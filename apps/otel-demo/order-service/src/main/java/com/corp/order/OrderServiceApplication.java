package com.corp.order;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;

/**
 * order-service 的启动类。
 *
 * 这个服务故意「一行埋点代码都不写」，只靠 Dockerfile 里的
 * -javaagent:/opt/otel/opentelemetry-javaagent.jar 就把
 * Spring MVC、RestClient、Lettuce(Redis) 全部自动埋上了。
 *
 * 这是 Java 生态相比 Go/Python 最大的优势：存量系统接入 OTel 通常
 * 只需要在启动命令加一个参数，代码零改动。
 */
@SpringBootApplication
public class OrderServiceApplication {
    public static void main(String[] args) {
        SpringApplication.run(OrderServiceApplication.class, args);
    }
}