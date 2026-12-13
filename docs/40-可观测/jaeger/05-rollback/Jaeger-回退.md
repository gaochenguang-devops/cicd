---
title: Jaeger 回退
service: jaeger
type: rollback
env: [all]
version: 2.23.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/tracing/
  - scripts/tracing/
---

# Jaeger 回退

> 本环境 Jaeger：`tracing` 命名空间，单副本 Deployment（`Recreate`），
> 镜像 `192.168.200.12:30090/library/jaeger:2.23.0`，存储为内嵌 badger，PVC `jaeger-badger`（5Gi `longhorn`）。
> Jaeger v2 是"用 OTel Collector 组装出来的单体"，collector / query / storage 在同一进程里。
>
> 追踪数据和日志一样属于"可丢弃"类别，回退目标是**尽快恢复采集与查询**，不是保历史 trace。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| 新版本启动失败 / UI 打不开 | 3.1 A：镜像回退 | 2 min | 无 |
| 升级后 trace 写入报错、badger 打不开 | 3.1 A + 3.2 B：回镜像 + 换空 PVC | 10 min | 丢历史 trace |
| 采样/管线配置改错导致 trace 全丢 | 3.3：配置回退 | 3 min | 无 |
| 从 v1 升到 v2 后想退回 v1 | **不可行**，见第 5 节 | — | 必须清空 badger |

## 2. 回退前快照

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/jaeger-$TS

# 1) 配置原文（v2 的配置是 OTel Collector 风格 YAML）
kubectl -n tracing get cm -o yaml > /root/backup/jaeger-$TS/configmaps.yaml
kubectl -n tracing get deploy jaeger -o yaml > /root/backup/jaeger-$TS/deploy.yaml

# 2) 当前可查的服务与 trace 量（回退后对比）
curl -s 'http://jaeger.tracing:16686/api/services' > /root/backup/jaeger-$TS/services.json
curl -s 'http://jaeger.tracing:16686/api/traces?service=api-gateway&limit=5' \
  > /root/backup/jaeger-$TS/sample-traces.json

# 3) 镜像 tag
kubectl -n tracing get deploy jaeger \
  -o jsonpath='{.spec.template.spec.containers[0].image}'; echo

# 4) badger 目录体积
kubectl -n tracing exec deploy/jaeger -- du -sh /badger 2>/dev/null
```

判据：`services.json` 里能看到 `api-gateway` 等服务名。

## 3. 回退步骤

### 3.1 应用层回退

**A. 回到上一个 ReplicaSet**

```bash
kubectl -n tracing rollout undo deploy/jaeger
kubectl -n tracing rollout status deploy/jaeger --timeout=300s
```

**B. 显式指定旧镜像**

```bash
kubectl -n tracing set image deploy/jaeger \
  jaeger=192.168.200.12:30090/library/jaeger:2.23.0
kubectl -n tracing rollout status deploy/jaeger --timeout=300s
```

**C. 回退上游采集器（OTel Collector / sidecar）**

如果回退涉及 `otel-demo`、`otel-sidecar` 的 collector 配置：

```bash
kubectl -n otel-demo  rollout undo ds/otel-collector 2>/dev/null || true
kubectl -n otel-sidecar rollout undo ds/otel-collector 2>/dev/null || true
```

### 3.2 数据层回退

Jaeger v2 的 badger 是**单进程内嵌存储**，没有集群化，也没有 snapshot 机制。两种处理：

**A. 同大版本内回退：保留 PVC**

badger 在同 minor 版本间格式稳定，直接回镜像即可读旧数据。这是首选。

**B. 跨版本回退：换空 PVC（数据必丢）**

```bash
kubectl -n tracing scale deploy/jaeger --replicas=0

# 保留旧卷做取证，别删
kubectl -n tracing get pvc jaeger-badger -o yaml > /root/backup/jaeger-$TS/pvc.yaml
kubectl -n tracing delete pvc jaeger-badger
kubectl -n tracing apply -f manifests/tracing/   # 重建 PVC + Deployment

kubectl -n tracing scale deploy/jaeger --replicas=1
kubectl -n tracing rollout status deploy/jaeger --timeout=300s
```

> badger 的锁文件在异常退出后会残留（`LOCK`），表现为启动报 `Cannot acquire directory lock`。
> 此时先确认没有第二个进程占用，再删 `LOCK` 文件，不要直接判死刑换卷。

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/tracing/
git checkout <上个好提交> -- manifests/tracing/
kubectl -n tracing apply -f manifests/tracing/

# v2 支持配置热加载（默认开启），改完看日志确认 reload 成功
kubectl -n tracing logs deploy/jaeger --tail=50 | grep -i 'config'
```

若热加载不生效，`kubectl -n tracing rollout restart deploy/jaeger`。

采样率回退要特别注意：采样配置在 collector 的 `processors.probabilistic_sampler` 或
`tail_sampling` 里，改错会让 trace 量骤降为 0，前端表现是"UI 正常但查不到任何 trace"。

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n tracing get pod,pvc` | 1/1 Running，PVC Bound |
| 健康检查 | `curl -s -o /dev/null -w '%{http_code}' http://jaeger.tracing:13133/` | 200（v2 的 healthcheck 扩展） |
| 服务列表 | `curl -s http://jaeger.tracing:16686/api/services` | 返回服务名数组，非空 |
| 能查到 trace | UI 选 `api-gateway`，最近 15 分钟 | 有 trace，span 完整 |
| 上报链路 | 请求一次 `prod-app` 业务接口 | 30 秒内出现新 trace |
| 无写入报错 | `kubectl -n tracing logs deploy/jaeger --tail=100` | 无 `failed to write` / `badger` 错误 |

## 5. 不可逆点（必读）

1. **v1 → v2 不可回退。** v2 用 badger 新 schema（也在 collector 组件体系下），v1 二进制读不了。要回 v1 只能清空存储，等于丢全部历史 trace。
2. **badger 不支持在线备份。** 想做数据保全只能停进程后复制整个目录，且恢复时必须同版本。
3. **没有 snapshot / 对象存储后端。** 本环境是单机 badger，节点故障即全丢。要"可回退"应改成 ES 或 S3 后端，这是架构级改进，不是回退手段。
4. **trace 采样不可重放。** 回退不会让错过的请求重新产生 trace。

## 6. 回退后必须做的事

- 在 `../02-install/Jaeger分布式追踪.md` 的版本表补「已回退」标注
- 记录是否丢了历史 trace、丢的时间区间
- 检查 `otel-demo` 的 OTLP 上报地址是否因回退变化（`jaeger:4317` vs `otel-collector:4317`），改错会静默丢数据
- 若本次因 badger 损坏回退，把「LOCK 文件残留」的处理写进该文档「常见失败」
