"""配置装载：config/settings.yaml 提供默认值，环境变量 / 仓库根 .env 覆盖。

优先级（低 → 高）：settings.yaml < 仓库根 .env < 进程环境变量。
所有口令只从环境变量来，仓库里不落明文。
"""
from __future__ import annotations

import os
from functools import lru_cache
from pathlib import Path

import yaml
from pydantic import AliasChoices, Field
from pydantic_settings import BaseSettings, SettingsConfigDict

APP_DIR = Path(__file__).resolve().parent.parent      # apps/alert-triage
REPO_ROOT = APP_DIR.parent.parent                     # 仓库根

# 口令统一复用仓库根 .env 里已有的键名，避免同一个口令抄两份
ENV_REDIS_PASS = AliasChoices("TRIAGE_REDIS_PASS", "TRIAGE_REDIS_PASSWORD")
ENV_GATEWAY_PASS = AliasChoices("TRIAGE_PROM_PASSWORD", "GATEWAY_BASIC_PASS")
ENV_ARGOCD_USER = AliasChoices("TRIAGE_ARGOCD_USER", "ARGOCD_ADMIN_USER")
ENV_ARGOCD_PASS = AliasChoices("TRIAGE_ARGOCD_PASSWORD", "ARGOCD_ADMIN_PASS")
ENV_DINGTALK_HOOK = AliasChoices("TRIAGE_DINGTALK_WEBHOOK", "DINGTALK_WEBHOOK_URL")
ENV_DINGTALK_SECRET = AliasChoices("TRIAGE_DINGTALK_SECRET", "DINGTALK_SECRET")
ENV_GITLAB_TOKEN = AliasChoices("TRIAGE_GITLAB_TOKEN", "GITLAB_WEBHOOK_TOKEN")


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="TRIAGE_",
        env_file=(str(REPO_ROOT / ".env"),),
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    # ---- 服务 ----
    host: str = "0.0.0.0"
    port: int = 8095
    log_level: str = "INFO"
    api_token: str = ""                      # 空=不鉴权（仅内网）
    workers: int = 1

    # ---- Redis：fingerprint 聚合 / 去重 / 状态缓存 ----
    redis_host: str = "192.168.200.12"
    redis_port: int = 30379
    redis_password: str = Field(default="", validation_alias=ENV_REDIS_PASS)
    redis_db: int = 0
    redis_prefix: str = "triage:"

    # ---- 只读观测工具 ----
    prom_url: str = "https://prometheus.corp.local"
    prom_user: str = "monitoring"
    prom_password: str = Field(default="", validation_alias=ENV_GATEWAY_PASS)
    prom_verify_tls: bool = False

    k8s_api: str = "https://192.168.200.12:6443"
    k8s_token_file: str = str(REPO_ROOT / ".secrets" / "k8s-token")
    k8s_ca_file: str = str(REPO_ROOT / ".secrets" / "k8s-ca.crt")

    elk_url: str = "http://192.168.200.12:30200"
    elk_index: str = "k8s-logs-*"
    elk_user: str = ""
    elk_password: str = ""

    argocd_url: str = "https://argocd.corp.local"
    argocd_user: str = Field(default="admin", validation_alias=ENV_ARGOCD_USER)
    argocd_password: str = Field(default="", validation_alias=ENV_ARGOCD_PASS)
    gitlab_url: str = "https://gitlab.corp.local"
    gitlab_token: str = Field(default="", validation_alias=ENV_GITLAB_TOKEN)
    jenkins_url: str = "https://jenkins.corp.local"
    jenkins_user: str = ""
    jenkins_token: str = ""

    # ---- 大模型（OpenAI 兼容） ----
    llm_base_url: str = "http://127.0.0.1:11434/v1"
    llm_api_key: str = "ollama"
    llm_model: str = "qwen2.5:7b-instruct"
    llm_timeout: float = 75.0
    llm_temperature: float = 0.1
    llm_max_tokens: int = 900
    llm_min_confidence: float = 0.60        # 低于此值不采信模型结论
    llm_enabled: bool = True

    # ---- 降噪与聚合 ----
    dedup_ttl: int = 3600                   # 同 fingerprint 多久内视为重复
    flap_window: int = 1800                 # 抖动统计窗口
    flap_threshold: int = 3                 # 窗口内状态翻转次数达到即判抖动
    transient_sec: int = 60                 # 持续时长低于此值视为瞬态
    cooldown_sec: int = 600                 # 推送冷却
    aggregate_window: int = 300             # P3 聚合窗口
    root_window_sec: int = 600

    # ---- 通知 ----
    dingtalk_enabled: bool = True
    dingtalk_webhook: str = Field(default="", validation_alias=ENV_DINGTALK_HOOK)
    dingtalk_secret: str = Field(default="", validation_alias=ENV_DINGTALK_SECRET)
    dingtalk_p1_at_all: bool = True

    # ---- 存储与知识库 ----
    db_path: str = str(APP_DIR / "data" / "triage.db")
    knowledge_dir: str = str(APP_DIR / "knowledge")
    skills_dir: str = str(APP_DIR / "skills")
    tools_file: str = str(APP_DIR / "tools" / "tools.json")
    fewshot_file: str = str(APP_DIR / "knowledge" / "fewshot.jsonl")
    rag_top_k: int = 4
    embed_model: str = "bge-m3"

    # ---- 上下文时间窗（分钟） ----
    ctx_lookback_min: int = 30
    ctx_max_events: int = 20
    ctx_max_logs: int = 20

    api_bearer: str = Field(default="", description="兼容旧字段，等同 api_token")


def _apply_yaml_defaults() -> None:
    path = APP_DIR / "config" / "settings.yaml"
    if not path.exists():
        return
    data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}

    def walk(node: dict, prefix: str = "") -> None:
        for key, val in node.items():
            env_key = f"TRIAGE_{prefix}{key}".upper()
            if isinstance(val, dict):
                walk(val, f"{prefix}{key}_")
            elif isinstance(val, bool):
                os.environ.setdefault(env_key, "true" if val else "false")
            elif val is not None:
                os.environ.setdefault(env_key, str(val))

    walk(data)


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    _apply_yaml_defaults()
    return Settings()
