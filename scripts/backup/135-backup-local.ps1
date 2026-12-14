# ============================================================================
# 135-backup-local.ps1 —— 工作站侧备份（.env 是唯一真值来源，必须单独备）
#
# 服务器上的备份脚本拿不到你 Windows 上的 .env、文档、清单仓库。
# 恢复时没有 .env 就没有任何口令，所以这份必须一起进备份计划。
#
# 用法：
#   pwsh scripts\backup\135-backup-local.ps1
#   pwsh scripts\backup\135-backup-local.ps1 -Out "D:\backup\cicd-local"
#   pwsh scripts\backup\135-backup-local.ps1 -Encrypt        # 有 openssl 时 AES 加密
#
# 产出：<Out>\cicd-local-<时间戳>.tar.gz (+ .sha256, 可选 .enc)
# ============================================================================
param(
    [string]$Out = "$env:USERPROFILE\backup\cicd-local",
    [switch]$Encrypt
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)   # 仓库根
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
New-Item -ItemType Directory -Force -Path $Out | Out-Null

# 要备的东西：凭据 + 文档 + 清单 + 脚本 + 顶层说明
$Items = @('.env', '.env.example', 'docs', 'manifests', 'scripts', 'README.md')
$Exist = @()
foreach ($i in $Items) {
    $p = Join-Path $Root $i
    if (Test-Path $p) { $Exist += $i } else { Write-Host "跳过（不存在）：$i" -ForegroundColor DarkYellow }
}

if ($Exist -notcontains '.env') {
    Write-Host "!! 警告：仓库根没有 .env，这份备份将不含任何口令" -ForegroundColor Yellow
}

$Tar = Join-Path $Out "cicd-local-$Stamp.tar.gz"
Push-Location $Root
try {
    & tar.exe -czf $Tar @Exist
    if ($LASTEXITCODE -ne 0) { throw "tar 打包失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

$Hash = (Get-FileHash -Algorithm SHA256 -Path $Tar).Hash.ToLower()
"$Hash  cicd-local-$Stamp.tar.gz" | Set-Content -Encoding ascii (Join-Path $Out "cicd-local-$Stamp.sha256")

Write-Host ""
Write-Host "✓ 已打包：$Tar" -ForegroundColor Green
Write-Host "  体积：$([math]::Round((Get-Item $Tar).Length/1MB,2)) MB"
Write-Host "  SHA256：$Hash"
Write-Host "  包含：$($Exist -join ', ')"

if ($Encrypt) {
    $ossl = Get-Command openssl -ErrorAction SilentlyContinue
    if ($ossl) {
        $Enc = "$Tar.enc"
        # 口令从环境变量读，不写进脚本、不进历史
        if (-not $env:BACKUP_PASSPHRASE) {
            throw "请先设置环境变量 BACKUP_PASSPHRASE，再执行 -Encrypt"
        }
        & openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -salt `
            -pass "env:BACKUP_PASSPHRASE" -in $Tar -out $Enc
        if ($LASTEXITCODE -eq 0) {
            Remove-Item $Tar -Force
            Write-Host "✓ 已加密：$Enc（解密：openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 -pass env:BACKUP_PASSPHRASE -in xxx.enc -out xxx.tar.gz）" -ForegroundColor Green
        } else {
            throw "openssl 加密失败"
        }
    } else {
        Write-Host "!! 没找到 openssl，保持明文打包。请把该目录放到 BitLocker 加密盘或 7z 加密码。" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "下一步（手动，别省）："
Write-Host "  1) 把 $Out 里的文件复制到移动硬盘/NAS"
Write-Host "  2) 把 .env 里的口令抄进密码管理器（备份包泄露=全平台沦陷）"
Write-Host "  3) 每季度用 tar -tzf 验证一次能解开"