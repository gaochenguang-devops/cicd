# MySQL 双节点高可用：K8s 单机验证环境

> 配套设计稿：`docs/07-mysql/MySQL双节点高可用方案设计.md`（v0.3，Keepalived + HAProxy + etcd + Go Agent）
> 本文件记录**在 192.168.200.12 单机 K8s 上真正跑起来的那套实现**，以及相对设计稿的偏离与实测数据。
>
> ⚠️ 本文描述的是 V1.0（单文件 Agent，切主 RTO 16s）。Agent 已重构为包化工程并修掉围栏/快路径/FROZEN 等问题，**切主 RTO 实测 11s**，详见 `ha-agent工程化改造.md`。拓扑、组件、8 个踩坑与目录结构仍然有效。

## 1. 为什么用 K8s 而不是裸机进程

宿主机 `2379/2380` 已被 K8s 控制面的系统 etcd 占用、`127.0.0.1:8080` 被其它服务占用。裸机部署必然撞端口。
放进集群后，每个组件都有独立 Pod 网络命名空间，端口互不干扰，且 MySQL 两个实例的"双机"语义可以用两个独立 Pod 模拟（各自 server_id、各自数据目录、互不可见）。

## 2. 落地拓扑（单机等价形态）

```
                     192.168.200.12
  ┌────────────────────────────────────────────────────────────────┐
  │  NodePort 30306 (写)          NodePort 30307 (读)  30404(/stats)│
  │            │                        │                        │
  │      ┌─────┴──── haproxy Pod (mysql-vip Service) ────┴─────┐   │
  │      │  bk_mysql_rw: balance first + httpchk /health/rw     │   │
  │      │  bk_mysql_ro: balance leastconn + httpchk /health/ro  │   │
  │      └───────┬──────────────────────────┬───────────────────┘   │
  │   server:mysql-a:3306 check port 8080   server:mysql-b:3306 ... │
  │              │                          │                       │
  │  ┌───────────┴──────────┐   ┌───────────┴──────────┐            │
  │  │ Pod mysql-a (2/2)    │   │ Pod mysql-b (2/2)    │            │
  │  │  c1: mysql 8.0 (101) │   │  c1: mysql 8.0 (102) │            │
  │  │  c2: ha-agent :8080  │   │  c2: ha-agent :8080  │            │
  │  └───────────┬──────────┘   └───────────┬──────────┘            │
  │              └────────┬─────────────────┘                       │
  │              ┌────────┴─────────┐                               │
  │              │ etcd 三成员 (n1/n2/witness)                       │
  │              │  etcd-0 / etcd-1 / etcd-2  (2379/2380 in Pod net) │
  │              └──────────────────┘                               │
  └────────────────────────────────────────────────────────────────┘
```

- 命名空间：`mysql-ha`
- MySQL 用两个独立 Deployment（`mysql-a` / `mysql-b`），不是 StatefulSet：单副本、`Recreate` 策略、hostPath 数据目录，避免 PVC（本集群无 StorageClass）。
- ha-agent 与 mysqld **同 Pod 不同容器**，共享网络命名空间 —— 所以 HAProxy 的 `check port 8080` 语义与设计稿完全一致（探的是该节点 Agent，而不是另一台机器）。
- etcd 三成员用三个独立 Deployment + headless Service（`publishNotReadyAddresses: true` + Pod `hostname/subdomain`），拿到稳定的 `etcd-N.etcd-headless.mysql-ha.svc.cluster.local` 解析。

## 3. 与设计稿的偏离点（务必在生产替换回来）

| 设计稿 | 本环境实现 | 原因 |
|---|---|---|
| VIP 由 Keepalived 管理 | **不部署 Keepalived**，用 NodePort `30306/30307` 作为"VIP 等价入口" | 单节点无 VRRP 对端，Keepalived 无可选主；生产双机时必须启用，`keepalived.conf` 与 vip 脚本可直接搬回 |
| etcd 客户端 mTLS | 纯 HTTP（Pod 网络内） | 单机验证缩短链路，生产必须开 mTLS 并配证书轮转 |
| 电源围栏（IPMI/SSH 停 mysqld） | 只有 SQL 软围栏（对端 `SET GLOBAL read_only=1`）+ 租约契约 + `promote_margin` | 无 BMC 权限，且单机无真实网络分区；生产要补 L2 SSH 停进程、L3 租约兜底 |
| 两台物理机，网络分区演练 | 单机三 etcd 成员（其中一个当 witness） | 单机只能做成员停摆演练，做不出真正的双向分区 |
| systemd `Restart=always` | 容器重启 + Agent 租约丢失时 `os.Exit(2)` | 容器语义等价 |
| 至少 1C1G 的 witness 机 | etcd-2 Pod（同节点） | 资源受限（根分区仅剩 ~13G 可用） |

## 4. 目录与文件

```
scripts/mysql-ha/
├── agent/                 # ha-agent 源码（Go 1.22，单文件 + go.mod）
├── manifests/
│   ├── 10-etcd.yaml       # etcd 三成员 + headless Service
│   ├── 20-mysql.yaml      # mysql-a/b Deployment + Service + my.cnf/init ConfigMap
│   ├── 30-haproxy.yaml    # HAProxy 双前端 + NodePort Service
│   └── 40-build-job.yaml  # 容器内编译 ha-agent 的 Job
├── deploy.sh              # 一键部署（命名空间/凭据/etcd/构建/MySQL/HAProxy）
├── verify.sh              # 只读验收（端点、后端健康、读写分流、复制、半同步）
├── test-failover.sh       # 演练1：杀主库 Pod，测 RTO + 旧主自动回归
└── test-degraded.sh       # 演练2/3：副本故障读流量回落主库、etcd 成员停摆
```

服务器侧路径（部署后）：

```
/data/mysql-ha/
├── bin/ha-agent           # 静态二进制（Job 构建产物，挂到容器 /opt/ha-agent）
├── src/{main.go,go.mod}   # 构建输入
├── manifests/             # 清单副本
├── secret.env             # 凭据（root/repl/haagent/admin token），600 权限
├── etcd/{etcd-0,1,2}/     # etcd 数据目录（与 MySQL datadir 分离，符合设计要求）
├── mysql-a/  mysql-b/     # MySQL datadir
├── deploy.sh verify.sh test-failover.sh test-degraded.sh
```

## 5. 部署与验收

```bash
# 服务器上
cd /data/mysql-ha && bash deploy.sh          # 幂等：首次生成 secret.env，后续复用
bash verify.sh                                # 只读验收
bash test-failover.sh                         # 杀主库（会真的切主，谨慎在生产跑）
bash test-degraded.sh                         # 副本故障 + etcd 成员停摆
```

入口（单机 VIP 等价）：

- 写：`192.168.200.12:30306`
- 读：`192.168.200.12:30307`
- HAProxy 统计：`http://192.168.200.12:30404/stats`
- Agent：`http://<pod-ip>:8080/health/rw`、`/health/ro`、`/status`、`/metrics`、`POST /admin/unfreeze`

MySQL 基线（两台仅 `server_id` 不同，101/102）：GTID、ROW、`sync_binlog=1`、`innodb_flush_log_at_trx_commit=1`、`read_only=ON`、`skip_replica_start=ON`、半同步 `AFTER_SYNC` / `timeout=3000` / `wait_for_replica_count=1`。
注意：`rpl_semi_sync_*` 在 my.cnf 里加了 `loose-` 前缀 —— `--initialize` 阶段插件尚未加载，不带 `loose-` 会直接初始化失败（见 §8 踩坑）。

## 6. 实测结果（2026-11-29）

| 项目 | 结果 |
|---|---|
| etcd 三成员 | `endpoint health` 全绿，成员列表 3/3 started，`/mysql-ha/election/leader` 有值 |
| 稳态读/写分流 | 主 `mysql-a`：`/health/rw=200`、`/health/ro=503`（`has_healthy_replica`）；从 `mysql-b`：`/health/rw=503`、`/health/ro=200` |
| HAProxy 后端 | `bk_mysql_rw/mysql1=UP`、`mysql2=DOWN`；`bk_mysql_ro/mysql1=DOWN`、`mysql2=UP`（与角色完全对齐） |
| 经 30306 写入 | 落到 `mysql-a`（`@@read_only=0`），`CREATE/INSERT` 成功；经 30307 读到同一条数据 |
| 复制 | `Source_Host=mysql-a`，`Replica_IO_Running=Yes`、`Replica_SQL_Running=Yes`、`Seconds_Behind_Source=0` |
| 半同步 | 两台 `semi_source_enabled=1`、`timeout=3000`、`repl_semisync=1` |
| **演练1：杀主库 Pod** | 第 **16s** 写入恢复，落到 `mysql-b`（新主 `sid=102, ro=0`）；旧主 `mysql-a` 重启后自动成为 `mysql-b` 的只读副本（IO/SQL=Yes，滞后 0） |
| **演练2：副本故障** | 删掉副本 Pod 后 **4s**，30307 回落由主库承担读流量（主库 `/health/ro=200`） |
| **演练3：etcd 成员停摆** | 删掉 etcd-0 后 quorum 仍在（2/3），`endpoint health` 正常、写入入口可用；etcd-0 被 Deployment 自动拉起并重新加入 |

RTO 说明：设计稿快路径 9–11s 对应"主机还活着、只是 mysqld 崩"且由**本机 Agent 立刻让位**；本环境用"删 Pod"模拟，Pod 重建 + 租约 TTL 10s + `promote_margin` 5s，实测 16s 属于设计稿的慢路径区间（15–18s），符合预期。

## 7. 读/写端点语义（与设计稿 §4.5 对齐）

| 端点 | 200 条件 | 503 典型 reasons |
|---|---|---|
| `/health/rw` | 快照 <3s ∧ MySQL 探活成功 ∧ `read_only=0` ∧ 持 etcd 领导权 ∧ 写探针 <10s ∧ 状态 ∉ {FROZEN, SPLIT_BRAIN} | `snapshot_stale` / `mysql_probe_failed` / `read_only` / `not_leader` / `write_probe_stale` / `frozen` |
| `/health/ro` | 快照 <3s ∧ 探活成功 ∧（只读 ∧ IO+SQL 双跑 ∧ 滞后 ≤3s ∧ **复制源=当前 leader** ∧ **复制错误面为空** ∧ **gtid 是主库子集**）**或**（可写 ∧ 集群无健康副本时主库回落） | `replica_not_running` / `lag_xxx>3000ms` / `has_healthy_replica` / `replica_source_mismatch` / `replica_io_error` / `replica_sql_error` / `gtid_not_subset:*` / `errant_uuid:*` |

摘流（1 次失败 1–2s）与切主（连续 3 次 ≈6s）阈值分离体现在 HAProxy：读后端 `fall 3 rise 2`，写后端 `fall 2 rise 1` 但 `retries 0` + 禁止 `redispatch` —— 写连接绝不自动换节点，宁可报错也不写错库。

## 8. 本环境踩过的坑（排障手册）

1. **etcd 官方镜像没有 `/bin/sh`** → `command: ["/bin/sh","-c"]` 直接 `exec: no such file`。改成 `command: ["/usr/local/bin/etcd"]` + 显式 `args`，三个成员各写一份 Deployment。
2. **headless Service 的 Pod 级 DNS 解析不到**：`etcd-1.etcd-headless...` 报 `no such host`，集群永远选不出 leader。根因是 Deployment 创建的 Pod 没有 `hostname`，CoreDNS 不会生成 `<hostname>.<service>` 记录。修法：Service 加 `publishNotReadyAddresses: true`，Pod 加 `hostname` + `subdomain`。
3. **`mysql.sock` 路径不一致**：my.cnf 里写 `socket=/var/run/mysqld/mysql.sock`，而 entrypoint 初始化脚本用默认 `mysqld.sock`，导致 `ERROR 2002`、用户与表都没建。修法：my.cnf 不覆盖 socket/pid-file，交给官方 entrypoint。
4. **`--initialize` 阶段崩在 `rpl_semi_sync_source_enabled`**：initialize 时 `plugin-load-add` 被忽略，插件变量变成 `unknown variable`，datadir 处于"半初始化"状态，之后每次启动都 `Table 'mysql.plugin' doesn't exist`。修法：semi-sync 相关变量全部加 `loose-` 前缀；数据目录必须删干净再重建。
5. **`GRANT ... REPLICATION ADMIN` 语法错误**：静态权限名是 `REPLICATION_SLAVE_ADMIN`；Agent 提升时 `RESET REPLICA ALL` 还需要 `RELOAD`。最终授权：
   ```sql
   GRANT SELECT, PROCESS, RELOAD, REPLICATION CLIENT,
         REPLICATION_SLAVE_ADMIN, SYSTEM_VARIABLES_ADMIN ON *.* TO 'haagent'@'%';
   GRANT ALL ON ha_meta.* TO 'haagent'@'%';
   ```
6. **旧主回归报 `Error 1872 Replica failed to initialize applier metadata structure`**：上一轮 `RESET REPLICA ALL` 残留 applier metadata。修法：Agent 建链顺序固定为 `STOP REPLICA` → `RESET REPLICA ALL` → `CHANGE REPLICATION SOURCE TO ...` → `START REPLICA`。
7. **MySQL 重启后连接池残留坏连接**：Agent 提升时写探针可能拿到 `invalid connection`，曾经把节点误置 FROZEN。修法：`execSQL` 对 `invalid/bad connection` 重试一次；提升期写探针失败改为 fail-closed（回退 `read_only=1`）而不是 FROZEN。
8. **HAProxy 启动报 `cannot bind UNIX socket /var/run/haproxy/admin.sock`**：alpine 镜像无该目录。挂一个 `emptyDir` 到 `/var/run/haproxy` 即可。
9. **`RESET MASTER` 之后不能靠"从主库 binlog 全量重放"救回副本**：清空 `gtid_executed` 的节点重新建链时会从头请求 binlog，而 `ha_meta.heartbeat` 在主库流里的第一条事件是 `Update_rows`（该行是更早由旧主写入的），空表必然 `Error 1032 Can't find record`，SQL 线程停住。正确做法是**快照 + `gtid_purged`**：主库 `mysqldump --databases ha_meta demo --single-transaction --set-gtid-purged=ON` → 副本 `STOP/RESET REPLICA ALL → RESET MASTER → 导入` → 再把 `gtid_executed` 校正成与主库一致，Agent 才会通过 GTID 子集校验并建链。**不要**用 `RESET MASTER` 当作"清 errant 事务"的常规手段——它会把本机真实历史一起抹掉（本项目就踩过一次，`mysql-a` 的 `gtid_executed` 从 587 条变成 15 条，binlog 编号回到 `000001`）。
10. **同一节点反复重建 Pod 会堆积 relay log**：`/data/mysql-ha/mysql-a` 下按 Pod 名生成的 `*-relay-bin.00000N` 不会自动清理，几十次重启后能攒上百个文件。演练前可 `rm` 掉非当前 Pod 名的 relay 文件（`STOP REPLICA` 状态下操作）。

## 9. 已知限制（下一步）

- `FROZEN` 目前只能人工 `POST /admin/unfreeze`（`X-HA-Token` 需与 Secret 里的 `admin-token` 一致）；设计稿要求的"自动恢复判定"未实现。
- `/health/ro` 的"主库回落"判据依赖对端探测结果 `PeerReplicaOK`；对端 Agent 探活失败但 MySQL 实际健康时，主库会短暂误判为"无健康副本"而放行读流量（可接受，需记录）。
- 未实现设计稿的 `/mysql-ha/state` CAS、事件归档告警联动（频次门禁与事件归档已在 V1.1 实现，V1.2 起门禁只记账不再硬阻塞）。
- 单机形态没有真正的网络分区能力，`SPLIT_BRAIN` 分支只能靠人工造（把对端 `read_only` 手动改 0）验证。
- Keepalived 与真实 VIP 未落地，生产需按设计稿 §4.1 补回。
