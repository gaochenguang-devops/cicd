#!/usr/bin/env python3
"""
压测脚本 —— 只发 HTTP 请求，不自己埋点。

这是刻意的：真实业务方不会为了让你看 trace 而改代码。
trace 必须由服务端自己产生，压测端只要会发 http 就行。

用法：
  # 集群内（推荐，走 Service 名，没有 NodePort 转发损耗）
  python load.py --url http://api-gateway:8080 --count 300 --concurrency 10

  # 从节点上（走 NodePort）
  python load.py --url http://192.168.200.12:30080 --count 200 --concurrency 8

关键设计：每次请求都换一个随机 user_id。
因为 order-service 有 5 分钟幂等缓存（key = user_id + sku），
如果 user_id 固定，从第二次请求开始全部命中缓存，根本走不到 payment-service，
链路就只剩两层 —— 那样压出来的 trace 是假的。
"""

import argparse
import json
import random
import statistics
import string
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

# 只用真实存在的 SKU，否则会稳定 400，压不出深度链路
VALID_SKUS = ["SKU-A100", "SKU-B200", "SKU-C300"]
# 少量非法 SKU，用来刻意制造 400，让 Jaeger 里有「参数错误」类样本
BAD_SKUS = ["SKU-X999"]


def rand_user_id() -> str:
    """随机用户 ID。长度随机 -> 会命中不同的会员等级（userLevel 按长度算）"""
    n = random.randint(6, 12)
    return "u-" + "".join(random.choices(string.ascii_lowercase + string.digits, k=n))


def one_request(base_url: str) -> dict:
    """发一次下单请求，返回 {code, ms, trace_id, error}"""
    sku = random.choice(BAD_SKUS) if random.random() < 0.03 else random.choice(VALID_SKUS)

    payload = {
        "user_id": rand_user_id(),
        "sku": sku,
        # quantity 跨过不同的折扣档位（1 / 2-4 / 5-9 / 10+），
        # 这样 gateway.calc_discount 这个 span 的属性会有多种取值，便于对比
        "quantity": random.choice([1, 1, 2, 3, 5, 8, 12]),
        "price": round(random.uniform(50, 2000), 2),
    }

    data = json.dumps(payload).encode()
    req = urllib.request.Request(
        base_url.rstrip("/") + "/api/checkout",
        data=data,
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    start = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            body = json.loads(resp.read().decode())
            return {
                "code": resp.status,
                "ms": (time.perf_counter() - start) * 1000,
                "trace_id": body.get("trace_id", ""),
                "error": None,
            }
    except urllib.error.HTTPError as e:
        # 402/409/400 是「业务失败」，服务本身是健康的。
        # 这类响应必须单独统计，否则会被误判成服务不可用
        body = {}
        try:
            body = json.loads(e.read().decode())
        except Exception:
            pass
        return {
            "code": e.code,
            "ms": (time.perf_counter() - start) * 1000,
            "trace_id": body.get("trace_id", ""),
            "error": body.get("error"),
        }
    except Exception as e:
        return {
            "code": 0,
            "ms": (time.perf_counter() - start) * 1000,
            "trace_id": "",
            "error": str(e),
        }


def pct(values, p):
    if not values:
        return 0.0
    k = max(0, min(len(values) - 1, int(round((p / 100.0) * (len(values) - 1)))))
    return sorted(values)[k]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://api-gateway:8080")
    ap.add_argument("--count", type=int, default=200)
    ap.add_argument("--concurrency", type=int, default=8)
    args = ap.parse_args()

    print(f"target={args.url} count={args.count} concurrency={args.concurrency}")
    print("=" * 62)

    results = []
    started = time.time()

    with ThreadPoolExecutor(max_workers=args.concurrency) as pool:
        futures = [pool.submit(one_request, args.url) for _ in range(args.count)]
        done = 0
        for f in futures:
            results.append(f.result())
            done += 1
            if done % max(1, args.count // 10) == 0:
                print(f"  progress {done}/{args.count}")

    elapsed = time.time() - started

    ok = [r for r in results if r["code"] == 200]
    declined = [r for r in results if r["code"] == 402]
    stock = [r for r in results if r["code"] == 409]
    bad = [r for r in results if r["code"] == 400]
    srv_err = [r for r in results if r["code"] >= 500]
    net_err = [r for r in results if r["code"] == 0]

    lat = [r["ms"] for r in ok]

    print("=" * 62)
    print(f"耗时          : {elapsed:.1f}s   QPS≈{len(results)/elapsed:.1f}")
    print(f"总请求        : {len(results)}")
    print(f"200 成功      : {len(ok)}  ({len(ok)/len(results)*100:.1f}%)")
    print(f"402 拒付      : {len(declined)}  ({len(declined)/len(results)*100:.1f}%)")
    print(f"409 库存不足  : {len(stock)}")
    print(f"400 参数错误  : {len(bad)}")
    print(f"5xx 服务错误  : {len(srv_err)}  <-- 必须是 0")
    print(f"网络错误      : {len(net_err)}  <-- 必须是 0")
    if lat:
        print("-" * 62)
        print(f"延迟 P50      : {pct(lat,50):.0f} ms")
        print(f"延迟 P95      : {pct(lat,95):.0f} ms")
        print(f"延迟 P99      : {pct(lat,99):.0f} ms")
        print(f"延迟 max      : {max(lat):.0f} ms")

    # 打印几条 trace_id，方便直接去 Jaeger 里搜
    samples = [r["trace_id"] for r in results if r["trace_id"]]
    if samples:
        print("-" * 62)
        print("样本 trace_id（拿去 Jaeger 搜索框粘贴）:")
        for tid in random.sample(samples, min(5, len(samples))):
            print(f"  {tid}")

    return 0 if (not srv_err and not net_err) else 1


if __name__ == "__main__":
    sys.exit(main())