# 一次性工具：给迁移后缺 front-matter 的文档补骨架
#
#   pwsh scripts/docs/72-inject-frontmatter.ps1 -Plan      # 只看会改哪些
#   pwsh scripts/docs/72-inject-frontmatter.ps1 -Execute
#
# 只补「首行不是 ---」的文件，已有序言块的原样保留。
# env / version 无法从内容推断，统一写 all 并在控制台列出，交人工复核。

param([switch]$Execute)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$DocsRoot = Join-Path $RepoRoot 'docs'

$Types = @('install','upgrade','rollback','design','runbook','config')
$Owner = 'Morning'
$today = (Get-Date).ToString('yyyy-MM-dd')

# 域级 design 目录的虚拟服务名（其余一律取路径第 2 段）
$VirtualService = @{ '40-可观测/design' = 'observability' }

$files = Get-ChildItem -Path $DocsRoot -Recurse -Filter *.md -File |
    Where-Object {
        $r = $_.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
        $r -notlike '00-规范/*' -and $r -notlike '90-归档/*' -and $_.Name -ne 'README.md'
    }

$todo = @()
foreach ($f in $files) {
    $first = Get-Content -LiteralPath $f.FullName -TotalCount 1 -Encoding UTF8
    if ($first -and $first.Trim() -eq '---') { continue }

    $rel = $f.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
    $segs = $rel.Split('/')
    if ($segs.Count -lt 4 -and -not ($segs.Count -eq 3 -and $segs[1] -eq 'design')) {
        Write-Host "  跳过（结构异常）$rel" -ForegroundColor DarkYellow
        continue
    }

    $service = $segs[1]
    $dirKey = ($segs[0..1] -join '/')
    if ($VirtualService.ContainsKey($dirKey)) { $service = $VirtualService[$dirKey] }
    $type = if ($segs.Count -eq 3) { 'design' } else { $segs[2] }
    if ($Types -notcontains $type) { $type = 'design' }

    # 标题：取第一个 H1，没有就用文件名
    $title = $f.BaseName
    foreach ($line in (Get-Content -LiteralPath $f.FullName -TotalCount 30 -Encoding UTF8)) {
        if ($line -match '^#\s+(.+)$') { $title = $Matches[1].Trim(); break }
    }
    $title = $title -replace '"','''' -replace ':','：'

    $updated = $f.LastWriteTime.ToString('yyyy-MM-dd')
    $fm = @(
        '---',
        "title: $title",
        "service: $service",
        "type: $type",
        'env: [all]                     # 待复核：适用环境',
        'version: all                   # 待复核：对应组件版本',
        'status: active',
        "owner: $Owner",
        "updated: $updated",
        '---',
        ''
    ) -join "`n"

    $todo += [pscustomobject]@{ File = $f; Rel = $rel; Front = $fm }
}

Write-Host "`n待补 front-matter：$($todo.Count) 篇" -ForegroundColor Cyan
$todo | Group-Object { ($_.Front -split "`n" | Where-Object { $_ -match '^service: ' }) } |
    ForEach-Object { "  {0,2} 篇  {1}" -f $_.Count, $_.Name }

if (-not $Execute) {
    Write-Host "`n这是 -Plan 模式，未改动文件。" -ForegroundColor Yellow
    return
}

$done = 0
foreach ($t in $todo) {
    $body = [IO.File]::ReadAllText($t.File.FullName, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($t.File.FullName, $t.Front + "`n" + $body, (New-Object System.Text.UTF8Encoding($false)))
    $done++
}
Write-Host "`n已补 $done 篇。env/version 统一写成 all，需人工按实际情况复核。" -ForegroundColor Green
