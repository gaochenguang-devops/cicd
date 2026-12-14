#!/usr/bin/env bash
# ============================================================================
# 130-backup.sh —— 全栈备份主脚本（单节点 K8s + 15 个有状态组件）
#
# 用法：
#   bash 130-backup.sh                        # 标准备份（不含 Harbor 镜像层）
#   bash 130-backup.sh --with-registry        # 含 Harbor 镜像层（增量，硬链接）
#   bash 130-backup.sh --only etcd,db,config  # 只跑指定层
#   bash 130-backup.sh --dest /mnt/usb/bk     # 换备份目标
#   bash 130-backup.sh --prune                # 备份后清理超期
#   bash 130-backup.sh --es-quiesce           # 备份 ES 前停 Pod（强一致，会中断检索）
#
# 分层：etcd / k8s / db / fs / gitlab / registry / config
# 产出：$DEST/<时间戳>/  内含 00-INDEX.md、checksums.sha256、各层数据
# 退出码：0 全部成功；1 有失败项（详见日志尾部与 00-INDEX.md）
# ============================================================================
set -uo pipefail

DEST="${BACKUP_DEST:-/backup}"
KEEP_DAYS="${KEEP_DAYS:-30}"
STAMP="$(date +%Y%m%d-%H%M%S)"
ONLY="all"
WITH_REGISTRY=0
ES_QUIESCE=0
PRUNE=0
FAILS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --only)          ONLY="$2"; shift 2 ;;
    --dest)          DEST="$2"; shift 2 ;;
    --with-registry) WITH_REGISTRY=1; shift ;;
    --es-quiesce)    ES_QUIESCE=1; shift ;;
    --prune)         PRUNE=1; shift ;;
    -h|--help)       sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

DIR="$DEST/$STAMP"
LOGDIR="$DEST/logs"
LOG="$LOGDIR/backup-$STAMP.log"
KEYFILE="/root/.backup.key"
START_TS=$(date +%s)

mkdir -p "$DIR" "$LOGDIR"

log(){ printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$LOG"; }
fail(){ FAILS+=("$1"); log "  ✗ 失败：$1"; }
ok(){ log "  ✓ $*"; }

want(){
  [ "$ONLY" = "all" ] && return 0
  case ",$ONLY," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

# ---------- 加密钥匙（首次生成，务必单独抄走） ----------
if [ ! -f "$KEYFILE" ]; then
  umask 077; openssl rand -base64 32 > "$KEYFILE"; umask 022
  log "!! 首次运行，已生成备份加密钥匙 $KEYFILE"
  log "!! 请立刻把它抄进密码管理器：cat $KEYFILE"
fi
enc(){ openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -salt -pass "file:$KEYFILE"; }
dec(){ openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 -salt -pass "file:$KEYFILE"; }

# ---------- 工具函数 ----------
podpfx(){ kubectl -n "$1" get pod --no-headers 2>/dev/null | awk -v p="$2" '$1 ~ "^"p {print $1; exit}'; }

secretval(){
  kubectl -n "$1" get secret "$2" -o "jsonpath={.data.$3}" 2>/dev/null | base64 -d 2>/dev/null
}

pgdump(){ # ns podprefix db user secret secretkey outfile
  local ns="$1" pfx="$2" db="$3" usr="$4" sec="$5" skey="$6" out="$7"
  local pod pw
  pod=$(podpfx "$ns" "$pfx")
  [ -z "$pod" ] && { fail "pg_dump $ns/$db：找不到 Pod"; return 1; }
  pw=$(secretval "$ns" "$sec" "$skey")
  [ -z "$pw" ] && { fail "pg_dump $ns/$db：取不到密码 $sec/$skey"; return 1; }
  if kubectl -n "$ns" exec "$pod" -- env PGPASSWORD="$pw" \
       pg_dump -U "$usr" -d "$db" -Fc --no-owner --no-privileges > "$out" 2>>"$LOG"; then
    if [ "$(head -c 5 "$out")" = "PGDMP" ]; then
      ok "$ns/$db  →  $(du -h "$out" | cut -f1)"
    else
      fail "pg_dump $ns/$db：产出不是合法 PGDMP 文件"; rm -f "$out"
    fi
  else
    fail "pg_dump $ns/$db 执行失败"; rm -f "$out"
  fi
}

tarz(){ # src outfile [extra tar args]
  local src="$1" out="$2"; shift 2
  if ( cd "$src" && tar -I 'zstd -3 -T0' -cf "$out" "$@" . ) 2>>"$LOG"; then
    ok "$(basename "$out")  ←  $src  ($(du -h "$out" | cut -f1))"
  else
    fail "tar $src"; rm -f "$out"
  fi
}

longhorn_mount(){ # ns pvc → 宿主机挂载点
  local pv mp
  pv=$(kubectl -n "$1" get pvc "$2" -o jsonpath='{.spec.volumeName}' 2>/dev/null)
  [ -z "$pv" ] && return 1
  mp=$(mount 2>/dev/null | awk -v p="$pv" '$0 ~ p {print $3; exit}')
  [ -n "$mp" ] && echo "$mp"
}

# ============================================================================
log "===== 备份开始  $STAMP  →  $DIR ====="
df -h "$DEST" | tail -1 | tee -a "$LOG"

# ---------- 1. etcd ----------
if want etcd; then
  log "[1/7] etcd 快照"
  mkdir -p "$DIR/etcd"
  ETCD_POD=$(kubectl -n kube-system get pod --no-headers 2>/dev/null | awk '/^etcd-/ {print $1; exit}')
  if [ -z "$ETCD_POD" ]; then
    fail "etcd：找不到 etcd Pod"
  else
    SNAP="/var/lib/etcd/bk-$STAMP.db"
    if kubectl -n kube-system exec "$ETCD_POD" -c etcd -- etcdctl \
         --endpoints=https://127.0.0.1:2379 \
         --cacert=/etc/kubernetes/pki/etcd/ca.crt \
         --cert=/etc/kubernetes/pki/etcd/server.crt \
         --key=/etc/kubernetes/pki/etcd/server.key \
         snapshot save "$SNAP" >>"$LOG" 2>&1; then
      mv -f "$SNAP" "$DIR/etcd/etcd-snapshot.db"
      chmod 600 "$DIR/etcd/etcd-snapshot.db"
      REV=$(kubectl -n kube-system exec "$ETCD_POD" -c etcd -- etcdctl \
              --endpoints=https://127.0.0.1:2379 \
              --cacert=/etc/kubernetes/pki/etcd/ca.crt \
              --cert=/etc/kubernetes/pki/etcd/server.crt \
              --key=/etc/kubernetes/pki/etcd/server.key \
              endpoint status -w json 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)[0]["Status"]["header"]["revision"])' 2>/dev/null)
      echo "revision=$REV" > "$DIR/etcd/revision.txt"
      ok "etcd 快照 $(du -h "$DIR/etcd/etcd-snapshot.db" | cut -f1)，revision=$REV"
    else
      fail "etcd：snapshot save 失败"
    fi
  fi
fi

# ---------- 2. K8s 资源与清单 ----------
if want k8s; then
  log "[2/7] K8s 资源清单"
  mkdir -p "$DIR/k8s"
  kubectl get ns -o name > "$DIR/k8s/namespaces.txt" 2>>"$LOG"

  # 工作负载类资源（不含 secret，secret 单独加密）
  kubectl get deploy,sts,ds,cronjob,job,svc,ing,pvc,sc,cm,sa,role,rolebinding,netpol,limitrange,resourcequota -A -o yaml \
    > "$DIR/k8s/workloads.yaml" 2>>"$LOG" && ok "workloads.yaml" || fail "导出 workloads"

  # 集群级 RBAC / CRD / webhook / storageclass
  kubectl get clusterrole,clusterrolebinding,crd,mutatingwebhookconfiguration,validatingwebhookconfiguration,priorityclass -o yaml \
    > "$DIR/k8s/cluster-scope.yaml" 2>>"$LOG" && ok "cluster-scope.yaml" || fail "导出 cluster-scope"

  # GitOps 活配置（ArgoCD 的 Application 不在 Git 里就是单点）
  kubectl get applications.argoproj.io,applicationsets.argoproj.io,appprojects.argoproj.io -A -o yaml \
    > "$DIR/k8s/argocd-apps.yaml" 2>>"$LOG" && ok "argocd-apps.yaml" || true

  # Secret 全量加密（含 SA token、镜像拉取凭据、数据库口令）
  if kubectl get secret -A -o yaml 2>/dev/null | enc > "$DIR/k8s/secrets.yaml.enc"; then
    ok "secrets.yaml.enc  $(du -h "$DIR/k8s/secrets.yaml.enc" | cut -f1)"
  else
    fail "导出 secret"
  fi

  # 集群 PKI（没有它无法重建集群，最高优先级敏感件）
  tar -czf "$DIR/k8s/pki.tar.gz" -C /etc/kubernetes pki admin.conf controller-manager.conf scheduler.conf kubelet.conf 2>>"$LOG" \
    && enc < "$DIR/k8s/pki.tar.gz" > "$DIR/k8s/pki.tar.gz.enc" \
    && rm -f "$DIR/k8s/pki.tar.gz" \
    && ok "pki.tar.gz.enc（含 CA 私钥，已加密）" || fail "备份 /etc/kubernetes/pki"

  # helm 已装 chart 版本
  command -v helm >/dev/null && helm list -A -o yaml > "$DIR/k8s/helm-releases.yaml" 2>/dev/null && ok "helm-releases.yaml"
fi

# ---------- 3. 数据库 ----------
if want db; then
  log "[3/7] 数据库逻辑备份（pg_dump -Fc）"
  mkdir -p "$DIR/db"
  pgdump harbor      "harbor-database"  registry    postgres    harbor-database    POSTGRES_PASSWORD "$DIR/db/harbor.dump"
  pgdump keycloak    "keycloak-db"      keycloak    keycloak    keycloak-db        password          "$DIR/db/keycloak.dump"
  pgdump openproject "openproject-db"   openproject openproject openproject-secret db-password      "$DIR/db/openproject.dump"
  pgdump sonar       "sonar-db"         sonar       sonar       sonar-db           password          "$DIR/db/sonar.dump"
  pgdump artifactory "artifactory-db"   artifactory artifactory artifactory-db     password          "$DIR/db/artifactory.dump"

  # MySQL HA 当前未运行，只记录状态
  if ! ss -lnt 2>/dev/null | grep -q ':3306'; then
    log "  · MySQL HA 未在监听 3306，跳过（仅备份编排文件，见 config 层）"
  fi
fi

# ---------- 4. 文件系统卷 ----------
if want fs; then
  log "[4/7] 文件系统卷（hostPath / Longhorn）"
  mkdir -p "$DIR/fs"

  [ -d /data/jenkins ]     && tarz /data/jenkins     "$DIR/fs/jenkins-home.tar.zst"
  [ -d /data/nexus ]       && tarz /data/nexus       "$DIR/fs/nexus-data.tar.zst"
  [ -d /data/sonarqube ]   && tarz /data/sonarqube   "$DIR/fs/sonarqube-data.tar.zst" --exclude=./data/es6
  [ -d /data/artifactory/data ] && tarz /data/artifactory/data "$DIR/fs/artifactory-data.tar.zst"
  [ -d /data/openproject/assets ] && tarz /data/openproject/assets "$DIR/fs/openproject-assets.tar.zst"
  [ -d /data/loki ]        && tarz /data/loki        "$DIR/fs/loki-data.tar.zst"

  # Elasticsearch（Longhorn 卷，宿主机挂载点动态查）
  ES_MP=$(longhorn_mount elk data-elasticsearch-0)
  if [ -n "${ES_MP:-}" ]; then
    if [ "$ES_QUIESCE" = "1" ]; then
      log "  · 暂停 ES 写入（scale 0）…"
      kubectl -n elk scale sts elasticsearch --replicas=0 >>"$LOG" 2>&1
      for i in $(seq 1 60); do
        [ -z "$(kubectl -n elk get pod -l app=elasticsearch --no-headers 2>/dev/null)" ] && break; sleep 2
      done
      ES_MP=$(longhorn_mount elk data-elasticsearch-0)   # 重新解析（Pod 重建后路径会变）
    fi
    [ -n "$ES_MP" ] && tarz "$ES_MP" "$DIR/fs/elasticsearch-data.tar.zst"
    if [ "$ES_QUIESCE" = "1" ]; then
      kubectl -n elk scale sts elasticsearch --replicas=1 >>"$LOG" 2>&1
      kubectl -n elk rollout status sts/elasticsearch --timeout=180s >>"$LOG" 2>&1 && ok "ES 已恢复 1 副本"
    fi
  else
    fail "ES：解析不到 Longhorn 挂载点"
  fi

  # Thanos 对象存储（MinIO hostPath）
  [ -d /data/thanos/minio ] && tarz /data/thanos/minio "$DIR/fs/thanos-minio.tar.zst"
fi

# ---------- 5. GitLab ----------
if want gitlab; then
  log "[5/7] GitLab（应用一致性备份）"
  mkdir -p "$DIR/gitlab"
  if systemctl is-active --quiet gitlab-runsvdir; then
    # gitlab-backup 会在 /var/opt/gitlab/backups 生成 <ts>_gitlab_backup.tar
    if gitlab-backup create SKIP=registry,builds,pages >>"$LOG" 2>&1; then
      BK=$(ls -1t /var/opt/gitlab/backups/*_gitlab_backup.tar 2>/dev/null | head -1)
      if [ -n "$BK" ]; then
        cp -f "$BK" "$DIR/gitlab/"
        ok "GitLab 备份 $(du -h "$BK" | cut -f1)"
      else
        fail "GitLab：未生成 tar"
      fi
    else
      fail "gitlab-backup create 失败"
    fi
    cp -f /etc/gitlab/gitlab.rb           "$DIR/gitlab/"
    cp -f /etc/gitlab/gitlab-secrets.json "$DIR/gitlab/"
    cp -f /etc/gitlab-runner/config.toml  "$DIR/gitlab/" 2>/dev/null
    chmod -R 600 "$DIR/gitlab"/*
  else
    fail "GitLab：gitlab-runsvdir 未运行"
  fi
fi

# ---------- 6. Harbor 镜像层（可选，增量） ----------
if [ "$WITH_REGISTRY" = "1" ] && want registry; then
  log "[6/7] Harbor registry 镜像层（rsync 硬链接增量）"
  mkdir -p "$DIR/registry"
  LAST=$(ls -1d "$DEST"/20*/registry 2>/dev/null | grep -v "$STAMP" | tail -1)
  if [ -n "${LAST:-}" ]; then
    log "  · 基准：$LAST"
    if rsync -a --delete --link-dest="$LAST" /data/harbor/registry/ "$DIR/registry/" 2>>"$LOG"; then
      ok "registry 增量完成（$(du -sh "$DIR/registry" | cut -f1) 逻辑，$(du -sh --apparent-size "$DIR/registry" | cut -f1) 实际）"
    else
      fail "rsync registry"
    fi
  else
    if cp -a /data/harbor/registry/. "$DIR/registry/" 2>>"$LOG"; then
      ok "registry 首次全量（$(du -sh "$DIR/registry" | cut -f1)）"
    else
      fail "首次全量 registry"
    fi
  fi
else
  log "[6/7] 跳过 Harbor registry（加 --with-registry 开启）"
fi

# ---------- 7. 配置与凭据 ----------
if want config; then
  log "[7/7] 配置、凭据、宿主机状态"
  mkdir -p "$DIR/config"
  cp -f /etc/hosts "$DIR/config/hosts" 2>/dev/null
  cp -f /etc/resolv.conf "$DIR/config/resolv.conf" 2>/dev/null
  cp -f /etc/containerd/config.toml "$DIR/config/containerd-config.toml" 2>/dev/null
  cp -f /var/lib/kubelet/config.yaml "$DIR/config/kubelet-config.yaml" 2>/dev/null
  cp -f /etc/systemd/system/kubelet.service.d/10-kubeadm.conf "$DIR/config/" 2>/dev/null
  crontab -l > "$DIR/config/crontab-root.txt" 2>/dev/null
  systemctl list-units --type=service --state=running --no-pager 2>/dev/null | awk '{print $1}' > "$DIR/config/running-services.txt"
  ss -lntp 2>/dev/null > "$DIR/config/listen-ports.txt"
  lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT 2>/dev/null > "$DIR/config/lsblk.txt"

  # 项目编排文件（脚本、清单、文档）
  if [ -d /root/cicd/.git ]; then
    git -C /root/cicd bundle create "$DIR/config/cicd-repo.bundle" --all >>"$LOG" 2>&1 \
      && ok "cicd 仓库 bundle（含全部历史）" || fail "git bundle"
  elif [ -d /root/cicd ]; then
    tarz /root/cicd "$DIR/config/cicd-scripts.tar.zst" --exclude=./.git
  fi

  # MySQL HA 编排（当前未运行，但配置有价值）
  [ -d /data/mysql-ha ] && tarz /data/mysql-ha "$DIR/config/mysql-ha.tar.zst"

  # 敏感配置统一加密
  tar -czf - -C / root/.ssh /etc/gitlab-runner /data/mysql-ha/secret.env 2>/dev/null | enc > "$DIR/config/sensitive.tar.gz.enc" \
    && ok "sensitive.tar.gz.enc（ssh key / runner token / mysql secret）" || true
fi

# ---------- 索引与校验 ----------
log "生成索引与校验和"
IMGS=$(kubectl get pod -A -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null | sort -u)
{
  echo "# 备份索引 $STAMP"
  echo
  echo "- 主机：$(hostname) / $(hostname -I | awk '{print $1}')"
  echo "- 时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "- K8s：$(kubectl version -o json 2>/dev/null | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["serverVersion"]["gitVersion"])' 2>/dev/null)"
  echo "- 节点：$(kubectl get node --no-headers 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
  echo "- 命名空间数：$(kubectl get ns --no-headers 2>/dev/null | wc -l)"
  echo "- 使用镜像种数：$(echo "$IMGS" | wc -l)"
  echo "- etcd revision：$(cat "$DIR/etcd/revision.txt" 2>/dev/null | cut -d= -f2)"
  echo
  echo "## 各层体积"
  echo '```'
  du -sh "$DIR"/* 2>/dev/null | sort -h
  echo '```'
  echo
  echo "## 失败项"
  if [ ${#FAILS[@]} -eq 0 ]; then echo "无"; else printf -- '- %s\n' "${FAILS[@]}"; fi
  echo
  echo "## 恢复入口"
  echo '```'
  echo 'bash 131-restore.sh --list                     # 看有哪些备份'
  echo 'bash 131-restore.sh --from <此目录> --component etcd --yes'
  echo 'bash 132-verify.sh --from <此目录>             # 演练校验'
  echo '```'
} > "$DIR/00-INDEX.md"

echo "$IMGS" > "$DIR/00-images.txt"
kubectl get pvc -A --no-headers 2>/dev/null > "$DIR/00-pvc.txt"
kubectl get pv --no-headers 2>/dev/null > "$DIR/00-pv.txt"

( cd "$DIR" && find . -type f ! -name checksums.sha256 -print0 | sort -z | xargs -0 sha256sum > checksums.sha256 2>/dev/null )
ok "checksums.sha256（$(wc -l < "$DIR/checksums.sha256") 个文件）"

if [ "$PRUNE" = "1" ]; then
  log "清理超过 ${KEEP_DAYS} 天的备份"
  find "$DEST" -maxdepth 1 -type d -name '20*' -mtime +"$KEEP_DAYS" -print -exec rm -rf {} + 2>/dev/null | tee -a "$LOG"
fi

COST=$(( $(date +%s) - START_TS ))
TOTAL=$(du -sh "$DIR" | cut -f1)
log "===== 完成：$TOTAL，耗时 ${COST}s，失败 ${#FAILS[@]} 项 ====="
if [ ${#FAILS[@]} -gt 0 ]; then
  printf '  - %s\n' "${FAILS[@]}" | tee -a "$LOG"
  exit 1
fi
exit 0