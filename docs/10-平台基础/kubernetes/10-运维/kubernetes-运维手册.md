---
title: Kubernetes 运维手册
service: kubernetes
type: ops
env: [dev, test, prod]
version: v1.32.13
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/kubernetes/
---

# Kubernetes 运维手册

> 单节点集群 `pxe-boot-test-1`（kubeadm 装的 v1.32.13，16 核 / 31 GiB）。这篇只回答一个问题：**怎么让它一直活着，以及出问题时第一分钟看什么**。安装见 `02-安装/`，坏了怎么修见 `06-排障/`。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 控制面（apiserver / etcd / scheduler / controller-manager） | 业务负载本身（各自产品手册） |
| kubelet、containerd、Calico、CoreDNS、metrics-server | 南北向流量入口（`20-入口与安全/gateway/`） |
| 节点资源水位、磁盘、Pod 密度 | 镜像仓库（`30-交付流水线/harbor/`） |
| 证书与 kubeconfig 轮转 | 中间件数据（各自 PVC 与备份） |

## 2. 每天 5 分钟巡检

顺序照抄，每条都有「期望」和「不对怎么办」。

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 节点在线 | `kubectl get node` | `pxe-boot-test-1  Ready` | 看 `journalctl -u kubelet -n 50` |
| 2 | 非 Running 的 Pod | `kubectl get pod -A --field-selector=status.phase!=Running` | 只有 3 个 `Completed`（`fleet-default` 的 machineconfig-cleanup CronJob 残留） | 出现 Pending/Error 就 `kubectl describe` 看事件 |
| 3 | 控制面组件 | `kubectl -n kube-system get pod` | 全部 `1/1 Running`，`RESTARTS` 不持续增长 | `RESTARTS` 每隔几分钟涨一次 = 探针或 etcd 有问题 |
| 4 | 就绪探针 | `kubectl get --raw='/readyz?verbose'` | 末尾 `readyz check passed` | 单独 `?verbose` 会指出哪个检查失败 |
| 5 | 根盘 | `df -h / /var/lib/containerd` | `/` < 80%（当前 67%）、containerd < 80%（当前 47%） | 见 `10-平台基础/storage/06-排障/` |
| 6 | 资源请求水位 | `kubectl describe node pxe-boot-test-1 \| grep -A6 'Allocated resources'` | CPU 请求 < 75%（当前 71%）、内存 < 80%（当前 56%） | 高于阈值就别再加组件，先看 requests 是否虚高 |
| 7 | 最近事件 | `kubectl get events -A --sort-by=.lastTimestamp \| tail -15` | 无 `FailedScheduling`、`OOMKilling`、`Unhealthy` 连续出现 | 按事件类型分流，见 `06-排障/环境体检与容量基线.md` |

一条命令跑完前 4 项：

```bash
kubectl get node && kubectl get pod -A --field-selector=status.phase!=Running && kubectl -n kube-system get pod && kubectl get --raw='/readyz?verbose' | tail -3
```

## 3. 健康判据（出事时先跑这个）

```bash
# 就绪：全部 ok 才算通过
kubectl get --raw='/readyz?verbose' | grep -c 'ok'

# etcd 健康与耗时（超过 100ms 就要查磁盘 IO）
kubectl -n kube-system exec etcd-pxe-boot-test-1 -- \
  etcdctl --cacert=/etc/kubernetes/pki/etcd/ca.crt \
          --cert=/etc/kubernetes/pki/etcd/server.crt \
          --key=/etc/kubernetes/pki/etcd/server.key \
          endpoint health --cluster

# etcd 库大小（默认 2GiB 上限，超过 1.5GiB 会告警 NOSPACE）
kubectl -n kube-system exec etcd-pxe-boot-test-1 -- \
  etcdctl --cacert=/etc/kubernetes/pki/etcd/ca.crt \
          --cert=/etc/kubernetes/pki/etcd/server.crt \
          --key=/etc/kubernetes/pki/etcd/server.key \
          endpoint status --cluster -w table
```

## 4. 启停与重载（哪些能动、哪些别动）

| 操作 | 命令 | 影响 | 注意 |
| --- | --- | --- | --- |
| 重载 kubelet | `systemctl restart kubelet` | 不重启容器，只重建探针与状态同步 | 期间 `kubectl exec` 会短暂失败 |
| 重载 containerd | `systemctl restart containerd` | 容器不停，但读写层有 1~3 秒 `input/output error` | 数据库类 Pod 可能报一次连接错误，会自动恢复 |
| 改静态 Pod（apiserver 等） | 改 `/etc/kubernetes/manifests/*.yaml` | kubelet 检测到文件变化后自动删旧建新，约 10~30 秒 | **改错等于控制面宕机**，改前先 `cp` 备份到 `/root/` |
| 改 kubelet 参数（`maxPods` 等） | 改 `/var/lib/kubelet/config.yaml` 后 `systemctl restart kubelet` | 参数立即生效 | 2026-12-12 已把 `maxPods` 从 110 调到 250 |
| 重启节点 | `cordon` → `drain` → `reboot` → `uncordon` | 全部业务中断 | **单节点环境没有"滚动重启"这回事**，必须先进维护窗口 |
| 优雅驱逐 | `kubectl drain pxe-boot-test-1 --ignore-daemonsets --delete-emptydir-data --force` | 逐个驱逐 Pod | `--force` 是因为有非 DaemonSet 管理的单体 Pod |

**不要做的事**：`systemctl stop kubelet` 之后放着不管。容器还在跑但集群"瞎了"，重新启动时 kubelet 会把所有 Pod 按期望状态重建一遍，等于一次全量重启。

## 5. 日志与指标在哪

| 对象 | 怎么看 |
| --- | --- |
| kubelet | `journalctl -u kubelet -f`（`-n 200` 看历史） |
| containerd | `journalctl -u containerd -f` |
| 控制面 | `kubectl -n kube-system logs kube-apiserver-pxe-boot-test-1 --tail=100` |
| 容器 stdout | `kubectl logs <pod> -n <ns> --previous`（看崩溃前那一次） |
| 落盘的容器日志 | `/var/log/pods/<ns>_<pod>_<uid>/<container>/0.log` |
| 指标 | Prometheus 抓 kubelet / cAdvisor / kube-state-metrics，看板「Kubernetes 生产总览」 |
| 事件 | `kubectl get events` 只保留 1 小时，要留证据就先 `-o yaml` 存下来，长期归档去 Kibana 搜 |

## 6. 容量水位

| 资源 | 当前 | 预警线 | 到线怎么办 |
| --- | --- | --- | --- |
| CPU 请求 | 71%（11.46 核 / 16 核） | 75% | 停止新增组件；先审 `requests` 是否有人写了 1 核却只用 50m |
| CPU 限制 | 425%（超卖） | 不看这条 | 超卖是正常的，看实际使用率 |
| 内存请求 | 56%（20.1 GiB / 31 GiB） | 80% | 同上，先砍虚高的 requests |
| Pod 数 | 114 / 250（46%） | 200 | 清 Completed 的 Job；再不行调 `maxPods` |
| 根盘 `/` | 67%（42G / 64G） | 80% | 见 `storage/06-排障/磁盘容量治理.md` |
| containerd 盘 | 47%（47G / 100G） | 80% | `crictl rmi --prune` 清无标签镜像 |

## 7. 例行维护节奏

| 周期 | 做什么 |
| --- | --- |
| 每日 | 上面 7 项巡检；看 Completed Job 有没有堆积 |
| 每周 | `kubectl delete job -n fleet-default --field-selector status.successful=1`（清 Rancher Fleet 的清理 Job）；`kubectl get pvc -A` 看有没有 Pending |
| 每月 | etcd 快照（见 `10-平台基础/backup/`）；`crictl rmi --prune`；`kubeadm certs check-expiration` |
| 每季 | 演练一次节点重启（维护窗口）；重算资源水位；核对 `maxPods` 与实际 Pod 增长趋势 |

## 8. 证书

```bash
kubeadm certs check-expiration
```

控制面证书有效期 1 年（`ca` 10 年），kubelet 客户端证书由 kubelet 自动轮转。**到期前 30 天**执行 `kubeadm certs renew all` 并重启控制面静态 Pod。续期后记得重新生成 kubeconfig（`/etc/kubernetes/admin.conf`）并覆盖 `~/.kube/config`。

## 9. 变更与回退入口

- 清单类变更：改 git 里的 YAML → `kubectl apply`（大对象用 `--server-side --force-conflicts`，Grafana 看板 CM 就属于这类）
- 版本升级：见 `04-升级/`
- 回退：见 `05-回退/`；没有专门文档时，回退 = `git revert` 对应提交后重新 apply
- 集群级灾难回退：etcd 快照恢复，步骤在 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md`

## 10. 值班速查

| 症状 | 第一个命令 | 最常见原因 |
| --- | --- | --- |
| 节点 `NotReady` | `journalctl -u kubelet -n 100` | containerd 挂了、证书过期、磁盘满 |
| 大量 Pod `Pending` | `kubectl describe pod <p> \| tail -20` | 资源请求排不下（CPU 已 71%）、PVC 未绑定 |
| `kubectl` 连不上 apiserver | `crictl ps \| grep apiserver` | 静态 Pod 起不来，多半是 `manifests/` 里 YAML 写坏 |
| 所有 API 操作变慢 | etcd `endpoint status` 的 `DB SIZE` 与延迟 | etcd 磁盘 IO 打满，或库接近 2GiB |
| `ImagePullBackOff` | `kubectl describe pod \| grep -A3 Events` | 镜像地址指向已关闭的 `192.168.200.12:30090`（靠 containerd 别名兜底），或 `harbor-regcred` 缺失 |