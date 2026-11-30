# mysql-ha（单机 K8s 验证形态）

Keepalived + HAProxy + etcd + Go Agent 的 MySQL 8.0 双节点高可用，在**单节点 K8s** 上落地的等价实现。
设计依据：`docs/07-mysql/MySQL双节点高可用方案设计.md`（v0.3）；偏离点与实测结果见 `docs/07-mysql/K8s单机验证环境.md`。

## 组成

| 组件 | 形态 | 说明 |
|---|---|---|
| etcd | 3 个 Deployment（etcd-0/1/2）+ headless Service | 对应 n1/n2/witness；决定"谁可写"的租约来源 |
| MySQL | mysql-a / mysql-b 两个 Deployment，各含 mysql:8.0 + ha-agent 两容器 | server_id 101/102，hostPath 数据目录 |
| ha-agent | Go 静态二进制（Job 编译），与 mysqld 同 Pod | `/health/rw`、`/health/ro` 投影角色给 HAProxy |
| HAProxy | 1 个 Deployment + NodePort Service | 30306 写 / 30307 读 / 30404 统计 |

## 快速开始

```bash
# 本地（Windows）与服务器之间用 scripts/tools/ssh_exec.py 传输
# 服务器上：
cd /data/mysql-ha
bash deploy.sh        # 幂等部署：ns → 凭据 → etcd → 编译 agent → MySQL → HAProxy
bash verify.sh        # 验收：端点、HAProxy 后端、读写分流、复制、半同步
bash test-failover.sh # 演练：杀主库 Pod，记录 RTO 与旧主回归
bash test-degraded.sh # 演练：副本故障回落、etcd 成员停摆
bash test-no-double-write.sh 40 0.3   # 切换期间采样，检测双主窗口
```

## ha-agent 源码结构（V1.1）

单文件 `main.go` 已拆成包化工程，入口在 `cmd/ha-agent`：

```
agent/
├── cmd/ha-agent/main.go     装配、信号、HTTP、tick 生命周期
└── internal/
    ├── config/   环境变量 → 配置 + 启动校验
    ├── logging/  slog JSON
    ├── model/    Snapshot 与状态常量（copy-on-write）
    ├── mysqldb/  连接池、探针、提升/建链/半同步、GTID 解析
    ├── election/ etcd 选举（单会话 + leader 观察 + 租约余量）
    ├── failover/ cooldown / 每小时上限（etcd CAS 账本）
    ├── events/   事件归档
    ├── metrics/  Prometheus 指标
    ├── agent/    状态机、围栏、提升、复制链路
    └── httpapi/  所有 HTTP 端点
```

本地开发可直接编译与测试（要求 Go ≥ 1.22）：

```bash
cd agent
CGO_ENABLED=0 go build -o tmp/ha-agent ./cmd/ha-agent
go test ./...      # 17 个单测
go vet ./...
```

## 入口

- 写：`192.168.200.12:30306`
- 读：`192.168.200.12:30307`
- 统计：`http://192.168.200.12:30404/stats`
- Agent：`http://<pod-ip>:8080/{health/rw,health/ro,status,metrics,healthz}`，人工解冻 `POST /admin/unfreeze`

凭据在服务器 `/data/mysql-ha/secret.env`（`ROOT_PASS` / `REPL_PASS` / `HA_PASS` / `ADMIN_TOKEN`），对应 Secret `mysql-ha-secret`。

## ha-agent 环境变量

| 变量 | 示例 | 含义 |
|---|---|---|
| `NODE_NAME` / `PEER_NAME` | mysql-a / mysql-b | 本节点与对端标识 |
| `MYSQL_ADDR` / `PEER_ADDR` | 127.0.0.1:3306 / mysql-b:3306 | DSN 由 `MYSQL_USER/PASS` + addr 拼装 |
| `ETCD_ENDPOINTS` | `http://etcd-0.etcd-headless.mysql-ha.svc.cluster.local:2379,...` | 三成员 |
| `LEASE_TTL` / `PROMOTE_MARGIN` | 10 / 5 | 秒；`PROMOTE_MARGIN` 必须 < `LEASE_TTL` |
| `WRITE_PROBE_SEC` / `WRITE_PROBE_MAX_AGE` | 5 / 10s | 写探针间隔与结果有效时长 |
| `SELF_DOWN_THRESHOLD` / `SELF_DOWN_GRACE` | 3 / 15s | 连续探测失败几次判死；让位后多久不重新竞选 |
| `FAILOVER_COOLDOWN` / `FAILOVER_MAX_PER_HOUR` | 300s / 2 | 切主频次**账本**：V1.2 起只记账与告警（`gate_bypass` 事件、`gate_bypassed_total`），不再阻塞提升——否则两台会同时只读 |
| `WRITE_PROBE_FAIL_LIMIT` | 3 | 连续写探针失败几次判定主库"写不了"，立即降级让位（V1.2） |
| `PROMOTE_RETRY_SEC` / `PROMOTE_FAIL_LIMIT` | 5 / 3 | 提升真失败后的退避；连续失败几次放弃领导权（V1.2） |
| `FENCE_MODE` | sql / none | 围栏方式：默认 sql（连对端 mysqld 执行只读）；Agent 不提供 SSH/命令停对端进程 |
| `SNAPSHOT_MAX_AGE` | 5s | `/healthz` 判定"Agent 还活着"的快照年龄上限 |
| `REPL_USER` / `REPL_PASS` | repl / *** | 建链账号 |
| `ADMIN_TOKEN` | *** | `/admin/unfreeze` 的 `X-HA-Token`，启动校验非空 |
| `AGENT_VERSION` / `LOG_LEVEL` | dev / info | 日志与版本标识 |

## 重新编译 Agent

源码在 `agent/`，服务器侧放 `/data/mysql-ha/src`（保持 `cmd/` + `internal/` 目录结构），然后：

```bash
kubectl -n mysql-ha delete job ha-agent-build --ignore-not-found
kubectl apply -f /data/mysql-ha/manifests/40-build-job.yaml
kubectl -n mysql-ha wait --for=condition=complete job/ha-agent-build --timeout=600s
kubectl -n mysql-ha rollout restart deployment/mysql-a   # 先副本
kubectl -n mysql-ha rollout restart deployment/mysql-b   # 后主库
```

构建 Job 会先执行 `go vet ./...` 与 `go test ./...`，任一失败则不产出二进制。

> 注意：同时重启两个 Pod 会在"新主围栏对端"的瞬间产生竞争，务必逐个重启；V1.1 已把"围栏失败"改成 FROZEN + 主动让位，但仍不建议制造竞争。

## 演练脚本

| 脚本 | 覆盖 |
|---|---|
| `verify.sh` | 端点、分流、复制、半同步全量体检 |
| `test-failover.sh` | 杀主库 Pod，测 RTO 与旧主自动回归 |
| `test-degraded.sh` | 杀副本，验证读流量回落主库 |
| `test-no-double-write.sh` | 0.3s 采样 HAProxy 后端，统计"同时可写后端数"与双写样本 |
| `test-write-fail.sh` | 收回 `haagent` 写权限，验证"能连但写不了"时主动让位（V1.2） |
| `check-consistency.sh` | 只读巡检：复制错误面、双节点 GTID 账本比对（errant/子集）、积压、端点实测；退出码 0=一致 1=偏差 |

## 一致性防护（V1.3）

**基线只读**：my.cnf 里 `read_only = ON` + `super_read_only = ON` 双写死。mysqld 起到 Agent 接管之间那几秒也写不进去（这段窗口是 errant GTID 的高发区）；主库由 Agent 在提升时关掉。

**`/status` 新增一致性字段**

| 字段 | 含义 |
|---|---|
| `repl_io_error` / `repl_sql_error` | 复制错误原文（排障用） |
| `gtid_diverge` | 非空即与主库账本不一致，值就是 `/health/ro` 的拒绝原因 |
| `gtid_gap_tx` | 已收未执行的事务数（观察项，不参与拒绝） |
| `errant_uuid_count` | 本机有、主库完全没有的 uuid 数量 |

`/health/ro` 在副本分支依次检查：复制错误面 → GTID 账本 → 线程状态 → 复制源 → 滞后。新增拒绝原因 `replica_io_error`、`replica_sql_error`、`gtid_not_subset:*`、`errant_uuid:*`。

**判定上的两个坑**

- `Last_SQL_Error` 非空不代表坏了——线程在跑时可能只是历史残留，只有"线程停 + 有错误文本"才判死。
- errant 不能用 uuid 白名单判：集群历史里合法的旧主 uuid 两边都有，会误杀。只看"**本机有、对端完全没有**"。

**指标**：`ha_agent_replica_error`、`ha_agent_gtid_diverge`、`ha_agent_gtid_gap_tx`、`ha_agent_errant_uuid_count`、`ha_agent_consistency_violation_total`；Prometheus 抓取 `job=mysql-ha-agent`（`mysql-a/b.mysql-ha.svc.cluster.local:8080`），告警组 `corp-mysql-ha`。

## 副本被重置后如何重新加入（别再踩这个坑）

`RESET MASTER` 会把本机真实 GTID 历史一起抹掉，之后**不能**指望从主库 binlog 全量重放来恢复：主库流里 `ha_meta.heartbeat` 的第一条事件是 `Update_rows`，空表必然 `Error 1032`。标准路径是"快照 + `gtid_purged`"：

```bash
# 1) 主库导出（带 GTID）
mysqldump --databases ha_meta demo --single-transaction --set-gtid-purged=ON > /root/seed.sql
# 2) 副本先清空再导入
mysql -e "STOP REPLICA; RESET REPLICA ALL; RESET MASTER;
          SET GLOBAL super_read_only=0; SET GLOBAL read_only=0;
          DROP DATABASE IF EXISTS ha_meta; DROP DATABASE IF EXISTS demo;"
mysql < /root/seed.sql
# 3) 校正 gtid_executed 与主库一致（再 RESET MASTER 一次后 SET GLOBAL gtid_purged='<主库 set>'）
# 4) 等 Agent 通过 GTID 子集校验并自动建链
```


