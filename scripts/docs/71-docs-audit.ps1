# 文档规范审计（只读，不改文件）
#
#   pwsh scripts/docs/71-docs-audit.ps1            # 全量
#   pwsh scripts/docs/71-docs-audit.ps1 -Brief     # 只看统计
#
# 退出码：0 无 ERROR，1 有 ERROR（用于阻断合并）
# 判据见 docs/00-规范/文档归档架构规范.md §7.4

param(
    [switch]$Brief,
    [string]$DocsRootOverride = ""   # 仅用于在副本上演练，正常不用传
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$DocsRoot = Join-Path $RepoRoot 'docs'
if ($DocsRootOverride) { $DocsRoot = (Resolve-Path $DocsRootOverride).Path }

$script:Err = 0
$script:Warn = 0
function E([string]$m) { $script:Err++;  Write-Host "  ERROR $m" -ForegroundColor Red }
function W([string]$m) { $script:Warn++; Write-Host "  WARN  $m" -ForegroundColor Yellow }
function S([string]$m) { if (-not $Brief) { Write-Host "`n== $m ==" -ForegroundColor Cyan } }

# 类型语义名（front-matter 的 type 值）与目录名（带两位序号前缀）
$Types = @('guide','install','usage','upgrade','rollback','runbook','config','design','interop','ops')
$TypeDirMap = [ordered]@{
    '01-说明'='guide'; '02-安装'='install'; '03-使用'='usage'; '04-升级'='upgrade'
    '05-回退'='rollback'; '06-排障'='runbook'; '07-配置'='config'; '08-设计'='design'
    '09-对接'='interop'; '10-运维'='ops'
}
$allMd = Get-ChildItem -Path $DocsRoot -Recurse -Filter *.md -File
$rel = { param($f) $f.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/' }

function Get-FrontMatter([string]$path) {
    $lines = Get-Content -LiteralPath $path -TotalCount 40 -Encoding UTF8
    if (-not $lines -or $lines[0].Trim() -ne '---') { return $null }
    $end = -1
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq '---') { $end = $i; break } }
    if ($end -lt 0) { return $null }
    $h = @{}
    for ($i = 1; $i -lt $end; $i++) {
        if ($lines[$i] -match '^([A-Za-z_]+)\s*:\s*(.*)$') {
            $h[$Matches[1]] = $Matches[2].Trim()
        }
    }
    return $h
}

# ---------- 1 front-matter ----------
S "1 front-matter 完整性"
$noFm = @()
foreach ($f in $allMd) {
    $r = & $rel $f
    if ($r -like '00-规范/*') { continue }
    if ($r -like '*/11-脚本/README.md') { continue }  # 脚本清单不是文档，不做 front-matter 校验
    $fm = Get-FrontMatter $f.FullName
    if (-not $fm) { $noFm += $r; continue }
    foreach ($k in 'service','type','status','updated') {
        if (-not $fm.ContainsKey($k) -or -not $fm[$k]) { E "$r 缺字段 $k" }
    }
    if ($fm.ContainsKey('type') -and $fm['type'] -and $Types -notcontains $fm['type']) {
        E "$r type=$($fm['type']) 不在 $($Types -join '|')"
    }
}
if ($noFm.Count) {
    $script:Warn += $noFm.Count
    Write-Host "  WARN  $($noFm.Count) 篇缺 front-matter（迁移期允许，迁完必修）：" -ForegroundColor Yellow
    $noFm | Select-Object -First 8 | ForEach-Object { Write-Host "        $_" -ForegroundColor DarkGray }
    if ($noFm.Count -gt 8) { Write-Host "        … 另 $($noFm.Count - 8) 篇" -ForegroundColor DarkGray }
}

# ---------- 2 status 与目录一致性 ----------
S "2 status 与位置一致性"
foreach ($f in $allMd) {
    $r = & $rel $f
    if ($r -like '00-规范/*') { continue }
    $fm = Get-FrontMatter $f.FullName
    if (-not $fm) { continue }
    $inArchive = $r.StartsWith('90-归档/')
    if ($fm['status'] -eq 'obsolete' -and -not $inArchive) { E "$r status=obsolete 但不在 90-归档/" }
    if ($inArchive -and $fm['status'] -ne 'obsolete') { E "$r 在 90-归档/ 但 status=$($fm['status'])" }
    if ($fm['status'] -eq 'obsolete' -and $inArchive -and -not $fm.ContainsKey('superseded-by') -and -not $fm.ContainsKey('reason')) {
        W "$r 已归档但没写 superseded-by 或 reason"
    }
}

# ---------- 3 类型目录合规 ----------
S "3 类型目录合规"
foreach ($f in $allMd) {
    $r = & $rel $f
    if ($r -like '00-规范/*' -or $r -like '90-归档/*') { continue }
    if ($r -eq 'README.md') { continue }
    $segs = $r.Split('/')
    if ($segs.Count -lt 3) { W "$r 不在 <域>/<服务>/<类型>/ 结构里"; continue }
    if ($f.Name -eq 'README.md') { continue }  # <域>/<产品>/README.md 是产品入口，只有三段
    $typeSeg = $segs[2]
    if (-not $TypeDirMap.Contains($typeSeg)) { W "$r 第 3 层是 '$typeSeg'，不是合法类型目录（须为 01-说明~09-对接、10-运维、11-脚本）" }
    else {
        $fm = Get-FrontMatter $f.FullName
        $want = $TypeDirMap[$typeSeg]
        if ($fm -and $fm['type'] -and $fm['type'] -ne $want) {
            E "$r 所在目录 type=$want，但 front-matter type=$($fm['type'])"
        }
    }
    if ($segs.Count -gt 4) { W "$r 超过四层（允许的例外只有 middleware/<组件>）" }
}

# ---------- 3b 脚本目录清单 ----------
S "3b 11-脚本 目录清单"
$scriptDirs = Get-ChildItem -Path $DocsRoot -Recurse -Directory | Where-Object { $_.Name -eq '11-脚本' }
foreach ($d in $scriptDirs) {
    $dRel = $d.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
    if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'README.md'))) { W "$dRel 缺脚本清单 README.md" }
    $files = Get-ChildItem -LiteralPath $d.FullName -File | Where-Object { $_.Name -ne 'README.md' }
    if ($files.Count -eq 0) { W "$dRel 目录为空（只有 README）" }
}

# ---------- 4 服务 README ----------
S "4 服务目录 README"
$serviceDirs = Get-ChildItem -Path $DocsRoot -Directory |
    Where-Object { $_.Name -match '^\d{2}-' -and $_.Name -notin @('00-规范','90-归档') } |
    ForEach-Object { Get-ChildItem -Path $_.FullName -Directory }
foreach ($d in $serviceDirs) {
    $has = Get-ChildItem -Path $d.FullName -Recurse -Filter *.md -File | Where-Object { $_.Name -eq 'README.md' }
    if (-not $has) {
        $dRel = $d.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
        $script:Warn++
        Write-Host "  WARN  $dRel 缺 README.md（服务无入口）" -ForegroundColor Yellow
    }
}

# ---------- 5 install/rollback 缺口 ----------
S "5 有安装无回退（上线裸奔）"
foreach ($d in $serviceDirs) {
    $hasInstall = Get-ChildItem -Path $d.FullName -Recurse -Directory -Filter '02-安装' -ErrorAction SilentlyContinue
    $hasRollback = Get-ChildItem -Path $d.FullName -Recurse -Directory -Filter '05-回退' -ErrorAction SilentlyContinue
    if ($hasInstall -and -not $hasRollback) {
        $script:Warn++
        Write-Host "  WARN  $(($d.FullName.Substring($DocsRoot.Length + 1)) -replace '\\','/') 有 install 无 rollback" -ForegroundColor Yellow
    }
}

# ---------- 6 死链 ----------
S "6 死链"
# 先剥离围栏代码块与行内代码，否则正文里的正则/示例 `](...)` 会被当成链接
function Remove-Code([string]$s) {
    $s = [regex]::Replace($s, '(?s)```.*?```', '')
    $s = [regex]::Replace($s, '`[^`\n]*`', '')
    return $s
}
$dead = 0
foreach ($f in $allMd) {
    $content = Remove-Code (Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8)
    $baseDir = Split-Path $f.FullName -Parent
    foreach ($m in [regex]::Matches($content, '\]\(([^)]+)\)')) {
        $t = $m.Groups[1].Value
        if ($t -match '^(https?:|mailto:|#)') { continue }
        if ($t -match '^(.*?)#') { $t = $Matches[1] }
        if (-not $t) { continue }
        $t = [Uri]::UnescapeDataString($t)
        $p = Join-Path $baseDir $t
        if (-not (Test-Path -LiteralPath $p)) {
            $dead++
            E "死链 $((& $rel $f)) -> $($m.Groups[1].Value)"
        }
    }
}
if ($dead -eq 0 -and -not $Brief) { Write-Host "  无死链" }

# ---------- 7 过期文档 ----------
S "7 可能过期"
$stale = 0
foreach ($f in $allMd) {
    $fm = Get-FrontMatter $f.FullName
    if (-not $fm -or -not $fm['updated']) { continue }
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParse($fm['updated'], [ref]$d)) { E "$((& $rel $f)) updated=$($fm['updated']) 不是合法日期"; continue }
    if (((Get-Date) - $d).TotalDays -gt 180) {
        $stale++
        W "$((& $rel $f)) 已 $([int]((Get-Date)-$d).TotalDays) 天未更新"
    }
}
if ($stale -eq 0 -and -not $Brief) { Write-Host "  无超期文档" }

# ---------- 8 命名规范 ----------
S "8 命名规范"
foreach ($f in $allMd) {
    $r = & $rel $f
    if ($r -like '00-规范/*') { continue }
    $n = $f.BaseName
    if ($n -match '(最终|副本|新建|（1）|\(1\))') { E "$r 含禁用状态词" }
    if ($n -match '\d{8}') { W "$r 文件名含日期，日期应进 front-matter updated" }
    if ($n -match '\s') { W "$r 文件名含空格" }
    if ($f.Directory.Name -like '*upgrade' -and $n -notmatch '\d+\.\d+') {
        W "$r 在 upgrade/ 下但不带目标版本号"
    }
}

Write-Host ""
Write-Host ("结论：ERROR {0} / WARN {1}（共 {2} 篇文档）" -f $script:Err, $script:Warn, $allMd.Count) -ForegroundColor $(if ($script:Err) { 'Red' } else { 'Green' })
if ($script:Err) { exit 1 }
exit 0
