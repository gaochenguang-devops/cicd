# ---------- 构建阶段 ----------
FROM docker.io/maven:3.9-eclipse-temurin-21 AS build

WORKDIR /src

# 先只 COPY pom，跑一次 go-offline 把依赖下全。
# 这样改业务代码时这一层能命中缓存，不用每次重下几百个 jar
COPY pom.xml .
RUN mvn -B -q -DskipTests dependency:go-offline

COPY src ./src
# package 阶段会顺带把 opentelemetry-javaagent.jar 拷到 target/ 下（pom 里配的 dependency-plugin）
RUN mvn -B -q -DskipTests package

# ---------- 运行阶段 ----------
FROM docker.io/eclipse-temurin:21-jre-alpine

RUN apk add --no-cache tzdata curl && \
    addgroup -S app && adduser -S -G app app

WORKDIR /app

COPY --from=build /src/target/order-service-1.0.0.jar /app/app.jar
COPY --from=build /src/target/opentelemetry-javaagent.jar /opt/otel/opentelemetry-javaagent.jar

# JVM 内存参数在编排层用 JAVA_OPTS 覆盖。
# 小规格 Pod 用 SerialGC 比 G1 省内存也省 CPU（G1 的后台线程对小堆是浪费）
ENV JAVA_OPTS="-XX:MaxRAMPercentage=70 -XX:+UseSerialGC -XX:+ExitOnOutOfMemoryError"

USER app
EXPOSE 8080

# 必须用 sh -c 才能让 $JAVA_OPTS 展开。
# exec 保证 java 成为 1 号进程，能正确收到 SIGTERM 做优雅停机
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -javaagent:/opt/otel/opentelemetry-javaagent.jar -jar /app/app.jar"]