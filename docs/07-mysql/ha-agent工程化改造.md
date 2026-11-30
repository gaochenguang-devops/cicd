# ha-agent 工程化改造与缺陷修复（V1.1）

> 上游设计稿：`docs/07-mysql/MySQL双节点高可用方案设计.md`（v0.3）
> 上一版落地记录：`docs/07-mysql/K8s单机验证环境.md`（V1.0，单文件实现，切主 RTO 16s）
> 本文记录 **2026-11-29 的重构与修复**：单文件 660 行拆成 8 个包，修掉 4 处正确性缺陷，补齐频次门禁 / 指标 / 事件归档 / 结构化日志 / 真实健康探针，并把 `go vet` 与单测纳入构建 Job。

## 1. 为什么必须拆

V1.0 的 `main.go` 把配置、探针、状态机、围栏、提升、选主、HTTP 全塞在一个文件里，直接后果是：

- 状态机与围栏逻辑互相耦合，修一个边界要重读全文；
- 没有依赖注入，任何逻辑都无法单测（连 `gtid_subset` 这种东西都只能靠演练验）；
- 选主与观察各开一个 etcd 会话，leader 真相有两份；
- 所有状态字段混在一处，哪些跨 goroutine 访问全靠记忆。

拆包的第一原则是**按"谁能独立测试"切**，而不是按"代码长短"切。

## 2. 职责边界（按使用方口径收窄）

ha-agent 只负责**本机 MySQL 服务**：本机 mysqld 是否活着、当前该可写还是只读、复制链路是否正常、写探针是否通过。对端只作为**判定输入**（探测 `@@read_only`、复制状态、GTID），不做任何"跨机操作进程"的动作：

- 不通过 SSH / `systemctl` / 带外接口停对端 mysqld；
- 唯一的跨机写动作是 SQL 软围栏（`SET GLOBAL read_only=1`），且可用 `FENCE_MODE=none` 关闭；
- 原先预留的 `FENCE_MODE=exec` / `FENCE_CMD` 已按需求删除，配置校验也会拒绝 `exec`。

这带来一个明确后果：**围栏能力上限是 L1**。对端 Agent 死掉、mysqld 仍可写、且网络可达时，本机能用 SQL 把它压成只读；网络不可达时只能等 `PROMOTE_MARGIN` 的"连续不可达"判定，靠"不可达即视为死亡"的假设。

## 3. 包结构

```
agent/
├── go.mod / go.sum
├── cmd/ha-agent/main.go            入口：装配、信号、HTTP、tick 生命周期
└── internal/
    ├── config/      Config、Load、Validate（启动即校验，非法直接 EX_CONFIG 退出）
    ├── logging/     slog JSON logger（带 node 字段）
    ├── model/       Snapshot、状态/角色常量、copy-on-write 辅助
    ├── mysqldb/     连接池、QueryOne、Exec 重试、探针、提升/建链/半同步、GTID 解析
    ├── election/    etcd 选举：单会话承担竞选 + leader 观察 + 租约余量
    ├── failover/    切主频次门禁（cooldown / 每小时上限，etcd CAS 账本）
    ├── events/      事件归档到 /mysql-ha/events/（独立 lease，自动过期）
    ├── metrics/     Prometheus 文本指标（counter + gauge）
    ├── agent/       状态机、围栏、提升、复制链路（Tick 单 goroutine 独占）
    └── httpapi/     /health/rw、/health/ro、/status、/metrics、/healthz、/admin/unfreeze
```

| 包 | 一句话职责 | 依赖方向 |
|---|---|---|
| config | 环境变量 → 强类型配置 + 合法性校验 | 无 |
| mysqldb | 所有 SQL 都在这里，别处不出现裸 `db.Exec` | config 无关 |
| election | 只回答"谁是 leader、我还持有租约吗" | 不依赖 agent |
| failover / events | 只读写 etcd 键，纯副作用 | 不依赖 agent |
| agent | 唯一的状态机；Tick 单线程，跨 goroutine 字段用 atomic | 依赖上面全部 |
| httpapi | 只读快照 + 一个写入口（unfreeze） | 依赖 agent |

`agent.Tick` 的内部约定写进了类型注释：普通字段只允许 Tick 读写（天然无锁），`leaderSelf / frozen / noCampaignUntil / snap` 才用 atomic。这样避免"给所有字段加一把大锁"的退化。

## 4. P0：四个正确性缺陷

### 4.1 围栏放行看"对端连续不可达"，而不是"我当 leader 多久"

- 旧实现：`fencePeer` 在对端探测失败时判断 `time.Since(becameAt) >= PROMOTE_MARGIN`。
- 问题：`becameAt` 是**获得领导权的时刻**。持有领导权很久以后，本机 mysqld 重启变回只读、需要重新提升时，这个判断会立即成立（1h ≫ 5s），**跳过故障持续窗口直接放行围栏**。
- 新实现：`peerDownSince` 只在"本轮探测失败且此前已达"时置位，探测恢复清零；放行条件是**连续不可达 ≥ PROMOTE_MARGIN**。
- 代码：`internal/agent/tick.go`（计时）、`internal/agent/promote.go:peerIsolated`。
- 单测：`TestPeerIsolatedUnreachableShortWindow` / `TestPeerIsolatedUnreachableLongEnough`。

### 4.2 本机 mysqld 死亡的快路径真正生效

- 旧实现：`mysqlDownTooLong` = `becameAt + 15s`，比慢路径（租约 10s 过期）还慢——所谓快路径从未生效，实测 RTO 16s 就是这么来的。
- 新实现：`selfDownCount` 连续探测失败 ≥ `SELF_DOWN_THRESHOLD`（默认 3，≈3s）即 `Resign("mysql_down_3x")`；`SELF_DOWN_GRACE`（15s）只用于"让位后禁止立刻重新竞选"，不用于延迟让位。
- 效果：对端拿到领导权的等待从"15s / 租约 10s"变成"租约 10s"，实测切主 **RTO 11s**（V1.0 为 16s）。

### 4.3 FROZEN 必须让位，否则写入口永久不可用

- 旧实现：围栏失败置 `frozen=true` 后状态机停在 FROZEN，但**leader 租约仍攥在手里**，对端永远当不上 leader；同时 `/health/rw` 503，写入口 100% 断，只能人工 `/admin/unfreeze`。V1.0 两次 FROZEN 事故都卡在这里。
- 新实现：FROZEN 分支做两件事——强制本机只读（防漏写）+ `Resign("frozen")`，让对端在租约到期后接管（DEGRADED 可写优于全站只读）。`/admin/unfreeze` 只清本机标记，不改变"别人已是 leader"的事实。
- 代码：`internal/agent/tick.go` 第一个 case；`agent.Resign` 幂等。

### 4.4 提升前二次确认

- 旧实现：给对端发完 `SET read_only=1` → 睡 200ms → 复检 → 立刻 `super_read_only=0`。
- 新实现：提升前用**独立连接再查一次**对端 `@@read_only`：
  - 对端可达且仍可写 → `peer_confirmed_writable`，拒绝提升；
  - 对端不可达但连续不可达不足 margin → `peer_confirmation_short`，拒绝；
  - 只有"确认只读"或"连续不可达满 margin"才进入 `promote()`。
- 代码：`internal/agent/promote.go` 第 3 步。`promote()` 内部写探针失败会回退只读（V1.0 已加），本次补充了失败即计入 `promote_failed_total`。

## 5. P1：七项工程化

| 项 | 实现 | 落点 |
|---|---|---|
| 切主频次门禁 | `FAILOVER_COOLDOWN=300s` + `FAILOVER_MAX_PER_HOUR=2`，账本存 `/mysql-ha/failover/state`，`TryAcquire/Commit` 用 modRevision CAS | `internal/failover/gate.go` |
| 冷却期紧急提升 | 冷却未过但"对端连续不可达 ≥ 2×margin"（集群只剩自己）时放行，并记 `cooldown_bypass` 事件；每小时上限仍不绕过 | `agent/promote.go` |
| 快照 copy-on-write | `deny` 不再往共享 `atomic.Pointer` 指向的结构里 append，改为 `WithReasons` 返回深拷贝；`/status` 的 reasons 不再累积污染 | `model/model.go`、`httpapi/server.go` |
| 指标补齐 | 20+ 项：`failover_total`、`promote_failed_total`、`fence_total/failed`、`resign_total`、`gate_blocked_total`、`events_total`、`split_brain_total`、`tick_panic_total`、`snapshot_age_seconds`、`lease_remaining_seconds`、`peer_down_seconds`、探针延迟 | `internal/metrics` |
| 单 etcd 会话 | 删掉 observer 的第二个 session/lease；`Campaigner.Leader()` 直接按 create_revision 取 election 前缀第一条（与 `Election.Leader()` 语义一致） | `internal/election/election.go` |
| 事件归档 | 每次状态跃迁 / 提升 / 建链失败 / GTID 不匹配 / 冷却绕过都写一条，键 `/mysql-ha/events/<nano>-<node>-<kind>`，值 JSON，独立 lease（默认 90 天） | `internal/events` |
| 结构化日志 + 真实健康探针 | 全量 `slog` JSON；`/healthz` 从"恒 200"改为"快照年龄 ≤ SNAPSHOT_MAX_AGE 才 200"，Agent 自身卡死会被 kubelet 重启 | `internal/logging`、`httpapi/server.go` |

## 6. P2：落地情况

| 项 | 状态 | 说明 |
|---|---|---|
| 参数校验 | ✅ 已做 | `config.Validate()`：`LEASE_TTL≥5s`、`1s≤PROMOTE_MARGIN<LEASE_TTL`、`WRITE_PROBE_MAX_AGE > WRITE_PROBE`、`SELF_DOWN_THRESHOLD≥2`、fence 模式枚举与命令占位符检查；非法直接退出码 78 |
| 旧主回归 GTID 校验 | ✅ 已做 | 建链前比对本机 `gtid_executed ⊆ 对端`；发现 errant transaction 拒绝挂回并发 `gtid_mismatch` 事件（读不到时放行，避免抖动导致永久无法恢复） |
| 围栏 L2（SSH/命令停对端） | ❌ 已按需求移除 | Agent 职责收窄为"保证本机 MySQL"，不跨机操作对端进程；`FENCE_MODE` 仅剩 `sql|none` |
| 单测与 `-race` | ✅ 17 个测试函数 | `go vet ./... && go test ./...` 已写进构建 Job；本地另跑过 `go test -vet=off ./...` 全绿 |
| 双写检测脚本 | ✅ 已做 | `test-no-double-write.sh`：切换期间 0.3s 采样 HAProxy rw 后端，任何时刻 >1 个 UP 即判定双主窗口 |
| Agent 独立进程（与 mysqld 分离） | ⚠️ 仅记录 | 单机 K8s 的 sidecar 形态是权宜；生产应拆成 systemd 单元，否则 mysqld 容器重启会带走内存态（frozen/epoch） |
| 网络分区 / BMC 围栏演练 | ⚠️ 仅记录 | 单机做不出真实网络分区，L2 围栏也未在验证环境启用 |

## 7. 测试与实测

**单测（17 个函数，全部通过）**

| 包 | 覆盖点 |
|---|---|
| config | 合法配置通过；9 类非法配置被拒（TTL/margin/同名/模式/占位符/阈值/DSN） |
| model | `WithReasons` 不修改共享快照；nil 快照安全 |
| mysqldb | GTID 子集判定 11 组用例（子集/缺口/多 uuid/单值）；区间合并 |
| failover | 冷却拒绝、冷却过期放行、每小时上限、窗口重置、空账本 |
| agent | 无对端放行；**不可达不足 margin 不放行（P0-1 回归）**；满 margin 放行；围栏失败返回错误；对端已只读放行；resign 幂等 + 冷静期 |

**演练（V1.1 重新跑）**

| 演练 | 结果 |
|---|---|
| 主库 Pod 崩溃 | **RTO 11s**（V1.0 为 16s / 早期 19s）；新主 `sid=101 ro=0 sro=0 epoch=1`；旧主新 Pod 自动成为副本，`Source_Host=mysql-a`、IO/SQL=Yes、滞后 0 |
| 副本故障 | 6s 后 30307 回落主库，主库 `/health/ro` 200；`failover_total` 不增加（正确：不触发切主） |
| etcd-0 停摆 | quorum 2/3 保持、`endpoint health` 正常、写入可用；Pod 被 Deployment 自动拉起并重新入群 |
| 事件归档 | etcd 中可见完整时间线：`promote` → `state_change DEGRADED/HEALTHY/REPLICA`，带 epoch 与 leader |
| 门禁账本 | `/mysql-ha/failover/state` 记录 `last_unix` 与 `window_count=1`，冷却期内确实拦住下一次提升 |

## 8. 构建与上线流程（有变化）

构建 Job 现在**先跑 vet 与单测再编译**：

```yaml
go vet ./...
go test ./... -count=1
go build -trimpath -ldflags="-s -w" -o /out/ha-agent ./cmd/ha-agent
```

源码不再是单文件，上传时按目录同步（本地 `agent/` → 服务器 `/data/mysql-ha/src/`，保留 `cmd/` 与 `internal/` 树）。上线仍要**逐个**重启（先副本后主库），因为二进制从 hostPath 挂载，容器不重启不会换。

## 9. 已知限制

1. **单机无法做真实网络分区**，`peerDownSince` 的正确性主要靠单测保障；集群侧只能验"对端进程消失"。
2. **cooldown 是一把双刃剑**：2 节点场景下，第二次真实故障若落在 5 分钟冷却内，会走"紧急提升"分支（对端长时间不可达才放行），否则宁可只读。生产应按 RTO 预算调小 `FAILOVER_COOLDOWN`。
3. **Agent 与 mysqld 同 Pod**：容器重启会丢内存态，V1.0 的 FROZEN 就是这样产生的；V1.1 用"frozen 即让位"兜住了后果，但结构上仍应分离。
4. **围栏上限是 L1（SQL）**：按需求不提供"SSH/命令停对端进程"。对端 Agent 死、mysqld 仍可写且网络可达时，可用 SQL 把它压成只读；网络不可达时只能等 margin，靠"不可达即视为死亡"的假设。这是明确的取舍，不是遗漏。
5. **election leader 观察直接读键**：依赖 `concurrency.Election` 的键布局（`<prefix>/<leaseID>`）。升级 etcd client 时需回归这一处。

## 10. 运维速查

| 场景 | 动作 |
|---|---|
| 改参数 | 更新 `20-mysql.yaml` 的 env（`LEASE_TTL`/`PROMOTE_MARGIN`/`SELF_DOWN_THRESHOLD`/`FAILOVER_COOLDOWN`/`FAILOVER_MAX_PER_HOUR`/`FENCE_MODE=sql|none`） |
| 看状态 | `curl http://<pod-ip>:8080/status`；`/metrics` 看计数器 |
| 看历史 | `kubectl -n mysql-ha exec deployment/etcd-0 -- etcdctl get /mysql-ha/events/ --prefix -w json` |
| 被冷却拦住 | 查看 `/status` 的 `failover` reasons 是否 `gate_blocked`；确认对端确实长时间不可达后再考虑调参，**不要**直接改账本键 |
| FROZEN | 现在会自动让位；如需清理本机标记：`curl -X POST -H "X-HA-Token: $ADMIN_TOKEN" http://<pod-ip>:8080/admin/unfreeze` |
| 重建 Agent | `delete job ha-agent-build` → `apply 40-build-job.yaml` → 等 complete → 逐个 `rollout restart` |
