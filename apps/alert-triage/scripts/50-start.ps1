# 启动告警研判服务（本机 Windows，宿主直跑）
# 用法：pwsh -File scripts\50-start.ps1 [-Port 8095] [-Foreground]
param(
    [int]$Port = 8095,
    [switch]$Foreground
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

Write-Host "[1/4] 检查端口 $Port" -ForegroundColor Cyan
$listeners = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
foreach ($l in $listeners) {
    Write-Host "  -> 停止旧进程 PID=$($l.OwningProcess)"
    Stop-Process -Id $l.OwningProcess -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Seconds 2

Write-Host "[2/4] 依赖自检" -ForegroundColor Cyan
python -c "import fastapi, uvicorn, pydantic_settings, httpx, redis, yaml; print('  deps ok')"
if ($LASTEXITCODE -ne 0) {
    Write-Host "  缺少依赖，请先执行：python -m pip install -r requirements.txt" -ForegroundColor Yellow
    exit 1
}

Write-Host "[3/4] 启动 uvicorn" -ForegroundColor Cyan
if ($Foreground) {
    python -m uvicorn app.main:app --host 0.0.0.0 --port $Port
    exit $LASTEXITCODE
}

New-Item -ItemType Directory -Force -Path logs | Out-Null

# 用 .bat 承载重定向：python 的 stdout/stderr 指向文件句柄（由 cmd 打开），
# 不继承本脚本的输出管道。直接 Start-Process -RedirectStandardOutput 在 PS 5.1 下会让
# 调用方（管道/CI）一直等子进程句柄关闭，表现为"脚本卡住不返回"。
$pyExe = (Get-Command python).Source
$bat = Join-Path $env:TEMP ("triage-run-{0}.bat" -f $Port)
$batLines = @(
    '@echo off',
    ('cd /d "{0}"' -f $root),
    ('"{0}" -m uvicorn app.main:app --host 0.0.0.0 --port {1} >> "{2}" 2>> "{3}"' -f `
        $pyExe, $Port, (Join-Path $root 'logs\stdout.log'), (Join-Path $root 'logs\stderr.log'))
)
Set-Content -Path $bat -Value $batLines -Encoding ASCII
Start-Process -FilePath $bat -WorkingDirectory $root -WindowStyle Hidden | Out-Null

Write-Host "[4/4] 等待就绪" -ForegroundColor Cyan
for ($i = 1; $i -le 30; $i++) {
    Start-Sleep -Seconds 1
    try {
        $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/healthz" -TimeoutSec 3
        Write-Host "  健康检查通过：status=$($h.status) redis=$($h.redis) llm=$($h.llm) skills=$($h.skills) chunks=$($h.knowledge_chunks)" -ForegroundColor Green
        Write-Host "  接口文档：http://127.0.0.1:$Port/docs"
        exit 0
    } catch { }
}
Write-Host "  启动超时，看看 logs\stderr.log：" -ForegroundColor Red
Get-Content "$root\logs\stderr.log" -Tail 20
exit 1
