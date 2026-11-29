# MySQL 8.0 双节点高可用方案设计（Keepalived + HAProxy + etcd + Go 切换器）

> 状态：设计稿 v0.3，决策已确认，未实施。
>
> 变更记录：
> - v0.2：RPO 定为半同步 `timeout=3000ms`；用 etcd 3 成员替代轻量 witness；取消 IPMI，改用「租约契约 + SSH 硬围栏 + 提升余量」；两台各跑一个 Go Agent 共享集群状态。
> - v0.3：**角色投影改为 Agent 暴露 HTTP 健康端点 + HAProxy `httpchk`**（主返回 200 / 从返回 503）；Runtime API 降级为"管理意图"通道；对账范围收窄为清理 MAINT 残留。

---

## 0. 决策摘要

| 决策点 | 选择 | 理由 |
|---|---|---|
| 复制模型 | 单向链路 + 角色可互换（非双向同时复制） | 双向复制引入循环复制、GTID 冲突、自增冲突，故障时必产幽灵事务 |
| VIP 归属 | VIP 只绑 HAProxy，不绑 MySQL | 切主不触发 ARP 抖动，连接池无需重建 |
| 读写分离方式 | 端口区分：3306 写、3307 读 | HAProxy 是 TCP 代理，不解析 SQL |
| **角色投影方式** | **Agent 暴露 `/health/rw`、`/health/ro`，HAProxy 用 `httpchk` 探活（主 200 / 从 503）** | 单一事实源；两台 HAProxy 各自独立推导，不存在跨节点状态同步问题 |
| 管理意图（排空/维护） | HAProxy Runtime API（`drain` / `disable`，不 reload） | 健康检查表达不了"优雅排空" |
| MAINT 残留自愈 | Agent 对账（只清理"无管理意图却仍处于 MAINT"的 server） | runtime 状态不持久，HAProxy 重启即丢 |
| 只读兜底 | 两台 `my.cnf` 默认 `read_only=ON` + `super_read_only=ON` + `skip_replica_start=ON` | 任何重启都回只读，物理上不可能自己变回可写主库 |
| 数据一致性 | 半同步 `AFTER_SYNC`，`timeout=3000ms` | 正常态 RPO≈0；降级窗口 RPO>0，已接受 |
| 一致性仲裁 | etcd 3 成员（n1 + n2 + witness），Leader Election + Session Lease | 既能仲裁又能存集群状态；Go 侧直接复用 `concurrency` 包 |
| 围栏（无 IPMI） | 租约失效 → 自降级（主）+ SSH 停 mysqld（硬）+ `promote_margin`（兜底） | 用"可写权契约"替代电源围栏 |
| 切换触发 | 领导权交接：Leader 主动 `Resign` 或租约到期 | 只有拿到领导权的 Agent 才允许提升，天然互斥 |
| 回切 | 默认不自动回切，旧主自动回归为只读副本 | 避免角色与 VIP 抖动 |

**预期指标**：快路径 RTO 11–13s，慢路径 RTO 15–18s；正常态 RPO≈0；etcd quorum 丢失时全集群只读（fail-static）。

---

## 1. 需求与取舍

### 1.1 需求归纳

1. Keepalived + HAProxy 提供入口，HAProxy 代理两台 MySQL。
2. 两台 MySQL 8.0 "互为主从"。
3. 同一时刻只有一个 MySQL 提供读写，另一个只读。
4. master 挂掉后另一台自动升级为 master。
5. 用 Go 程序完成状态检查、主从切换、只读控制。
6. 有 witness，无 IPMI/云 API，两台都有 Go Agent，引入 etcd 做分布式一致性。
7. **（v0.3）Agent 暴露接口给 HAProxy 探活，主返回 200、从返回 503。**

### 1.2 关键取舍

**"互为主从" ≠ "双向同时复制"。** 实际要做的是"角色可互换的单向链路"：

- 稳态：`A(read_only=OFF，主) → B(read_only=ON，从)`，只有一条链路。
- 切换后：拆链路，反向建立 `B(主) → A(从)`。
- 好处：无循环、无 `auto_increment` 冲突、GTID 单调、排障面单一。

**HAProxy 不做 SQL 解析**，读写分离由端口表达（3306/3307）。

**Keepalived 不参与 MySQL 判定**，只保证 VIP 永远指向活着的 HAProxy。

**etcd 不存业务数据**，只存"谁是主、第几代、切换记录"。业务数据一致性靠半同步 + GTID 校验。

**健康检查只做"路由判决"，不做"切换判决"。** 这是整套设计里最关键的一条分工，见 §4.5.4：摘流要快，切主要稳，两者阈值必须分离。

### 1.3 非目标

- 不做多主写入、分片、SQL 级路由。
- 不做跨机房容灾（同机房同网段双机 + witness）。
- 不自动修复 errant transaction（走 Clone 重建 + 告警跟踪）。

---

## 2. 总体架构

### 2.1 拓扑

```
                  ┌────────────── 应用 / 连接池 ──────────────┐
                  │   写: VIP:3306        读: VIP:3307        │
                  └───────────────────┬───────────────────────┘
                                      │  VIP 10.0.0.10 (Keepalived 浮动)
        ┌─────────────────────────────┴─────────────────────────────┐
        │                                                           │
┌───────▼──────────────────────────┐          ┌────────────────────▼─────────────────────┐
│ Node1  10.0.0.11                 │          │ Node2  10.0.0.12                         │
│  keepalived   priority 100       │          │  keepalived  priority 90                 │
│  haproxy      :3306→bk_mysql_rw  │          │  haproxy     同配置                      │
│               :3307→bk_mysql_ro  │  httpchk  │               :3306 / :3307              │
│  ha-agent (Go)  :8080 /health/*  │◄────────►│  ha-agent (Go)  :8080 /health/*          │
│  etcd member    :2379/:2380      │  选举/租约 │  etcd member    :2379/:2380              │
│  mysqld 8.0     :3306            │  半同步链路 │  mysqld 8.0     :3306                    │
└──────────┬───────────────────────┘          └───────────────────┬──────────────────────┘
           │                                                      │
           └──────── 单向复制链路（方向随角色翻转，AFTER_SYNC）──────┘

                    ┌────────── Witness 10.0.0.50 ──────────┐
                    │  etcd member #3（唯一职责：凑够 3 成员）│
                    │  1C/1G ~ 2C/2G，本地 SSD，独立供电       │
                    └───────────────────────────────────────┘
```

两台 HAProxy 都定期探两端的 `:8080/health/rw`（读后端探 `/health/ro`）。谁返回 200，谁就在该后端里被标记为 UP。**这一步不经过任何跨节点调用**，各自独立推导，天然一致。

etcd 成员布局为 n1 + n2 + witness，这个布局直接决定分区时的行为（详见 §6.6.6）：

- 只断 n1↔n2、两边都通 witness → etcd 仍有 quorum，领导权不丢 → 主库继续服务，不切换。
- 一台被完全隔离（连 witness 也断）→ 它的租约必然失效 → 自己降级只读，另一侧接管。

### 2.2 职责边界

| 组件 | 只负责 | 明确不负责 |
|---|---|---|
| Keepalived | VIP 在活着的 HAProxy 间漂移；VRRP 组通信 | 不管 MySQL 死活，不管谁是主 |
| HAProxy | TCP 转发、连接复用、用 `httpchk` 探 `/health/*` 决定后端上下线、用 runtime 做排空/维护 | 不解析 SQL，不判定主从（判定交给 Agent） |
| etcd | 领导权选举、租约、集群状态（master/epoch）、切换互斥锁 | 不存业务数据，不参与复制 |
| ha-agent (Go) | MySQL 健康/角色判定、租约持有、切换编排、只读开关、**暴露 `/health` 端点**、MAINT 对账、告警审计 | 不参与 VIP 选举，不改 keepalived 配置 |
| MySQL | 数据、复制、`read_only` 状态位 | 不管流量入口 |

### 2.3 端口

| 端口 | 用途 | 访问来源 | 说明 |
|---|---|---|---|
| VIP:3306 | 写 | 业务 | 只应命中"可写且持领导权"的节点 |
| VIP:3307 | 读 | 业务 | 只应命中健康副本（无副本时回落主库） |
| NodeIP:8404 | HAProxy 统计页 | 本机 | 运维 |
| **NodeIP:8080** | **Agent 端点：`/health/rw`、`/health/ro`、`/status`、`/metrics`** | **本机 + 对端 HAProxy + 对端 Agent** | **角色投影（httpchk）、监控、心跳** |
| NodeIP:2379 | etcd client | Agent + 运维 | mTLS |
| NodeIP:2380 | etcd peer | 三成员互通 | 建议独立网段 |

防火墙必须双向放行 `8080`（A 的 haproxy 要探 B 的 agent），这是 v0.3 新增的硬依赖。

### 2.4 版本

- MySQL 8.0.32+（或 8.4 LTS），两台同版本。
- HAProxy 2.8 LTS（`http-check send/expect` 与 runtime `set server ... state` 均成熟）。
- Keepalived 2.2+。
- etcd 3.5.x，三成员同大版本。
- Go 1.22+，`go.etcd.io/etcd/client/v3`。

---

## 3. MySQL 层

### 3.1 复制模型

- GTID：`gtid_mode=ON` + `enforce_gtid_consistency=ON`，`SOURCE_AUTO_POSITION=1` 建链。
- 角色只用两个变量表达：master 为 `read_only=OFF` 且 `super_read_only=OFF`；replica 为两者都 ON。
- 只读是运行时开关而非配置开关：两台 `my.cnf` 都写 `read_only=ON`，Agent 只在运行时 `SET GLOBAL` 提升。

### 3.2 my.cnf 基线（两台仅 `server_id` 不同）

```ini
[mysqld]
server_id = 101                  # Node2 = 102
port = 3306
datadir = /data/mysql
socket  = /var/lib/mysql/mysql.sock

gtid_mode = ON
enforce_gtid_consistency = ON
binlog_format = ROW
log_replica_updates = ON
sync_binlog = 1
innodb_flush_log_at_trx_commit = 1
max_binlog_size = 256M
binlog_expire_logs_seconds = 604800        # 7 天，须大于最长节点离线时间
                                           # 否则旧主回归无法 auto_position，只能 Clone

read_only = ON
super_read_only = ON
skip_replica_start = ON                    # 不自动起复制，避免重启后自己跟自己成环

plugin-load-add = semisync_source.so
plugin-load-add = semisync_replica.so
rpl_semi_sync_source_enabled = ON
rpl_semi_sync_source_timeout = 3000        # ms，默认 1000 太短，网络抖动即误降级
rpl_semi_sync_source_wait_for_replica_count = 1
rpl_semi_sync_source_wait_point = AFTER_SYNC
rpl_semi_sync_replica_enabled = ON

[client]
default-character-set = utf8mb4
```

### 3.3 半同步与 RPO（3s 方案的配套动作）

| 阶段 | 行为 | RPO |
|---|---|---|
| 正常态 | `AFTER_SYNC`，提交前等备库 ack | ≈0 |
| 备库故障后 0–3s | 每事务最多多等 3s，仍无 ack 则本地提交 | 开始 >0 |
| 备库故障 >10s | Agent 主动 `rpl_semi_sync_source_enabled=OFF`，明确转异步并告警 | >0 |
| 备库追平后 | Agent 重新 `=ON` | 回到 ≈0 |
| 单节点态（DEGRADED） | 提升时即关半同步（无副本可 ack） | >0 |

`timeout=3s` 的真实含义是"备库挂了 3s 后就开始丢事务"。所以必须由 Agent 主动切异步并告警，不能让业务每笔写都多等 3s 还不知道自己在丢数据。

### 3.4 账号与权限

```sql
CREATE USER 'repl'@'10.0.0.%' IDENTIFIED WITH caching_sha2_password BY '***' REQUIRE SSL;
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'10.0.0.%';

CREATE USER 'haagent'@'10.0.0.%' IDENTIFIED BY '***';
GRANT SELECT, PROCESS, REPLICATION CLIENT, REPLICATION ADMIN,
      SYSTEM_VARIABLES_ADMIN ON *.* TO 'haagent'@'10.0.0.%';
GRANT ALL ON ha_meta.* TO 'haagent'@'10.0.0.%';

CREATE DATABASE ha_meta;
CREATE TABLE ha_meta.heartbeat (
  id        TINYINT      NOT NULL PRIMARY KEY,
  ts        DATETIME(6)  NOT NULL,
  server_id INT          NOT NULL
) ENGINE=InnoDB;
```

不给 `SUPER`：`REPLICATION ADMIN` 覆盖 `START/STOP/RESET REPLICA`，`SYSTEM_VARIABLES_ADMIN` 覆盖 `SET GLOBAL read_only / super_read_only / rpl_semi_sync_*`。

### 3.5 延迟度量

`Seconds_Behind_Source` 在 SQL 线程空闲时返回 0，不可靠。改为心跳表：

- 主库每 1s：`REPLACE INTO ha_meta.heartbeat VALUES(1, NOW(6), @@server_id)`
- 备库读：`SELECT TIMESTAMPDIFF(MICROSECOND, ts, NOW(6))/1000000 FROM ha_meta.heartbeat`

时钟必须 chrony 对齐，否则滞后值失真。

### 3.6 GTID 一致性

| 检查 | SQL | 含义 |
|---|---|---|
| 备库缺 | `SELECT GTID_SUBTRACT('<master_executed>', @@global.gtid_executed)` | 落后，可等追平后切换 |
| 备库多（errant） | `SELECT GTID_SUBTRACT(@@global.gtid_executed, '<master_executed>')` | 数据已分叉，禁止建链 |

禁止用 `SET gtid_purged` 掩盖分叉。唯一正确做法是重建节点。

### 3.7 重建：Clone Plugin

```sql
-- 供体（当前 master）
SET GLOBAL clone_valid_donor_list = '10.0.0.12:3306';
CREATE USER 'cloner'@'10.0.0.11' IDENTIFIED BY '***';
GRANT BACKUP_ADMIN ON *.* TO 'cloner'@'10.0.0.11';

-- 接收端（旧主）
INSTALL PLUGIN clone SONAME 'mysql_clone.so';
CLONE INSTANCE FROM 'cloner'@'10.0.0.12':3306
  IDENTIFIED BY '***' DATA DIRECTORY '/data/mysql';
-- 完成后接收端重启（8.0.20+ 自动），再由 Agent 建链
```

Clone 是物理页级复制，比逻辑 dump 快一到两个数量级。

---

## 4. HAProxy 层与角色投影

### 4.1 为什么 `mode tcp` + 双前端

- MySQL 协议无法在 HTTP 模式下解析，必须 `mode tcp`。
- 两个 frontend（3306/3307）各绑一个 backend，用端口表达读写意图。
- 长连接：`timeout client/server` 拉到 1h，避免杀掉空闲连接引发 `invalid connection`。

### 4.2 配置样例

```haproxy
global
  log /dev/log local0 info
  maxconn 4096
  nbthread 2
  stats socket /var/run/haproxy/admin.sock mode 660 level admin
  stats timeout 30s
  pidfile /var/run/haproxy.pid

defaults
  mode tcp
  log global
  option tcplog
  option dontlognull
  retries 0                    # 写后端绝不自动换节点重试
  timeout connect 3s
  timeout client  3600s
  timeout server  3600s
  timeout check   2s
  default-server inter 2s fastinter 1s downinter 2s fall 3 rise 2

frontend ft_mysql_rw
  bind 0.0.0.0:3306
  maxconn 1500
  default_backend bk_mysql_rw

backend bk_mysql_rw
  balance first                        # 只应有一个 UP 后端，first 保证确定性
  option httpchk
  http-check send meth GET uri /health/rw ver HTTP/1.1 hdr Host localhost
  http-check expect status 200
  server mysql1 10.0.0.11:3306 check port 8080 inter 2s fall 2 rise 1
  server mysql2 10.0.0.12:3306 check port 8080 inter 2s fall 2 rise 1

frontend ft_mysql_ro
  bind 0.0.0.0:3307
  maxconn 2500
  default_backend bk_mysql_ro

backend bk_mysql_ro
  balance leastconn
  option httpchk
  http-check send meth GET uri /health/ro ver HTTP/1.1 hdr Host localhost
  http-check expect status 200
  server mysql1 10.0.0.11:3306 check port 8080 inter 2s fall 3 rise 2
  server mysql2 10.0.0.12:3306 check port 8080 inter 2s fall 3 rise 2

frontend ft_stats
  bind 127.0.0.1:8404
  mode http
  stats enable
  stats uri /stats
```

三点说明：

1. `mode tcp` 的 backend 加 `option httpchk` 是合法的，HAProxy 会用 HTTP 方式做检查；业务流量仍走 TCP。
2. `check port 8080` 是必须的：server 地址写的是 3306（业务口），检查口要另指 8080。
3. 写后端用 `fall 2 rise 1`（4s 判死、2s 接入），读后端用 `fall 3 rise 2`（更稳，避免读流量抖）。

### 4.3 Runtime API：只用于管理意图

角色上下线已经交给 `httpchk`，runtime 只保留三个用途：计划内排空、临时维护、禁止某节点接流量。

```bash
SOCK=/var/run/haproxy/admin.sock
echo "show servers state bk_mysql_rw"            | socat stdio unix-connect:$SOCK
echo "show stat"                                 | socat stdio unix-connect:$SOCK | cut -d, -f1-3,18,19
echo "set server bk_mysql_rw/mysql1 state drain" | socat stdio unix-connect:$SOCK   # 计划内排空
echo "disable server bk_mysql_rw/mysql1"         | socat stdio unix-connect:$SOCK   # 强制摘除
echo "enable server bk_mysql_rw/mysql1"          | socat stdio unix-connect:$SOCK
```

规则：

- `disable` 置 MAINT，与健康检查无关（MAINT 优先于 200），是"人工强于自动"的唯一入口。
- 存量连接不会被踢；排空靠 `drain` + 应用侧关池，故障场景靠 TCP RST 自然收尾。
- **对账只做一件事**：清理"没有管理意图却仍处于 MAINT"的 server，防止人工操作或崩溃残留把流量永久挡在门外。

### 4.4 三个必踩的坑

1. 不要用 `option mysql-check`：它只做一次握手登录，`read_only=1` 的实例照样"健康"；且 MySQL 8 默认 `caching_sha2_password`，老 HAProxy 会一直判 DOWN。viable 的做法只有"HTTP 探 Agent"（§4.5）或"纯 TCP 探端口 + Agent 深度判定"。
2. 写后端必须 `retries 0`、禁用 `option redispatch`：否则建立连接阶段的失败会被静默换节点重发——对写语句是灾难。
3. `enable` 之后要确认 check 已恢复：目标端点 503 时 `enable` 仍是 DOWN，业务侧看到快速拒绝，这是期望行为。

### 4.5 角色投影：`/health` 端点契约（v0.3 核心）

#### 4.5.1 为什么用 Agent 端点，而不是让 HAProxy 自己判断

| 方案 | 能否表达"谁可写" | 问题 |
|---|---|---|
| `option mysql-check` | 否 | 只验握手，读 `read_only` 无从得知 |
| HAProxy 直连 3306 跑 SQL | 勉强 | 需要额外账号与 SQL 检查插件，且无法表达 lag/errant/冻结态 |
| HAProxy 直查 etcd | 否 | etcd v3 是 gRPC/HTTP2，`httpchk` 只发 HTTP/1.1 |
| **Agent 暴露 `/health`** | **是** | 任意多因子组合都能表达，HAProxy 侧零逻辑 |
| Agent 下发 runtime 指令 | 是 | 状态单向推送，两台 HAProxy 需各自下发，有一致性窗口 |

所以最终形态：**Agent 把判定结果压缩成一个状态码，HAProxy 只认 200/503。**

#### 4.5.2 两个端点，语义相反

| 端点 | 语义 | 返回 200 的充分必要条件 | 否则 |
|---|---|---|---|
| `/health/rw` | 我可以承接写 | mysql 最近一次探测成功 ∧ `read_only=0` ∧ `super_read_only=0` ∧ 本节点持有 etcd 领导权 ∧ 写探针 10s 内成功过 ∧ 状态 ∈ {HEALTHY, DEGRADED} | 503 |
| `/health/ro` | 我可以承接读 | mysql 探测成功 ∧ （`read_only=1` ∧ 复制 IO/SQL 双线程运行 ∧ 心跳滞后 < 3s）**或**（`read_only=0` ∧ 集群内无任何健康副本） | 503 |

第二个端点的"或"分支是关键：**当副本不可用（挂了、滞后、复制断裂）时，主库自己会返回 200**，HAProxy 自动把读流量回落到主库，不需要任何额外下发。这一条把原设计里"读后端回落"的复杂度彻底消掉了。

响应体（便于排障，可读但不参与判决）：

```http
HTTP/1.1 200 OK
Content-Type: application/json
Connection: close

{"role":"master","node":"n2","epoch":42,"lag_ms":0,"lease_remaining_ms":8200,"reasons":[]}
```

503 时 `reasons` 必填，例如 `["lease_lost"]`、`["replica_sql_not_running"]`、`["lag_8.2s>3s"]`、`["frozen"]`、`["snapshot_stale_4.1s"]`。

#### 4.5.3 三个实现约束（不满足就会把 HAProxy 拖死）

1. **纯内存响应，禁止实时 SQL。** 端点只读一份 1s 刷新一次的不可变快照（`atomic.Pointer`），p99 必须 < 5ms。如果在这里跑 `SELECT 1`，主库一慢，检查超时，HAProxy 把主库摘了，写全停——故障被放大。
2. **快照过期即 503。** 快照超过 3s 未更新（探测 goroutine 卡死、Agent 半死），一律返回 503。宁可摘流量，不可拿陈旧状态骗 HAProxy。
3. **失败即拒（fail-closed）。** 任何内部异常、panic 兜底、锁竞争超时，全部 503，没有"默认放行"分支。

```go
// 每秒由探测协程生成一次不可变快照；HTTP 侧只读
type Snapshot struct {
    At             time.Time
    Node           string
    Role           string        // master / replica / unknown
    ReadOnly       bool
    SuperReadOnly  bool
    MySQLProbeOK   bool
    ReplIO, ReplSQL bool
    LagMs          int64
    LeaseValid     bool
    LeaderIsSelf   bool
    State          string
    WriteProbeAt   time.Time
}

func (s *Server) handleRW(w http.ResponseWriter, r *http.Request) {
    snap := s.snap.Load()
    if snap == nil || time.Since(snap.At) > 3*time.Second {
        deny(w, "snapshot_stale"); return
    }
    if !snap.MySQLProbeOK            { deny(w, "mysql_probe_failed"); return }
    if snap.ReadOnly || snap.SuperReadOnly { deny(w, "read_only"); return }
    if !snap.LeaseValid              { deny(w, "lease_lost"); return }
    if !snap.LeaderIsSelf            { deny(w, "not_leader"); return }
    if time.Since(snap.WriteProbeAt) > 10*time.Second { deny(w, "write_probe_stale"); return }
    if snap.State == "FROZEN" || snap.State == "SPLIT_BRAIN" { deny(w, "frozen"); return }
    allow(w, snap)
}
```

#### 4.5.4 最关键的分离：摘流快，切主稳

| 判定 | 阈值 | 目的 |
|---|---|---|
| `/health/rw` 返回 503 | 1 次探测失败（约 1–2s） | 尽快把流量从坏节点挪走，避免客户端连接堆积 |
| 触发切主（Resign / 等 TTL） | 连续 3 次失败（6s） | 防止 2s 抖动被放大成一次主从切换 |

两条阈值必须分开。如果让健康检查直接驱动切换，一次网络抖动就会引发切主风暴；如果让切主阈值驱动流量，坏节点会多接 4–6s 的脏连接。

#### 4.5.5 边界与安全

- 监听 `0.0.0.0:8080` 但只对 `10.0.0.0/24`（集群网）与本机开放，业务网段禁止访问；`/status` 可进一步限制到运维网段。
- 端点无鉴权（HAProxy 的 `httpchk` 无法带 token），因此**绝不能暴露到业务可达网段**——这是部署时的硬要求。
- `Host` 头不参与判定，`GET` 之外的方法一律 405。
- 端点日志只在状态变化时打一行，避免 2s 一次 × 2 后端 × 2 节点把日志打爆。

#### 4.5.6 它保证了什么，没保证什么

- **保证：VIP:3306 永远不会打到只读节点或非法主库。** 写后端里只会有 0 或 1 个 UP，且那一个必然是持领导权且 `read_only=0` 的节点。
- **不保证：永远可用。** 若新主提升后端点还没翻 200，或 VIP 所在节点到主库网络中断导致写后端为空，写会快速失败（`connection refused`），但不会写错地方。**"不写错"优先于"写得进"**，这是 DB 场景的底线。

---

## 5. Keepalived 层

### 5.1 只做 VIP

- VIP 与主角色解耦：切主时业务 IP 不变。
- HAProxy 才是入口，keepalived 盯 HAProxy 就够。把 MySQL 纳入 `track_script` 会让 VIP 随 MySQL 抖动漂移，叠加上下文丢失。
- 两台都跑 HAProxy（同配置、独立进程），VIP 只在一台上——标准 active/standby 入口。

### 5.2 配置样例

```conf
global_defs {
  router_id mysql-ha-01                 # Node2 = mysql-ha-02
  script_user root
  enable_script_security
}

vrrp_script chk_haproxy {
  script   "/opt/ha/bin/chk_haproxy.sh"
  interval 2
  timeout  2
  fall     3
  rise     2
}

vrrp_instance VI_MYSQL_ENTRY {
  state            BACKUP
  interface        eth0
  virtual_router_id 88
  priority         100                 # Node2 = 90
  nopreempt                            # 恢复后不抢回 VIP
  advert_int       1
  unicast_src_ip   10.0.0.11           # Node2 = 10.0.0.12
  unicast_peer {
    10.0.0.12
  }
  authentication {
    auth_type PASS
    auth_pass ********
  }
  virtual_ipaddress {
    10.0.0.10/24 dev eth0
  }
  track_script { chk_haproxy }
  notify       "/opt/ha/bin/keepalived_notify.sh"
}
```

`chk_haproxy.sh`：

```bash
#!/bin/bash
SOCK=/var/run/haproxy/admin.sock
pgrep -x haproxy >/dev/null 2>&1 || exit 1
echo "show info" | socat -t2 stdio unix-connect:$SOCK 2>/dev/null | grep -q '^Name:' || exit 1
exit 0
```

`keepalived_notify.sh`：

```bash
#!/bin/bash
STATE=/var/lib/ha/vip.json
case "$2" in
  MASTER) echo '{"vip":"10.0.0.10","owner":"'$(hostname)'","ts":"'$(date -Is)'"}' > $STATE ;;
  BACKUP) echo '{"vip":"10.0.0.10","owner":"","ts":"'$(date -Is)'"}'                     > $STATE ;;
esac
```

### 5.3 环境注意项

| 问题 | 处理 |
|---|---|
| VRRP 组播被屏蔽 | 已用 `unicast_src_ip/unicast_peer`；安全组放行协议号 112 双向 |
| VIP 漂移后 ARP 不刷新 | `net.ipv4.conf.all.arp_ignore=1`、`arp_announce=2` |
| 两台同持 VIP | `nopreempt` + 防火墙只放对端 VRRP + Agent 检测双 VIP 强告警 |
| 无 IPMI/云 API | 用 etcd 租约契约 + SSH 软围栏 + 提升余量（§6.6） |
| 分区时 VIP 落在被隔离节点 | 该节点写后端为空 → 客户端快速拒绝；读仍可用，可接受 |

---

## 6. Go 切换器（ha-agent）

### 6.1 定位

一句话：**ha-agent 用 etcd 租约决定"谁有资格可写"，把这个资格用 `/health/rw` 变成一个状态码，HAProxy 只负责照着转发。**

三个事实源，优先级要分清：

| 事实 | 权威来源 | 冲突时怎么办 |
|---|---|---|
| 物理上谁能写 | MySQL `read_only` | 物理优先：端点按 `read_only` 拒，HAProxy 按端点拒 |
| 逻辑上谁该写 | etcd 领导权 | 决定 Agent 是否 `read_only=OFF` |
| 谁在接流量 | HAProxy runtime / VIP | 纯投影，由前两者推导 |

核心不变式：`read_only=0` 的节点 ⊆ 持有 etcd 领导权的节点。任何时候被打破，Agent 在 1s 内修回去（或自降级），§6.12 的 Invariant 自检负责兜底。

### 6.2 进程模型

- 两台各跑一个常驻进程（systemd），每个 Agent 只操作本机 HAProxy socket，不跨机改对端配置。
- 共享领导权与集群状态通过 etcd；`/mysql-ha/state` 是全局唯一决策记录。
- systemd 守护：`Restart=always`、`RestartSec=1`、`WatchdogSec=3`。这是围栏契约成立的前提（§6.6.6）。
- 状态机与步骤日志落盘（`/var/lib/ha-agent/state.json`），每步执行前写盘，崩溃后可断点续跑或中止（幂等步骤）。

### 6.3 配置样例

```yaml
cluster: mysql-ha
vip:
  addr: 10.0.0.10
  iface: eth0
  state_file: /var/lib/ha/vip.json

etcd:
  endpoints: ["https://10.0.0.11:2379", "https://10.0.0.12:2379", "https://10.0.0.50:2379"]
  cert: /opt/ha/etc/etcd-client.crt
  key:  /opt/ha/etc/etcd-client.key
  ca:   /opt/ha/etc/etcd-ca.crt
  dial_timeout: 2s
  lease_ttl: 10s             # Session TTL，6~15s 可调；越短 RTO 越快、误降级越多
  keepalive_interval: 1s
  keys:
    election: /mysql-ha/election/leader
    state:    /mysql-ha/state
    lock:     /mysql-ha/lock/failover

nodes:
  - name: n1
    host: 10.0.0.11
    mysql:  { dsn: "haagent:***@tcp(10.0.0.11:3306)/ha_meta?timeout=1s&readTimeout=2s" }
    haproxy_socket: /var/run/haproxy/admin.sock
    fence:  { ssh: { host: 10.0.0.11, user: hafence, key: /opt/ha/etc/id_ed25519,
                     sudo: ["systemctl stop mysqld"] } }
  - name: n2
    host: 10.0.0.12
    mysql:  { dsn: "haagent:***@tcp(10.0.0.12:3306)/ha_meta?timeout=1s&readTimeout=2s" }
    haproxy_socket: /var/run/haproxy/admin.sock
    fence:  { ssh: { host: 10.0.0.12, user: hafence, key: /opt/ha/etc/id_ed25519,
                     sudo: ["systemctl stop mysqld"] } }

health:
  listen: ":8080"
  allow_cidrs: ["127.0.0.1/32", "10.0.0.0/24"]
  max_snapshot_age: 3s
  write_probe_max_age: 10s
  lag_read_limit: 3s

haproxy:
  write_backend: bk_mysql_rw
  read_backend:  bk_mysql_ro
  servers: { n1: mysql1, n2: mysql2 }

probe:
  interval: 1s
  mysql_timeout: 1s
  fail_threshold: 3          # 6s，仅用于切主判定
  lag_block_promote: 30s
  heartbeat_table: ha_meta.heartbeat

behavior:
  local_recovery_grace: 15s  # 本机库挂了先尝试本地拉起，超时才 Resign
  self_demote_deadline: 2s
  promote_margin: 5s
  cooldown: 300s
  max_per_hour: 2
  semisync_manage: true

rejoin:
  auto: true
  strategy: gtid-first       # gtid-first | clone
  wait_catchup_timeout: 30m

alerts:
  feishu_webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/***"
  min_interval: 60s
```

### 6.4 模块划分

```
mysql-ha-agent/
├── cmd/agent/main.go             # cobra: agent/status/switchover/failover/rejoin/reconcile/unfreeze/simulate
├── internal/config/
├── internal/probe/mysql.go       # 健康/角色/GTID/滞后/复制状态
├── internal/probe/haproxy.go     # runtime socket 客户端（drain/disable/enable/show）
├── internal/probe/vip.go
├── internal/health/              # /health 端点 + 快照（atomic.Pointer）
├── internal/cluster/             # etcd：会话、选举、状态、互斥锁、epoch
├── internal/fsm/                 # 状态机 + 持久化
├── internal/failover/            # 剧本编排
├── internal/fence/               # SSH 软围栏 + 可写性验证
├── internal/reconcile/           # MAINT 残留清理
├── internal/api/                 # /status /metrics
├── internal/audit/
└── internal/selftest/            # simulate 干跑
```

### 6.5 探测项

| 类别 | 手段 | 采集字段 | 用途 |
|---|---|---|---|
| 存活 | TCP dial + `SELECT 1`（1s） | up/down | 端点判定 + 切主判定 |
| 角色 | `SELECT @@global.read_only, @@global.super_read_only` | 两布尔 | 唯一物理角色真相 |
| 复制 | `SHOW REPLICA STATUS` | IO/SQL 线程、`Source_Host`、`Last_IO_Error`、`Last_SQL_Error` | 端点 ro 分支 + 提升门禁 |
| GTID | `@@global.gtid_executed` / `gtid_purged` / `GTID_SUBTRACT` | 集合差 | RPO 评估、errant 检测、冷启动选主 |
| 滞后 | 心跳表 | 微秒差 | 端点 ro 分支、提升门禁 |
| binlog | `SHOW BINARY LOGS` | 大小/最早文件 | 预警"旧主回归无法追平" |
| HAProxy | `show servers state` / `show stat` | server state | MAINT 对账 |
| etcd | `endpoint health`、租约剩余 | 健康成员数、leader key、epoch | 决定能否行动 |
| VIP | notify 文件 | owner | 日志/告警上下文 |

### 6.6 领导权与租约契约（etcd）

#### 6.6.1 为什么是 etcd 而不是裸 witness

裸 witness 只能回答"谁先来"，回答不了"集群第几代、上一任主是谁、切换进行到哪一步"。etcd 一次给齐：Leader Election（raft 保证唯一）、Session Lease（失效即删 key，天然形成围栏时点）、集群状态记录、分布式互斥锁，Go 侧直接复用 `concurrency` 包。

#### 6.6.2 可写权契约

> 只有持有 `/mysql-ha/election/leader` 的 Agent，才允许让其所在节点的 mysqld 变成 `read_only=OFF`；租约一旦丢失，本节点必须在 `self_demote_deadline`（2s）内 `SET GLOBAL super_read_only=1`。

可执行性由三件事保证：

| 保证手段 | 作用 | 时延 |
|---|---|---|
| `sess.Done()` 回调 | 会话失效立即触发自降级 | 续租 1s，通常 1–2s 内发现 |
| systemd `Restart=always` + `WatchdogSec=3s` | Agent 崩溃后拉起，新进程第一件事核对领导权 | ≤2–3s |
| `promote_margin=5s` | 对端看到 key 消失后强制等待 | 5s |

结果：对端最坏 3s 只读，另一侧至少等 5s 才提升，中间留 2s 余量。

#### 6.6.3 键空间

```
/mysql-ha/election/leader          # concurrency.Election，值为节点名
/mysql-ha/state                    # {master, epoch, promoted_at, gtid_baseline, reason, prev_master}
/mysql-ha/lock/failover            # concurrency.Mutex，切换互斥
/mysql-ha/nodes/<name>             # 节点元数据（静态）
/mysql-ha/events/<RFC3339>-<node>  # 切换/自降级审计，TTL 90d
```

`state` 走 CAS 写入，保证并发下只有一代生效：

```go
_, err := cli.Txn(ctx).
    If(clientv3.Compare(clientv3.ModRevision(keyState), "=", rev)).
    Then(clientv3.OpPut(keyState, newJSON)).
    Commit()
if err != nil { return ErrStaleEpoch }
```

#### 6.6.4 领导权生命周期

```go
sess, _ := concurrency.NewSession(cli,
    concurrency.WithTTL(cfg.Etcd.LeaseTTL),      // 10s
    concurrency.WithContext(ctx))
el := concurrency.NewElection(sess, keyElection)

// 失权即自降级，无条件执行
go func() {
    <-sess.Done()
    a.selfDemote(ctx)          // SET GLOBAL super_read_only=1; read_only=1
}()

if a.canBeMaster() {
    if err := el.Campaign(ctx, a.nodeName); err == nil {
        a.promoteLocal(ctx)    // 受 §6.9 门禁约束
    }
}

obs := el.Observe(ctx)         // 非 Leader 侧：key 消失即可参选
```

#### 6.6.5 成员布局与参数

```conf
# /etc/etcd/etcd.conf.yml（以 n1 为例，n2/w 仅 name 与 URL 不同）
name: n1
data-dir: /data/etcd                    # 必须独立于 MySQL datadir，最好独立盘
listen-client-urls: https://10.0.0.11:2379,https://127.0.0.1:2379
advertise-client-urls: https://10.0.0.11:2379
listen-peer-urls: https://10.0.0.11:2380
initial-advertise-peer-urls: https://10.0.0.11:2380
initial-cluster: n1=https://10.0.0.11:2380,n2=https://10.0.0.12:2380,w=https://10.0.0.50:2380
initial-cluster-state: new
heartbeat-interval: 100
election-timeout: 1000
quota-backend-bytes: 2147483648         # 2G
auto-compaction-mode: periodic
auto-compaction-retention: 1h
client-cert-auth: true
trusted-ca-file: /etc/etcd/pki/ca.crt
cert-file: /etc/etcd/pki/server.crt
key-file:  /etc/etcd/pki/server.key
peer-client-cert-auth: true
peer-trusted-ca-file: /etc/etcd/pki/ca.crt
peer-cert-file: /etc/etcd/pki/peer.crt
peer-key-file:  /etc/etcd/pki/peer.key
```

运维要点：

- 三成员同机房、NTP 对齐；`2379` 只对集群网开放。
- etcd 数据目录必须独立分区：MySQL 刷盘会把 etcd 的 fsync 拖到几十毫秒，进而误触发选举。
- `quota-backend-bytes` 打满要 `compact + defrag`，否则写入报 `mvcc: database space exceeded`，会话建不起来 → 全集群只读。
- 监控：`etcd_server_has_leader`、`etcd_server_leader_changes_seen_total`、`etcd_mvcc_db_total_size_in_bytes`、`etcd_disk_wal_fsync_duration_seconds`。

#### 6.6.6 分区场景推演

| 场景 | etcd quorum | 领导权 | MySQL 行为 | 结果 |
|---|---|---|---|---|
| 只断 n1↔n2，两边都通 witness | 2/3 保持 | 仍在 n1 | n1 继续写，n2 复制断裂读陈旧 | 不切换，写不中断 |
| n1 被完全隔离（连 witness 也断） | n1 侧 0/3；n2+w 侧 2/3 | n2 获得 | n1 会话失效 → 2s 内自降级 | n2 等 margin 后接管，无双写 |
| n1 主机断电 | n2+w = 2/3 | n2 获得（TTL 到期后） | n1 不存在 | 慢路径接管，15–18s |
| n1 的 mysqld 崩溃、主机存活 | 保持 | n1 先自救 15s，失败则 Resign | n1 无库可写 | 快路径接管，11–13s |
| n1 的 Agent 崩溃、主机网络正常 | 保持 | key 随 TTL 消失 | 新 Agent 2s 内拉起并自检失权 → 自降级 | n2 在 TTL+margin 后接管，无双写 |
| witness 单点故障 | 2/3 | 不变 | 无变化 | 无影响 |
| 三成员全断 | 无 quorum | 无 | 主库续租失败 → 自降级 | 全集群只读，恢复后自动重选 |

残余风险（写进值班手册）：`n1 的 Agent 反复崩溃 + n1 到 etcd 的网络同时异常` 组合下，存在最长约 3s 的"物理可写但逻辑已失权"窗口。缓解：`WatchdogSec=3s` + `RestartSec=1s`；监控 `ha_agent_restarts_total`，1 小时内超 3 次直接转人工。

### 6.7 状态机

```
        ┌──────────┐  冷启动：两库只读 → 按 (GTID 大小, priority) 选主
        │   INIT   ├────────────►┐
        └──────────┘             │
                                 ▼
   ┌──────────┐  本机库连续失败  ┌──────────────┐  Resign/TTL 到期  ┌────────────┐
   │ HEALTHY  ├────────────────►│   SUSPECT    ├──────────────────►│  FAILOVER  │
   │ 单主单从 │◄──── 恢复/误报 ──┤ 本地尝试拉起 │                   │ 等领导权   │
   └────┬─────┘                 └──────────────┘                   │ + 围栏验证 │
        │  副本回归并追平                                            └─────┬──────┘
        │        ┌──────────────┐                                        │ 提升成功
        └───────►│  RECOVERING  │◄──────────────────────────┐            ▼
                 │ 旧主建链追平  │                            │     ┌────────────────┐
                 └──────────────┘                            └─────┤   DEMOTING     │
                                                                  │ 失权自降级中   │
                                                                  └────────┬───────┘
                                                                           ▼
                                                                  ┌────────────────┐
                                                                  │   DEGRADED     │
                                                                  │ 单节点可写     │
                                                                  └────────────────┘

  FROZEN（只告警、不动作）触发条件：
    · etcd 无 quorum / 建不起会话
    · 切换步骤超时
    · 1 小时内切换次数超 max_per_hour
    · Agent 反复重启

  SPLIT_BRAIN：read_only=0 的节点 ≠ leader 持有者
    → 立即对非法侧 SET super_read_only=1，然后 FROZEN 等人工
```

不在 HEALTHY / DEGRADED / RECOVERING / FAILOVER 的状态，一律禁止 `read_only=OFF`。

### 6.8 判定规则与门禁

触发切换的两条路径都以"领导权"为准，不以"Ping 不通"为准：

1. 主动让位（快）：Leader 发现本机 mysqld 不可用，先 `systemctl restart mysqld` 尝试本地恢复（`local_recovery_grace=15s`），失败则 `el.Resign(ctx)` 立即释放 key，并自降级。
2. 租约到期（慢）：Leader 失联，key 随 Session TTL 自然消失。

候选方提升门禁（全满足才允许）：

| 门禁 | 条件 | 不满足时 |
|---|---|---|
| 领导权 | `Campaign` 成功且 lease 有效 | 继续等 |
| 对端可写性 | 见下方三级验证 | 等 `promote_margin` 后再试 |
| 复制健康 | `Replica_SQL_Running=Yes`、`Last_SQL_Error` 空 | 拒绝提升，FROZEN |
| 错误分类 | `Last_IO_Error` 只允许连不上类（`Can't connect` / `Lost connection` / `server shutdown`） | 鉴权/relay 损坏 → 拒绝 |
| 数据落后 | 心跳滞后 < 30s，否则最多再等 60s | 仍落后 → 拒绝自动切换 |
| 防抖 | 距上次切换 > `cooldown`，1 小时内 < `max_per_hour` | 超限 → FROZEN |

对端可写性三级验证（无 IPMI 时的围栏证据）：

| 级别 | 手段 | 判定 | 耗时 |
|---|---|---|---|
| L1 网络可达 | 直连对端 3306 查 `@@read_only` | =1 → 已自降级，安全 | 毫秒级 |
| L2 SSH 可达 | `systemctl stop mysqld` 后验证 3306 拒绝 | 端口拒绝 → 硬围栏成立 | 2–5s |
| L3 都不可达 | 等 `promote_margin` 5s + 依赖租约契约 | 契约成立 → 允许提升 | 5s |

L3 敢放行的依据是 §6.6.2 的三重时延保证：对端自降级最坏 3s，这里等了 5s。

### 6.9 切换时序

#### 6.9.1 快路径（n1 的 mysqld 崩溃，主机与网络正常）

| 阶段 | 动作 | 命令/事件 | 超时 | 校验 |
|---|---|---|---|---|
| P0 | 本机库探测失败 | probe | 6s | 连续 3 次 |
| P1 | 本地自救 | `systemctl restart mysqld` | 15s | 起来了 → 回 HEALTHY，结束 |
| P2 | 主动让位 | `el.Resign` + 自降级 | 1s | key 已删；`read_only=1` |
| P3 | 对端当选 | n2 `Campaign` 成功 | 1s | lease 有效 |
| P4 | 围栏验证 | L1 直连 n1:3306 查 `@@read_only` | 1s | =1 |
| P5 | GTID 评估 | 候选 `@@gtid_executed` vs 旧基准 | 1s | 缺失集写审计 |
| P6 | 提升 | `STOP REPLICA;` → `SET GLOBAL super_read_only=0;` → `SET GLOBAL read_only=0;` → `RESET REPLICA ALL;` | 2s | 两变量均为 0 |
| P7 | 写验证 | 心跳表 upsert | 1s | 成功 |
| P8 | 切流（自动） | 提升完成后 `/health/rw` 翻 200，两台 HAProxy 各自在 2s 内把新主标 UP、旧主标 DOWN（无需跨节点下发） | ≤4s | `show stat` 一 UP 一 DOWN |
| P9 | 半同步降级 | `SET GLOBAL rpl_semi_sync_source_enabled=OFF` | 1s | 状态 OFF |
| P10 | 记录 | `state` CAS 写入（`epoch+1`、`master=n2`、`prev_master=n1`）+ 审计 + 告警 | — | DEGRADED |

总耗时约 11–13s（含 HAProxy 感知的 2–4s）。P1 成功时直接收敛，不发生切换。

#### 6.9.2 慢路径（n1 主机失联，无法主动让位）

| 阶段 | 动作 | 说明 |
|---|---|---|
| P0 | n2 持续探测 n1 失败 | 6s |
| P1 | 观察 leader key | 仍属 n1，无法 Campaign |
| P2 | 等 TTL 到期（10s） | key 消失 |
| P3 | 尝试 L2 SSH 围栏 | 分区时必然失败 → 走 L3 |
| P4 | 等 `promote_margin`（5s） | 覆盖对端自降级时延 |
| P5–P10 | 同快路径 | 提升 + 自动切流 + 记录 |

总耗时约 15–18s。

### 6.10 回切、重入与自愈

#### 6.10.1 旧主回归（自动，只做"变副本"）

| 步骤 | 判断 | 动作 |
|---|---|---|
| 1 | 节点可达 + mysqld 接受连接 | 确认 `read_only=1`；若为 0 → 立即 `super_read_only=1` + 告警 |
| 2 | 从 etcd `state` 读到 `master=n2` | 作为建链目标 |
| 3 | `GTID_SUBTRACT(old, n2)` 为空 | `CHANGE REPLICATION SOURCE TO ... SOURCE_AUTO_POSITION=1, SOURCE_SSL=1; START REPLICA;` |
| 4 | `GTID_SUBTRACT(old, n2)` 非空（errant） | 不建链，告警，确认后走 Clone |
| 5 | 追平 | 滞后 <1s 且 IO/SQL 双 Yes → `ro` 端点自动翻 200，HAProxy 自动接入读后端 |
| 6 | 追平超时（30m） | 保持只读、不接流量、告警 |
| 7 | 半同步 | 副本健康后由当前 master 重新开启 |

注意第 5 步：**不再需要 Agent 去"enable"读后端**，`/health/ro` 翻 200 后 HAProxy 自己接入，读流量恢复是自动的。

#### 6.10.2 默认不回切

要回到原拓扑执行计划内切换：`drain` 写后端 → 等滞后归零 → 当前 Leader `Resign` → 对方 `Campaign` → 提升 → 翻转 → 原主变副本。不使用自动回切，避免抖动。

#### 6.10.3 对账范围（v0.3 已收窄）

角色上下线由 `httpchk` 全权负责，Agent 不再向 HAProxy 下发 enable/disable。对账只剩一件事：

```
for server in {mysql1, mysql2} × {rw, ro}:
    if server.state == MAINT and no adminIntent(server):   # 人工 disable 或崩溃残留
        「仅当与该 server 对应的节点当前应可服务时」执行 enable
```

- 管理意图记录在 `/var/lib/ha-agent/admin-intent.json`（`disable` / `drain` 的发起人、原因、TTL）。
- 有管理意图且未到期 → 保持 MAINT，不动。
- 无管理意图却仍是 MAINT（HAProxy 重启、人工操作、崩溃残留）→ 清理。
- `FROZEN` / `SPLIT_BRAIN` 下只允许 `disable`，不允许任何 `enable`。

这套规则自动覆盖：HAProxy 重启丢状态、运维临时摘除忘记恢复、切换残局。

### 6.11 CLI

```bash
ha-agent status                      # 双节点 + etcd：up/role/repl/lag/gtid/leader/epoch/health 状态码/vip
ha-agent watch
ha-agent health                       # 本机 curl /health/rw 与 /health/ro 的实时结果与 reasons
ha-agent reconcile
ha-agent gtid-check
ha-agent etcd-health
ha-agent switchover --to n2 [--reason "内核升级"]
ha-agent failover --to n2 --force [--fence ssh|contract]
ha-agent rejoin --node n1 [--clone]
ha-agent disable --node n1 --reason "硬件检修" --ttl 2h    # 写管理意图 + drain
ha-agent enable  --node n1
ha-agent simulate --scenario master-kill|host-down|partition|agent-crash
ha-agent unfreeze --confirm --reason "..."
```

### 6.12 可观测性

| 指标 | 说明 |
|---|---|
| `ha_mysql_up{node}` | 0/1 |
| `ha_mysql_role{node}` | 1=可写，0=只读 |
| `ha_repl_lag_seconds{node}` | 心跳滞后 |
| `ha_agent_state{node}` | 状态机枚举 |
| **`ha_health_rw{node}` / `ha_health_ro{node}`** | **端点当前返回码（200/503），异常时带 reason label** |
| **`ha_health_requests_total{path,code}`** | **供 HAProxy 探活的请求计数** |
| **`ha_health_snapshot_age_seconds`** | **快照新鲜度，>3s 即告警** |
| `ha_epoch` | 当前代次 |
| `ha_lease_owner` / `ha_lease_remaining_seconds` | 领导权归属与剩余（<3s 告警） |
| `ha_agent_restarts_total` | >3/h 转人工 |
| `ha_etcd_members_healthy` / `ha_etcd_fsync_p99_seconds` | quorum 与盘延迟 |
| `ha_failover_total` / `ha_failover_last_ts` | 切换计数 |
| `ha_gtid_gap_tx{node}` | 差集事务数 |
| `ha_haproxy_backend_state{backend,server}` | 从 `show stat` 抓取，验证"投影 = 期望" |

审计：`/var/log/ha-agent/audit.jsonl` + etcd `/mysql-ha/events/*`。切换告警必须带全：触发原因、领导权交接路径（快/慢）、围栏证据级别（L1/L2/L3）、缺失 GTID 集、端点状态码、是否已降级异步。

### 6.13 关键代码骨架

```go
func (a *Agent) Loop(ctx context.Context) {
    tick := time.NewTicker(a.cfg.Probe.Interval)
    for {
        select {
        case <-ctx.Done():
            return
        case <-tick.C:
        }
        snap := a.probeAll(ctx)                   // 2 节点 + etcd + vip + haproxy
        a.health.Publish(snap)                     // 原子换快照，端点立即生效
        a.fsm.Step(snap)                           // 迁移状态，必要时触发 failover
        a.reconcile.MaintOnly(snap)                // 仅清理 MAINT 残留
        a.metrics.Publish(snap)
    }
}

func (a *Agent) promote(ctx context.Context, cand *Node) error {
    if !a.isLeader(ctx) { return ErrNotLeader }

    mu := concurrency.NewMutex(a.sess, a.cfg.Etcd.Keys.Lock)
    if err := mu.Lock(ctx); err != nil { return err }
    defer mu.Unlock(ctx)

    if err := a.fence.VerifyPeerNotWritable(ctx, cand.Peer); err != nil { return err }  // L1/L2/L3
    if err := a.gate.Check(cand); err != nil { return err }

    steps := []step{
        {"stop-replica",  func() error { return cand.SQL(ctx, "STOP REPLICA") }},
        {"writable",      func() error {
            _, err := cand.SQL(ctx, "SET GLOBAL super_read_only=0; SET GLOBAL read_only=0")
            return err
        }},
        {"reset-replica", func() error { return cand.SQL(ctx, "RESET REPLICA ALL") }},
        {"verify-write",  func() error { return a.verify.Writable(ctx, cand) }},
        {"semisync-off",  func() error { return a.semisync.Disable(ctx, cand) }},
        {"record",        func() error { return a.cluster.BumpEpoch(ctx, cand.Name) }},  // 触发端点翻 200
    }
    return a.runSteps(ctx, steps)   // 每步前落盘，失败即 FROZEN
}
```

提升流程里没有任何"切 HAProxy"的步骤——`BumpEpoch` 后端点自己就翻 200 了，HAProxy 2–4s 内自动接入。这是 v0.3 比 v0.2 少掉的一整段编排。

---

## 7. 故障场景矩阵

| # | 场景 | 检测/触发 | 动作 | 写可用性 | 读可用性 | RPO |
|---|---|---|---|---|---|---|
| 1 | 主库 mysqld 崩溃（主机正常） | rw 端点 2s 内 503；6s 后触发让位 | 快路径提升 | 中断 11–13s | 端点自动回落 | ≈0 |
| 2 | 主库主机断电 | 租约 TTL 到期 | 慢路径提升 | 中断 15–18s | 短暂中断 | ≈0 |
| 3 | 只断 n1↔n2、两边都通 etcd | 复制中断告警 | 不切换，主库继续写 | 无影响 | 备库读陈旧 | 0 |
| 4 | n1 被完全隔离（连 etcd 也断） | 租约失效 | n1 2s 自降级；n2 5s 后接管 | 中断 2–15s | 局部 | 0 |
| 5 | 备库进程崩溃 | ro 端点 503 | 读自动回落主库（主库 ro 分支翻 200）；10s 后转异步并告警 | 无影响（+3s/事务 ≤10s） | 2–4s 抖动 | 备库离线期间 >0 |
| 6 | 备库复制断裂（SQL 错误） | ro 端点 503 | 读回落主库；拒绝提升该节点 | 无影响 | 读走主库 | — |
| 7 | 复制延迟 >3s | ro 端点 503 | 读回落主库，滞后恢复后自动切回 | 无影响 | 读走主库 | — |
| 8 | Agent 进程崩溃（主机网络正常） | systemd 2s 拉起 | 端点全 503（读也短暂中断）→ 新进程自检失权自降级 | 中断至新主当选 | 中断 2–3s | 0 |
| 9 | Agent 卡死（探测协程停摆） | 快照超 3s | 端点全 503 → HAProxy 摘除 → systemd 重启 | 中断至重启完成 | 同 | 0 |
| 10 | etcd 单成员故障 | 1s | quorum 2/3 保持 | 无影响 | 无影响 | 0 |
| 11 | etcd quorum 丢失 | 会话建不起来 | 主库续租失败 → 自降级，全集群只读 | 中断至恢复 | 正常 | 0 |
| 12 | 两库同时可写 | 1s | 非 leader 侧立即 `super_read_only=1` + SPLIT_BRAIN 告警 | 保持单写 | 正常 | 视落后量 |
| 13 | 旧主带 errant 事务回归 | 回归探测 | 不建链，走 Clone；ro 端点保持 503 | 不受影响 | 不受影响 | 0 |
| 14 | binlog 早于离线点被 purge | rejoin 报 `purged` | 改走 Clone | 不受影响 | 不受影响 | 0 |
| 15 | 频繁抖动 | 冷静期 + 计数 | 首切后 300s 不再切；>2/h 转 FROZEN | 端点会抖动但**不切主** | 有限 | — |
| 16 | HAProxy 重启丢 runtime 态 | 2s | `httpchk` 自动恢复上下线；MAINT 由对账清理 | <4s 抖动 | 同 | 0 |
| 17 | 主库变慢（非死，如全表扫描压满） | — | **端点不做实时 SQL，主库不会被误摘**，写继续（慢） | 无中断 | 正常 | 0 |
| 18 | VIP 双持（VRRP 脑裂） | 检测双 VIP | 强告警，人工处理 | 可能乱序 | 同 | 0 |

第 17 行是 v0.3 特意保护的行为：慢≠死。如果端点里跑 `SELECT 1`，慢主库会被 HAProxy 摘掉，写就彻底停了，故障被放大。

---

## 8. 时间预算

| 路径 | 组成 | 合计 |
|---|---|---|
| 端点摘流 | 探测失败 1s + `httpchk` `fall 2 × 2s` | 2–4s |
| 快路径切主 | 检测 6s + Resign/自降级 1s + 围栏 1s + 提升 2s + 端点翻 200 与 HAProxy 接入 2–4s | 11–13s |
| 慢路径切主 | 检测 6s + 等 TTL 10s（重叠）+ margin 5s + 提升 2s + 接入 2–4s | 15–18s |
| etcd 恢复后重选 | 会话 1s + Campaign 1s + 提升 2s + 接入 2–4s | 6–8s |
| 业务侧重连 | 连接池重试 | 1–3s |

想压缩慢路径：`lease_ttl` 10s→6s、`promote_margin` 5s→3s，代价是抖动更易误降级。建议先稳后快。

---

## 9. 风险清单

| 风险 | 影响 | 缓解 | 必须解决？ |
|---|---|---|---|
| 半同步 3s 超时后开始丢事务 | 备库离线期间 RPO>0 | Agent 10s 内主动切异步 + 告警显式标注 | 已接受 |
| etcd 与 MySQL 同机 IO 竞争 | fsync 抖动误选举 | etcd data-dir 独立盘；监控 `fsync p99` | 是 |
| etcd quorum 丢失 → 全集群只读 | 写中断 | fail-static；三成员分散 + 独立供电；监控 `has_leader` | 已接受 |
| Agent 崩溃窗口 | 短暂"可写但失权" | `WatchdogSec=3s` + `RestartSec=1s` + `promote_margin=5s` | 是 |
| **健康端点自身故障** | 端点全 503 → 写读都停 | 纯内存响应 p99<5ms；快照 3s 过期即拒；systemd 守护；端点级告警 | 是 |
| **端点误判返回 200** | 写打到非主 | 多因子与门 + 租约校验 + Invariant 自检 + 物理 `read_only` 兜底 | 是 |
| **慢主库被误摘流** | 写失败但库其实可用 | 端点禁止实时 SQL；探活与切主阈值分离 | 是 |
| 端点暴露到业务网段 | 信息泄露/被刷 | `allow_cidrs` + 安全组，只对集群网 | 是 |
| 无 IPMI → 无法电源围栏 | 极端组合残余风险 | 租约契约 + L1/L2/L3 + 双 VIP 检测 | 已缓解，写入手册 |
| errant 事务只能 Clone | 回归时间变长 | 拉长 `binlog_expire_logs_seconds`；监控 binlog 窗口 | 是 |
| 长连接切换集中报错 | 业务抖动 | 应用侧短超时 + 幂等重试 + `testOnBorrow` | 是（应用配合） |
| VRRP 组播被屏蔽 | VIP 不漂移 | unicast + 放行 112 | 是 |
| 时钟漂移 | 滞后值失真 | chrony 强同步 | 是 |
| `disable` 不踢存量连接 | 切流后旧连接打旧主 | 计划内 `drain` + 应用关池；故障场景靠 RST | 否 |

---

## 10. 实施阶段（不动手）

| 阶段 | 内容 | 验收 |
|---|---|---|
| P0 决策与网络 | RPO 3s（已定）、etcd 三成员地址、witness 就位；放行 112 / 2379 / 2380 / 3306 / 3307 / **8080（节点间双向）** | 网络清单 + 决策记录 |
| P1 基础 | 两台 mysqld 按 §3.2 起库、建账号、GTID 打开、默认只读；etcd 三成员起来 | 两库 `read_only=1`；`endpoint health` 三绿 |
| P2 复制 | 手工建单向链路，验证追平与半同步 | `Rpl_semi_sync_source_status=ON`，lag=0 |
| P3 入口 | HAProxy + Keepalived 上线；**先用手工 curl 验证 `/health/*` 的 200/503 语义**，再接进 backend | 两端口连通性 + 端点语义正确 |
| P4 Agent | `simulate` 干跑 → 只开端点（不切主）观察 HAProxy 是否按角色正确上下线 → 最后放开自动切换 | 端点投影与 HAProxy 行为一致 |
| P5 演练 | 按 §11 逐项 | RTO/RPO 达标 |
| P6 交付 | runbook（切换/回切/重建/解冻/etcd 故障处置）、看板、值班表 | 文档归档 |

P4 的顺序很关键：**先让端点只读不写（即只暴露状态、不执行切换），观察一段时间的 200/503 是否与预期一致**，再放开切主。端点错了会把流量带偏，比切主逻辑错更危险。

---

## 11. 演练与验收

| # | 演练 | 期望结果 | 判定点 |
|---|---|---|---|
| 1 | `curl -i :8080/health/rw` 在主机/从机上 | 主机 200、从机 503，reasons 正确 | 端点语义 |
| 2 | 手工把主库 `read_only=1` | 2s 内 rw 翻 503，HAProxy 标 DOWN | 投影时延 |
| 3 | `kill -9` 主库 mysqld | 端点 2s 内 503；15s 自救失败 → 快路径 13s 内写恢复 | RTO |
| 4 | 主库主机硬关机 | 慢路径 18s 内写恢复；审计 L3 围栏 | RTO |
| 5 | 断 n1↔n2 网络（两边通 etcd） | 不切换，主库继续写 | 无误切 |
| 6 | 断 n1 到 etcd+witness | n1 2s 自降级、端点 503；n2 15s 内当选 | 无双写 |
| 7 | 备库 `STOP REPLICA` | ro 503 → 读回落主库；10s 后转异步告警 | 降级动作 |
| 8 | 备库滞后 60s 后杀主 | 拒绝自动切换，告警 | 门禁 |
| 9 | `kill -9` Agent | 2s 拉起；失权则自降级；对端 TTL+margin 后接管 | 无窗口双写 |
| 10 | 给 Agent 发 SIGSTOP（模拟卡死） | 快照超 3s → 端点 503 → HAProxy 摘除 → 恢复后重新接入 | fail-closed |
| 11 | 停 witness 的 etcd | quorum 2/3，无动作 | 无影响 |
| 12 | 停两个 etcd 成员 | 主库自降级，全集群只读并告警，恢复后自动重选 | fail-static |
| 13 | 用 `tc` 给主库加 200ms 延迟与 20% 丢包（模拟慢而非死） | 端点维持 200，写不中断（只变慢） | 不误摘 |
| 14 | 人为把备库 `read_only=0` | 1s 内被置回只读 + SPLIT_BRAIN 告警 | 防御 |
| 15 | 旧主带一条 errant 事务回归 | 不建链，提示 Clone，ro 保持 503 | 一致性优先 |
| 16 | 30s 内连续两次闪断 | 第 3 次转 FROZEN | 风暴保护 |
| 17 | `systemctl restart haproxy` | `httpchk` 2s 内恢复上下线；MAINT 对账清理 | 自愈 |
| 18 | `curl` 打 2 万次压端点 | p99 < 5ms，无 5xx，HAProxy 无异常判定 | 性能 |

第 13 条是 v0.3 必须专门做的一次演练，直接验证"慢≠死"这条设计假设。

---

## 12. 备选方案对比

| 方案 | 自动切换 | 读写分离 | 契合度 | 说明 |
|---|---|---|---|---|
| 本方案（Keepalived + HAProxy + etcd + Go + `/health`） | 自研，行为可控 | 端口级 | 高 | 组件全透明、可审计 |
| MHA | 有（Perl，停更） | 无 | 中 | 不建议新建 |
| Orchestrator + raft | 有（成熟） | 无 | 中 | 可只借切换逻辑与拓扑视图；它的 `/api/master` 正是本方案 `/health/rw` 的同类做法 |
| InnoDB Cluster + Router | 原生全自动 | Router 端口分流 | 低（需 3 数据节点） | 若不限制数据节点数，这是最省心的官方方案 |
| ProxySQL | 配合脚本 | SQL 级 | 中 | 未来要"同端口自动分流"时，前置 ProxySQL，Agent 只改 hostgroup |

---

## 附录 A：命令速查

```sql
-- 角色
SELECT @@global.read_only, @@global.super_read_only, @@global.gtid_executed;

-- 提升（顺序不能反）
STOP REPLICA;
SET GLOBAL super_read_only = OFF;
SET GLOBAL read_only = OFF;
RESET REPLICA ALL;

-- 自降级（失权后 2s 内完成）
SET GLOBAL super_read_only = ON;
SET GLOBAL read_only = ON;

-- 降为副本建链
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST='10.0.0.12', SOURCE_PORT=3306,
  SOURCE_USER='repl', SOURCE_PASSWORD='***',
  SOURCE_AUTO_POSITION=1, SOURCE_SSL=1, GET_SOURCE_PUBLIC_KEY=1;
START REPLICA;

-- GTID 差集（把主库 gtid_executed 结果代入）
SELECT GTID_SUBTRACT('<master_gtid_executed>', @@global.gtid_executed);   -- 我缺的
SELECT GTID_SUBTRACT(@@global.gtid_executed, '<master_gtid_executed>');   -- 我多的

SHOW STATUS LIKE 'Rpl_semi_sync%';
```

```bash
# 端点自检
curl -is http://127.0.0.1:8080/health/rw | head -20
curl -is http://10.0.0.12:8080/health/ro | head -20
curl -s  http://127.0.0.1:8080/status | jq .

# 端点压测（验证 p99）
hey -n 20000 -c 50 http://127.0.0.1:8080/health/rw

# HAProxy 视图
SOCK=/var/run/haproxy/admin.sock
echo "show servers state bk_mysql_rw" | socat stdio unix-connect:$SOCK
echo "show stat" | socat stdio unix-connect:$SOCK | cut -d, -f1-3,18,19
echo "set server bk_mysql_rw/mysql1 state drain" | socat stdio unix-connect:$SOCK
```

```bash
# etcd 排障
ETCD="etcdctl --endpoints=https://10.0.0.11:2379,https://10.0.0.12:2379,https://10.0.0.50:2379 \
      --cacert=/etc/etcd/pki/ca.crt --cert=/etc/etcd/pki/client.crt --key=/etc/etcd/pki/client.key"
$ETCD endpoint health --cluster
$ETCD endpoint status -w table
$ETCD member list -w table
$ETCD get /mysql-ha/election/leader --prefix -w json
$ETCD get /mysql-ha/state -w json
$ETCD lease list
```

## 附录 B：参数默认值

| 参数 | 默认 | 说明 |
|---|---|---|
| `probe.interval` | 1s | 探测周期，也是端点快照刷新周期 |
| `probe.fail_threshold` | 3 | 仅用于切主判定（6s），不用于端点 |
| `probe.mysql_timeout` | 1s | 单次 SQL 超时 |
| `health.max_snapshot_age` | 3s | 超时即 503 |
| `health.write_probe_max_age` | 10s | 写探针新鲜度 |
| `health.lag_read_limit` | 3s | ro 端点的滞后门槛 |
| `etcd.lease_ttl` | 10s | 决定慢路径 RTO |
| `etcd.keepalive_interval` | 1s | 发现失权时延 |
| `behavior.local_recovery_grace` | 15s | 本机自救窗口 |
| `behavior.self_demote_deadline` | 2s | 失权后完成只读的硬期限 |
| `behavior.promote_margin` | 5s | 看到 key 消失后的强制等待 |
| `behavior.cooldown` | 300s | 冷静期 |
| `behavior.max_per_hour` | 2 | 超出转 FROZEN |
| `rejoin.wait_catchup_timeout` | 30m | 追平等待 |
| `alerts.min_interval` | 60s | 告警去重 |

## 附录 C：Invariant 自检（Agent 每秒执行，违反即修）

1. `read_only=0` 但不是 leader 持有者 → 立即 `super_read_only=1`，告警 SPLIT_BRAIN。
2. 是 leader 持有者但本机 `read_only=1` 且本机库可用 → 按门禁恢复可写，或 Resign 让位（避免占着领导权不干活）。
3. `bk_mysql_rw` 无任何 UP 后端 → WARN 级告警（写不可用）。
4. 两节点同时 `read_only=0` → 保留 leader 侧，另一侧强制只读，转 FROZEN。
5. etcd 无 quorum 超过 3s → 转 FROZEN 并自降级（若本机可写）。
6. 端点快照超过 3s 未刷新 → 记一条 `health_snapshot_stale` 告警（端点已自动 503）。
