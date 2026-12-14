# ============================================================================
# 440-deploy-gateway.ps1 —— 网关配置发布入口（在工作站执行，服务器上不需要手工操作）
#
# 唯一源文件：gateway/nginx.conf（Git 里只有这一份）
#
# 用法：
#   .\440-deploy-gateway.ps1              # 校验 → 备份 → 发布 → 热重载 → 按 expected-status.tsv 回归（失败自动回滚）
#   .\440-deploy-gateway.ps1 -DryRun      # 只做校验，不写集群
#   .\440-deploy-gateway.ps1 -Drift       # 只对比仓库与集群是否漂移（不一致返回 1）
#   .\440-deploy-gateway.ps1 -Rollback    # 回滚到上一版 gateway-nginx-conf-prev
#
# 为什么不再 kubectl apply + rollout restart：
#   旧流程改一次配置就重启两个 Pod，配置写错等于全站 502/421；
#   新流程 Pod 不重启（reloader 校验通过后 nginx -s reload），回归不通过自动回滚。
#
# 注意：本脚本上传的 nginx.conf 会自动去掉 CRLF —— Windows 换行会让 nginx 报莫名其妙的错。
# ============================================================================
param(
  [switch]$DryRun,
  [switch]$Drift,
  [switch]$Rollback
)

$ErrorActionPreference = 'Stop'
$repo   = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)   # …\cicd
$ssh    = Join-Path $repo 'scripts\tools\ssh_exec.py'
$conf   = Join-Path $repo 'gateway\nginx.conf'
$base   = Join-Path $repo 'gateway\expected-status.tsv'
$apply  = Join-Path $repo 'gateway\apply.sh'
$driftScript  = Join-Path $repo 'gateway\drift-check.sh'

foreach ($f in @($ssh, $conf, $base, $apply, $driftScript)) {
  if (-not (Test-Path $f)) { throw "缺少文件：$f" }
}
$env:PYTHONIOENCODING = 'utf-8'

# 统一的上传清单：三个文件每次都推，脚本里才有得用
$puts = @(
  '--put', "$conf=>/root/gateway/nginx.conf",
  '--put', "$base=>/root/gateway/expected-status.tsv",
  '--put', "$apply=>/root/bk/440.sh",
  '--put', "$driftScript=>/root/bk/drift.sh"
)

function Invoke-Remote([string]$cmd) {
  $all = $puts + $cmd
  # 必须 Out-Host：否则远程输出会被当成函数返回值，退出码变成一长串字符串
  & python $ssh @all | Out-Host
  return $LASTEXITCODE
}

# 每次执行前做 CRLF 归一，避免 Windows 侧编辑器保存成 CRLF
$normalize = 'sed -i "s/\r$//" /root/bk/440.sh /root/bk/drift.sh /root/gateway/nginx.conf /root/gateway/expected-status.tsv; '

if ($Drift) {
  $code = Invoke-Remote ($normalize + 'bash /root/bk/drift.sh /root/gateway/nginx.conf')
  if ($code -eq 0) { Write-Host "仓库与集群一致。" -ForegroundColor Green }
  else             { Write-Host "存在漂移（退出码 $code），见上面差异。" -ForegroundColor Yellow }
  exit $code
}

if ($Rollback) {
  Write-Host "回滚到 gateway-nginx-conf-prev ..." -ForegroundColor Yellow
  $cmd = $normalize + 'kubectl -n gateway get cm gateway-nginx-conf-prev -o jsonpath="{.data.nginx\.conf}" > /root/gateway/prev.nginx.conf && bash /root/bk/440.sh --file /root/gateway/prev.nginx.conf'
  $code = Invoke-Remote $cmd
  if ($code -ne 0) { Write-Host "回滚未通过（退出码 $code），请看上面的输出。" -ForegroundColor Red }
  else             { Write-Host "已回滚。" -ForegroundColor Green }
  exit $code
}

$tail = if ($DryRun) { ' --dry-run' } else { '' }
$code = Invoke-Remote ($normalize + 'bash /root/bk/440.sh' + $tail)

if ($code -eq 0) {
  if ($DryRun) { Write-Host "`n校验通过（dry-run，未改动集群）。" -ForegroundColor Green }
  else         { Write-Host "`n网关配置已生效，回归全部通过。" -ForegroundColor Green }
} else {
  Write-Host "`n发布未通过（退出码 $code）：若已写入集群，脚本已自动回滚到上一版。" -ForegroundColor Red
}
exit $code