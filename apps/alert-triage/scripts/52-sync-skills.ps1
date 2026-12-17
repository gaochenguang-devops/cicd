# 从社区同步 Skill 包（SKILL.md 规范）
# 说明：本机出网受限（GitHub 需代理），脚本对失败是幂等的——失败就保留现有 skills/，不影响服务。
# 用法：pwsh -File scripts\52-sync-skills.ps1 [-Source <git仓库或目录>]
param(
    [string]$Source = "",
    [string]$Proxy = "http://127.0.0.1:7890"
)

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$candidates = @(
    "https://github.com/anthropics/skills",
    "https://github.com/anthropics/claude-cookbooks"
)

function Test-Proxy {
    param([string]$Url)
    try {
        $u = [Uri]$Url
        $c = New-Object System.Net.Sockets.TcpClient
        $c.Connect($u.Host, $u.Port)
        $c.Close()
        return $true
    } catch { return $false }
}

if (-not $Source) {
    if (-not (Test-Proxy $Proxy)) {
        Write-Host "代理 $Proxy 未监听，跳过在线同步。" -ForegroundColor Yellow
        Write-Host "现有 Skill（离线可用）："
        Get-ChildItem skills -Directory | ForEach-Object { "  - $($_.Name)" }
        Write-Host "`n手工同步方式：把符合 SKILL.md 规范的目录放进 apps\alert-triage\skills\<name>\ 即可，服务重启后自动加载。"
        exit 0
    }
    $Source = $candidates[0]
}

$tmp = Join-Path $root ".tmp\skills-sync"
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

Write-Host "同步源：$Source"
git -c http.proxy=$Proxy -c https.proxy=$Proxy clone --depth 1 $Source $tmp 2>&1 | ForEach-Object { "  $_" }
if ($LASTEXITCODE -ne 0) {
    Write-Host "克隆失败，保持现有 skills 不变。" -ForegroundColor Yellow
    exit 0
}

$added = 0
Get-ChildItem $tmp -Directory | Where-Object { Test-Path (Join-Path $_.FullName "SKILL.md") } | ForEach-Object {
    $dst = Join-Path $root "skills\$($_.Name)"
    if (Test-Path $dst) { Write-Host "  已存在，跳过：$($_.Name)"; return }
    Copy-Item $_.FullName $dst -Recurse
    Write-Host "  新增：$($_.Name)" -ForegroundColor Green
    $added++
}
Write-Host "`n新增 $added 个 Skill。重启服务后生效：pwsh scripts\50-start.ps1"
