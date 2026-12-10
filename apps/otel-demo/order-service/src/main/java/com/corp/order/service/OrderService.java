package com.corp.order.service;

import com.corp.order.client.PaymentClient;
import com.corp.order.model.Dtos.ChargeRequest;
import com.corp.order.model.Dtos.ChargeResponse;
import com.corp.order.model.Dtos.OrderRequest;
import com.corp.order.model.Dtos.OrderResponse;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.instrumentation.annotations.SpanAttribute;
import io.opentelemetry.instrumentation.annotations.WithSpan;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ThreadLocalRandom;

@Service
public class OrderService {

    private static final Logger log = LoggerFactory.getLogger(OrderService.class);

    /** 模拟库存。真实项目这里会是一个库存服务或一张表 */
    private static final Map<String, Integer> STOCK = Map.of(
            "SKU-A100", 500,
            "SKU-B200", 120,
            "SKU-C300", 800
    );

    private final StringRedisTemplate redis;
    private final PaymentClient paymentClient;
    private final ObjectMapper objectMapper;

    public OrderService(StringRedisTemplate redis, PaymentClient paymentClient, ObjectMapper objectMapper) {
        this.redis = redis;
        this.paymentClient = paymentClient;
        this.objectMapper = objectMapper;
    }

    /**
     * @WithSpan 会以 order.place 为名创建一个 INTERNAL span。
     *
     * 为什么值得单独开一个？因为 HTTP server span（order-service 的 POST /orders）
     * 包含了反序列化、框架开销，而真正「下单」这段业务逻辑的耗时是另一回事。
     * 排查「接口慢」时，需要能区分「慢在框架」还是「慢在我自己的逻辑」。
     *
     * @SpanAttribute 把方法入参变成 span 属性，Jaeger 里可以直接按 user_id 过滤。
     * 注意：不要在参数里放密码、token、身份证这类敏感信息 —— span 属性是不脱敏存储的。
     */
    @WithSpan("order.place")
    public OrderResponse placeOrder(@SpanAttribute("order.user_id") String userId,
                                    @SpanAttribute("order.sku") String sku,
                                    OrderRequest req) {
        long start = System.currentTimeMillis();
        Span span = Span.current();
        span.setAttribute("order.quantity", req.quantity());

        double amount = req.price() * req.quantity() - req.discount();
        if (amount < 0) {
            amount = 0;
        }

        // ---- 1. 幂等拦截 ----
        // 同一用户 5 分钟内重复买同一个 SKU，直接返回上次的订单。
        // 这是真实电商最常见的防重复提交手段，也让 trace 里能看到「缓存命中」这条分支
        String idemKey = "idem:" + userId + ":" + sku;
        String cachedOrderId = redis.opsForValue().get(idemKey);
        if (cachedOrderId != null) {
            String cached = redis.opsForValue().get("order:" + cachedOrderId);
            if (cached != null) {
                span.setAttribute("order.idempotent_hit", true);
                span.setAttribute("order.order_id", cachedOrderId);
                log.info("idempotent hit userId={} sku={} orderId={}", userId, sku, cachedOrderId);
                try {
                    return objectMapper.readValue(cached, OrderResponse.class);
                } catch (Exception e) {
                    log.warn("failed to parse cached order, fallthrough", e);
                }
            }
        }
        span.setAttribute("order.idempotent_hit", false);

        // ---- 2. 库存校验 ----
        Integer stock = STOCK.get(sku);
        if (stock == null) {
            throw new OrderException(HttpStatus.BAD_REQUEST, "unknown sku: " + sku);
        }
        if (stock < req.quantity()) {
            span.setAttribute("order.stock_available", stock);
            throw new OrderException(HttpStatus.CONFLICT,
                    "insufficient stock for " + sku + ", available=" + stock);
        }

        // ---- 3. 调用支付 ----
        String orderId = "ORD-" + System.currentTimeMillis() + "-"
                + String.format("%04d", ThreadLocalRandom.current().nextInt(10000));
        span.setAttribute("order.order_id", orderId);

        ChargeRequest chargeReq = new ChargeRequest(
                orderId, amount, userId, sku, UUID.randomUUID().toString());
        ChargeResponse charge = paymentClient.charge(chargeReq);

        if (charge == null) {
            throw new OrderException(HttpStatus.BAD_GATEWAY, "payment returned empty body");
        }
        if (charge.declined()) {
            // 拒付是业务失败，不是技术故障。这里把原因记进 span，方便事后统计
            span.setAttribute("payment.failure_reason", String.valueOf(charge.failureReason()));
            span.setAttribute("payment.status", charge.status());
            throw new OrderException(HttpStatus.PAYMENT_REQUIRED,
                    "payment declined: " + charge.failureReason());
        }
        span.setAttribute("payment.charge_id", String.valueOf(charge.chargeId()));
        span.setAttribute("payment.status", charge.status());

        // ---- 4. 落库 ----
        long elapsed = System.currentTimeMillis() - start;
        OrderResponse resp = new OrderResponse(
                orderId, "PAID", amount,
                Span.current().getSpanContext().getTraceId(), elapsed);

        try {
            String json = objectMapper.writeValueAsString(resp);
            redis.opsForValue().set("order:" + orderId, json, Duration.ofHours(24));
            // 幂等键比订单本身短命：5 分钟内防重复提交就够了
            redis.opsForValue().set(idemKey, orderId, Duration.ofMinutes(5));
        } catch (Exception e) {
            // 写缓存失败不回滚订单（钱已经扣了），只记日志。这是真实的取舍
            log.error("failed to persist order {}", orderId, e);
            span.setAttribute("order.persist_error", true);
        }

        log.info("order placed orderId={} amount={} elapsedMs={}", orderId, amount, elapsed);
        return resp;
    }

    @WithSpan("order.get")
    public OrderResponse getOrder(@SpanAttribute("order.order_id") String orderId) {
        String cached = redis.opsForValue().get("order:" + orderId);
        if (cached == null) {
            throw new OrderException(HttpStatus.NOT_FOUND, "order not found: " + orderId);
        }
        try {
            return objectMapper.readValue(cached, OrderResponse.class);
        } catch (Exception e) {
            throw new OrderException(HttpStatus.INTERNAL_SERVER_ERROR, "corrupted order record");
        }
    }

    /** 带 HTTP 状态码的业务异常，由 GlobalExceptionHandler 统一转换 */
    public static class OrderException extends RuntimeException {
        private final HttpStatus status;

        public OrderException(HttpStatus status, String message) {
            super(message);
            this.status = status;
        }

        public HttpStatus getStatus() {
            return status;
        }
    }
}