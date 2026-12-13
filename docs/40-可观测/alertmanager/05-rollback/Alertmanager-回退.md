---
title: Alertmanager 回退
service: alertmanager
type: rollback
env: [all]
version: v0.27.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
  - scripts/monitoring/
---

# Alertmanager 回退

> 本环境 Alertmanager：`monitoring` 命名空间，单副本 Deployment，镜像 `alertmanager:v0.27.0`。
> 配置来自 ConfigMap（`alertmanager-config`），**没有 PVC**，silences 与通知日志在 Pod 本地临时目录。
>
> 这是全栈里最好回退的组件：无状态、无数据迁移、镜像秒切。
> 代价是**回退即丢 silences**，正在抑制的告警会重新响起来。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 影响 |
|---|---|---|---|
| 新版本启动失败 / 配置校验不过 | 3.1 A：镜像回退 | 1 min | 期间告警不发送 |
| 改了路由规则导致告警发错人/漏发 | 3.3：ConfigMap 回退 + reload | 2 min | 无 |
| 新版本行为变化（去重、分组）引发告警风暴 | 3.1 A + 3.3 | 3 min | 短时重复通知 |
| 模板（钉钉/邮件）渲染报错 | 3.3 | 2 min | 通知内容异常 |

## 2. 回退前快照

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/alertmanager-$TS

# 1) 当前配置原文（ConfigMap 里的 alertmanager.yml）
kubectl -n monitoring get cm alertmanager-config -o yaml > /root/backup/alertmanager-$TS/cm.yaml
kubectl -n monitoring get cm alertmanager-config -o jsonpath='{.data.alertmanager\.yml}' \
  > /root/backup/alertmanager-$TS/alertmanager.yml

# 2) 当前生效状态：活跃告警、静默
curl -s http://alertmanager.corp.local/api/v2/alerts?active=true&silenced=false \
  > /root/backup/alertmanager-$TS/alerts.json
curl -s http://alertmanager.corp.local/api/v2/silences \
  > /root/backup/alertmanager-$TS/silences.json

# 3) 镜像与副本现状
kubectl -n monitoring get deploy alertmanager \
  -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

判据：`alertmanager.yml` 非空；`silences.json` 里能数出当前所有静默（回退后要手工重建）。

## 3. 回退步骤

### 3.1 应用层回退

**A. 回到上一个 ReplicaSet**

```bash
kubectl -n monitoring rollout undo deploy/alertmanager
kubectl -n monitoring rollout status deploy/alertmanager --timeout=120s
```

**B. 显式指定旧镜像**

```bash
kubectl -n monitoring set image deploy/alertmanager \
  alertmanager=192.168.200.12:30090/library/alertmanager:v0.27.0

kubectl -n monitoring rollout status deploy/alertmanager --timeout=120s
```

> Alertmanager 单副本、无状态，`Recreate`/`RollingUpdate` 都只中断几秒。
> 若配置了 `--cluster.peer` 做 HA，回退时注意 peer 版本不一致会导致 gossip 协议不兼容（0.27 与 0.26 之间通常兼容，跨大版本需全部一起切）。

### 3.2 数据层回退

Alertmanager 只有两类本地状态，都不在 PVC 上：

| 状态 | 落点 | 回退方式 |
|---|---|---|
| Silences（静默） | Pod 内临时目录 | **无法恢复**，按 2 节 `silences.json` 手工重建 |
| Notification log（已发通知去重记录） | Pod 内临时目录 | 丢失后可能短时重复发送同一告警，属可接受 |

重建静默示例：

```bash
# 从备份 json 里逐个重建（创建时间与结束时间要换算成 RFC3339）
amtool silence add alertname="TargetDown" namespace="argocd" \
  --duration=2h --comment="回退后重建：原静默 <id>"
```

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/monitoring/

# 取回上一版 alertmanager 配置
git checkout <上个好提交> -- manifests/monitoring/
kubectl -n monitoring apply -f manifests/monitoring/

# 先做配置校验，别直接 reload
kubectl -n monitoring exec deploy/alertmanager -- \
  amtool check-config /etc/alertmanager/alertmanager.yml

# 校验通过再热加载（Alertmanager 支持 SIGHUP 与 /-/reload）
POD=$(kubectl -n monitoring get pod -l app=alertmanager -o jsonpath='{.items[0].metadata.name}')
kubectl -n monitoring exec $POD -- wget -qO- --post-data='' http://localhost:9093/-/reload
```

判据：`check-config` 输出 `SUCCESS`。若 reload 报错，Alertmanager 会**保留旧配置继续运行**，不会挂掉，但要立刻修。

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n monitoring get pod -l app=alertmanager` | 1/1 Running，重启次数不增长 |
| 状态接口 | `curl -s http://alertmanager.corp.local/api/v2/status` | `cluster.status` 正常，`versionInfo.version` 与目标一致 |
| 配置生效 | `curl -s .../api/v2/status \| grep -o '"configYamlSha256":"[^"]*"'` | 与本地配置哈希一致 |
| 告警可见 | `curl -s .../api/v2/alerts` | 能列出当前活跃告警，字段完整 |
| 通知链路 | 手动注入一条测试告警（`amtool alert add`） | 钉钉与邮件都能收到 |
| Prometheus 连通 | Prometheus → Status → Alertmanagers | 显示 1 个 active alertmanager |

## 5. 不可逆点（必读）

1. **Silences 不回退。** 没有 PVC，Pod 一重建就没了。回退前务必导出 `silences.json`，回退后手工重建关键的几条（否则维护窗口内的抑制全部失效）。
2. **已发出的通知不可撤回。** 回退不会"取消"已经发到钉钉/邮箱的消息。
3. **`amtool` 版本要与服务端匹配。** 用 0.28 的 amtool 操作 0.27 的实例，部分子命令参数不认，回退时优先直接在 Pod 内用自带 amtool。
4. **配置 reload 失败是"静默失败"。** 不会 crash，只会继续用旧配置，容易误以为已生效——必须看 `/-/reload` 返回码和日志。

## 6. 回退后必须做的事

- 在 `../02-install/告警接入.md` 补「回退记录」：时间、原因、重建了哪些静默
- 把回退窗口内漏发/重发的告警在告警群里说明（避免值班误判为二次故障）
- 若因路由规则回退，把出错的规则写进该文档的「常见失败」表
- 检查 `dingtalk-bridge` / `es-alerts` 的日志，确认没有因为 Alertmanager 短暂不可用堆积重试
