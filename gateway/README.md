# gateway/ —— 网关（nginx 反向代理 + MetalLB VIP）

20 个 `*.corp.local` 站点全部经 `https://192.168.200.210/`（MetalLB L2）对外，`gateway/nginx.conf` 是**唯一配置源**。

集群内已无 `type: NodePort` 的 Service（2026-12-12 收敛 14 个为 ClusterIP），对外只剩 3 个 LoadBalancer VIP：网关 `210`、ingress-nginx `201`、istio-ingressgateway `200`。细节见 `docs/20-入口与安全/gateway/08-设计/访问层与证书.md` 3.3。

## 目录

| 文件 | 作用 |
| --- | --- |
| `nginx.conf` | 唯一源：20 个 server 段。改配置只改这里 |
| `../manifests/gateway/30-deployment-service.yaml` | 2 副本 Deployment（nginx + reloader sidecar，`maxUnavailable: 0`）+ LoadBalancer Service（固定 VIP 192.168.200.210，`externalTrafficPolicy: Local`） |
| `expected-status.tsv` | 回归基线：20 行 `域名<TAB>期望状态码<TAB>说明`，`skip` = 已知不测 |
| `apply.sh` | 服务器侧发布脚本（校验 → 备份 → 更新 CM → 等热重载 → 回归 → 失败回滚） |
| `drift-check.sh` | 仓库 vs 集群 ConfigMap 比对，漂移 exit 1 |
| `../scripts/gateway/440-deploy-gateway.ps1` | 工作站入口，日常只用它 |
| `../scripts/gateway/446-nodeport-to-clusterip.sh` | NodePort → ClusterIP（`--check` / 执行 / `--rollback`） |
| `../scripts/gateway/447-verify-no-nodeport.sh` | 收敛后的全量验收：20 站回归 + 老端口探测 + 类型统计 |
| `../scripts/gateway/445-podman-registry-fix.sh` | 把 podman 的 Harbor 地址从 `IP:30090` 改成 `harbor.corp.local` |
| `../scripts/gateway/476-fix-trivy-db.sh` | 把 Harbor 扫描器的漏洞库地址改到 `harbor.corp.local/trivy/*` 并重扫验证 |
| `../scripts/gateway/482~483-*.sh` | 全链路验收：交付包下载/解包/md5 自检、生产 Pod 与 Helm 版本核对 |
| `../scripts/gateway/479/481-approve-*.sh` | 无浏览器时用 Groovy 放行 ⑦ 生产审批、⑨ 制品确认 |

> 收敛 NodePort 后**必须一起改的 CI 资产清单**（webhook、共享库、Jenkinsfile、settings.xml、Dockerfile、Harbor env）见 `docs/20-入口与安全/gateway/08-设计/访问层与证书.md` 的 3.4 节，漏一个流水线就断。

## 日常操作

```powershell
cd C:\Users\morning\Desktop\cicd\scripts\gateway
.\440-deploy-gateway.ps1            # 发布
.\440-deploy-gateway.ps1 -DryRun    # 只校验
.\440-deploy-gateway.ps1 -Drift     # 查漂移
.\440-deploy-gateway.ps1 -Rollback  # 退回上一版
```

## 三条纪律

1. **不要手改集群里的 ConfigMap**。改了会被下一次发布覆盖，而且没人知道哪份是对的（2026-12-12 的 421 事故就是这么来的，见 `docs/20-入口与安全/gateway/08-设计/访问层与证书.md` 5.7.1）。
2. **不要再 `rollout restart` 来让配置生效**。改配置由 reloader 热加载，Pod 不重启；只有改 Secret（证书、Basic Auth）或改 Deployment 结构时才需要重启。
3. **不要在服务器上另存一份 nginx.conf**。历史副本已归档到 `/root/gateway/legacy/2026-12-12/`，仅供追溯。

## 后端地址必须是 ClusterIP

配置里只允许 `set $backend <ClusterIP>:<端口>`，不能写 Service 域名（会被主机侧透明代理劫持成 198.18.x.x）也不能写 `upstream { server <域名> }`（启动期解析，ns 还不存在就崩）。原因见文档 5.6。Service 重建后 ClusterIP 会变，用 `scripts/gateway/432-check-backend-ips.sh` 对一遍。

## 加一个新站点（四步）

1. `nginx.conf` 里照现有 server 段复制，改 `server_name` + `set $backend`；
2. `expected-status.tsv` 加一行基线（不写就没人回归它）；
3. CoreDNS 的 `corp.hosts` 加一条 `A` 记录（否则客户端解析不到）；
4. `.\440-deploy-gateway.ps1` 发布 —— 脚本自带 `nginx -t` 门禁与失败自动回滚。
