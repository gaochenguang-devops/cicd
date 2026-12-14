#!/usr/bin/env bash
# 全域安全侦察（第三轮）：修正 ES 测试（索引名不能以下划线开头）+ 边界与凭据卫生
# 用法：bash 102-recon3.sh   （只读；ES 会建一个 sec-probe 临时索引，测完立即删）
set -uo pipefail
NODE=127.0.0.1
hr() { echo; echo "======== $* ========"; }

hr "1. Elasticsearch 匿名写/删（用合法索引名，上一轮 _sec_probe 被 400 是因为下划线开头）"
echo -n "  建索引 sec-probe: "; curl -s -m 8 -X PUT "http://$NODE:30200/sec-probe" -o /tmp/e1 -w '%{http_code}  '; head -c 60 /tmp/e1; echo
echo -n "  写一条文档:       "; curl -s -m 8 -X POST "http://$NODE:30200/sec-probe/_doc?refresh=true" -H 'Content-Type: application/json' -d '{"probe":"anonymous-write-ok"}' -o /tmp/e2 -w '%{http_code}  '; head -c 50 /tmp/e2; echo
echo -n "  读回刚写的:       "; curl -s -m 8 "http://$NODE:30200/sec-probe/_search" -o /tmp/e3 -w '%{http_code}  '; head -c 80 /tmp/e3; echo
echo -n "  删整个索引:       "; curl -s -m 8 -X DELETE "http://$NODE:30200/sec-probe" -o /tmp/e4 -w '%{http_code}  '; head -c 50 /tmp/e4; echo
echo "  （若上面是 200/201，结论：无认证即可增删索引，日志可被任意篡改）"
echo -n "  顺带看集群是否暴露节点信息: "; curl -s -m 8 "http://$NODE:30200/_cluster/health?pretty" | tr -d '\n ' | head -c 120; echo

hr "2. 监控栈匿名度（不走网关直连 NodePort）"
echo -n "  thanos 存储信息: "; curl -sk -m 8 "http://$NODE:30097/api/v1/status/flags" -o /tmp/t1 -w '%{http_code}  '; head -c 80 /tmp/t1; echo
echo -n "  thanos 能查 harbor 密码类指标?（标签枚举前 20 个）: "; curl -sk -m 8 "http://$NODE:30097/api/v1/label/__name__/values" | head -c 150; echo

hr "3. 边界：节点对外端口（除 K8s 以外的宿主服务）"
ss -lntp 2>/dev/null | awk 'NR>1 && $4 !~ /^(127\.0\.0\.1|\[::1\])/ {print "  "$4"  "$6}' | sort -u | head -30
echo "  --- 防火墙 ---"
systemctl is-active firewalld 2>/dev/null | sed 's/^/  firewalld: /'
systemctl is-active ufw 2>/dev/null | sed 's/^/  ufw: /'
iptables -L INPUT -n 2>/dev/null | head -5 | sed 's/^/  /'
echo "  --- SSH 安全 ---"
sshd -T 2>/dev/null | grep -E '^(permitrootlogin|passwordauthentication|pubkeyauthentication|permitemptypasswords|maxauthtries)' | sed 's/^/  /'

hr "4. GitLab（宿主机）入口与协议"
echo -n "  HTTP 80 是否跳转 HTTPS: "; curl -s -m 8 -o /dev/null -w '%{http_code} -> %{redirect_url}\n' http://127.0.0.1/users/sign_in
echo -n "  匿名项目枚举: "; curl -s -m 8 "http://127.0.0.1/api/v4/projects?per_page=3" -o /tmp/g1 -w '%{http_code}  '; head -c 80 /tmp/g1; echo
echo -n "  匿名用户枚举: "; curl -s -m 8 "http://127.0.0.1/api/v4/users?per_page=3" -o /tmp/g2 -w '%{http_code}  '; head -c 60 /tmp/g2; echo

hr "5. 证书与有效期（自签也要知道什么时候到期）"
kubeadm certs check-expiration 2>/dev/null | grep -E 'CERTIFICATE|CA' | head -8 | sed 's/^/  /'
echo "  --- 网关证书 ---"
echo | openssl s_client -connect 127.0.0.1:32636 -servername kibana.corp.local 2>/dev/null | openssl x509 -noout -subject -issuer -dates 2>/dev/null | sed 's/^/  /'

hr "6. 凭据卫生（.env 里的口令是否弱/复用）"
if [ -f /root/.ci/.env ]; then echo "  服务端 .env 存在"; else echo "  服务端无 /root/.ci/.env（口令只在本地与清单）"; fi
echo "  含口令的明文清单（manifests 里直接写 value: 的敏感项，抽样）:"
kubectl get deploy,statefulset -A -o json | python3 -c '
import json,sys,re
d=json.load(sys.stdin)
kw=re.compile(r"(PASS|PASSWORD|SECRET|TOKEN|KEY)$",re.I)
hits=[]
for it in d["items"]:
    ns=it["metadata"]["namespace"]; name=it["metadata"]["name"]
    for c in it["spec"]["template"]["spec"].get("containers",[]):
        for e in c.get("env",[]):
            if kw.search(e.get("name","")) and e.get("value"):
                hits.append(f"{ns}/{name}:{e[\"name\"]}")
print("    共 "+str(len(hits))+" 处")
for h in hits[:12]: print("    - "+h)
'

hr "7. 备份与恢复能力（安全最后一道是能回滚）"
echo "  Velero/etcd 快照定时任务:"; kubectl get cronjob -A --no-headers 2>/dev/null | sed 's/^/    /' || echo "    无"
echo "  Longhorn 快照数: $(kubectl -n longhorn-system get volumesnapshot -A --no-headers 2>/dev/null | wc -l)"
echo "  GitLab 备份 cron: $(crontab -l 2>/dev/null | grep -c gitlab || echo 0) 条"