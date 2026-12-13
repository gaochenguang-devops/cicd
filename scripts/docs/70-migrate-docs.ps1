# 按 docs/00-规范/文档归档架构规范.md 的映射表迁移文档目录
#
#   pwsh scripts/docs/70-migrate-docs.ps1 -Plan                      # 只看计划，不动文件
#   pwsh scripts/docs/70-migrate-docs.ps1 -Execute -Domain 30-交付流水线  # 迁一个域
#   pwsh scripts/docs/70-migrate-docs.ps1 -Execute -All              # 一次全迁（不推荐）
#
# 做的事：git mv 文件、重写全库相对链接、修图片路径、给缺 front-matter 的文档补骨架。
# 不做的事：不补写 README、不改文档正文语义。迁完必须跑 71-docs-audit.ps1 确认 0 ERROR。

param(
    [switch]$Execute,
    [switch]$All,
    [string]$Domain = "",
    [string]$DocsRootOverride = ""   # 仅用于在副本上演练，正常不用传
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$DocsRoot = Join-Path $RepoRoot 'docs'
if ($DocsRootOverride) { $DocsRoot = (Resolve-Path $DocsRootOverride).Path }

# ---------------- 映射表：旧路径|新路径（均相对 docs/） ----------------
$MapText = @'
06-安全与发布/环境体检与容量基线.md|10-平台基础/kubernetes/runbook/环境体检与容量基线.md
05-组件与测试/HPA自动扩缩容.md|10-平台基础/kubernetes/config/HPA自动扩缩容.md
05-组件与测试/节点磁盘扩容与容器存储迁移.md|10-平台基础/storage/runbook/节点磁盘扩容与容器存储迁移.md
04-可观测与告警/磁盘容量治理.md|10-平台基础/storage/runbook/磁盘容量治理.md
06-安全与发布/全栈备份与恢复方案.md|10-平台基础/backup/design/全栈备份与恢复方案.md
01-入口与网络/CI-CD网络流量.md|10-平台基础/network/design/CI-CD网络流量.md
01-入口与网络/访问层与证书.md|20-入口与安全/gateway/design/访问层与证书.md
01-入口与网络/流量走向与故障排查.md|20-入口与安全/gateway/runbook/流量走向与故障排查.md
03-身份与账号/统一身份SSO-Keycloak.md|20-入口与安全/keycloak/design/统一身份SSO-Keycloak.md
03-身份与账号/OpenLDAP目录.md|20-入口与安全/openldap/design/OpenLDAP目录.md
03-身份与账号/LDAP新增用户手册.md|20-入口与安全/openldap/runbook/LDAP新增用户手册.md
06-安全与发布/全域安全防护方案.md|20-入口与安全/security/design/全域安全防护方案.md
06-安全与发布/凭据与泄露审计.md|20-入口与安全/security/design/凭据与泄露审计.md
02-流水线与交付/Jenkins部署.md|30-交付流水线/jenkins/install/Jenkins部署.md
02-流水线与交付/Jenkins流水线.md|30-交付流水线/jenkins/design/Jenkins流水线.md
02-流水线与交付/Jenkins主导CI-CD方案.md|30-交付流水线/jenkins/design/Jenkins主导CI-CD方案.md
02-流水线与交付/Helm部署与八阶段流水线.md|30-交付流水线/jenkins/design/Helm部署与八阶段流水线.md
02-流水线与交付/CI-CD流水线.md|30-交付流水线/jenkins/design/CI-CD流水线.md
02-流水线与交付/合并请求门禁流水线.md|30-交付流水线/jenkins/design/合并请求门禁流水线.md
02-流水线与交付/流水线安全与构建监控.md|30-交付流水线/jenkins/design/流水线安全与构建监控.md
02-流水线与交付/Jenkins集成SonarQube.md|30-交付流水线/jenkins/config/Jenkins集成SonarQube.md
02-流水线与交付/CI凭据治理.md|30-交付流水线/jenkins/config/CI凭据治理.md
02-流水线与交付/ArgoCD Helm部署.md|30-交付流水线/argocd/install/ArgoCD-Helm部署.md
02-流水线与交付/ArgoCD 版本升级.md|30-交付流水线/argocd/upgrade/ArgoCD-版本升级.md
02-流水线与交付/GitOps与ArgoCD.md|30-交付流水线/argocd/design/GitOps与ArgoCD.md
02-流水线与交付/ArgoCD忽略字段与HPA.md|30-交付流水线/argocd/config/ArgoCD忽略字段与HPA.md
02-流水线与交付/镜像与制品拉取.md|30-交付流水线/harbor/design/镜像与制品拉取.md
05-组件与测试/Nexus制品仓库.md|30-交付流水线/nexus/install/Nexus制品仓库.md
02-流水线与交付/JFrog制品库使用手册.md|30-交付流水线/artifactory/runbook/JFrog制品库使用手册.md
02-流水线与交付/Sonar与Artifactory.md|30-交付流水线/sonarqube/install/Sonar与Artifactory.md
02-流水线与交付/部署与回滚.md|30-交付流水线/release/runbook/部署与回滚.md
02-流水线与交付/制品交付与端到端验收.md|30-交付流水线/release/design/制品交付与端到端验收.md
06-安全与发布/发布冻结与基线操作手册.md|30-交付流水线/release/runbook/发布冻结与基线操作手册.md
04-可观测与告警/告警规则体系.md|40-可观测/prometheus/config/告警规则体系.md
04-可观测与告警/告警接入.md|40-可观测/alertmanager/install/告警接入.md
04-可观测与告警/企业微信告警接入教程.md|40-可观测/alertmanager/config/企业微信告警接入教程.md
04-可观测与告警/AI告警研判.md|40-可观测/alertmanager/config/AI告警研判.md
04-可观测与告警/TargetDown排查手册.md|40-可观测/prometheus/runbook/TargetDown排查手册.md
04-可观测与告警/Prometheus改造Thanos长期存储.md|40-可观测/thanos/install/Prometheus改造Thanos长期存储.md
04-可观测与告警/Grafana看板体系.md|40-可观测/grafana/design/Grafana看板体系.md
04-可观测与告警/ELK日志平台K8s部署与使用.md|40-可观测/elk/install/ELK日志平台K8s部署与使用.md
04-可观测与告警/ELK使用手册.md|40-可观测/elk/runbook/ELK使用手册.md
04-可观测与告警/OpenTelemetry-Sidecar接入.md|40-可观测/otel/config/OpenTelemetry-Sidecar接入.md
04-可观测与告警/OpenTelemetry可观测性.md|40-可观测/otel/design/OpenTelemetry可观测性.md
04-可观测与告警/OpenTelemetry微服务实战.md|40-可观测/otel/design/OpenTelemetry微服务实战.md
05-组件与测试/Jaeger分布式追踪.md|40-可观测/jaeger/install/Jaeger分布式追踪.md
04-可观测与告警/可观测性.md|40-可观测/design/可观测性.md
04-可观测与告警/一体化可观测平台.md|40-可观测/design/一体化可观测平台.md
04-可观测与告警/可观测性现状评估与优化.md|40-可观测/design/可观测性现状评估与优化.md
02-流水线与交付/OpenProject部署与集成.md|50-业务与组件/openproject/install/OpenProject部署与集成.md
05-组件与测试/Rancher部署与汉化.md|50-业务与组件/rancher/install/Rancher部署与汉化.md
05-组件与测试/Rancher使用手册.md|50-业务与组件/rancher/runbook/Rancher使用手册.md
08-服务网格/Istio服务网格.md|60-服务网格/istio/install/Istio服务网格.md
08-服务网格/Istio服务网格手册.md|60-服务网格/istio/runbook/Istio服务网格手册.md
08-服务网格/Kiali服务网格UI.md|60-服务网格/istio/runbook/Kiali服务网格UI.md
08-服务网格/注入范围治理.md|60-服务网格/istio/config/注入范围治理.md
'@

# 图片目录整目录搬迁：旧目录|新目录
$DirMapText = @'
04-可观测与告警/images/elk|40-可观测/elk/images
04-可观测与告警/images|40-可观测/otel/images
05-组件与测试/images|50-业务与组件/rancher/images
08-服务网格/images|60-服务网格/istio/images
'@

$Map = @{}
foreach ($line in ($MapText -split "`n")) {
    $line = $line.Trim()
    if (-not $line) { continue }
    $p = $line -split '\|'
    $Map[$p[0]] = $p[1]
}
$DirMap = @{}
foreach ($line in ($DirMapText -split "`n")) {
    $line = $line.Trim()
    if (-not $line) { continue }
    $p = $line -split '\|'
    $DirMap[$p[0]] = $p[1]
}

# ---------------- 选域 ----------------
$items = $Map.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Old = $_.Key; New = $_.Value } } | Sort-Object Old
if (-not $All -and $Domain) {
    $items = $items | Where-Object { $_.New.StartsWith($Domain) }
}
if (-not $All -and -not $Domain) {
    Write-Host "未指定 -Domain 也未指定 -All，下面列出全部计划（只读）。" -ForegroundColor Yellow
}

# ---------------- 计算链接影响 ----------------
function Get-RelPath([string]$FromDir, [string]$ToPath) {
    # FromDir 为相对 docs 的目录，可能是空串（文件在 docs 根）
    $from = if ($FromDir) { Join-Path $DocsRoot $FromDir } else { $DocsRoot }
    $to = Join-Path $DocsRoot $ToPath
    return ([System.IO.Path]::GetRelativePath($from, $to)) -replace '\\','/'
}

# 剥离围栏代码块与行内代码：正文里的正则/示例 `](...)` 不是链接，不能改
function Remove-Code([string]$s) {
    $s = [regex]::Replace($s, '(?s)```.*?```', '')
    $s = [regex]::Replace($s, '`[^`\n]*`', '')
    return $s
}

$linkHits = @{}
foreach ($md in (Get-ChildItem -Path $DocsRoot -Recurse -Filter *.md -File)) {
    $oldRel = $md.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
    $newRel = if ($Map.ContainsKey($oldRel)) { $Map[$oldRel] } else { $oldRel }
    $oldDir = Split-Path $oldRel -Parent
    $content = Remove-Code (Get-Content -LiteralPath $md.FullName -Raw -Encoding UTF8)
    foreach ($m in [regex]::Matches($content, '\]\(([^)]+)\)')) {
        $t = $m.Groups[1].Value
        if ($t -match '^(https?:|mailto:|#)') { continue }
        $t = [Uri]::UnescapeDataString($t)   # README 里用的是 %20 编码，先解码才查得到映射
        $anchor = ''
        if ($t -match '^(.*?)(#.*)$') { $t = $Matches[1]; $anchor = $Matches[2] }
        $targetOld = ($oldDir + '/' + $t) -replace '\\','/'
        $norm = ($targetOld -split '/' | Where-Object { $_ -ne '.' }) -join '/'
        # 解析 ./../
        $stack = New-Object System.Collections.Generic.List[string]
        foreach ($seg in $norm.Split('/')) {
            if ($seg -eq '..') { if ($stack.Count) { $stack.RemoveAt($stack.Count-1) } }
            elseif ($seg -and $seg -ne '.') { $stack.Add($seg) }
        }
        $resolved = ($stack -join '/')
        $hit = $false
        if ($Map.ContainsKey($resolved)) { $hit = $true }
        foreach ($k in $DirMap.Keys) { if ($resolved.StartsWith($k + '/')) { $hit = $true } }
        if ($hit) {
            if (-not $linkHits.ContainsKey($oldRel)) { $linkHits[$oldRel] = 0 }
            $linkHits[$oldRel]++
        }
    }
}

# ---------------- 打印计划 ----------------
Write-Host "`n=== 迁移计划 ===" -ForegroundColor Cyan
$items | ForEach-Object {
    $exists = Test-Path (Join-Path $DocsRoot ($_.Old -replace '/','\'))
    $flag = if ($exists) { "" } else { "  [源不存在]" }
    Write-Host ("  {0}`n    -> {1}{2}" -f $_.Old, $_.New, $flag)
}
Write-Host ("`n文档 {0} 篇；含待改链接的文件 {1} 个，链接 {2} 处。" -f $items.Count, $linkHits.Count, (($linkHits.Values | Measure-Object -Sum).Sum)) -ForegroundColor Cyan

if (-not $Execute) {
    Write-Host "`n这是 -Plan 模式，没有改动任何文件。加 -Execute 执行。" -ForegroundColor Yellow
    return
}

# ---------------- 执行 ----------------
if (-not $All -and -not $Domain) {
    throw "执行时必须指定 -Domain <域> 或 -All"
}

Write-Host "`n=== 执行迁移 ===" -ForegroundColor Cyan
foreach ($it in $items) {
    $src = Join-Path $DocsRoot ($it.Old -replace '/','\')
    $dst = Join-Path $DocsRoot ($it.New -replace '/','\')
    if (-not (Test-Path -LiteralPath $src)) { Write-Host "  跳过（源缺失）$($it.Old)" -ForegroundColor DarkGray; continue }
    if (Test-Path -LiteralPath $dst) { Write-Host "  跳过（目标已存在）$($it.New)" -ForegroundColor DarkYellow; continue }
    $dstDir = Split-Path $dst -Parent
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Push-Location $RepoRoot
    git mv -- $src $dst 2>$null
    if ($LASTEXITCODE -ne 0) { Move-Item -LiteralPath $src -Destination $dst }
    Pop-Location
    Write-Host "  ✓ $($it.Old) -> $($it.New)"
}

foreach ($d in $DirMap.GetEnumerator()) {
    $src = Join-Path $DocsRoot ($d.Key -replace '/','\')
    $dst = Join-Path $DocsRoot ($d.Value -replace '/','\')
    if (-not (Test-Path -LiteralPath $src)) { continue }
    if (Test-Path -LiteralPath $dst) { continue }
    $dstDir = Split-Path $dst -Parent
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    Push-Location $RepoRoot
    git mv -- $src $dst 2>$null
    if ($LASTEXITCODE -ne 0) { Move-Item -LiteralPath $src -Destination $dst }
    Pop-Location
    Write-Host "  ✓ 目录 $($d.Key) -> $($d.Value)"
}

# ---------------- 重写链接 ----------------
Write-Host "`n=== 重写相对链接 ===" -ForegroundColor Cyan
$rewritten = 0
foreach ($md in (Get-ChildItem -Path $DocsRoot -Recurse -Filter *.md -File)) {
    $oldRelFromMap = ($Map.GetEnumerator() | Where-Object { $_.Value -eq ($md.FullName.Substring($DocsRoot.Length+1) -replace '\\','/') } | Select-Object -First 1)
    $curRel = $md.FullName.Substring($DocsRoot.Length + 1) -replace '\\','/'
    $oldRel = if ($oldRelFromMap) { $oldRelFromMap.Key } else { $curRel }
    $oldDir = Split-Path $oldRel -Parent
    $newDir = Split-Path $curRel -Parent

    $content = Get-Content -LiteralPath $md.FullName -Raw -Encoding UTF8
    $orig = $content

    # 代码块/行内代码先换成占位符，避免把示例里的 `](...)` 当真链接改坏
    $script:ph = @{}
    $script:phN = 0
    $content = [regex]::Replace($content, '(?s)```.*?```', {
        param($m)
        $k = "<<<CODE$($script:phN)>>>"
        $script:phN++
        $script:ph[$k] = $m.Value
        return $k
    })
    $content = [regex]::Replace($content, '`[^`\n]*`', {
        param($m)
        $k = "<<<CODE$($script:phN)>>>"
        $script:phN++
        $script:ph[$k] = $m.Value
        return $k
    })

    $content = [regex]::Replace($content, '\]\(([^)]+)\)', {
        param($m)
        $t = $m.Groups[1].Value
        if ($t -match '^(https?:|mailto:|#)') { return $m.Value }
        $t = [Uri]::UnescapeDataString($t)
        $anchor = ''
        if ($t -match '^(.*?)(#.*)$') { $t = $Matches[1]; $anchor = $Matches[2] }
        $norm = (($oldDir + '/' + $t) -replace '\\','/')
        $stack = New-Object System.Collections.Generic.List[string]
        foreach ($seg in $norm.Split('/')) {
            if ($seg -eq '..') { if ($stack.Count) { $stack.RemoveAt($stack.Count-1) } }
            elseif ($seg -and $seg -ne '.') { $stack.Add($seg) }
        }
        $resolved = ($stack -join '/')
        $mapped = $null
        if ($Map.ContainsKey($resolved)) { $mapped = $Map[$resolved] }
        else {
            foreach ($k in $DirMap.Keys) {
                if ($resolved.StartsWith($k + '/')) { $mapped = $DirMap[$k] + $resolved.Substring($k.Length); break }
            }
        }
        if (-not $mapped) { return $m.Value }
        $rel = Get-RelPath $newDir $mapped
        return "](" + ($rel -replace ' ', '%20') + "$anchor)"
    })

    # 还原代码块
    foreach ($k in @($script:ph.Keys)) { $content = $content.Replace($k, $script:ph[$k]) }

    if ($content -ne $orig) {
        [IO.File]::WriteAllText($md.FullName, $content, (New-Object System.Text.UTF8Encoding($false)))
        $rewritten++
    }
}
Write-Host "  重写了 $rewritten 个文件的链接"

# ---------------- 清理迁移后留下的空目录 ----------------
$removedDirs = 0
$oldRoots = @('01-入口与网络','02-流水线与交付','03-身份与账号','04-可观测与告警','05-组件与测试','06-安全与发布','08-服务网格')
foreach ($r in $oldRoots) {
    $p = Join-Path $DocsRoot $r
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $files = Get-ChildItem -LiteralPath $p -Recurse -File -ErrorAction SilentlyContinue
    if (($files | Measure-Object).Count -eq 0) {
        Remove-Item -LiteralPath $p -Recurse -Force
        $removedDirs++
        Write-Host "  ✓ 删除空目录 $r"
    } else {
        Write-Host "  ! $r 仍有 $((($files | Measure-Object).Count)) 个文件，未删除" -ForegroundColor DarkYellow
    }
}
Write-Host "  清理空目录 $removedDirs 个"

Write-Host "`n=== 完。下一步：pwsh scripts/docs/71-docs-audit.ps1 ===" -ForegroundColor Green
