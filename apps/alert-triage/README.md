# alert-triage · 告警研判服务

接 Alertmanager webhook，用**规则 skill + 本地 Ollama + Prometheus 上下文**给告警做结构化研判：
这条告警是真问题还是噪声、大概什么原因、下一步查什么、该给几级。

跑在 Windows 宿主（`192.168.200.1:8095`），因为 Ollama 也在这台机器上，研判不跨网、不占 K8s 资源。

```
Alertmanager(ns monitoring)
   │  route: triage-local (continue: true，旁路，不影响钉钉)
   ▼
alert-triage (:8095, Python 标准库 + PyYAML)
   ├─ skills/*.yaml       规则层：确定性结论（零延迟、可回归）
   ├─ Prometheus API      上下文层：把告警相关指标查出来当证据
   ├─ Ollama :11434       模型层：可选，润色摘要/补根因，失败自动降级
   └─ SQLite + JSONL     落库，GET /api/alerts 查询
```

## 快速开始

```powershell
cd apps\alert-triage

# 1) 启动（后台），自动装 PyYAML、加防火墙规则
pwsh scripts\50-start.ps1 -Background

# 2) 健康检查：skills / prometheus / ollama 三项都要 ok
curl.exe -s http://127.0.0.1:8095/healthz

# 3) 自测：4 条典型告警走同步研判
pwsh scripts\51-test-webhook.ps1

# 4) 看历史研判
curl.exe -s "http://127.0.0.1:8095/api/alerts?limit=5"
```

## 目录

| 路径 | 说明 |
| --- | --- |
| `app.py` | 全部逻辑：HTTP、skill 引擎、Prometheus 客户端、Ollama、SQLite |
| `config.yaml` | 监听、Prometheus 认证、模型、去重/抑制窗口、存储 |
| `skills/*.yaml` | 研判规则，改完 `POST /api/skills/reload` 或等下次请求自动热加载 |
| `scripts/50-start.ps1` | 启动（前台/后台），自动依赖与防火墙 |
| `scripts/51-test-webhook.ps1` | 4 条模拟告警自测 |
| `data/triage.db` | SQLite，`alerts` 表 |
| `data/triage.jsonl` | 逐条追加的研判结果，便于 grep / 采集 |

## 接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| POST | `/webhook/alertmanager` | Alertmanager v4 payload，立即 202，异步入队 |
| POST | `/api/triage` | 同步研判（单条 alert 或 AM payload），直接返回结论 |
| GET | `/api/alerts?limit=&alertname=&namespace=` | 历史研判 |
| GET | `/api/alerts/{id}` | 单条详情 |
| GET | `/api/skills` | 已加载 skill 列表 |
| POST | `/api/skills/reload` | 重新加载 skills |
| GET | `/healthz` | 自身 + Prometheus + Ollama 连通性 |
| GET | `/metrics` | Prometheus 文本指标 |

配置了 `server.token` 时，需带 `?token=xxx` 或 `Authorization: Bearer xxx`。

## 新增一条 skill

拷 `skills/target-down.yaml` 改 `match` 与文案即可，字段说明见
`docs/40-可观测/alertmanager/07-配置/告警研判服务.md`。

## 依赖

Python 3.9+、PyYAML（`requirements.txt`）。其余全部标准库，不需要 FastAPI/Flask。
