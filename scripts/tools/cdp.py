#!/usr/bin/env python3
"""cdp.py —— 极简 Chrome DevTools Protocol 客户端，用于给 Web 界面截图/取 DOM

用途：写文档要"点哪里"的实证截图时，用真实浏览器登录、导航、截图，比 headless
fetch 可靠（fetch 不带 Origin 会被 Rancher 的 CSRF 校验挡成 422，表单提交不会）。

前置：先用 --remote-debugging-port 起一个 Chrome
    & "C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe" `
      --headless=new --remote-debugging-port=9222 `
      --user-data-dir=$env:TEMP\\cdp-profile --window-size=1600,1000 about:blank

用法（在 python 里）：
    from cdp import CDP
    b = CDP()
    b.goto("https://rancher.corp.local/")
    b.shot("login.png")
"""
import base64
import json
import time
import urllib.request

import websocket


class CDP:
    def __init__(self, port=9222, ws_timeout=120):
        for _ in range(20):
            try:
                tabs = json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/json", timeout=2))
                break
            except Exception:
                time.sleep(0.5)
        else:
            raise RuntimeError(f"连不上 127.0.0.1:{port}，先确认 Chrome 起了 --remote-debugging-port")
        pages = [t for t in tabs if t.get("type") == "page"]
        if not pages:
            raise RuntimeError("没有可用的 page target")
        self.ws = websocket.create_connection(pages[0]["webSocketDebuggerUrl"], timeout=ws_timeout)
        self.mid = 0

    def send(self, method, **params):
        self.mid += 1
        self.ws.send(json.dumps({"id": self.mid, "method": method, "params": params}))
        while True:
            msg = json.loads(self.ws.recv())
            if msg.get("id") == self.mid:
                if "error" in msg:
                    raise RuntimeError(f"{method}: {msg['error']}")
                return msg.get("result", {})

    def goto(self, url, wait=4.0):
        self.send("Page.enable")
        self.send("Runtime.enable")
        self.send("Page.navigate", url=url)
        time.sleep(wait)

    def eval(self, js):
        r = self.send("Runtime.evaluate", expression=js, returnByValue=True, awaitPromise=True)
        res = r.get("result", {})
        if res.get("subtype") == "error":
            raise RuntimeError(res.get("description"))
        return res.get("value")

    def wait_for(self, js, timeout=30, interval=0.5):
        end = time.time() + timeout
        while time.time() < end:
            try:
                if self.eval(js):
                    return True
            except Exception:
                pass
            time.sleep(interval)
        return False

    def shot(self, path, full=False, wait=1.0):
        time.sleep(wait)
        params = {"format": "png"}
        if full:
            params["captureBeyondViewport"] = True
        r = self.send("Page.captureScreenshot", **params)
        with open(path, "wb") as f:
            f.write(base64.b64decode(r["data"]))
        return path

    def set_viewport(self, w=1600, h=1000):
        self.send("Emulation.setDeviceMetricsOverride", width=w, height=h,
                  deviceScaleFactor=1, mobile=False)

    def text(self):
        return self.eval("document.body.innerText")