package com.corp.order.client;

import com.corp.order.model.Dtos.ChargeRequest;
import com.corp.order.model.Dtos.ChargeResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatusCode;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClient;

/**
 * 调用 Python 写的 payment-service。
 *
 * 关键点：这里没有任何 trace 相关代码，但 RestClient 的调用会因为 javaagent
 * 自动产生一个 CLIENT 类型的 span，并且自动把 traceparent 头注入到请求里。
 * 这就是 Java → Python 的链路能连上的原因。
 */
@Component
public class PaymentClient {

    private static final Logger log = LoggerFactory.getLogger(PaymentClient.class);

    private final RestClient restClient;

    public PaymentClient(RestClient.Builder builder,
                         @Value("${payment.url}") String baseUrl) {
        this.restClient = builder
                .baseUrl(baseUrl)
                // 支付是强依赖，超时必须设得比网关短，
                // 否则网关先超时返回 502，这边还在等，trace 里会出现"孤儿 span"
                .build();
    }

    public ChargeResponse charge(ChargeRequest req) {
        log.info("calling payment-service orderId={} amount={}", req.orderId(), req.amount());

        return restClient.post()
                .uri("/charge")
                .header("Idempotency-Key", req.idempotencyKey())
                .body(req)
                .retrieve()
                // 支付服务用 402 表示拒付。这不是"技术错误"，不能当成 5xx 处理，
                // 但 trace 里依然要标红，方便统计拒付率
                .onStatus(HttpStatusCode::isError, (request, response) -> {
                    log.warn("payment-service returned {} for order {}", response.getStatusCode(), req.orderId());
                })
                .body(ChargeResponse.class);
    }
}