# 告警研判服务启停（本机 Windows，宿主直跑）
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 start
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 stop
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 restart
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 status
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\50-start.ps1 -Foreground   # 前台调试（Ctrl+C 退出）
# 说明：
#   - 不带参数默认 start（兼容老用法）
#   - stop 按「端口监听者 + 命令行含 uvicorn app.main:app --port <Port>」双重匹配，避免误杀别的 python
#   - 服务是宿主进程，没有 systemd/服务注册，所以 stop 就是杀进程；重启电脑后需要重新 start
param(
    [Parameter(Position = 0)]
    [ValidateSet('start', 'stop', 'restart', 'status')]
    [string]$Action = 'start',

    [int]$Port = 8095,
    [switch]$Foreground
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$bat = Join-Path $env:TEMP ("triage-run-{0}.bat" -f $Port)
$stdout = Join-Path $root 'logs\stdout.log'
$stderr = Join-Path $root 'logs\stderr.log'

function Get-TriagePid {
    <# 找本服务进程：优先端口监听，其次命令行匹配（进程刚起还没监听时也能找到） #>
    $pids = @()
    $listeners = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
    foreach ($l in $listeners) { if ($l.OwningProcess -gt 0) { $pids += $l.OwningProcess } }
    $procs = Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match 'uvicorn' -and $_.CommandLine -match 'app\.main:app' -and $_.CommandLine -match ("--port\s+{0}(\s|$)" -f $Port) }
    foreach ($p in $procs) { $pids += $p.ProcessId }
    return ($pids | Sort-Object -Unique)
}

function Invoke-Stop {
    $targets = Get-TriagePid
    if (-not $targets) {
        Write-Host "  没有运行中的实例（端口 $Port 无监听）" -ForegroundColor Yellow
        if (Test-Path $bat) { Remove-Item $bat -Force -ErrorAction SilentlyContinue }
        return $true
    }
    foreach ($p in $targets) {
        Write-Host "  停止 PID=$p" -ForegroundColor Cyan
        Stop-Process -Id $p -Force -ErrorAction SilentlyContinue
    }
    # 等端口真正释放，最多 10 秒
    for ($i = 1; $i -le 10; $i++) {
        Start-Sleep -Seconds 1
        $left = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
        if (-not $left) {
            if (Test-Path $bat) { Remove-Item $bat -Force -ErrorAction SilentlyContinue }
            Write-Host "  已停止，端口 $Port 已释放" -ForegroundColor Green
            return $true
        }
    }
    Write-Host "  端口 $Port 仍被占用，手动确认：" -ForegroundColor Red
    Get-NetTCPConnection -State Listen -LocalPort $Port | Format-Table -AutoSize | Out-String | Write-Host
    return $false
}

function Invoke-Status {
    $targets = Get-TriagePid
    if (-not $targets) {
        Write-Host "状态：未运行（端口 $Port 无监听）" -ForegroundColor Yellow
        return $false
    }
    Write-Host "状态：运行中 PID=$($targets -join ',') 端口=$Port" -ForegroundColor Green
    try {
        $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/healthz" -TimeoutSec 5
        Write-Host ("  健康：status={0} redis={1} llm={2}({3}) skills={4} chunks={5}" -f `
                $h.status, $h.redis, $h.llm, $h.llm_model, $h.skills, $h.knowledge_chunks)
    } catch {
        Write-Host "  healthz 不通（可能还在初始化，uvicorn 起来后约 20 秒才挂完 RAG 索引）" -ForegroundColor Yellow
    }
    try {
        $s = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/stats" -TimeoutSec 5
        $r = $s.redis; $f = $s.feedback
        Write-Host ("  统计：received={0} suppressed={1} notified={2} llm_called={3} | 反馈 {4} 条，准确率 {5}" -f `
                $r.received, $r.suppressed, $r.notified, $r.llm_called, $f.total, $f.accuracy)
    } catch { }
    if (Test-Path $stdout) {
        $last = Get-Content $stdout -Tail 1 -ErrorAction SilentlyContinue
        if ($last) { Write-Host "  日志尾：$last" }
    }
    return $true
}

function Invoke-Start {
    Write-Host "[1/4] 检查端口 $Port" -ForegroundColor Cyan
    $old = Get-TriagePid
    if ($old) {
        Write-Host "  -> 已有实例 PID=$($old -join ',')，先停掉"
        if (-not (Invoke-Stop)) { return $false }
    } else {
        Write-Host "  端口空闲"
    }
    Start-Sleep -Seconds 1

    Write-Host "[2/4] 依赖自检" -ForegroundColor Cyan
    python -c "import fastapi, uvicorn, pydantic_settings, httpx, redis, yaml; print('  deps ok')"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  缺少依赖，请先执行：python -m pip install -r requirements.txt" -ForegroundColor Yellow
        return $false
    }

    Write-Host "[3/4] 启动 uvicorn" -ForegroundColor Cyan
    if ($Foreground) {
        python -m uvicorn app.main:app --host 0.0.0.0 --port $Port
        return ($LASTEXITCODE -eq 0)
    }

    New-Item -ItemType Directory -Force -Path logs | Out-Null

    # 用 .bat 承载重定向：python 的 stdout/stderr 指向文件句柄（由 cmd 打开），
    # 不继承本脚本的输出管道。直接 Start-Process -RedirectStandardOutput 在 PS 5.1 下会让
    # 调用方（管道/CI）一直等子进程句柄关闭，表现为"脚本卡住不返回"。
    $pyExe = (Get-Command python).Source
    $batLines = @(
        '@echo off',
        ('cd /d "{0}"' -f $root),
        ('"{0}" -m uvicorn app.main:app --host 0.0.0.0 --port {1} >> "{2}" 2>> "{3}"' -f `
            $pyExe, $Port, $stdout, $stderr)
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
            return $true
        } catch { }
    }
    Write-Host "  启动超时，看看 logs\stderr.log：" -ForegroundColor Red
    if (Test-Path $stderr) { Get-Content $stderr -Tail 20 }
    return $false
}

switch ($Action) {
    'start' { if (Invoke-Start) { exit 0 } else { exit 1 } }
    'stop' { if (Invoke-Stop) { exit 0 } else { exit 1 } }
    'restart' {
        Write-Host "== 重启 ==" -ForegroundColor Cyan
        if (-not (Invoke-Stop)) { exit 1 }
        Start-Sleep -Seconds 2
        if (Invoke-Start) { exit 0 } else { exit 1 }
    }
    'status' { if (Invoke-Status) { exit 0 } else { exit 3 } }
}
