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
2. **cooldown 不再是硬阻塞**：V1.2 起门禁只记账（`gate_bypass` 事件 + `ha_agent_gate_bypassed_total`），不再决定可用性——见 §11 的实测原因。要抑制翻转，靠的是租约 TTL + `SELF_DOWN_GRACE`，而不是拒绝提升。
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

## 11. V1.2：P0 治理第二轮（本轮）

V1.1 解决了"提升期的正确性"，但仍留下 5 条**会把集群写成"两台都只读"**的路径。本轮按这 5 条改判定逻辑，每条都有单测或真实演练兜底。

**11.1 五条改动**

| # | 缺陷（V1.1 实际行为） | V1.2 行为 | 代码位置 |
|---|---|---|---|
| P0-1 | 写探针失败只让 `/health/rw` 转 503，leader 仍攥着租约，写入口永久断 | 连续 `WRITE_PROBE_FAIL_LIMIT`（默认 3）次失败 → 强制只读 + `Resign("write_probe_failed_3x")` | `tick.go` / `decide.go` |
| P0-2 | 门禁命中时既不提升也不让位，最长卡 300s（`max_per_hour` 卡满则 1 小时） | 门禁降级为**记账 + 告警**（`gate_bypass` 事件、`gate_bypassed_total`）；另加"提升真失败"的退避（`PROMOTE_RETRY_SEC`）与"连续失败 N 次放弃领导权"（`PROMOTE_FAIL_LIMIT`）、"卡住超过 `SELF_DOWN_GRACE` 主动让位" | `promote.go` |
| P0-3 | 半同步用内存零值当真相，而 my.cnf 里 `source_enabled=ON`：新主刚提升、副本没连上时"以为关了其实还开着"，每次提交空等 `timeout=3000` | `SemisyncManage` 每轮先读 `@@global.rpl_semi_sync_source_enabled` 的真实值，再决定是否下发；`/status` 的 `semisync_on` 也就是真实值 | `tick.go` / `mysqldb/control.go` |
| P0-4 | "健康副本"只看 `RO + ReplSQL + lag`，不看复制源：旧主残留链路会被当成健康副本（半同步等不到 ACK、读流量送到追不上主的副本） | 统一用 `PeerReplicaHealthy`（含 `peer.Source == 本节点`）；`/health/ro` 增加 `replica_source_mismatch` | `decide.go` / `tick.go` / `httpapi` |
| P0-5 | 围栏只 `SET read_only`，挡不住已开启事务的提交，围栏→提升之间可能再落一笔旧主写 | 围栏后等 `information_schema.innodb_trx` 排空（上限 3s，超时算围栏失败）；成功时把对端 `gtid_executed` 一并写进 `fenced` 事件留证 | `fence.go` / `mysqldb/control.go` |

**11.2 门禁为什么必须降级为"记账"（实测证据）**

演练 5（收回 `haagent` 在 `ha_meta` 的 INSERT 权限，模拟"能连但写不了"）暴露了最坏组合：

1. `mysql-a` 写探针连失败 → 让位（P0-1 生效，符合预期）；
2. `mysql-b` 拿到领导权，但对端刚降级、仍是"从我这复制"的副本形态，`IsOnlyWritableCandidate` 判定为"拓扑正常" → 门禁硬拦（当时距上次成功切主不到 5 分钟）；
3. 结果 **`mysql-a ro=1` 且 `mysql-b ro=1`**，写入口全断；两台再各自"卡住超时让位"，形成乒乓。

结论：**隔离已确认（对端只读或连续不可达）时，提升不可能造成双写；此时任何频次拒绝都等价于主动停机。** 所以门禁被降级为观测手段，保留 `ShouldBlockPromotion` 只在"隔离尚未确认"时有效。

**11.3 新增参数**

| 变量 | 默认 | 作用 |
|---|---|---|
| `WRITE_PROBE_FAIL_LIMIT` | 3 | 连续写探针失败几次判定主库"写不了"，触发降级让位 |
| `PROMOTE_RETRY_SEC` | 5 | 提升真失败后的重试退避，避免每 tick 反复围栏 |
| `PROMOTE_FAIL_LIMIT` | 3 | 提升连续失败几次后放弃领导权，让对端尝试 |

**11.4 单测**

17 → **24** 个：新增 `decide_test.go`（健康副本必须校验复制源、半同步 want 不看 lag 但看源、`ShouldBlockPromotion` 四种组合、写失败阈值、卡住放弃），`agent_test.go` 增加"写失败驱动让位"与"提升退避"回归，`config_test` 增加三个新参数的非法值用例。

**11.5 演练结果（V1.2，2026-11-30）**

| 演练 | 结果 |
|---|---|
| 主库 Pod 崩溃（`test-failover.sh`） | **RTO 11s**，新主 `sid=101 ro=0 epoch=1`，旧主自动回归副本（`Source_Host=mysql-a`、IO/SQL=Yes、滞后 0） |
| 副本故障（`test-degraded.sh`） | **6s** 读回落主库，主库 `/health/ro=200`，`failover_total` 不增加 |
| 双写采样（`test-no-double-write.sh`） | 126 次采样，**最大同时可写后端 = 1，双写样本 0** |
| 写探针失败（`test-write-fail.sh`，新增） | 收回权限后 **26s** 内 leader `/health/rw` 转 503 并主动让位，写入口由对端接管；恢复权限后旧主自动回到副本 |

RTO 仍是 11s，瓶颈是 etcd 租约 TTL（10s）而不是移植代码——想再压，只能调 `LEASE_TTL`（代价是 etcd 抖动时更容易误判）。

**11.6 本轮又踩到的运维坑**

`RESET MASTER` 清 errant 事务之后，副本**不能**靠"从主库 binlog 全量重放"恢复：主库流里 `ha_meta.heartbeat` 的第一条事件是 `Update_rows`，空表必然 `Error 1032`。正确路径是"快照 + `gtid_purged`"（详见 `K8s单机验证环境.md` §8 坑 9）。本次 `mysql-a` 就是这样重建成干净副本的，期间记录：`gtid_executed` 校正为与主库完全一致后，Agent 的 GTID 子集校验才放行建链。

## 12. V1.3：把"不一致"从"事后发现"变成"当场熔断"

V1.2 修的是"会不会写坏"，V1.3 修的是"已经坏了多久才知道"。核心判断：**脏副本继续服务读流量，比让它 503 危险得多。**

**12.1 补上启动窗口的只读兜底**

my.cnf 之前只有 `read_only = ON`，`super_read_only` 由 Agent 在提升/降级时 `SET`。问题是 mysqld 起来到 Agent 接管之间那几秒，`root`/DDL/event 可以直接写进副本——线上 `mysql-a` 的 `90ca1862:1-2` 就是这么来的。现在写死在 cnf：

```ini
read_only = ON
super_read_only = ON
```

主库重启后同样起于 `super_read_only=ON`，由 Agent 在拿到领导权时走一次"围栏 + 提升"关掉。实测两次"先副后主"重启，两侧 `probe` 都是 `super_read_only=true → 提升后 false`，没有出现"两台都写不了"。

**12.2 采集面：把复制错误和 GTID 账本拉进快照**

`ProbeMySQL` 新增四项：`Last_IO_Error`、`Last_SQL_Error`、`Retrieved_Gtid_Set`、`@ server_uuid`（连同原有 `gtid_executed`）。`/status` 新增字段：

| 字段 | 含义 |
|---|---|
| `repl_io_error` / `repl_sql_error` | 原样保留的复制错误文本 |
| `gtid_diverge` | 非空即与主库账本不一致，值就是拒绝原因 |
| `gtid_gap_tx` | `Retrieved - Executed` 的积压事务数（观察项） |
| `errant_uuid_count` | 本机有、主库完全没有的 uuid 数量 |

**12.3 判定：三类才熔断，两类只观测**

| 条件 | 动作 |
|---|---|
| IO/SQL 线程停 **且** 带错误文本 | `/health/ro` 503（`replica_io_error` / `replica_sql_error`） |
| `gtid_executed` 不是主库子集 | 503（`gtid_not_subset: ...`） |
| 集合同出现"本机有、主库完全没有"的 uuid | 503（`errant_uuid:<uuid>`），事件 + 指标 |
| 线程在跑但 `Last_SQL_Error` 有历史文本 | **放行**（最常见的误杀点） |
| `gtid_gap_tx > 0` | **放行**，只写 gauge（瞬态积压是正常的） |

**12.4 线上踩到的一个真误判（值得记住）**

第一版规则是"uuid 必须属于 {本机, 主库}"。上线 10 秒后 `mysql-a` 立刻被判 `errant_uuid:39457c71` 并摘掉读流量——但 `39457c71` 是**快照引入的旧主 uuid**，两台机器的 `gtid_executed` 里都有它，是完全合法的历史。改成"**本机有、对端完全没有**才算 errant"后恢复正常。教训：判断 errant 不能靠 uuid 白名单，只能靠"对端有没有这批事务"。

**12.5 端点契约变化**

`/health/ro` 的判定顺序变为：快照新鲜 → 探活 → （主库回落 / 副本分支）→ **复制错误面 → GTID 账本 → 线程状态 → 复制源 → 滞后**。新增拒绝原因：`replica_io_error`、`replica_sql_error`、`gtid_not_subset:*`、`errant_uuid:*`。

**12.6 监控与巡检**

- Prometheus 新增抓取 `job=mysql-ha-agent`（`mysql-a/b.mysql-ha.svc.cluster.local:8080`），两个 target 均 `up`，指标按 `node` 打标签。
- 新增指标：`ha_agent_replica_error`、`ha_agent_gtid_diverge`、`ha_agent_gtid_gap_tx`、`ha_agent_errant_uuid_count`、`ha_agent_consistency_violation_total`。
- 告警组 `corp-mysql-ha`（7 条）：Agent 抓不到、复制报错、GTID 不一致、errant uuid、积压 >20、1 小时切主 >2 次、主库半同步关闭。
- 巡检脚本 `scripts/mysql-ha/check-consistency.sh`：角色自适应打印复制状态、双节点 GTID 账本比对（python3 做区间运算）、积压、`/health/*` 实测；退出码 0/1，可直接挂到定时巡检。首次运行输出 `RESULT: consistent`。

**12.7 单测**

24 → **37**：新增 `consistency_test.go`（干净副本、子集缺失、errant uuid、**共有历史 uuid 不误杀**、线程停才判死、leader 账本未知时跳过、gap 只观测）、`gtid_test` 的 `GTIDUUIDs`/`GTIDGapCount`、`httpapi/server_test.go`（把 `/health/ro` 判定抽成纯函数 `roVerdict`，覆盖"脏副本必被摘"、"残留错误文本不误摘"、"主库有健康副本时让读"）。

**12.8 验收（2026-11-30 03:41Z）**

`mysql-b` 主（`HEALTHY, epoch=1, semisync_on=true`）、`mysql-a` 从（`REPLICA, IO/SQL=Yes, source=mysql-b, lag 0, sro=true`）、`gtid_diverge` 两侧为空、`errant_uuid_count=0`、`gtid_gap_tx=0`；HAProxy `rw→mysql2 / ro→mysql1`；`check-consistency.sh` 全绿；Prometheus 两 target `up`、规则组加载 7 条。


