#!/usr/bin/env bash
# ============================================================================
# 131-restore.sh —— 分组件恢复（默认只打印计划，加 --yes 才动手）
#
# 用法：
#   bash 131-restore.sh --list
#   bash 131-restore.sh --component db:harbor            # 看计划
#   bash 131-restore.sh --component db:harbor --yes      # 真的恢复
#   bash 131-restore.sh --from /home/backup/2026... --component fs:jenkins --yes
#
# 组件名：
#   etcd | k8s | secrets | gitlab | registry
#   db:harbor | db:keycloak | db:openproject | db:sonar | db:artifactory
#   fs:jenkins | fs:nexus | fs:sonarqube | fs:artifactory | fs:openproject | fs:es | fs:loki | fs:thanos
#
# 不指定 --from 时，自动在 $DEST 下按时间倒序找“最近一个包含该组件”的备份
# —— 因为每日备份与每周备份的层不同，恢复时不必记住目录。
# ============================================================================
set -uo pipefail

DEST="${BACKUP_DEST:-/backup}"
KEYFILE="/root/.backup.key"
FROM=""
COMP=""
YES=0
SKIP_SUM=0

while [ $# -gt 0 ]; do
  case "$1" in
    --list)      for d in $(ls -1dt "$DEST"/20*/ 2>/dev/null); do
                   layers=""
                   for L in etcd k8s db gitlab registry config; do
                     [ -d "$d/$L" ] && layers="$layers$L,"
                   done
                   [ -n "$(ls -A "$d"/fs 2>/dev/null)" ] && layers="${layers}fs,"
                   printf '%s  %6s  %-34s %s\n' "${d%/}" "$(du -sh "$d" 2>/dev/null | cut -f1)" "${layers%,}" "$(grep -c '^- ' "$d/00-INDEX.md" 2>/dev/null)"
                 done; exit 0 ;;
    --from)      FROM="$2"; shift 2 ;;
    --component) COMP="$2"; shift 2 ;;
    --yes)       YES=1; shift ;;
    --skip-checksum) SKIP_SUM=1; shift ;;
    -h|--help)   sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

[ -z "$COMP" ] && { echo "必须指定 --component，或先 --list"; exit 2; }
log(){ printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die(){ echo "✗ $*"; exit 1; }
run(){ if [ "$YES" = "1" ]; then log "执行：$*"; eval "$@"; else log "将执行：$*"; fi; }
# 带口令的命令用这个：打印时把口令替换成 ***，避免终端/日志泄露
run_masked(){
  local cmd="$1" secret="${2:-}" shown
  shown="$cmd"
  [ -n "$secret" ] && shown="${cmd//$secret/***}"
  if [ "$YES" = "1" ]; then log "执行：$shown"; eval "$cmd"; else log "将执行：$shown"; fi
}

dec(){ openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 -salt -pass "file:$KEYFILE"; }
podpfx(){ kubectl -n "$1" get pod --no-headers 2>/dev/null | awk -v p="$2" '$1 ~ "^"p {print $1; exit}'; }
secretval(){ kubectl -n "$1" get secret "$2" -o "jsonpath={.data.$3}" 2>/dev/null | base64 -d 2>/dev/null; }

find_layer(){ # 相对路径 → 最近的包含它的备份目录
  local pat="$1" d
  for d in $(ls -1dt "$DEST"/20*/ 2>/dev/null); do
    d="${d%/}"
    if [ -e "$d/$pat" ]; then echo "$d"; return 0; fi
  done
  return 1
}

wait_gone(){ # ns label 超时秒
  local i
  for i in $(seq 1 $3); do
    [ -z "$(kubectl -n "$1" get pod -l "$2" --no-headers 2>/dev/null)" ] && return 0
    sleep 2
  done
  return 1
}

# ---------- 定位备份 ----------
LAYER_PATH=""
case "$COMP" in
  etcd)        LAYER_PATH="etcd/etcd-snapshot.db" ;;
  k8s)         LAYER_PATH="k8s/workloads.yaml" ;;
  secrets)     LAYER_PATH="k8s/secrets.yaml.enc" ;;
  gitlab)      LAYER_PATH="gitlab/gitlab.rb" ;;
  registry)    LAYER_PATH="registry" ;;
  db:harbor)        LAYER_PATH="db/harbor.dump" ;;
  db:keycloak)      LAYER_PATH="db/keycloak.dump" ;;
  db:openproject)   LAYER_PATH="db/openproject.dump" ;;
  db:sonar)         LAYER_PATH="db/sonar.dump" ;;
  db:artifactory)   LAYER_PATH="db/artifactory.dump" ;;
  fs:jenkins)       LAYER_PATH="fs/jenkins-home.tar.zst" ;;
  fs:nexus)         LAYER_PATH="fs/nexus-data.tar.zst" ;;
  fs:sonarqube)     LAYER_PATH="fs/sonarqube-data.tar.zst" ;;
  fs:artifactory)   LAYER_PATH="fs/artifactory-data.tar.zst" ;;
  fs:openproject)   LAYER_PATH="fs/openproject-assets.tar.zst" ;;
  fs:es)            LAYER_PATH="fs/elasticsearch-data.tar.zst" ;;
  fs:loki)          LAYER_PATH="fs/loki-data.tar.zst" ;;
  fs:thanos)        LAYER_PATH="fs/thanos-minio.tar.zst" ;;
  *) die "未知组件：$COMP（用 --help 看清单）" ;;
esac

if [ -n "$FROM" ]; then
  SRCDIR="${FROM%/}"
  [ -e "$SRCDIR/$LAYER_PATH" ] || die "$SRCDIR 里没有 $LAYER_PATH"
else
  SRCDIR=$(find_layer "$LAYER_PATH") || die "在 $DEST 下找不到含 $LAYER_PATH 的备份"
fi

echo "=============================================="
echo " 组件：$COMP"
echo " 来源：$SRCDIR"
echo " 方式：$([ "$YES" = "1" ] && echo '真实执行' || echo '演练（只打印，加 --yes 执行）')"
echo "=============================================="

# ---------- 校验和 ----------
if [ "$SKIP_SUM" = "0" ] && [ -f "$SRCDIR/checksums.sha256" ]; then
  log "校验源文件完整性…"
  ( cd "$SRCDIR" && sha256sum -c checksums.sha256 >/dev/null 2>&1 ) \
    && log "✓ 校验和全部通过" \
    || die "校验和不通过，拒绝恢复（确需强制，加 --skip-checksum）"
fi

# ============================================================================
case "$COMP" in
# ---------------------------------------------------------------- etcd
etcd)
  echo
  echo "etcd 恢复 = 回到快照时刻的整个集群状态（之后的部署/配置全部丢失）。"
  echo "单节点做法必须停机，脚本只做‘旁路还原’，替换文件留给你确认。"
  echo
  ETCD_POD=$(kubectl -n kube-system get pod --no-headers | awk '/^etcd-/ {print $1; exit}')
  log "1) 把快照复制到 etcd 数据目录旁（Pod 内可读）"
  run "cp -f '$SRCDIR/etcd/etcd-snapshot.db' /var/lib/etcd/restore-src.db"
  log "2) 还原到 /var/lib/etcd/restore-data（hostPath 内，不覆盖现有数据）"
  log "   注意：不能写到 /var/lib/etcd-restore —— 那个路径不在 hostPath 里，Pod 一删就没了"
  run "kubectl -n kube-system exec $ETCD_POD -c etcd -- etcdctl snapshot restore /var/lib/etcd/restore-src.db --data-dir=/var/lib/etcd/restore-data --initial-cluster=pxe-boot-test-1=https://192.168.200.12:2380 --initial-advertise-peer-urls=https://192.168.200.12:2380 --name=pxe-boot-test-1"
  cat <<'EOF'

   3) 人工切换（三条命令，逐条确认）：
      mv /etc/kubernetes/manifests/etcd.yaml /root/etcd.yaml.bak
      # 把 etcd.yaml 里 hostPath 的 /var/lib/etcd 改成 /var/lib/etcd/restore-data
      mv /root/etcd.yaml.bak /etc/kubernetes/manifests/etcd.yaml
      kubectl get pod -n kube-system -w        # 等 etcd 重新 Running

   4) 验证：
      kubectl get nodes && kubectl get pod -A | grep -v Running

   5) 回滚（如果起不来）：把 hostPath 改回 /var/lib/etcd，恢复原 manifest。
EOF
  ;;
# ---------------------------------------------------------------- k8s 资源
k8s)
  OUT=/root/restore-$COMP-$(date +%H%M%S)
  log "解出资源清单到 $OUT（不自动 apply，避免覆盖现有对象）"
  run "mkdir -p $OUT && cp -f '$SRCDIR'/k8s/*.yaml '$SRCDIR'/k8s/*.txt $OUT/ 2>/dev/null"
  cat <<EOF

   看差异（推荐先做这个，再决定 apply 哪些）：
     kubectl diff -f $OUT/workloads.yaml | head -80

   全量重建命名空间级资源（谨慎）：
     kubectl apply -f $OUT/workloads.yaml

   集群级 RBAC / CRD：
     kubectl apply -f $OUT/cluster-scope.yaml

   ArgoCD 应用（GitOps 的活配置，Git 里没有就得靠它）：
     kubectl apply -f $OUT/argocd-apps.yaml
EOF
  ;;
# ---------------------------------------------------------------- secrets
secrets)
  log "解密并 apply 全部 Secret（会覆盖同名对象）"
  run "dec < '$SRCDIR/k8s/secrets.yaml.enc' > /tmp/secrets.yaml && kubectl apply -f /tmp/secrets.yaml && rm -f /tmp/secrets.yaml"
  log "提示：SA token 类 Secret 由集群自动重建，apply 时可能报 already exists，可忽略"
  ;;
# ---------------------------------------------------------------- gitlab
gitlab)
  BK=$(ls -1 "$SRCDIR/gitlab"/*_gitlab_backup.tar 2>/dev/null | head -1)
  [ -z "$BK" ] && die "备份里没有 gitlab tar"
  TS=$(basename "$BK" | sed 's/_gitlab_backup.tar//')
  echo
  echo "GitLab 恢复顺序很重要：先 secrets.json，再数据，最后 reconfigure。"
  echo "如果 /etc/gitlab/gitlab-secrets.json 丢了，CI 变量、2FA、runner token 全部作废。"
  echo
  log "1) 恢复配置与密钥"
  run "cp -f '$SRCDIR/gitlab/gitlab.rb' /etc/gitlab/gitlab.rb && cp -f '$SRCDIR/gitlab/gitlab-secrets.json' /etc/gitlab/gitlab-secrets.json && chmod 600 /etc/gitlab/gitlab-secrets.json"
  log "2) 停写入服务"
  run "gitlab-ctl stop puma sidekiq"
  log "3) 放回备份包（文件名必须是 <时间戳>_gitlab_backup.tar）"
  run "cp -f '$BK' /var/opt/gitlab/backups/ && chown git:git /var/opt/gitlab/backups/$(basename "$BK")"
  log "4) 恢复数据"
  run "GITLAB_ASSUME_YES=1 gitlab-backup restore BACKUP=$TS"
  log "5) 重配并启动"
  run "gitlab-ctl reconfigure && gitlab-ctl restart && gitlab-rake gitlab:check SANITIZE=true"
  log "6) 验证：登录、看仓库列表、跑一条流水线"
  ;;
# ---------------------------------------------------------------- harbor registry
registry)
  echo
  echo "恢复镜像层：先停 harbor-core/jobservice/registry，再同步回去。"
  echo "注意：这只恢复 blob 文件，项目/标签元数据在 db/harbor.dump 里，两个都要。"
  echo
  log "1) 停写"
  run "kubectl -n harbor scale deploy harbor-core harbor-jobservice harbor-registry --replicas=0"
  run "sleep 20"
  log "2) 旧数据改名保留（不删，出问题能换回来）"
  run "mv /data/harbor/registry /data/harbor/registry.bak-$(date +%H%M%S)"
  log "3) 拷回"
  run "cp -a '$SRCDIR/registry' /data/harbor/registry"
  log "4) 起服务"
  run "kubectl -n harbor scale deploy harbor-core harbor-jobservice harbor-registry --replicas=1"
  run "kubectl -n harbor rollout status deploy/harbor-core --timeout=180s"
  log "5) 验证：docker pull 一个镜像 + 网页看项目"
  ;;
# ---------------------------------------------------------------- 数据库
db:*)
  case "$COMP" in
    db:harbor)      NS=harbor;      PFX=harbor-database;   DB=registry;    USR=postgres;    SEC=harbor-database;    SK=POSTGRES_PASSWORD; APPS="harbor-core harbor-jobservice harbor-registry" ;;
    db:keycloak)    NS=keycloak;    PFX=keycloak-db;       DB=keycloak;    USR=keycloak;    SEC=keycloak-db;        SK=password;          APPS="keycloak" ;;
    db:openproject) NS=openproject; PFX=openproject-db;    DB=openproject; USR=openproject; SEC=openproject-secret; SK=db-password;       APPS="openproject-web openproject-worker openproject-cron" ;;
    db:sonar)       NS=sonar;       PFX=sonar-db;          DB=sonar;       USR=sonar;       SEC=sonar-db;           SK=password;          APPS="sonarqube" ;;
    db:artifactory) NS=artifactory; PFX=artifactory-db;    DB=artifactory; USR=artifactory; SEC=artifactory-db;     SK=password;          APPS="artifactory" ;;
  esac
  POD=$(podpfx "$NS" "$PFX")
  [ -z "$POD" ] && die "找不到 $NS/$PFX 的 Pod（数据库自己得先活着）"
  PW=$(secretval "$NS" "$SEC" "$SK")
  [ -z "$PW" ] && die "取不到数据库口令 $SEC/$SK"
  echo
  echo "恢复 $NS/$DB："
  echo "  1) 停应用（保留数据库运行，否则连不上）"
  echo "  2) pg_restore --clean --if-exists 覆盖同名对象"
  echo "  3) 起应用并等就绪"
  echo
  log "1) 停应用：$APPS"
  for a in $APPS; do run "kubectl -n $NS scale deploy/$a --replicas=0"; done
  run "sleep 10"
  log "2) pg_restore（--clean 会覆盖同名对象，这是 RPO 的代价）"
  run_masked "kubectl -n $NS exec -i $POD -- env PGPASSWORD='$PW' pg_restore -U $USR -d $DB --clean --if-exists --no-owner --no-privileges < '$SRCDIR/db/'${COMP#db:}'.dump'" "$PW"
  log "3) 起应用"
  for a in $APPS; do run "kubectl -n $NS scale deploy/$a --replicas=1"; done
  log "4) 验证表数量（不是 0 就说明数据进来了）"
  run_masked "kubectl -n $NS exec -i $POD -- env PGPASSWORD='$PW' psql -U $USR -d $DB -tAc \"select count(*) from information_schema.tables where table_schema='public'\"" "$PW"
  ;;
# ---------------------------------------------------------------- 文件卷
fs:*)
  case "$COMP" in
    fs:jenkins)     NS=jenkins;     APP=jenkins;        DIR=/data/jenkins;             OWNER=1000:1000 ;;
    fs:nexus)       NS=nexus;       APP=nexus;          DIR=/data/nexus;               OWNER=200:200 ;;
    fs:sonarqube)   NS=sonar;       APP=sonarqube;      DIR=/data/sonarqube;           OWNER=1000:1000 ;;
    fs:artifactory) NS=artifactory; APP=artifactory;    DIR=/data/artifactory/data;    OWNER=1030:1030 ;;
    fs:openproject) NS=openproject; APP=openproject-web; DIR=/data/openproject/assets;  OWNER=1000:1000 ;;
    fs:loki)        NS=monitoring;  APP=loki;           DIR=/data/loki;                OWNER=1000:1000 ;;
    fs:thanos)      NS=monitoring;  APP=minio;          DIR=/data/thanos/minio;        OWNER=1000:1000 ;;
    fs:es)          NS=elk;         APP=elasticsearch;  DIR="";                        OWNER=1000:1000 ;;
  esac

  if [ "$COMP" = "fs:es" ]; then
    echo
    echo "ES 恢复需要维护窗口（会先停 StatefulSet，检索中断约 1~3 分钟）。"
    echo
    PV=$(kubectl -n elk get pvc data-elasticsearch-0 -o jsonpath='{.spec.volumeName}')
    log "1) 停 ES"
    run "kubectl -n elk scale sts/elasticsearch --replicas=0"
    run "sleep 15"
    log "2) 找卷的挂载点（Pod 停掉后 globalmount 可能消失，则挂 /dev/longhorn/$PV）"
    run "MP=\$(mount | awk '/$PV/ {print \$3; exit}'); [ -z \"\$MP\" ] && { mkdir -p /mnt/es-restore; mount /dev/longhorn/$PV /mnt/es-restore && MP=/mnt/es-restore; }; echo \"MP=\$MP\""
    log "3) 把现有数据移到 /data/es-old-<时间>（不直接删，出问题能换回来），再解包"
    log "   注意：不能 mv 挂载点本身（device busy），要移走里面的内容"
    run "MP=\$(mount | awk '/$PV/ {print \$3; exit}'); [ -z \"\$MP\" ] && MP=/mnt/es-restore; OLD=/data/es-old-\$(date +%H%M%S); mkdir -p \$OLD; mv \$MP/* \$OLD/ 2>/dev/null; tar -I zstd -xf '$SRCDIR/fs/elasticsearch-data.tar.zst' -C \$MP"
    log "4) 起 ES 并等 green"
    run "kubectl -n elk scale sts/elasticsearch --replicas=1"
    run "kubectl -n elk rollout status sts/elasticsearch --timeout=300s"
    run "curl -s http://127.0.0.1:30200/_cluster/health?pretty | grep status"
    exit 0
  fi

  echo
  echo "恢复 $DIR：先停应用 → 旧目录改名保留 → 解包 → 修正属主 → 起应用"
  echo
  log "1) 停应用"
  run "kubectl -n $NS scale deploy/$APP --replicas=0"
  run "sleep 8"
  log "2) 旧目录改名（不删除，回滚就换回来）"
  run "mv $DIR ${DIR}.bak-\$(date +%H%M%S) && mkdir -p $DIR"
  log "3) 解包"
  run "tar -I zstd -xf '$SRCDIR/fs/$(basename "$LAYER_PATH")' -C $DIR"
  log "4) 修正属主 $OWNER"
  run "chown -R $OWNER $DIR"
  log "5) 起应用"
  run "kubectl -n $NS scale deploy/$APP --replicas=1"
  run "kubectl -n $NS rollout status deploy/$APP --timeout=240s"
  log "6) 验证：见文档「恢复后验证清单」"
  ;;
esac

echo
if [ "$YES" = "0" ]; then
  echo "以上为演练。确认无误后加 --yes 执行。"
fi