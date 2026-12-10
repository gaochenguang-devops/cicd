import os
import sys
import time

sys.path.insert(0, r"C:\Users\morning\Desktop\cicd\scripts\tools")
from cdp import CDP

BASE = "http://192.168.200.12:30686"
OUT = r"C:\Users\morning\Desktop\cicd\docs\05-组件与测试\images"

TID_OK = "21cdf176b2ba0697a6659d332cfecf64"      # 200 成功，14 span / 3 服务
TID_ERR = "1a3e6c4a4d03916a0a365268665c6847"     # 402 拒付

b = CDP(port=9333)

# ---------------- 1. trace 详情（紧凑视口，去掉大片留白）----------------
b.set_viewport(1600, 760)
b.goto(f"{BASE}/trace/{TID_OK}", wait=9)
if b.wait_for("document.body.innerText.includes('Total Spans')", timeout=25):
    b.shot(os.path.join(OUT, "otel-demo-trace-detail.png"), wait=2.5)
    print("[1] trace-detail OK")
else:
    print("[1] trace-detail FAILED")

# ---------------- 2. span 详情（点开 bank.gateway_call）----------------
b.set_viewport(1600, 1100)
b.goto(f"{BASE}/trace/{TID_OK}", wait=9)
b.wait_for("document.body.innerText.includes('Total Spans')", timeout=25)

r = b.eval("""
(() => {
  const a = [...document.querySelectorAll('a.span-name')]
    .find(e => (e.textContent||'').includes('bank.gateway_call'));
  if (!a) return 'not-found';
  a.scrollIntoView({block: 'center'});
  ['mousedown','mouseup','click'].forEach(t =>
    a.dispatchEvent(new MouseEvent(t, {bubbles: true, cancelable: true, view: window})));
  return 'clicked';
})()
""")
print("[2] click:", r)
time.sleep(2.5)
body = b.eval("document.body.innerText") or ""
has_panel = ("Span Attributes" in body) or ("Attributes" in body and "Process" in body)
print("[2] panel visible:", has_panel)
# 面板在下方，滚到它所在位置再截
b.eval("window.scrollTo(0, document.body.scrollHeight)")
time.sleep(1.5)
b.shot(os.path.join(OUT, "otel-demo-span-detail.png"), wait=1.5)
print("[2] span-detail shot done")

# ---------------- 3. 402 错误 trace 详情 ----------------
b.set_viewport(1600, 800)
b.goto(f"{BASE}/trace/{TID_ERR}", wait=9)
if b.wait_for("document.body.innerText.includes('Total Spans')", timeout=25):
    t = b.eval("document.body.innerText") or ""
    head = t[t.find('Trace Start'):t.find('Trace Start') + 160].replace("\n", " ")
    print("[3] header:", head)
    b.shot(os.path.join(OUT, "otel-demo-trace-error.png"), wait=2.5)
    print("[3] trace-error OK")
else:
    print("[3] trace-error FAILED")

print("\n== files ==")
for f in sorted(os.listdir(OUT)):
    if f.startswith("otel-demo-"):
        print(f"  {f}  {round(os.path.getsize(os.path.join(OUT, f))/1024)} KB")