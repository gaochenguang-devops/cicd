# alert-triage — 告警研判服务

Alertmanager 的**旁路研判**：告警进来自动取证、按硬规则给结论，再让本地大模型补根因与处置建议，
四道护栏复核后分级推钉钉。只读集群，不改业务、不执行修复。

- 接入：AM `route.routes` 第一条 `receiver: triage-local`（`continue: true`），不影响原通知
- 监听：`0.0.0.0:8095`（AM Pod 通过宿主 `192.168.200.1:8095` 访问）
- 设计文档：`docs/40-可观测/alertmanager/07-配置/告警研判服务.md`
- 使用文档：`docs/40-可观测/alertmanager/03-使用/告警研判服务-使用.md`

## 结构

```text
app/
  main.py           FastAPI 装配 / 路由 / 鉴权 / /metrics
  config.py         pydantic-settings（settings.yaml 默认值 + .env 覆盖）
  models.py         数据模型（Alert / ContextBundle / RuleVerdict / LLMVerdict / TriageResult）
  core/pipeline.py  编排：指纹去重 → 规则 → 取证 → RAG → 模型 → 护栏 → 推送
  core/rules.py     10 条硬规则（确定性）
  core/state.py     Redis：claim / 抖动 / 聚合 / 冷却 / 审批（safe_state.py 为降级包装）
  context/tools.py  11 个工具 + 五路并发取证
  llm/              OpenAI 兼容客户端 + 固定 Prompt（few-shot 已脱敏）
  rag/knowledge.py  BM25-lite + bge-m3 向量混合检索
  skills/loader.py  SKILL.md 解析、渐进披露、按告警选 skill
  notify/dingtalk.py 分级渲染（P1 @all / P2 直推 / P3 聚合）
  storage/db.py     SQLite WAL（alerts / events / feedback）
tools/tools.json    工具注册表（9 只读 + 2 高危需审批）
skills/             3 个 SKILL.md + references/
knowledge/          12 条知识切片
config/settings.yaml
scripts/            50-start.sh/.ps1 / 52-sync-skills / install_skill / import_kb / clear_state / selftest / probe / smoke
deploy/             alert-triage.service（Linux systemd unit）
tests/test_core.py  19 用例
```

## 快速开始

Windows（当前环境）：

```powershell
cd apps\alert-triage
python -m unittest discover -s tests         # 19 passed
python scripts\probe.py                      # 8/8 OK
.\scripts\50-start.ps1 start                  # 起服务（会先停旧进程）
# 起 / 停 / 重启 / 看状态，四个动作一个脚本；只有 PS5.1 时用 powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 <动作>
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 status
python -c "import httpx;print(httpx.get('http://127.0.0.1:8095/healthz',trust_env=False).json())"
```

Linux：

```bash
cd /opt/cicd/apps/alert-triage
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
chmod +x scripts/50-start.sh
./scripts/50-start.sh              # 后台起（nohup+setsid，PID 写 logs/app.pid，自动等 healthz）
./scripts/50-start.sh status
./scripts/50-start.sh stop
# 生产用 systemd：
sudo install -m 0644 deploy/alert-triage.service /etc/systemd/system/ && sudo systemctl enable --now alert-triage
```

跑一条不经过 AM 的自测告警（`--age-min` 要 >1，否则被瞬态过滤压掉）：

```powershell
python scripts\selftest.py --namespace monitoring --pod prometheus-0 --instance 10.244.150.244:15020 --age-min 22
```

接口冒烟（去重 / resolved / 反馈 / 审批门 / metrics）：

```powershell
python scripts\smoke.py
```

## API

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/webhook/alertmanager` | AM webhook（永远 202，内部兜底） |
| POST | `/api/triage` | 手工提交一条告警 |
| GET | `/api/alerts?limit=` / `/api/alerts/{fp}` / `/api/recent` | 结论查询 |
| GET | `/api/stats` | Redis 计数与降噪命中 |
| GET | `/api/skills` `/api/skills/{name}` | 已加载 skill |
| POST | `/api/skills/reload` · `/api/knowledge/reload` | 热加载（装 skill / 导知识后不用重启） |
| GET | `/api/tools` / POST `/api/tools/{name}?approval=` | 工具列表 / 调用（高危需审批） |
| POST | `/api/approvals` / GET `/api/approvals/{id}` | 审批单 |
| POST | `/api/feedback` / GET `/api/feedback/stats` `/api/feedback/samples` | 反馈闭环 |
| GET | `/healthz` · `/metrics` · `/docs` | 健康 / Prometheus 指标 / OpenAPI |

## 依赖

- Redis：`manifests/monitoring/44-redis-triage.yaml`（NodePort 30379，PVC 1Gi）
- K8s 只读身份：`manifests/monitoring/45-triage-rbac.yaml`（SA `monitoring/triage-reader`）
- 凭据只放仓库根 `.env`（`TRIAGE_REDIS_PASS` / `PROM_PASSWORD` / `ARGOCD_ADMIN_PASS` / `DINGTALK_*`）
- 运行时数据 `data/`、`logs/`、`.secrets/` 不入库

## 限制

- 现用 `qwen2.5:14b-instruct`：结论更细但爱发挥（单条 60–110 s），靠取证裁剪 + 护栏 ④ 兜住；换回 7B 更快却更易跑偏
- GitLab / Jenkins 变更源无 token，结论里标 `unavailable`
- SQLite 单实例；多副本需换 Postgres
