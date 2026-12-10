package com.corp.order.model;

/**
 * 所有 DTO 放一处，减少文件数量。
 *
 * 注意：application.yml 里配了 spring.jackson.property-naming-strategy=SNAKE_CASE，
 * 所以这些 camelCase 字段在网络上是 user_id / order_id / failure_reason 这种形式。
 * 这么做是为了和 Go 网关、Python 支付服务保持同一种 JSON 风格，
 * 否则跨语言联调时字段名对不上是最容易浪费时间的坑。
 */
public final class Dtos {

    private Dtos() {
    }

    /** 网关发过来的下单请求 */
    public record OrderRequest(
            String userId,
            String sku,
            int quantity,
            double price,
            double discount
    ) {
    }

    /** 下单结果，返回给网关 */
    public record OrderResponse(
            String orderId,
            String status,
            double amount,
            String traceId,
            long elapsedMs
    ) {
    }

    /** 发给 Python 支付服务的扣款请求 */
    public record ChargeRequest(
            String orderId,
            double amount,
            String userId,
            String sku,
            String idempotencyKey
    ) {
    }

    /** 支付服务返回的扣款结果。failureReason 只在 status=declined 时有值 */
    public record ChargeResponse(
            String chargeId,
            String status,
            String bankRef,
            double amount,
            String failureReason
    ) {
        public boolean declined() {
            return "declined".equalsIgnoreCase(status);
        }
    }
}