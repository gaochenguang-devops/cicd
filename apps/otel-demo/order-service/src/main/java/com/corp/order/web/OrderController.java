package com.corp.order.web;

import com.corp.order.model.Dtos.OrderRequest;
import com.corp.order.model.Dtos.OrderResponse;
import com.corp.order.service.OrderService;
import com.corp.order.service.OrderService.OrderException;
import io.opentelemetry.api.trace.Span;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
public class OrderController {

    private static final Logger log = LoggerFactory.getLogger(OrderController.class);

    private final OrderService orderService;

    public OrderController(OrderService orderService) {
        this.orderService = orderService;
    }

    @PostMapping("/orders")
    public OrderResponse create(@RequestBody OrderRequest req) {
        // 这个方法的 HTTP server span 由 javaagent 自动创建，
        // 不需要任何注解 —— 连 @WithSpan 都不用写
        return orderService.placeOrder(req.userId(), req.sku(), req);
    }

    @GetMapping("/orders/{orderId}")
    public OrderResponse get(@PathVariable String orderId) {
        return orderService.getOrder(orderId);
    }

    @GetMapping("/healthz")
    public Map<String, String> health() {
        return Map.of("status", "ok", "service", "order-service");
    }

    /**
     * 统一异常出口。
     *
     * 这里刻意「不吞异常」而是把状态码映射出去，原因：
     * 网关和压测端要能看到真实的 402/409/400，而不是一律 500。
     * 同时在响应体里带上 trace_id，前端/客服拿到这个 id 就能让你去 Jaeger 里捞。
     */
    @ExceptionHandler(OrderException.class)
    public ResponseEntity<Map<String, Object>> handleOrderException(OrderException ex) {
        // 手工给当前 span 补一个错误事件。
        // 虽然 javaagent 会因 4xx/5xx 状态自动标记 span 为 error，
        // 但业务原因（insufficient stock / payment declined）它猜不到，得自己写
        Span span = Span.current();
        span.setAttribute("error.business_reason", ex.getMessage());

        log.warn("order failed status={} reason={}", ex.getStatus(), ex.getMessage());

        return ResponseEntity.status(ex.getStatus()).body(Map.of(
                "error", ex.getMessage(),
                "status", ex.getStatus().value(),
                "trace_id", Span.current().getSpanContext().getTraceId()
        ));
    }

    @ExceptionHandler(Exception.class)
    public ResponseEntity<Map<String, Object>> handleAny(Exception ex) {
        log.error("unexpected error", ex);
        return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR).body(Map.of(
                "error", "internal error",
                "status", 500,
                "trace_id", Span.current().getSpanContext().getTraceId()
        ));
    }
}