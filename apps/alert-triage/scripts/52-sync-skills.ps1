# 从 GitHub 同步社区 Skill（SKILL.md 规范）
#
# 默认只「列出远程仓库里有哪些 skill」，不动本地；要装就明确指定：
#   pwsh -File scripts\52-sync-skills.ps1                     # 只列清单
#   pwsh -File scripts\52-sync-skills.ps1 -Only skill-creator # 装指定的（逗号分隔可多个）
#   pwsh -File scripts\52-sync-skills.ps1 -All                # 全装（19 个，体积大，慎用）
#   pwsh -File scripts\52-sync-skills.ps1 -Only pdf -Force -Tags pdf,document
#
# 装完自动调 /api/skills/reload 热加载；服务没起也不影响，下次启动加载。
param(
    [string]$Source = "https://github.com/anthropics/skills",
    [string]$Proxy  = "http://127.0.0.1:7890",
    [string]$Only   = "",
    [switch]$All,
    [switch]$Force,
    [string]$Tags   = ""
)

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Test-Proxy {
    param([string]$Url)
    try {
        $u = [Uri]$Url
        $c = New-Object System.Net.Sockets.TcpClient
        $c.Connect($u.Host, $u.Port); $c.Close(); return $true
    } catch { return $false }
}

if (-not (Test-Proxy $Proxy)) {
    Write-Host "代理 $Proxy 未监听，无法访问 GitHub。" -ForegroundColor Yellow
    Write-Host "离线安装：python scripts\install_skill.py --from-dir <本地skill目录>"
    Write-Host "现有 Skill："
    Get-ChildItem skills -Directory -ErrorAction SilentlyContinue | ForEach-Object { "  - $($_.Name)" }
    exit 0
}

$tmp = Join-Path $root ".tmp\skills-sync"
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

Write-Host "同步源：$Source"
git -c http.proxy=$Proxy -c https.proxy=$Proxy clone --depth 1 --quiet $Source $tmp 2>&1 | ForEach-Object { "  $_" }
if ($LASTEXITCODE -ne 0) {
    Write-Host "克隆失败，保持现有 skills 不变。" -ForegroundColor Yellow
    exit 1
}

$remote = Get-ChildItem $tmp -Recurse -Filter SKILL.md | Where-Object { $_.FullName -notmatch '\\template\\' }
$names = $remote | ForEach-Object { $_.Directory.Name } | Sort-Object -Unique
Write-Host "`n远程可用 $($names.Count) 个 skill：" -ForegroundColor Cyan
$names | ForEach-Object { "  - $_" }

$local = Get-ChildItem skills -Directory -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
Write-Host "`n本地已装：" (($local -join ', '))

if (-not $All -and -not $Only) {
    Write-Host "`n只列清单，未安装。安装示例：" -ForegroundColor Yellow
    Write-Host "  pwsh -File scripts\52-sync-skills.ps1 -Only skill-creator"
    Write-Host "  pwsh -File scripts\52-sync-skills.ps1 -Only pdf,docx -Tags pdf,document"
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    exit 0
}

$wanted = if ($All) { $names } else { $Only.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
$installed = 0
foreach ($n in $wanted) {
    $src = $remote | Where-Object { $_.Directory.Name -eq $n } | Select-Object -First 1
    if (-not $src) { Write-Host "  ! 远程没有：$n" -ForegroundColor Yellow; continue }
    $cli = @("scripts\install_skill.py", "--from-dir", $src.Directory.FullName, "--no-reload")
    if ($Force) { $cli += "--force" }
    if ($Tags)  { $cli += "--tags"; $cli += $Tags }
    python @cli
    if ($LASTEXITCODE -eq 0) { $installed++ }
}

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

try {
    $r = Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:8095/api/skills/reload" -TimeoutSec 15
    Write-Host "`n[reload] 共 $($r.count) 个 skill；新增 $(($r.added -join ', '))" -ForegroundColor Green
} catch {
    Write-Host "`n[reload] 服务未响应，下次启动时加载（$installed 个已就位）" -ForegroundColor Yellow
}
