---
title: SonarQube 运维手册
service: sonarqube
type: ops
env: [dev, test, prod]
version: 10.7-community
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/sonarqube/
---

# SonarQube 运维手册

> 流水线的**质量门禁**：Jenkins 里 `waitForQualityGate` 卡的就是它。它挂了不会让已发布的版本回滚，但**所有新构建都会卡住或直接失败**。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| SonarQube 服务、内嵌 ES 索引、PG 数据库 | 质量阈值的业务标准（由团队定） |
| 扫描器与 token | 代码本身的问题 |
| 项目、权限、OIDC 登录 | 流水线如何调用（Jenkins 共享库） |
| 磁盘（索引会持续增长） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n sonarqube get pod` | `sonarqube-*` 1/1 | 启动要 2~4 分钟，别急着重启 |
| 2 | 系统状态 | `curl -sk -u $SONAR_TOKEN: https://sonar.corp.local/api/system/status` | `{"status":"UP"}` | `STARTING` 就等；`DOWN` 看日志 |
| 3 | 健康详情 | `curl -sk -u $SONAR_TOKEN: https://sonar.corp.local/api/system/health` | 各节点 `GREEN`（ES 是 YELLOW 常见） | 见 §4 |
| 4 | 磁盘 | `kubectl -n sonarqube exec deploy/sonarqube -- df -h /opt/sonarqube/data` | < 80% | 清旧项目或调保留策略 |
| 5 | 最近扫描 | 管理台 → Projects | 最近一次分析时间在发版周期内 | 长期没分析 = 流水线没跑或 token 失效 |
| 6 | 数据库 | `kubectl -n sonarqube logs deploy/sonarqube \| grep -i 'connection'` | 无报错 | 连接池耗尽会全站 500 |

## 3. 与流水线的关系（关键约定）

| 约定 | 说明 |
| --- | --- |
| `sonar.forceAuthentication=true` | **匿名 API 一律 401**，所有自动化必须带 token |
| 质量门禁通过才继续 | `waitForQualityGate` 超时会失败，构建终止 |
| 扫描在 agent 里跑 | `sonar-scanner` 在 Jenkins agent，不在 Sonar 容器内 |
| token 存在 Jenkins Credentials | 轮换 token 要同步改 Jenkins |

## 4. 常见状态含义

| 状态 | 含义 | 处理 |
| --- | --- | --- |
| `UP` + health `GREEN` | 完全正常 | — |
| `UP` + ES `YELLOW` | 单节点副本无法分配，**正常现象** | 不用管（单节点本来就黄） |
| `STARTING` | 正在启动（最长 5 分钟） | 等；超过 10 分钟看日志 |
| `DOWN` + `Database connection` | PG 连不上 | 查 PG Pod 与口令 |
| `DOWN` + `Search` | 内嵌 ES 索引损坏 | 需要重建索引（见 §6） |

## 5. 重启与配置

```bash
# 重启（会中断正在跑的扫描）
kubectl -n sonarqube rollout restart deploy/sonarqube
kubectl -n sonarqube rollout status deploy/sonarqube --timeout=300s
```

| 改什么 | 生效方式 | 要不要重启 |
| --- | --- | --- |
| 质量阈值（Quality Gate） | 管理台保存 | 不用 |
| 项目权限、token | 管理台 | 不用 |
| `sonar.properties`（CM 注入） | apply CM → 重启 | 要 |
| 插件（OIDC 等） | 放插件目录 → 重启 | 要 |

## 6. 索引维护（出问题才做）

```bash
# 停服 → 删 ES 数据目录 → 起服 → 在管理台触发重新索引
kubectl -n sonarqube scale deploy sonarqube --replicas=0
kubectl -n sonarqube exec <pod> -- rm -rf /opt/sonarqube/data/es7   # 若还能进容器
kubectl -n sonarqube scale deploy sonarqube --replicas=1
# 起来后：管理台 → Administration → Projects → Re-index
```

> 重建索引期间**所有项目页面查不到数据**，要 10 分钟到数小时（取决于项目数）。

## 7. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 应用日志 | `kubectl -n sonarqube logs deploy/sonarqube --tail=200` |
| Web 访问 | `.../logs/web.log`（容器内） |
| 后台任务 | 管理台 → Administration → Background Tasks（卡住的就在这里） |
| 指标 | Prometheus 抓 `/api/monitoring/metrics`（需 token）；看板「代码质量」 |

## 8. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 数据目录 | 10Gi 级 | 80% |
| 项目数 | 少量 | — |
| 内存 | 约 2.3 GiB | 扫描大项目时会涨 |
| 后台任务 | 应无堆积 | 堆积 = 队列卡住 |

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 看 Background Tasks 有无失败；清无用项目 |
| 每月 | `pg_dump` 备份；核对 token 有效期 |
| 每季 | 升级（见 `04-升级/`）；复核质量阈值是否仍合理 |

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 流水线卡在 Quality Gate | `/api/system/status` | Sonar 挂了 / 分析报告没上报 |
| API 全部 401 | 带 token 重试 | `forceAuthentication=true`，必须带 token |
| 页面 500 | `logs \| grep -i exception` | 数据库连接池满 / ES 索引坏 |
| 扫描报 `Scanner not found` | Jenkins agent 里 `which sonar-scanner` | agent 镜像里没装扫描器 |
| 启动一直 STARTING | `logs \| tail -50` | ES 索引重建中，或磁盘满 |