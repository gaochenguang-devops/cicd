import os
import sys
import time

sys.path.insert(0, r"C:\Users\morning\Desktop\cicd\scripts\tools")
from cdp import CDP

BASE = "http://192.168.200.12:30686"
OUT = r"C:\Users\morning\Desktop\cicd\docs\05-组件与测试\images"

TID_ERR = "08b237e4aa0b696b4e60f49d49b922ae"   # 402 拒付，12 span

b = CDP(port=9333)

# ---- 1. 402 trace 全景 ----
b.set_viewport(1600, 780)
b.goto(f"{BASE}/trace/{TID_ERR}", wait=9)
b.wait_for("document.body.innerText.includes('Total Spans')", timeout=25)
t = b.eval("document.body.innerText") or ""
i = t.find("Trace Start")
print("[error] header:", t[i:i+140].replace("\n", " "))
b.shot(os.path.join(OUT, "otel-demo-trace-error.png"), wait=2.5)
print("[error] shot done")

# ---- 2. 错误 span 详情（bank.gateway_call 的 decline_reason）----
b.set_viewport(1600, 950)
b.goto(f"{BASE}/trace/{TID_ERR}", wait=9)
b.wait_for("document.body.innerText.includes('Total Spans')", timeout=25)
ok = b.eval("""
(() => {
  const a = [...document.querySelectorAll('a.span-name')]
    .find(e => (e.textContent||'').includes('bank.gateway_call'));
  if (!a) return false;
  a.scrollIntoView({block:'center'});
  ['mousedown','mouseup','click'].forEach(t =>
    a.dispatchEvent(new MouseEvent(t, {bubbles:true, cancelable:true, view:window})));
  return true;
})()
""")
time.sleep(2.5)
b.eval("window.scrollTo(0, document.body.scrollHeight)")
time.sleep(1.2)
body = b.eval("document.body.innerText") or ""
print("[err-span] clicked=", ok, "has decline_reason:", "decline_reason" in body)
b.shot(os.path.join(OUT, "otel-demo-span-error.png"), wait=1.2)
print("[err-span] shot done")

for f in sorted(os.listdir(OUT)):
    if f.startswith("otel-demo-"):
        print(f"  {f}  {round(os.path.getsize(os.path.join(OUT,f))/1024)} KB")