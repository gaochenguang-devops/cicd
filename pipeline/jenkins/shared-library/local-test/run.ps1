<#
  shared-library 本地调试入口（不需要 Jenkins）

  兼容 Windows PowerShell 5.1 与 PowerShell 7+，两个都能跑。

  用法：
    .\run.ps1 list                         列出所有 src 类和 vars 步骤
    .\run.ps1 check                        全量语法检查
    .\run.ps1 src Defaults                 直接跑 src 下的类（自动探测方法并调用）
    .\run.ps1 vars mavenPackage            mock 掉 Jenkins steps 后执行 vars 步骤
    .\run.ps1 vars mavenPackage -Cfg '{"appName":"x","version":"1.0.0"}'
    .\run.ps1 debug vars mavenPackage      挂起等 IDE attach（默认端口 5005）
    .\run.ps1 debug src Defaults -Port 5006
#>
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1)][string]$Target,
    [Parameter(Position = 2)][string]$Name,
    [string]$Cfg = '{"appName":"maven-demo","version":"1.0.42"}',
    [int]$Port = 5005
)

$ErrorActionPreference = 'Stop'

# 版本下限：5.1（Windows 自带）。低于则直接说清楚，避免更奇怪的报错。
if ($PSVersionTable.PSVersion.Major -lt 5) {
    throw "需要 PowerShell 5.1 或更高，当前是 $($PSVersionTable.PSVersion)。"
}

# 让 java 输出的中文不乱码。部分宿主（无控制台）会抛错，忽略即可。
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$root = Split-Path $PSScriptRoot -Parent          # shared-library
$jar = Join-Path $PSScriptRoot 'lib\groovy-4.0.24.jar'
$libCp = Join-Path $PSScriptRoot 'lib\*'   # 通配，把 groovy 与 groovy-json 等模块一起带上
$runnerDir = Join-Path $PSScriptRoot 'runner'

function Write-Step($msg) { Write-Host $msg -ForegroundColor Cyan }
function Write-Ok($msg)   { Write-Host $msg -ForegroundColor Green }
function Write-Bad($msg)  { Write-Host $msg -ForegroundColor Red }

# ---------- 找 java ----------
function Get-Java {
    $cands = @()
    if ($env:JAVA_HOME) { $cands += (Join-Path $env:JAVA_HOME 'bin\java.exe') }
    $cands += @(
        'C:\Users\morning\tools\jdk17\bin\java.exe',
        'C:\Program Files\Java\jdk-25.0.4.1\bin\java.exe'
    )
    $cmd = Get-Command java.exe -ErrorAction SilentlyContinue
    if ($cmd) { $cands += $cmd.Source }
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    throw "找不到 java.exe。请设置 JAVA_HOME 后重试。"
}

# ---------- 缺 groovy 时从 Nexus 拉 ----------
function Ensure-Groovy {
    if (Test-Path $jar) { return }
    Write-Step "本地没有 groovy 运行时，尝试从 Nexus 下载..."
    $envFile = Join-Path $root '..\..\.env'
    if (-not (Test-Path $envFile)) {
        throw "缺少 $jar，且找不到 $envFile 来读取 Nexus 凭据。请手动把 groovy-4.0.24.jar 放到 lib\ 下。"
    }
    Get-Content $envFile | ForEach-Object {
        if ($_ -match '^\s*NEXUS_SVC_USER\s*=\s*(.+)$') { $script:nu = $matches[1].Trim() }
        if ($_ -match '^\s*NEXUS_SVC_PASS\s*=\s*(.+)$') { $script:np = $matches[1].Trim() }
    }
    if (-not $nu -or -not $np) { throw "从 .env 读到空的 NEXUS_SVC_USER / NEXUS_SVC_PASS" }
    $b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${nu}:${np}"))
    $url = 'http://192.168.200.12:30881/repository/maven-public/org/apache/groovy/groovy/4.0.24/groovy-4.0.24.jar'
    New-Item -ItemType Directory -Path (Split-Path $jar) -Force | Out-Null
    Invoke-WebRequest -Uri $url -OutFile $jar -Headers @{ Authorization = "Basic $b64" }
    Write-Ok "已下载: $jar ($([math]::Round((Get-Item $jar).Length/1MB,1)) MB)"
}

# ---------- 定位目标脚本 ----------
function Resolve-Target([string]$kind, [string]$name) {
    if (-not $name) { throw "缺少目标名，例如：.\run.ps1 $kind mavenPackage" }
    if (Test-Path $name) { return (Resolve-Path $name).Path }
    $dir = Join-Path $root $kind
    $hit = Get-ChildItem $dir -Recurse -Filter '*.groovy' -ErrorAction SilentlyContinue |
           Where-Object { $_.BaseName -eq $name } | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    throw "在 $dir 下找不到名为 $name 的 .groovy 文件"
}

# ---------- 调 java 并收集 stdout+stderr ----------
# 背景：native 命令往 stderr 写内容时，在 $ErrorActionPreference='Stop' 下
# PowerShell 会把它变成终止性错误（NativeCommandError）直接中断脚本。
# 这里临时降到 Continue，把退出码和全部输出一起返回，交给调用方判断。
function Invoke-Java {
    param([string[]]$Arguments)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $java @Arguments 2>&1
        $code = $LASTEXITCODE
        $lines = @($out | ForEach-Object { "$_" })
        return [pscustomobject]@{
            ExitCode = $code
            Text     = ($lines -join "`r`n")
            Lines    = $lines
        }
    }
    finally { $ErrorActionPreference = $prev }
}

# ---------- 子命令 ----------
switch ($Command.ToLower()) {

    'list' {
        Write-Step "src 下的类："
        Get-ChildItem (Join-Path $root 'src') -Recurse -Filter *.groovy -ErrorAction SilentlyContinue |
            ForEach-Object { "  {0}" -f $_.FullName.Replace($root, '').TrimStart('\') }
        Write-Step "vars 下的步骤："
        Get-ChildItem (Join-Path $root 'vars') -Filter *.groovy -ErrorAction SilentlyContinue |
            ForEach-Object { "  {0}" -f $_.Name }
    }

    'check' {
        Ensure-Groovy
        $java = Get-Java
        $out = Join-Path $env:TEMP "groovy-check-$(Get-Random)"
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        $files = @(Get-ChildItem $root -Recurse -Filter *.groovy |
                 Where-Object { $_.FullName -notmatch '\\local-test\\' })
        $bad = 0
        foreach ($f in $files) {
            $rel = $f.FullName.Replace($root, '').TrimStart('\')
            $res = Invoke-Java @('-cp', $libCp, 'org.codehaus.groovy.tools.FileSystemCompiler', '-d', $out, $f.FullName)
            if ($res.ExitCode -eq 0) { Write-Ok "OK    $rel" }
            else {
                if ($res.Text -match 'org\.jenkinsci\.|hudson\.|jenkins\.') {
                    Write-Host "WARN  $rel  (引用了 Jenkins 运行时类，本地编译不到属正常)" -ForegroundColor Yellow
                } else {
                    $bad++
                    Write-Bad "FAIL  $rel"
                    $res.Lines | Select-Object -First 6 | ForEach-Object { "      $_" }
                }
            }
        }
        Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host ""
        if ($bad -eq 0) { Write-Ok "全部通过（$($files.Count) 个文件）" } else { Write-Bad "$bad 个文件有语法问题" }
    }

    'src' {
        Ensure-Groovy
        $java = Get-Java
        $path = Resolve-Target 'src' $Target
        Write-Step "执行: $path"
        & $java "-Dfile.encoding=UTF-8" -cp $libCp groovy.ui.GroovyMain (Join-Path $runnerDir 'run-src.groovy') $path
    }

    'vars' {
        Ensure-Groovy
        $java = Get-Java
        $path = Resolve-Target 'vars' $Target
        Write-Step "执行: $path"
        # 用环境变量传 JSON：PowerShell 5.1 经命令行传含双引号的参数会把引号剥掉
        $env:SHAREDLIB_CFG = $Cfg
        $res = Invoke-Java @('-Dfile.encoding=UTF-8', '-cp', $libCp, 'groovy.ui.GroovyMain', (Join-Path $runnerDir 'run-vars.groovy'), $path)
        Write-Host $res.Text
        if ($res.Text -match 'unable to resolve class (org\.jenkinsci|hudson\.|jenkins\.)') {
            Write-Host ""
            Write-Host "提示：这个步骤引用了 Jenkins 运行时类，本地 classpath 里没有，加载失败。" -ForegroundColor Yellow
            Write-Host "      这类步骤只能在 Jenkins 上跑，或用 JenkinsPipelineUnit（带 jenkins-core 依赖）做单测。" -ForegroundColor Yellow
        }
    }

    'debug' {
        Ensure-Groovy
        $java = Get-Java
        # debug vars <name> / debug src <name>
        $kind = $Target
        $name = $Name
        if (-not $name) { throw "用法: .\run.ps1 debug vars|src <名字> [-Port 5005]" }
        $path = Resolve-Target $kind $name
        $runner = if ($kind -eq 'src') { 'run-src.groovy' } else { 'run-vars.groovy' }
        Write-Step "调试模式：JVM 会停在端口 $Port 等 IDE attach"
        Write-Host "  1) IDE 里新建 Remote JVM Debug，Host=localhost Port=$Port"
        Write-Host "  2) 点 Debug 连接后，代码才会继续往下跑"
        Write-Host "  3) 不想 attach 了，按 Ctrl+C 结束"
        Write-Host ""
        $jdwp = "-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=127.0.0.1:$Port"
        if ($kind -eq 'src') {
            & $java "-Dfile.encoding=UTF-8" $jdwp -cp $libCp groovy.ui.GroovyMain (Join-Path $runnerDir $runner) $path
        } else {
            $env:SHAREDLIB_CFG = $Cfg
            & $java "-Dfile.encoding=UTF-8" $jdwp -cp $libCp groovy.ui.GroovyMain (Join-Path $runnerDir $runner) $path
        }
    }

    default {
        Write-Host "shared-library 本地调试工具" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  .\run.ps1 list                              列出所有 src 类和 vars 步骤"
        Write-Host "  .\run.ps1 check                             全量语法检查"
        Write-Host "  .\run.ps1 src Defaults                      直接跑 src 下的类"
        Write-Host "  .\run.ps1 vars mavenPackage                 mock 后跑 vars 步骤"
        Write-Host "  .\run.ps1 vars mavenPackage -Cfg '{...}'    指定入参"
        Write-Host "  .\run.ps1 debug vars mavenPackage           挂起等 IDE attach（端口 5005）"
    }
}