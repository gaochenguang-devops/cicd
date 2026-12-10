# shared-library 本地调试手册

不用打开 Jenkins，就能在本地把 `shared-library` 的 Groovy 代码跑起来、打日志、下断点。

---

## 0. 先搞清楚两类代码

| 目录 | 是什么 | 能不能脱离 Jenkins 跑 |
| --- | --- | --- |
| `src/` | 普通 Groovy 类（`Defaults` 这种） | **能**，直接 new 出来调用 |
| `vars/` | 流水线全局步骤（`mavenPackage` 这种） | **不能裸跑**，必须把 `sh`/`echo`/`error` 这些 steps 用假实现替换掉 |

原因：`vars/` 里的 `sh`、`echo`、`archiveArtifacts` 不是 Groovy 的方法，是 Jenkins 执行 `CpsScript` 时通过 `methodMissing` 动态注入的。脱离 Jenkins 直接调用，会报：

```
groovy.lang.MissingMethodException: No signature of method: mavenPackage.sh()
```

本目录就是解决这件事：提供一个假 Jenkins，把这些 steps 换成打印日志的桩，让脚本能跑完、能看调用顺序、能验证参数校验和分支逻辑。

---

## 1. 目录结构

```
local-test/
├── README.md                       ← 本文件
├── run.ps1                         ← 唯一入口，所有命令都走它
├── lib/
│   ├── groovy-4.0.24.jar           ← Groovy 运行时
│   └── groovy-json-4.0.24.jar      ← 解析入参 JSON 用
└── runner/
    ├── run-src.groovy              ← 加载 src 类并调用
    └── run-vars.groovy             ← mock 掉 steps 后执行 vars 步骤
```

`lib/` 里的 jar 不用管，缺了会自动从内网 Nexus 拉。

---

## 2. 一次性准备（约 30 秒）

**先确认 PowerShell 版本不是问题**：Windows 自带的 `powershell`（5.1）和 `pwsh`（7+）都能跑，`run.ps1` 已兼容两者，不用特意换终端。

打开 PowerShell，进到本目录：

```powershell
cd C:\Users\morning\Desktop\cicd\jenkins-pipeline\shared-library\local-test
```

确认能列出文件：

```powershell
.\run.ps1 list
```

**预期输出**：

```
src 下的类：
  src\com\corp\platform\Defaults.groovy
vars 下的步骤：
  buildAndPushImage.groovy
  deployService.groovy
  gitCheckout.groovy
  mavenPackage.groovy
  notifyOpenProject.groovy
  productionApproval.groovy
  publishArtifact.groovy
  publishToNexus.groovy
  sonarScan.groovy
```

看到这个就说明环境通了，可以往下走。

> 如果报 `无法加载文件 ... 因为在此系统上禁止运行脚本`，先执行一次：
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`
> 或者每次都用 `pwsh -ExecutionPolicy Bypass -File .\run.ps1 list`

---

## 3. 四种用法

### 3.1 语法检查：改完代码先跑这个

```powershell
.\run.ps1 check
```

会逐个编译 `src/` 和 `vars/` 下的文件。**预期输出**（10 个文件全过）：

```
OK    src\com\corp\platform\Defaults.groovy
OK    vars\buildAndPushImage.groovy
...
WARN  vars\productionApproval.groovy  (引用了 Jenkins 运行时类，本地编译不到属正常)
...
全部通过（10 个文件）
```

`WARN` 是正常的：`productionApproval.groovy` 里 `catch (org.jenkinsci.plugins.workflow.steps.FlowInterruptedException e)` 引用了 Jenkins 内部的类，本地 classpath 没有它。这不是语法错。

### 3.2 跑 src 下的类

```powershell
.\run.ps1 src Defaults
```

它会加载类、列出所有静态方法、再用一份示例参数（`appName=maven-demo, version=1.0.42, branch=feature/login`）自动调用一遍。

**预期输出（节选）**：

```
类名: com.corp.platform.Defaults
静态方法清单：
  String artifactPath(Map)
  String image(Map)
  String mvn()
  ...
--- 自动调用（示例参数: [appName:maven-demo, version:1.0.42, branch:feature/login]）---
  artifactPath(...) = maven-demo/feature_login/1.0.42
  image(...) = 192.168.200.12:30090/apps/maven-demo:1.0.42
  mvn(...) = /var/jenkins_home/tools/apache-maven-3.9.9/bin/mvn
```

想换参数验证，改 `runner\run-src.groovy` 里 `def sample = [...]` 那一行再跑一次。

### 3.3 跑 vars 下的步骤（mock 模式）

```powershell
.\run.ps1 vars mavenPackage
```

**预期输出**：

```
执行: mavenPackage.groovy
入参: [appName:maven-demo, version:1.0.42]
======================================================================
[sh] mvn -B -ntp clean package
[archiveArtifacts] [artifacts:target/*.jar, fingerprint:true, allowEmptyArchive:false]
[echo] [mavenPackage] 打包完成：target/maven-demo.jar (version 1.0.42)

----------------------------------------------------------------------
返回值: target/maven-demo.jar
触发步骤 3 次：
  1. sh -> mvn -B -ntp clean package
  2. archiveArtifacts -> [artifacts:target/*.jar, fingerprint:true, allowEmptyArchive:false]
  3. echo -> [mavenPackage] 打包完成：target/maven-demo.jar (version 1.0.42)
```

**注意**：`[sh]` 只是把命令打印出来，**并没有真的执行**。不要指望它帮你编译、推送镜像。

自定义入参：

```powershell
.\run.ps1 vars mavenPackage -Cfg '{"appName":"order-service","version":"2.3.1"}'
```

> 入参 JSON 是用**环境变量**（`SHAREDLIB_CFG`）传给 Groovy 的，不走命令行。因为 PowerShell 5.1 会把命令行里的双引号剥掉，导致 Groovy 收到 `{appName:xxx}` 这种非法 JSON。你不用关心这件事，照上面写就行。

注意每个步骤要求的必填参数不一样：`mavenPackage` 要 `appName`+`version`，`gitCheckout` 要 `repo`，`buildAndPushImage` 要 `appName`+`version`。缺了会走 `error` 分支——这正好是验证参数校验的方式。

测异常分支（故意不传 `appName`）：

```powershell
.\run.ps1 vars mavenPackage -Cfg '{"version":"1.0.42"}'
```

**预期输出**：

```
[error] [mavenPackage] 缺少必填参数 appName
执行抛出: java.lang.RuntimeException
  message: [mavenPackage] 缺少必填参数 appName
触发步骤 1 次：
  1. error -> [mavenPackage] 缺少必填参数 appName
```

这就是单元测试里断言"参数校验生效"的依据。

### 3.4 断点调试（挂起等 IDE 连接）

```powershell
.\run.ps1 debug vars mavenPackage
```

终端会打印：

```
调试模式：JVM 会停在端口 5005 等 IDE attach
  1) IDE 里新建 Remote JVM Debug，Host=localhost Port=5005
  2) 点 Debug 连接后，代码才会继续往下跑
  3) 不想 attach 了，按 Ctrl+C 结束
```

然后**卡住不动**，这是对的——它没连 IDE 就不往下走。

---

## 4. 断点调试操作步骤

### 4.1 IntelliJ IDEA

1. 先把本项目（`shared-library` 或整个 `jenkins-pipeline`）用 IDEA 打开，让 `.groovy` 文件能被识别
2. `Run` → `Edit Configurations` → 左上角 `+` → `Remote JVM Debug`
3. 填：
   - Name: `shared-library-debug`
   - Host: `localhost`
   - Port: `5005`
   - 其余保持默认
4. 先在 `vars/mavenPackage.groovy` 第 12 行（`sh """`）左侧点个红点下断点
5. 回到终端跑 `.\run.ps1 debug vars mavenPackage`
6. **立刻**在 IDEA 里点那只虫子（Debug）
7. 连接成功后，IDEA 会停在第 12 行，此时可以看变量 `cfg`、单步 F8、继续 F9

### 4.2 VS Code

`.vscode/launch.json` 里加：

```json
{
  "type": "java",
  "name": "Attach shared-library",
  "request": "attach",
  "hostName": "localhost",
  "port": 5005
}
```

其余同上：先启动 `.\run.ps1 debug ...`，再从 VS Code 点 Attach。

### 4.3 不想连 IDE 的替代办法

在代码里直接插 `println`：

```groovy
println "[DEBUG] cfg = ${cfg}"
```

然后用 `.\run.ps1 vars <步骤名>` 跑一遍看输出。改一行、跑一下，比配断点快。

---

## 5. mock 覆盖了哪些 steps

`runner\run-vars.groovy` 里预置了这些假实现：

| step | 行为 |
| --- | --- |
| `echo` | 打印 `[echo]` |
| `sh` | 打印 `[sh]`，**不执行**；带 `returnStdout` 时返回假字符串 `abc1234def56...` |
| `error` | 抛 `RuntimeException`，模拟流水线中断 |
| `archiveArtifacts` | 打印 `[archiveArtifacts]` |
| `withCredentials` | 打印提示，直接执行 body（不读真实凭据） |
| `withEnv` | 打印，执行 body |
| `input` | 打印，返回 `true`（模拟审批通过） |
| `timeout` / `retry` / `lock` | 直接执行 body |

**没列出来的 step 会走兜底**：打印 `[??] 未 mock 的步骤: xxx(...)`，然后尽量继续执行——如果它是"最后带一个闭包"的包装类 step，会把闭包执行掉；否则返回 `null`。

看到 `[??]` 说明这一句没有被真实验证，需要留意。比如 `gitCheckout` 里的 `checkout(...)` 就是兜底过的。

---

## 6. 已知限制（务必知道）

1. **mock 不验证 shell 命令对不对**。`[sh] docker login -u xxx -p yyy` 打印出来不代表这条命令能跑通，参数拼错、路径不存在，mock 都会"成功"。
2. **引用 Jenkins 内部类的步骤跑不了**。目前 `productionApproval.groovy` 就属于这种，加载时直接报 `unable to resolve class org.jenkinsci.plugins.workflow.steps.FlowInterruptedException`。要本地跑，得用 JenkinsPipelineUnit（它带 Jenkins 的 classpath）。
3. **CPS 语义没法模拟**。Jenkins 的 `@NonCPS`、序列化、`parallel` 的真实并发行为，在本地就是普通 Groovy 执行，结果可能和线上不一致。
4. **`returnStdout` 的假值是固定字符串**，如果你的脚本对它的格式有要求（比如必须是 40 位 sha），要注意别被假数据骗了。

结论：**本地 mock 用来看逻辑分支和参数校验；真要验证命令能不能跑，还是得在 Jenkins 上跑一遍。**

---

## 7. 常见报错对照

| 报错 | 原因 | 怎么办 |
| --- | --- | --- |
| `无法运行脚本"run.ps1"，因为该脚本包含用于 Windows PowerShell 7.0 的 "#requires" 语句` | 老版本脚本限定了 7.0，而你开的是 5.1 | 已删掉该限制，用当前这份 `run.ps1` 即可 |
| 满屏 `Unexpected token`，且中文变成 `鎵句笉鍒` 这种乱码 | `.ps1` 被存成 UTF-8 **无 BOM**，PS 5.1 按 GBK 解码 | 用编辑器另存为「UTF-8 带 BOM」；本仓库的 `run.ps1` 已带 BOM |
| `JsonException: expecting '}' or ',' but got current char 'a'`，入参回显成 `{appName:maven-demo}` | 5.1 把命令行里 JSON 的双引号剥了 | 已改用环境变量传递，更新 `run.ps1` 与 `run-vars.groovy` 即可 |
| `No signature of method: xxx.sh()` | 直接跑了 vars 脚本，没有 mock | 用 `.\run.ps1 vars <名字>`，别用 `groovy xxx.groovy` |
| `unable to resolve class org.jenkinsci...` | 引用了 Jenkins 内部类 | 见限制第 2 条；或把 catch 类型改宽 |
| `Cannot invoke method trim() on null object` | 某个 step 返回了 null 又被直接用 | 在 `run-vars.groovy` 里给该 step 补 mock |
| `无法加载文件，因为在此系统上禁止运行脚本` | PowerShell 执行策略 | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `找不到 java.exe` | JAVA_HOME 未设且默认路径不存在 | 设 `$env:JAVA_HOME`，或改 `run.ps1` 里的候选路径 |
| 中文输出乱码 | 控制台编码 | 先执行 `[Console]::OutputEncoding = [Text.Encoding]::UTF8` |
| `本地没有 groovy 运行时` 且下载失败 | 读不到 `.env` 里的 Nexus 凭据 | 手动把 `groovy-4.0.24.jar` 和 `groovy-json-4.0.24.jar` 放进 `lib\` |

---

## 8. 和 JenkinsPipelineUnit 的分工

| | 本工具（run.ps1） | JenkinsPipelineUnit |
| --- | --- | --- |
| 定位 | 手工调试、看输出 | 自动化单测，进 CI |
| 需要建工程 | 不需要 | 需要 Maven/Gradle 工程 |
| 能加载 Jenkins 类 | 不能 | 能 |
| 断言能力 | 肉眼看 | `assert` / JUnit |
| 适合 | 改完代码随手验一下 | 守护关键步骤不回归 |

两个都要的话：先用 `run.ps1` 快速迭代，逻辑稳定后把关键断言写成 JenkinsPipelineUnit 的测试用例。