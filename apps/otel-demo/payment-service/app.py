"""
payment-service —— OTel 埋点范式三：SDK + 自动 instrumentation + 手工 span

这个服务扮演「支付网关」：接收扣款请求，调用（模拟的）银行接口，返回成功或拒付。

埋点上它展示了两种手段混用：
  1. FastAPIInstrumentor 自动给每个路由生成 server span，并自动从请求头
     提取 traceparent —— 所以 Java 那边过来的链路能接上
  2. 银行调用这一段是纯模拟的（没有真实 HTTP），自动埋点看不见它，
     必须手工 tracer.start_as_current_span(...) 才能让它出现在瀑布图里

业务上它刻意保留了 10% 的拒付率和随机的银行延迟，这样压测时能稳定产生：
  - 正常的 4 层调用链
  - 带 error 的链路（拒付）
  - 耗时忽长忽短的链路（银行延迟抖动）
"""

import asyncio
import logging
import os
import random
import time
import uuid
from contextlib import asynccontextmanager
from typing import Optional

from fastapi import FastAPI, Header, HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.trace import Status, StatusCode

# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------

SERVICE_NAME = "payment-service"
SERVICE_VERSION = "1.0.0"
DEPLOYMENT_ENV = os.getenv("DEPLOYMENT_ENV", "prod")

OTEL_ENDPOINT = os.getenv(
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "http://otel-collector.monitoring.svc.cluster.local:4317",
)

# 拒付率。10% 是刻意的：太低看不到错误样本，太高下游看起来像挂了
DECLINE_RATE = float(os.getenv("DECLINE_RATE", "0.10"))

class _TraceIdFilter(logging.Filter):
    """把当前 span 的 trace_id / span_id 塞进每条日志。

    没有这一步，日志里只有时间戳，出问题时没法从一行日志跳到那条完整链路
    （Go 的网关、Java 的订单服务都会带 trace_id，就这个服务不带，链路就断在这一层）。
    trace.get_current_span() 在 handler 真正写日志时调用，拿到的是当时正在处理的那个 span。
    """

    def filter(self, record):
        ctx = trace.get_current_span().get_span_context()
        if ctx.is_valid:
            record.trace_id = format(ctx.trace_id, "032x")
            record.span_id = format(ctx.span_id, "016x")
        else:
            record.trace_id = "-"
            record.span_id = "-"
        return True


# defaults 是兜底：万一某条 record 没经过上面的 filter（比如第三方库直接写 handler），
# 格式串里的 %(trace_id)s 也不会抛 KeyError，只是打出 "-"
_handler = logging.StreamHandler()
_handler.setFormatter(logging.Formatter(
    "%(asctime)s %(levelname)-5s [trace_id=%(trace_id)s span_id=%(span_id)s] [%(name)s] %(message)s",
    defaults={"trace_id": "-", "span_id": "-"},
))
_handler.addFilter(_TraceIdFilter())

logging.basicConfig(level=logging.INFO, handlers=[_handler])
log = logging.getLogger("payment-service")

tracer: trace.Tracer = None
_provider: TracerProvider = None


def init_tracing() -> TracerProvider:
    """按「Exporter → Provider → 全局注册」三步装配，和 Go/Java 完全一致。

    跨语言的 OTel SDK API 长得几乎一样，这是标准化的好处：
    Go 的 NewTracerProvider / Java 的 OpenTelemetrySdk / Python 的 TracerProvider，
    概念一模一样，只是语法不同。
    """
    global tracer

    resource = Resource.create({
        "service.name": SERVICE_NAME,
        "service.version": SERVICE_VERSION,
        "deployment.environment": DEPLOYMENT_ENV,
        "service.namespace": "otel-demo",
        # 加这个属性，在 Jaeger 里能一眼区分这条 span 是哪门语言产生的
        "telemetry.sdk.language": "python",
    })

    # insecure=True 必须显式写：Collector 的 4317 没开 TLS。
    # 不写的话 gRPC 会尝试握手然后卡住，日志里只报个含糊的 deadline exceeded
    exporter = OTLPSpanExporter(endpoint=OTEL_ENDPOINT, insecure=True)

    provider = TracerProvider(resource=resource)
    provider.add_span_processor(
        # 2000ms 刷一次，比默认 5s 快，压测时能更快在 Jaeger 里看到数据
        BatchSpanProcessor(exporter, schedule_delay_millis=2000)
    )

    trace.set_tracer_provider(provider)
    tracer = trace.get_tracer(SERVICE_NAME, SERVICE_VERSION)
    return provider


# ---------------------------------------------------------------------------
# 业务模型
# ---------------------------------------------------------------------------

class ChargeRequest(BaseModel):
    order_id: str
    amount: float = Field(gt=0, description="扣款金额，必须为正")
    user_id: str
    sku: str
    idempotency_key: Optional[str] = None


# 内存幂等表。真实项目这里应是 Redis 或数据库；这里为了控制 Pod 数量用进程内 dict。
# 注意：因为是单副本 + 重启即清，所以它只能演示「同一进程内重复请求不重复扣款」
_charges: dict[str, dict] = {}


# ---------------------------------------------------------------------------
# 应用
# ---------------------------------------------------------------------------

@asynccontextmanager
async def lifespan(app: FastAPI):
    global _provider
    _provider = init_tracing()
    log.info("payment-service started, otel endpoint=%s decline_rate=%.2f",
             OTEL_ENDPOINT, DECLINE_RATE)
    yield
    # 退出前 flush 一次，否则最后 2 秒内产生的 span 会随进程一起丢掉
    if _provider:
        _provider.shutdown()
        log.info("tracer provider shut down")


app = FastAPI(title="payment-service", version=SERVICE_VERSION, lifespan=lifespan)


@app.post("/charge")
async def charge(
    req: ChargeRequest,
    idempotency_key: Optional[str] = Header(default=None, alias="Idempotency-Key"),
):
    """扣款。

    这里刻意「不在代码里写任何 traceparent 解析」—— FastAPIInstrumentor 已经做了。
    它从请求头里取 traceparent，把这次请求的 span 挂到上游 Java 服务的 span 下面。
    """
    key = idempotency_key or req.order_id

    # ---- 1. 幂等 ----
    if key in _charges:
        cached = _charges[key]
        log.info("idempotent hit key=%s charge_id=%s", key, cached["charge_id"])
        # 给当前 span 打标记，方便在 Jaeger 里筛出「走了幂等分支」的请求
        trace.get_current_span().set_attribute("payment.idempotent_hit", True)
        return cached["body"]

    trace.get_current_span().set_attribute("payment.idempotent_hit", False)

    # ---- 2. 调银行 ----
    charge_id = "CHG-" + uuid.uuid4().hex[:12].upper()

    # 这个 span 是本服务唯一的手工埋点。
    # 银行接口是外部系统，没有暴露 OTel，所以它不会自己产生 span，
    # 用「客户端侧手工 span」来度量它的耗时是行业标准做法
    with tracer.start_as_current_span("bank.gateway_call") as span:
        span.set_attribute("bank.name", "CORP-MOCK-BANK")
        span.set_attribute("bank.operation", "authorize")
        span.set_attribute("bank.amount", req.amount)
        span.set_attribute("bank.currency", "CNY")
        # 卡号这类敏感信息绝不能进 span 属性（span 是不脱敏存储的），只存后四位
        span.set_attribute("bank.card_last4", "6222")

        # 模拟银行侧 20~200ms 的处理延迟。用 asyncio.sleep 而不是 time.sleep，
        # 否则会阻塞事件循环，压测时所有请求串行，看起来像服务卡死
        latency_ms = random.uniform(20, 200)
        await asyncio.sleep(latency_ms / 1000.0)
        span.set_attribute("bank.latency_ms", round(latency_ms, 2))

        declined = random.random() < DECLINE_RATE
        if declined:
            reason = random.choice([
                "insufficient_funds",
                "card_expired",
                "risk_control_rejected",
                "daily_limit_exceeded",
            ])
            # 这三行是「错误可见性」的核心：
            # set_attribute 让原因可查，set_status 让 span 在 Jaeger 里标红
            span.set_attribute("bank.decline_reason", reason)
            span.set_status(Status(StatusCode.ERROR, reason))
            log.warning("payment declined order_id=%s reason=%s", req.order_id, reason)

            body = {
                "charge_id": charge_id,
                "status": "declined",
                "bank_ref": None,
                "amount": req.amount,
                "failure_reason": reason,
            }
            # 402 Payment Required：业务上的「支付失败」，不是服务故障
            return JSONResponse(status_code=402, content=body)

        span.set_attribute("bank.approved", True)

    # ---- 3. 成功 ----
    bank_ref = "BNK" + str(int(time.time() * 1000))[-10:]
    body = {
        "charge_id": charge_id,
        "status": "approved",
        "bank_ref": bank_ref,
        "amount": req.amount,
        "failure_reason": None,
    }
    _charges[key] = {"charge_id": charge_id, "body": body}

    trace.get_current_span().set_attribute("payment.charge_id", charge_id)
    log.info("payment approved order_id=%s charge_id=%s amount=%.2f",
             req.order_id, charge_id, req.amount)
    return body


@app.get("/payments/{charge_id}")
async def get_charge(charge_id: str):
    for rec in _charges.values():
        if rec["charge_id"] == charge_id:
            return rec["body"]
    raise HTTPException(status_code=404, detail=f"charge not found: {charge_id}")


@app.get("/healthz")
async def healthz():
    return {"status": "ok", "service": SERVICE_NAME}


# 自动埋点装在最外层，且排除健康检查路径。
# 不排除的话 kubelet 每 10 秒一次探活会刷出大量无意义的 trace，
# 把真正有业务价值的链路挤出列表（这是上线后最常见的「trace 泛滥」原因）
FastAPIInstrumentor.instrument_app(app, excluded_urls="healthz,metrics")