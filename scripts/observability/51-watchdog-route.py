#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
把 Watchdog 心跳改成「钉钉 + 企业微信」双发。

原因：企业微信的 WECHAT_WEBHOOK_URL 还没配（bridge 会降级成只打日志），
如果心跳只走企业微信，等于"看起来有心跳、其实没人收到"。
钉钉是当前唯一真正能送达人的通道，心跳必须先走它。

  python3 51-watchdog-route.py          # 应用
  python3 51-watchdog-route.py verify   # 只看现状

!! 历史脚本，已执行过，**不要再跑**：2026-12-14 起企业微信通道（wechat-bridge /
   wechat-ops 子路由 / receiver）已整体删除，本脚本的 OPT/B 步骤会把 wechat-ops
   路由又写回去，导致 Alertmanager 找不到 receiver 而拒绝加载配置。
   现行配置以 manifests/monitoring/40-alertmanager.yaml 为准。
"""
import json
import subprocess
import sys
import time

NS = "monitoring"

OLD = """    # 心跳单独走企业微信：它常 firing，混进业务群会淹没真告警
    - matchers: ['alertname="Watchdog"']
      receiver: wechat-ops
      group_wait: 5s
      group_interval: 5m
      repeat_interval: 1h
"""

NEW = """    # 心跳：每小时一条，唯一目的就是证明链路活着。
    # 钉钉是当前唯一真正能送达人的通道，所以心跳必须走它；
    # 企业微信填好 WECHAT_WEBHOOK_URL 后，第二条路由会自动双发。
    - matchers: ['alertname="Watchdog"']
      receiver: dingtalk-ops
      group_wait: 5s
      group_interval: 5m
      repeat_interval: 1h
      continue: true
    - matchers: ['alertname="Watchdog"']
      receiver: wechat-ops
      group_wait: 5s
      group_interval: 5m
      repeat_interval: 1h
"""


def run(args, check=True):
    p = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and p.returncode != 0:
        print(p.stdout + p.stderr)
        raise SystemExit("FAILED: " + " ".join(args))
    return p.stdout


def cm_data(name):
    return json.loads(run(["kubectl", "-n", NS, "get", "cm", name, "-o", "json"]))["data"]


def apply():
    am = cm_data("alertmanager-config")["alertmanager.yml"]
    if "receiver: dingtalk-ops\n      group_wait: 5s" in am:
        print("心跳已走钉钉，跳过")
    else:
        if OLD not in am:
            raise SystemExit("锚点不匹配，人工确认")
        run(["kubectl", "-n", NS, "patch", "cm", "alertmanager-config", "--type", "merge",
             "-p", json.dumps({"data": {"alertmanager.yml": am.replace(OLD, NEW)}})])
        print("CM 已更新")
    # 等 kubelet 把新 CM 同步进 Pod（约 60s），再 reload；顺序反了会读到旧文件
    time.sleep(65)
    run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9093/-/reload"], check=False)
    time.sleep(8)
    st = run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
              "wget", "-qO-", "http://localhost:9093/api/v2/status"], check=False)
    print("配置已生效：%s" % ("是" if st.count("Watchdog") >= 2 else "否"))


def verify():
    st = run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
              "wget", "-qO-", "http://localhost:9093/api/v2/status"], check=False)
    print("status 里 Watchdog 出现次数：", st.count("Watchdog"))
    q = ("sum by (integration) (rate(alertmanager_notifications_total[15m]))")
    out = run(["kubectl", "-n", NS, "exec", "-c", "prometheus", "deploy/prometheus", "--",
               "wget", "-qO-", "http://localhost:9090/api/v1/query?query=" + q])
    print("近 15 分钟各通道发送速率：")
    print(out[:400])
    print("企微桥日志：")
    print(run(["kubectl", "-n", NS, "logs", "deploy/wechat-bridge", "--tail=5"], check=False))
    print("钉钉桥日志：")
    print(run(["kubectl", "-n", NS, "logs", "deploy/dingtalk-bridge", "--tail=5"], check=False))


if __name__ == "__main__":
    (verify if len(sys.argv) > 1 and sys.argv[1] == "verify" else apply)()