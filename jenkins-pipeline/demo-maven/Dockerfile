# maven-demo 运行时镜像（由 Jenkins 用 Kaniko 按本 Dockerfile 构建）
#
# 构建阶段不在这里做：Maven 打包 + 单测 + Sonar 门禁在流水线前面已经完成，
# 这里只负责把 target/maven-demo.jar 装进最小运行时镜像，职责单一、可重现。
#
# 基础镜像使用自建 patched 版（apk upgrade 过，Trivy 0 漏洞），不要换回官方 tag。
FROM 192.168.200.12:30090/library/eclipse-temurin:21-jre-alpine-patched

ARG APP_VERSION=dev
LABEL org.opencontainers.image.title="maven-demo" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.source="http://192.168.200.12/root/demo-maven"

ENV APP_VERSION=${APP_VERSION} \
    JAVA_OPTS="-Xms128m -Xmx512m"

RUN addgroup -S app && adduser -S -G app app
WORKDIR /app
COPY --chown=app:app target/maven-demo.jar /app/app.jar
USER app

EXPOSE 8080
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar /app/app.jar"]
