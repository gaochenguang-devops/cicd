# 启动告警研判服务（前台运行，Ctrl+C 退出）
# 用法：
#   pwsh scripts\50-start.ps1            # 默认 8095
#   pwsh scripts\50-start.ps1 -Port 8096
#   pwsh scripts\50-start.ps1 -Background  # 后台跑，日志写 data/service.log
param(
    [int]$Port = 8095,
    [switch]$Background,
    [switch]$NoFirewall
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
New-Item -ItemType Directory -Force -Path data, logs | Out-Null

# 1) 依赖
python -c "import yaml" 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host '[deps] 安装 PyYAML ...'
    python -m pip install -q -r requirements.txt -i https://pypi.tuna.tsinghua.edu.cn/simple
}

# 2) 防火墙（Alertmanager 在 K8s 里，要从 192.168.200.1 打进来）
if (-not $NoFirewall) {
    $ruleName = "alert-triage $Port"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        try {
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP `
                -LocalPort $Port -Action Allow -Profile Any | Out-Null
            Write-Host "[fw] 已放行入站 TCP $Port"
        } catch {
            Write-Warning "[fw] 规则创建失败（需要管理员）：$($_.Exception.Message)"
            Write-Warning '     可手动执行：New-NetFirewallRule -DisplayName "alert-triage 8095" -Direction Inbound -Protocol TCP -LocalPort 8095 -Action Allow'
        }
    }
}

# 3) 启动
if ($Background) {
    $out = Join-Path $root 'logs\service.log'
    $err = Join-Path $root 'logs\service.err.log'
    $p = Start-Process -FilePath 'python' -ArgumentList 'app.py', '--port', $Port `
        -WorkingDirectory $root -WindowStyle Hidden `
        -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    Write-Host "[run] pid=$($p.Id)  http://0.0.0.0:$Port  日志: $out"
    Write-Host "[run] 停止：Stop-Process -Id $($p.Id)"
} else {
    Write-Host "[run] 前台启动 http://0.0.0.0:$Port（Ctrl+C 退出）"
    python app.py --port $Port
}
