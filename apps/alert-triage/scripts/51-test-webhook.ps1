# 自测：构造 4 条典型告警，走同步研判接口，打印关键结论
# 用法：pwsh scripts\51-test-webhook.ps1 [-Base http://127.0.0.1:8095] [-Token xxx]
param(
    [string]$Base = 'http://127.0.0.1:8095',
    [string]$Token = ''
)

$ErrorActionPreference = 'Stop'
$q = if ($Token) { "?token=$Token" } else { '' }
$now = (Get-Date).ToString('o')

$cases = @(
    @{
        name = 'TargetDown / istio-mesh'
        body = @{
            status = 'firing'
            alerts = @(@{
                status = 'firing'
                labels = @{
                    alertname = 'TargetDown'; severity = 'critical'; job = 'istio-mesh'
                    namespace = 'argocd'; pod = 'argocd-server-xxx'; instance = '10.244.150.40:15020'
                }
                annotations = @{
                    summary = '抓取目标 istio-mesh 掉线'; description = '已连续 2 分钟抓不到该 target。'
                }
                startsAt = $now
            })
        }
    },
    @{
        name = 'NodeDiskRunningFull'
        body = @{
            status = 'firing'
            alerts = @(@{
                status = 'firing'
                labels = @{
                    alertname = 'NodeDiskRunningFull'; severity = 'warning'; instance = 'pxe-boot-test-1:9100'
                    nodename = 'pxe-boot-test-1'; mountpoint = '/'; device = '/dev/mapper/root'
                }
                annotations = @{ summary = '根分区使用率 87%' }
                startsAt = $now
            })
        }
    },
    @{
        name = 'KubePodCrashLooping'
        body = @{
            status = 'firing'
            alerts = @(@{
                status = 'firing'
                labels = @{
                    alertname = 'KubePodCrashLooping'; severity = 'critical'; namespace = 'dev-app'
                    pod = 'maven-demo-7d9f-abc'; instance = '10.103.21.38'
                }
                annotations = @{ summary = 'Pod 反复重启'; description = '5 分钟内重启 6 次' }
                startsAt = $now
            })
        }
    },
    @{
        name = '演练告警（应判噪声）'
        body = @{
            status = 'firing'
            alerts = @(@{
                status = 'firing'
                labels = @{ alertname = 'TestDrillAlert'; severity = 'info'; namespace = 'monitoring' }
                annotations = @{ summary = '这是一条演练测试告警' }
                startsAt = $now
            })
        }
    }
)

foreach ($c in $cases) {
    Write-Host "`n=== $($c.name) ===" -ForegroundColor Cyan
    $json = $c.body | ConvertTo-Json -Depth 8 -Compress
    try {
        $r = Invoke-RestMethod -Uri "$Base/api/triage$q" -Method Post -ContentType 'application/json; charset=utf-8' -Body $json
    } catch {
        Write-Host "请求失败：$($_.Exception.Message)" -ForegroundColor Red
        continue
    }
    foreach ($item in $r.items) {
        [pscustomobject]@{
            alertname  = $item.alertname
            skill      = $item.skill
            category   = $item.category
            urgency    = $item.urgency
            noise      = $item.noise
            verdict    = $item.verdict
            llm_used   = if ($item.llm) { $item.llm.used } else { $false }
            evidence   = ($item.evidence | Measure-Object).Count
            ms         = $item.timings.total
        } | Format-List
        Write-Host '摘要：' -NoNewline; Write-Host $item.summary
        Write-Host '下一步：'
        $item.next_checks | Select-Object -First 3 | ForEach-Object { Write-Host "  - $_" }
    }
}
Write-Host "`n[ok] 自测完成。历史记录：$Base/api/alerts?limit=10" -ForegroundColor Green
