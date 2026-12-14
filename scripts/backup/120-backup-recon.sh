#!/usr/bin/env bash
# 备份现状侦察（只读，不改任何东西）
set -u
echo "########## 1. 磁盘与挂载 ##########"
df -hT | grep -Ev 'tmpfs|devtmpfs|overlay'
echo
echo "########## 2. 大目录占用（根盘 TOP） ##########"
du -sh /var/lib/docker /var/lib/containerd /var/lib/longhorn /var/lib/etcd /var/opt/gitlab /data /opt 2>/dev/null | sort -h
echo
echo "########## 3. StorageClass ##########"
kubectl get sc 2>&1
echo
echo "########## 4. PVC 清单 ##########"
kubectl get pvc -A 2>&1 | awk 'NR==1 || $0 !~ /^kube-/'
echo
echo "########## 5. PV 后端明细 ##########"
kubectl get pv -o json 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
for p in d['items']:
    n=p['metadata']['name']; cap=p['spec']['capacity']['storage']
    sc=p.get('spec',{}).get('storageClassName','')
    ref=p['spec'].get('claimRef',{})
    claim='%s/%s'%(ref.get('namespace',''),ref.get('name',''))
    src=''
    for k in ('hostPath','nfs','csi','local'):
        if k in p['spec']:
            if k=='csi':
                src='csi:%s %s'%(p['spec']['csi'].get('driver'),p['spec']['csi'].get('volumeHandle'))
            elif k=='hostPath':
                src='hostPath:'+p['spec']['hostPath']['path']
            elif k=='nfs':
                src='nfs:%s:%s'%(p['spec']['nfs']['server'],p['spec']['nfs']['path'])
            else:
                src='local:'+p['spec']['local']['path']
    print('%-52s %-7s %-18s %-40s %s'%(n,cap,sc,claim,src))
"
echo
echo "########## 6. Longhorn 卷 ##########"
kubectl -n longhorn-system get volumes.longhorn.io 2>&1 | head -30
echo
echo "########## 7. Longhorn 备份目标/快照 ##########"
kubectl -n longhorn-system get setting backup-target 2>&1
kubectl -n longhorn-system get volumesnapshot 2>&1 | head -5
kubectl -n longhorn-system get backups.longhorn.io 2>&1 | head -5
echo
echo "########## 8. etcd ##########"
ls -ld /var/lib/etcd 2>/dev/null; du -sh /var/lib/etcd 2>/dev/null
ls -l /var/lib/etcd-backup 2>/dev/null || echo "无 /var/lib/etcd-backup"
command -v etcdctl || echo "宿主机无 etcdctl"
echo
echo "########## 9. GitLab 形态 ##########"
docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null | grep -i gitlab || echo "docker 里无 gitlab"
kubectl get ns gitlab 2>&1 | tail -1
sudo -u git psql -tAc 'select version()' 2>/dev/null | head -1 || echo "宿主机 git 用户 psql 不可用"
ls -lh /var/opt/gitlab/backups 2>/dev/null | tail -5
cat /etc/gitlab/gitlab.rb 2>/dev/null | grep -E "^gitlab_rails\['backup|^external_url|backup_keep_time" || echo "未读到 gitlab.rb 备份项"
echo
echo "########## 10. Harbor 形态与数据库 ##########"
kubectl -n harbor get pods 2>&1 | head -20
kubectl -n harbor get pvc 2>&1 | head -10
kubectl -n harbor get secret 2>&1 | grep -iE "database|postgres" | head -5
echo
echo "########## 11. 其他有状态组件的存储 ##########"
for ns in keycloak openproject nexus sonarqube artifactory jfrog elk monitoring mysql-ha tracing argocd; do
  echo "--- $ns ---"
  kubectl -n $ns get pvc --no-headers 2>/dev/null | awk '{print "  pvc:",$1,$2,$4,$5}'
done
echo
echo "########## 12. ES 快照仓库 ##########"
curl -s -m 5 http://127.0.0.1:30200/_snapshot 2>/dev/null | head -c 300; echo
curl -s -m 5 http://127.0.0.1:30200/_cat/indices?h=index,store.size 2>/dev/null | sort -k2 -h | tail -10
echo
echo "########## 13. MinIO（monitoring） ##########"
kubectl -n monitoring get pod 2>&1 | grep -i minio
kubectl -n monitoring get pvc 2>&1 | head -5
echo
echo "########## 14. 已有备份任务/脚本 ##########"
crontab -l 2>/dev/null | grep -viE "^#" | head -20 || echo "root 无 cron"
ls -l /root/*backup* /root/sec 2>/dev/null | head -10
ls /etc/cron.d 2>/dev/null | head
echo
echo "########## 15. 备份目标候选 ##########"
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT 2>/dev/null | grep -v loop
echo "--- 外挂/NFS 挂载 ---"
mount | grep -E "nfs|cifs|192\.168" | head -10 || echo "无网络挂载"
echo
echo "########## 16. 组件版本（决定备份命令） ##########"
kubectl -n harbor get deploy -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}' 2>/dev/null | head -10
kubectl get ns 2>/dev/null | wc -l