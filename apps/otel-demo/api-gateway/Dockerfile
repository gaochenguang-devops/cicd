# 多阶段构建：builder 里编译，runtime 只留一个二进制
# 这样最终镜像 ~20MB，而不是 800MB 的 golang 全家桶

FROM docker.io/golang:1.23-alpine AS build

# 内网环境如果 proxy.golang.org 不通，改成 Nexus 的 go 代理或 direct
ENV GOPROXY=https://proxy.golang.org,direct \
    CGO_ENABLED=0 \
    GOOS=linux

WORKDIR /src
COPY go.mod ./
COPY main.go ./
# go.sum 由 tidy 生成；正式项目应该提交 go.sum 锁死依赖
RUN go mod tidy

# -trimpath 去掉本地路径信息，-s -w 去掉符号表，两者一起能把二进制再压 30%
RUN go build -trimpath -ldflags="-s -w" -o /out/api-gateway .

FROM docker.io/alpine:3.20

# ca-certificates：如果下游改 HTTPS 必须有；tzdata：日志时间戳要本地时区
RUN apk add --no-cache ca-certificates tzdata && \
    addgroup -S app && adduser -S -G app app

COPY --from=build /out/api-gateway /usr/local/bin/api-gateway

# 非 root 运行。K8s 里再配 securityContext 做双保险
USER app

EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/api-gateway"]