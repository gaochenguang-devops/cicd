// api-gateway —— OTel 埋点范式一：SDK 手工埋点 + otelhttp 中间件
//
// 这个服务是整个链路的入口。它的职责：
//   1. 接收 /api/checkout，做参数校验和「促销计算」（这一层是手工埋点的 span）
//   2. 用 otelhttp 包装的 http.Client 调下游 order-service（client span 自动生成）
//   3. 把 trace context 通过 W3C traceparent 头传给下游 —— 跨语言串联全靠这个
//
// 关键点：otelhttp.NewTransport() 包出来的 RoundTripper 会自动
//   注入 traceparent、记录 http.method/url/status_code、并把下游错误标记为 span error。
//   不需要手写任何 header 传递代码，这是 OTel 相比手写 traceId 透传的最大价值。
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracegrpc"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/trace"
)

const (
	serviceName    = "api-gateway"
	serviceVersion = "1.0.0"
)

var (
	logger *slog.Logger
	tracer trace.Tracer

	// 下游 order-service 地址。K8s 里走 Service 名，本地调试走 localhost:8081
	orderServiceURL = getenv("ORDER_SERVICE_URL", "http://order-service:8080")

	deploymentEnv = getenv("DEPLOYMENT_ENV", "prod")
)

// httpClient 是整个服务唯一的出站客户端。
// 注意它被 otelhttp.NewTransport 包过 —— 所有经过它的请求都会自动产生 client span。
var httpClient = &http.Client{
	// 用 otelhttp 包装默认 Transport。第二个参数是 span 名字，
	// 写成 "HTTP OUT" 是因为具体路径会在 attributes 里体现 url.full，
	// 保持 span 名稳定更利于在 Jaeger 里聚合统计。
	Transport: otelhttp.NewTransport(http.DefaultTransport),
	Timeout:   10 * time.Second,
}

func getenv(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

// initTracer 按 OTel SDK 的标准三段式装配：
//   Exporter（往哪送）→ TracerProvider（怎么攒、怎么采样）→ 全局注册
//
// 返回的 shutdown 必须被调用，否则 BatchSpanProcessor 里没来得及发送的 span 会丢。
func initTracer(ctx context.Context) (func(context.Context) error, error) {
	endpoint := getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.monitoring.svc.cluster.local:4317")
	insecure := getenv("OTEL_EXPORTER_OTLP_INSECURE", "true") == "true"

	// endpoint 有两种合法写法，必须分开处理：
	//   1) http://host:4317  —— 带 scheme，OCP/OTLP 规范的标准写法，用 WithEndpointURL
	//   2) host:4317         —— 只有主机端口，用 WithEndpoint（它不接受 scheme，会报 too many colons）
	// 混用会直接导致 exporter 初始化失败、span 一条都发不出去，所以这里显式判断。
	var endpointOpt otlptracegrpc.Option
	if strings.HasPrefix(endpoint, "http://") || strings.HasPrefix(endpoint, "https://") {
		endpointOpt = otlptracegrpc.WithEndpointURL(endpoint)
	} else {
		endpointOpt = otlptracegrpc.WithEndpoint(endpoint)
	}

	opts := []otlptracegrpc.Option{
		endpointOpt,
		// Collector 的 4317 没开 TLS，不写这行会一直报 handshake 失败
		otlptracegrpc.WithTimeout(5 * time.Second),
	}
	if insecure {
		opts = append(opts, otlptracegrpc.WithInsecure())
	}

	exp, err := otlptracegrpc.New(ctx, opts...)
	if err != nil {
		return nil, fmt.Errorf("create otlp exporter: %w", err)
	}

	// resource 描述「谁在产生这条 trace」，会原样出现在 Jaeger 的 Resource 面板里。
	// service.name 是最重要的一个 —— Jaeger 的服务下拉列表就是按它分组的。
	res, err := resource.New(ctx,
		resource.WithAttributes(
			attribute.String("service.name", serviceName),
			attribute.String("service.version", serviceVersion),
			attribute.String("deployment.environment", deploymentEnv),
			attribute.String("service.namespace", "otel-demo"),
			// 语言标识方便在 Jaeger 里一眼区分「这条 span 是哪门语言产的」
			attribute.String("telemetry.sdk.language", "go"),
		),
	)
	if err != nil {
		return nil, fmt.Errorf("build resource: %w", err)
	}

	tp := sdktrace.NewTracerProvider(
		sdktrace.WithBatcher(exp,
			// 演示环境把批量窗口压短，避免 Jaeger 里要等十几秒才看到数据
			sdktrace.WithBatchTimeout(2*time.Second),
			sdktrace.WithMaxExportBatchSize(256),
		),
		sdktrace.WithResource(res),
		// 全采样。生产上这里通常是 ParentBased(TraceIDRatioBased(0.1))，
		// parentbased 的含义是：上游已经决策过的就跟随，不要重复决策，否则链路会断。
		sdktrace.WithSampler(sdktrace.ParentBased(sdktrace.TraceIDRatioBased(1.0))),
	)

	otel.SetTracerProvider(tp)
	// W3C tracecontext 是跨语言、跨厂商唯一通用的传播格式。
	// 不设置的话下游拿不到 traceparent，链路在那里就断了。
	otel.SetTextMapPropagator(propagation.NewCompositeTextMapPropagator(
		propagation.TraceContext{},
		propagation.Baggage{},
	))

	tracer = tp.Tracer(serviceName)
	return tp.Shutdown, nil
}

// ---------------------------------------------------------------------------
// 业务
// ---------------------------------------------------------------------------

type CheckoutRequest struct {
	UserID   string  `json:"user_id"`
	SKU      string  `json:"sku"`
	Quantity int     `json:"quantity"`
	Price    float64 `json:"price"`
}

type CheckoutResponse struct {
	OrderID  string  `json:"order_id"`
	Status   string  `json:"status"`
	Amount   float64 `json:"amount"`
	Discount float64 `json:"discount"`
	// 把 trace_id 回传给客户端，是一个很实用的小设计：
	// 用户/客服报告问题时带上它，运维直接在 Jaeger 里粘贴就能定位整条链路，
	// 不需要再去翻日志找时间点
	TraceID   string `json:"trace_id"`
	ElapsedMs int64  `json:"elapsed_ms"`
}

type UpstreamOrder struct {
	OrderID  string  `json:"order_id"`
	Status   string  `json:"status"`
	Amount   float64 `json:"amount"`
	TraceID  string  `json:"trace_id"`
}

func (r *CheckoutRequest) Validate() error {
	if strings.TrimSpace(r.UserID) == "" {
		return errors.New("user_id is required")
	}
	if strings.TrimSpace(r.SKU) == "" {
		return errors.New("sku is required")
	}
	if r.Quantity <= 0 || r.Quantity > 99 {
		return fmt.Errorf("quantity out of range: %d", r.Quantity)
	}
	if r.Price <= 0 {
		return fmt.Errorf("price must be positive: %.2f", r.Price)
	}
	return nil
}

// calcDiscount 是一个「纯本地计算」，但它依然值得单独开一个 span。
//
// 为什么？因为当客诉说「这个用户明明应该打 9 折」时，你需要证明
// 「网关算出来就是 0.9，问题在下游」，而不是靠日志猜。
// 这就是 span 的价值：把「中间结果」变成可查询的证据。
func calcDiscount(ctx context.Context, req *CheckoutRequest) float64 {
	_, span := tracer.Start(ctx, "gateway.calc_discount")
	defer span.End()

	var rate float64
	switch {
	case req.Quantity >= 10:
		rate = 0.15
	case req.Quantity >= 5:
		rate = 0.10
	case req.Quantity >= 2:
		rate = 0.05
	default:
		rate = 0
	}

	// 会员等级加成（真实项目里这里会查一次用户服务，这里为了控制扇出内部模拟）
	level := userLevel(req.UserID)
	if level >= 3 {
		rate += 0.05
	}

	discount := req.Price * float64(req.Quantity) * rate

	span.SetAttributes(
		attribute.Int("discount.quantity", req.Quantity),
		attribute.Float64("discount.rate", rate),
		attribute.Float64("discount.amount", discount),
		attribute.Int("user.level", level),
	)
	return discount
}

func userLevel(userID string) int {
	// 用用户 ID 的长度做个稳定的伪等级，保证同一用户每次结果一致（便于复现问题）
	return len(userID)%4 + 1
}

func handleCheckout(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	// 从 context 里取当前 span，给它补业务维度属性。
	// 这一行之所以能拿到 span，是因为外面包了 otelhttp.NewHandler（见 main 里的路由注册）。
	ctx := r.Context()
	span := trace.SpanFromContext(ctx)

	var req CheckoutRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		span.RecordError(err)
		span.SetStatus(codes.Error, "invalid json body")
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid json body"})
		return
	}

	span.SetAttributes(
		attribute.String("checkout.user_id", req.UserID),
		attribute.String("checkout.sku", req.SKU),
		attribute.Int("checkout.quantity", req.Quantity),
	)

	if err := req.Validate(); err != nil {
		span.RecordError(err)
		span.SetStatus(codes.Error, err.Error())
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}

	discount := calcDiscount(ctx, &req)

	// 调下游 order-service。
	// NewRequestWithContext 很关键：必须带上 ctx，否则 otelhttp 的 Transport
	// 拿不到当前 span，会把这次调用变成一个「孤立的新 trace」。
	upstreamURL := orderServiceURL + "/orders"
	payload, _ := json.Marshal(map[string]any{
		"user_id":  req.UserID,
		"sku":      req.SKU,
		"quantity": req.Quantity,
		"price":    req.Price,
		"discount": discount,
	})

	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, upstreamURL, strings.NewReader(string(payload)))
	if err != nil {
		span.RecordError(err)
		span.SetStatus(codes.Error, "build upstream request failed")
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "internal error"})
		return
	}
	httpReq.Header.Set("Content-Type", "application/json")

	resp, err := httpClient.Do(httpReq)
	if err != nil {
		span.RecordError(err)
		span.SetStatus(codes.Error, "upstream unreachable")
		logger.Error("order-service unreachable", "err", err, "trace_id", traceID(ctx))
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": "order service unavailable"})
		return
	}
	defer resp.Body.Close()

	var order UpstreamOrder
	decErr := json.NewDecoder(resp.Body).Decode(&order)

	if resp.StatusCode >= 400 {
		// 下游报错时，网关不吞掉，原样透传状态码，
		// 这样 Jaeger 里网关这一层的 span 也会标红，一眼能看到错误是从哪跳开始变红的
		msg := "upstream error"
		if decErr == nil && order.Status != "" {
			msg = order.Status
		}
		span.SetStatus(codes.Error, fmt.Sprintf("upstream returned %d", resp.StatusCode))
		span.SetAttributes(attribute.Int("upstream.status_code", resp.StatusCode))
		logger.Warn("upstream error", "status", resp.StatusCode, "trace_id", traceID(ctx))
		writeJSON(w, resp.StatusCode, map[string]string{"error": msg, "trace_id": traceID(ctx)})
		return
	}

	result := CheckoutResponse{
		OrderID:   order.OrderID,
		Status:    order.Status,
		Amount:    order.Amount,
		Discount:  discount,
		TraceID:   traceID(ctx),
		ElapsedMs: time.Since(start).Milliseconds(),
	}

	span.SetAttributes(
		attribute.String("checkout.order_id", order.OrderID),
		attribute.String("checkout.result", order.Status),
	)
	logger.Info("checkout ok",
		"order_id", order.OrderID,
		"amount", order.Amount,
		"elapsed_ms", result.ElapsedMs,
		"trace_id", traceID(ctx),
	)
	writeJSON(w, http.StatusOK, result)
}

// handleProducts 是一个「不调下游」的接口，只产生本服务的 span。
// 有它的好处：Jaeger 里能对比出「只有一层的 trace」和「四层的 trace」长什么样。
func handleProducts(w http.ResponseWriter, r *http.Request) {
	_, span := tracer.Start(r.Context(), "gateway.list_products")
	defer span.End()

	type product struct {
		SKU   string  `json:"sku"`
		Name  string  `json:"name"`
		Price float64 `json:"price"`
	}
	items := []product{
		{"SKU-A100", "机械键盘", 499.00},
		{"SKU-B200", "人体工学椅", 1899.00},
		{"SKU-C300", "显示器支架", 259.00},
	}
	span.SetAttributes(attribute.Int("product.count", len(items)))
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

func handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok", "service": serviceName})
}

// ---------------------------------------------------------------------------

func traceID(ctx context.Context) string {
	sc := trace.SpanContextFromContext(ctx)
	if !sc.IsValid() {
		return ""
	}
	return sc.TraceID().String()
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func main() {
	// 结构化日志 + 每条都带 trace_id。
	// 这就是「trace 与 log 关联」最朴素的实现：
	// 有了 trace_id，才能在 Loki 里捞出这次请求的全部日志。
	logger = slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))

	ctx := context.Background()
	shutdown, err := initTracer(ctx)
	if err != nil {
		logger.Error("init tracer failed", "err", err)
		// 埋点初始化失败不能拖垮业务，降级继续跑（这条决策本身也值得讲）
		logger.Warn("running without tracing")
	} else {
		defer func() {
			sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			_ = shutdown(sctx)
			logger.Info("tracer shut down")
		}()
	}

	mux := http.NewServeMux()
	// otelhttp.NewHandler 会自动：
	//   - 从 traceparent 头里提取上游 context（跨服务串联的关键）
	//   - 为本次请求创建 server span
	//   - 记录 http.request.method / url.path / http.response.status_code
	mux.Handle("/api/checkout", otelhttp.NewHandler(http.HandlerFunc(handleCheckout), "POST /api/checkout"))
	mux.Handle("/api/products", otelhttp.NewHandler(http.HandlerFunc(handleProducts), "GET /api/products"))
	mux.HandleFunc("/healthz", handleHealth)

	srv := &http.Server{
		Addr:              ":8080",
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		logger.Info("api-gateway listening", "addr", ":8080",
			"order_service", orderServiceURL,
			"otel_endpoint", getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "otel-collector.monitoring.svc.cluster.local:4317"))
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("server failed", "err", err)
			os.Exit(1)
		}
	}()

	// 优雅退出：给正在处理的请求 15 秒收尾，避免压测中途重启造成大量 502
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	logger.Info("shutting down")

	sctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(sctx)
}