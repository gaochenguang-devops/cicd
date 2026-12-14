# hello-nexus

一个最小但完整的 Java 项目，用来验证「本地 Maven 构建 + 内网 Nexus 私服」这条链路：
依赖从私服拉、制品往私服发、别的项目能从私服消费。

## 环境

| 项 | 值 |
| --- | --- |
| JDK | 17.0.14（Microsoft OpenJDK），`C:\Users\morning\tools\jdk17` |
| Maven | 3.9.9（`C:\Users\morning\tools\apache-maven-3.9.9`）；系统 PATH 里还有 3.9.15，`mvn` 命令实际命中后者 |
| 私服地址 | `http://192.168.200.12:30881`（Nexus NodePort，本地直连） |
| 依赖聚合仓库 | `maven-public`（= maven-releases + maven-snapshots + maven-central 代理） |
| 发布目标 | `maven-releases` |
| 账号 | `svc-jenkins`（从 `cicd/.env` 的 `NEXUS_SVC_USER` / `NEXUS_SVC_PASS` 读，不落盘） |

## 环境变量（已持久化到用户级）

2026-12-09 写入 `HKCU\Environment`，新开终端即可生效，不用每次 `$env:` 临时设：

| 变量 | 值 |
| --- | --- |
| `JAVA_HOME` | `C:\Users\morning\tools\jdk17` |
| `MAVEN_HOME` | `C:\Users\morning\tools\apache-maven-3.9.9` |
| `Path`（用户级，前置） | `...\jdk17\bin`、`...\apache-maven-3.9.9\bin` |

写入前的原值备份在 `C:\Users\morning\tools\env-backup-*.txt`。

**为什么没写系统级**：需要管理员权限，且会影响这台机器上所有账号和后台服务。用户级变量对当前用户完全够用。

**必须知道的版本错位**：这台机器有三套 JDK，系统 PATH 里 Oracle 的 `javapath` 排在第 0 位，而用户 PATH 整体拼在系统 PATH 之后，所以——

```
java  -version  →  25.0.4.1   （Oracle javapath，压过用户 PATH）
mvn   -version  →  Maven 3.9.15 + Java 17.0.14  （Maven 读 JAVA_HOME，用上了 17）
```

`mvn` 用 17 编译（`pom.xml` 里 `maven.compiler.release=17`），产物就是 17 字节码；命令行 `java` 是 25，向下兼容，跑 17 的 class 没问题。要让 `java` 命令本身变成 17，必须提权改系统 PATH，代价是全系统生效，不建议。

## 为什么要 NodePort

Nexus 原来只有 ClusterIP（`10.109.163.229:8081`）和网关入口 `https://nexus.corp.local`。本地用 Maven 访问网关会遇到内部 CA 证书校验失败（`PKIX path building failed`），所以给 Nexus 加了一个 NodePort：

```bash
kubectl -n nexus get svc nexus-nodeport
# nexus-nodeport  NodePort  10.x.x.x  8081:30881/TCP
```

本地直接 `http://192.168.200.12:30881`，不碰证书，也不影响原有的网关入口。

## 快速开始

> **PowerShell 用户注意**：所有 `-Dxxx=yyy` 形式的参数必须整体加双引号，否则会被 PowerShell 拆成两段传给程序（详见踩坑第 6 条）。下面的命令已经处理好了，直接复制即可。

```powershell
cd "C:\Users\morning\Doubao\chats\2026-11-25\new-chat\hello-nexus"

# 1. 环境变量已持久化，新终端可直接检查；若未生效，用下面两行临时补
echo $env:JAVA_HOME            # 期望 C:\Users\morning\tools\jdk17
# $env:JAVA_HOME = "C:\Users\morning\tools\jdk17"
# $env:PATH = "$env:JAVA_HOME\bin;C:\Users\morning\tools\apache-maven-3.9.9\bin;$env:PATH"

# 2. 取私服凭据（不写进 settings.xml）
Get-Content "C:\Users\morning\Desktop\cicd\.env" | ForEach-Object {
  if ($_ -match '^\s*NEXUS_SVC_USER\s*=\s*(.+)$') { $env:NEXUS_USER = $matches[1].Trim() }
  if ($_ -match '^\s*NEXUS_SVC_PASS\s*=\s*(.+)$') { $env:NEXUS_PASS = $matches[1].Trim() }
}

# 3. 编译 + 测试 + 打包（依赖全部来自私服）
mvn -s settings.xml clean package "-Dmaven.repo.local=$PWD\.m2repo"

# 4. 运行（package 产出两份，跑的是带全部依赖的 -all.jar）
java "-Dfile.encoding=UTF-8" -jar "target\hello-nexus-1.0.0-all.jar" 张三

# 5. 发布到私服
mvn -s settings.xml deploy "-Dmaven.repo.local=$PWD\.m2repo"
```

`-Dmaven.repo.local=.m2repo` 是为了让本地仓库跟项目走，验证"干净环境下也能只靠私服构建"。想用全局 `~/.m2` 就去掉这个参数。

**用 CMD 而不是 PowerShell**：CMD 不会拆参数，上面的引号可以去掉，其余不变。

## 打成可执行 jar（薄 jar / fat jar 分工）

`pom.xml` 里挂了 `maven-shade-plugin` 3.5.3，并配上 `shadedArtifactAttached=true` + `shadedClassifierName=all`。这一次 `mvn package` 会同时产出两份用途不同的包：

| 文件 | 大小 | 内容 | 去向 |
| --- | --- | --- | --- |
| `hello-nexus-1.0.0.jar` | 5431 B | 薄 jar，13 个条目，0 个 slf4j 类 | **主 artifact**，`mvn deploy` 推给 Nexus，给别人当依赖 |
| `hello-nexus-1.0.0-all.jar` | 86553 B | fat jar，92 个条目，65 个 slf4j 类 | 独立运行、打镜像用，作为 classifier 附件一起推 |

**为什么必须这么分**：如果让 shade 直接替换主 artifact，`mvn deploy` 推上去的就是 fat jar，别的项目依赖你时会再打一遍 slf4j，造成类重复；而独立运行又需要所有依赖都在包里。attached 模式让两件事互不干扰。

```powershell
mvn -s settings.xml clean package "-Dmaven.repo.local=$PWD\.m2repo"

# 运行（用 -all）
java "-Dfile.encoding=UTF-8" -jar "target\hello-nexus-1.0.0-all.jar" 张三
```

实测（2026-12-09）：构建 5.4 s，4 个测试全过，日志是 `Attaching shaded artifact.`（不再是 `Replacing`），**不再产生 `original-*.jar` 备份**。

`mvn deploy` 实际推送的文件清单（用 `-DaltDeploymentRepository` 打到临时目录验证，未污染 Nexus）：

```
hello-nexus-1.0.0.pom            4116 B     ← 坐标
hello-nexus-1.0.0.jar            5431 B     ← 薄 jar，依赖解析拿的是它
hello-nexus-1.0.0-all.jar       86553 B     ← fat jar，作为 classifier 附件
maven-metadata.xml                304 B     ← 版本列表
+ 每个文件对应的 .sha1 / .md5
```

注意 `-all.jar` 也会一起推上去（attached 的产物算项目的一部分）。这不影响依赖解析——别人写 `<dependency>` 不指定 classifier 拿到的永远是薄 jar；只是仓库里多占 86 KB，换来的是"需要可运行包时能直接从 Nexus 下载"。

**shade 配置里两个 transformer 缺一不可**：

```xml
<transformer implementation="org.apache.maven.plugins.shade.resource.ManifestResourceTransformer">
  <mainClass>com.corp.demo.hello.App</mainClass>   <!-- 写 Main-Class，否则 java -jar 报 no main manifest attribute -->
</transformer>
<transformer implementation="org.apache.maven.plugins.shade.resource.ServicesResourceTransformer"/>
<!-- 合并 META-INF/services，slf4j 2.x 靠 ServiceLoader 找 provider，缺了会报 "No SLF4J providers were found" -->
```

打镜像时 `COPY` 的是 `-all.jar`：

```dockerfile
FROM eclipse-temurin:17-jre
WORKDIR /app
COPY target/hello-nexus-1.0.0-all.jar app.jar
ENTRYPOINT ["java","-Dfile.encoding=UTF-8","-jar","/app/app.jar"]
```

想给别人"双击就能跑"，同目录放个 `run.bat`：

```bat
@echo off
java -Dfile.encoding=UTF-8 -jar "%~dp0hello-nexus-1.0.0-all.jar" %*
```

> fat jar 只打包 `compile` + `runtime` 范围的依赖，`test` 范围（JUnit）不会进去。

## 目录说明

```
hello-nexus/
├── pom.xml                    # 依赖 + distributionManagement（发布目标）
├── settings.xml               # mirror / server 凭据，全部指向内网 Nexus
├── README.md
├── .gitignore                 # 忽略 target/ 、.m2repo/ 、*.log
├── .m2repo/                   # 项目本地仓库（约 28 MB，首次构建生成）
├── target/                    # 构建产物：薄 jar（主 artifact）+ -all.jar（fat jar）
└── src/
    ├── main/java/com/corp/demo/hello/
    │   ├── App.java           # main，用 slf4j 打日志
    │   └── Greeter.java       # 业务类，供测试覆盖
    └── test/java/com/corp/demo/hello/
        └── GreeterTest.java   # JUnit 5，4 个用例
```

## 实测结果（2026-12-08）

| 项 | 结果 |
| --- | --- |
| 首次 `clean package` | BUILD SUCCESS，**321.6 s**（要下插件 + 依赖，Nexus 逐级回源） |
| 单元测试 | 4 个全过，0 失败 |
| 日志中的下载来源 | 全部 `Downloaded from nexus: http://192.168.200.12:30881/...` |
| Nexus 侧请求量 | 构建期间收到 **548** 个请求（客户端 IP 192.168.200.1，账号 svc-jenkins） |
| Nexus 缓存增长 | **1.2 MB → 25 MB**（`/data/nexus/blobs/default`） |
| `mvn deploy` | BUILD SUCCESS，**19.6 s**，上传 pom / jar / maven-metadata.xml |
| 从 `maven-public` 回读 | jar 4417 B、pom 2553 B、metadata 352 B，均 HTTP 200 |
| 模拟其他项目依赖 | 删本地缓存后 `dependency:get` 能从私服拉回 jar，BUILD SUCCESS |

环境变量与参数解析补充验证（2026-12-09）：

| 项 | 结果 |
| --- | --- |
| `echo $env:JAVA_HOME`（新终端） | `C:\Users\morning\tools\jdk17` |
| `mvn -version` | Maven 3.9.15 + `Java version: 17.0.14, vendor: Microsoft` |
| `java -version` | 25.0.4.1（系统 PATH 的 Oracle javapath 优先，见上文） |
| `mvn validate "-Dmaven.repo.local=$PWD\.m2repo"` | BUILD SUCCESS，0.1 s |
| `java "-Dfile.encoding=UTF-8" -cp ...` | 正常输出中文，`Hello, 张三!` |

## 踩过的坑

1. **401 Unauthorized（下载也 401）**
   这台 Nexus 的匿名访问是关的，所以 **mirror 本身也要配凭据**——只配 `distributionManagement` 对应的 server 不够。`settings.xml` 里必须有 `id=nexus` 的 server，与 mirror 的 id 对上。

2. **凭据不要写死**
   `settings.xml` 里用 `${env.NEXUS_USER}` / `${env.NEXUS_PASS}`，Maven 3.9 支持环境变量插值。

3. **`maven-releases` 是 ALLOW_ONCE**
   同版本重复 `deploy` 会 409。改版本号（或用 `maven-snapshots`，它允许覆盖）。

4. **Windows 控制台中文乱码**
   程序输出是 UTF-8，PowerShell 默认按 GBK 解。运行时加 `-Dfile.encoding=UTF-8`，并在 PowerShell 里设 `[Console]::OutputEncoding = [System.Text.Encoding]::UTF8`。

5. **`.lastUpdated` 文件锁**
   上一次 Maven 进程没退干净时，下一次会报 `FileNotFoundException ... .lastUpdated ... 另一个程序正在使用此文件`。杀掉残留 `java` 进程、删掉 `*.lastUpdated` 再重试。

6. **PowerShell 把 `-D` 参数拆成两半（最容易误判成 Maven 报错）**

   在 PowerShell 里手打这条，必然失败：

   ```powershell
   mvn -Dmaven.repo.local=.m2repo clean package
   # [ERROR] Unknown lifecycle phase ".repo.local=.m2repo"
   ```

   实测机理：PowerShell 7.6.4 的 `$PSNativeCommandArgumentPassing` 是 `Windows`（传统解析），会把 `-Dmaven.repo.local=.m2repo` 拆成 `-Dmaven` + `.repo.local=.m2repo` 传给程序，Maven 就把后半截当成生命周期阶段了。同理 `java -Dfile.encoding=UTF-8` 会报 `找不到或无法加载主类 .encoding=UTF-8`。

   三种解法，任选：

   ```powershell
   # A. 给参数加引号（推荐，最省事）
   mvn clean package "-Dmaven.repo.local=$PWD\.m2repo"
   java "-Dfile.encoding=UTF-8" -cp "..." com.corp.demo.hello.App

   # B. 换 CMD，原样传递，不用引号
   # C. 会话级改解析模式（对 .cmd 脚本不一定生效，实测 mvn 仍被拆，别依赖它）
   $PSNativeCommandArgumentPassing = 'Standard'
   ```

   注意 `$PSNativeCommandArgumentPassing = 'Standard'` 实测对 `mvn.cmd` 没起作用；引号才是可靠方案。

7. **`java` 与 `JAVA_HOME` 指向不同版本**
   系统 PATH 里 `C:\Program Files\Common Files\Oracle\Java\javapath` 排在第 0 位，`java`/`javac` 都解析到它（25.0.4.1），而 `JAVA_HOME` 已被用户级变量覆盖成 17。结果：`mvn` 用 17 编译，命令行 `java` 是 25。不影响构建，但排查版本问题时别被绕晕——以 `mvn -version` 里那行 `Java version` 为准。

8. **JDK 8 静默降级，报出误导性的「找不到符号 isBlank()」**

   现象：

   ```
   [INFO] Compiling 2 source files with javac [debug release 17] to target\classes
   [ERROR] Greeter.java:[8,33] 找不到符号
     符号:   方法 isBlank()
   ```

   **不是代码问题**。`String.isBlank()` 是 Java 11 引入的。当 Maven 实际跑在 JDK 8 上时，maven-compiler-plugin 不报“版本不支持”，而是静默把 `release 17` 降级成 `-source/-target 1.8`，日志依旧打印 `[debug release 17]`，于是 javac 8 拿 Java 8 的 `rt.jar` 编译，找不到 `isBlank()`。

   判断方法（一行定论）：

   ```powershell
   mvn -version | Select-String 'Java version'
   # 显示 1.8.0_xxx → 就是这个问题；显示 17.0.14 → 正常
   ```

   根本原因是终端里 `JAVA_HOME` 还指向 Java 8。实测两组对照：

   | `JAVA_HOME` | 结果 |
   | --- | --- |
   | `F:\software\java8` | `[ERROR] 找不到符号 isBlank()` |
   | `C:\Users\morning\tools\jdk17` | BUILD SUCCESS，5.24 s，4 测试全过 |

   **改完环境变量后“新开终端”仍是旧值的原因**：Windows 新窗口的环境继承自 `explorer.exe`，explorer 是登录时启动的，变量改了它不会刷新。判断方法：

   ```powershell
   (Get-Process explorer).StartTime    # 比变量写入时间早 → 新窗口仍是旧环境
   ```

   解法：注销重登（最稳），或管理员执行 `Stop-Process -Name explorer -Force` 让 explorer 重启；临时救急就在当前终端直接 `$env:JAVA_HOME = "C:\Users\morning\tools\jdk17"`。

9. **打成 fat jar 后 `SLF4J 版本：null`**

   薄 jar 用 `-cp` 跑时显示 `2.0.13`，改成 `java -jar` 跑 fat jar 后变成 `null`。

   原因：原来用 `Logger.class.getPackage().getImplementationVersion()` 取版本，这个值来自各依赖 jar 自己的 `MANIFEST.MF`；shade 把依赖并进主 jar 后会重写 MANIFEST，只保留 `Main-Class`，`Implementation-Version` 就没了。

   解法：优先读 slf4j-api 自带的 `META-INF/maven/org.slf4j/slf4j-api/pom.properties`（jar 内一定存在，两种运行方式都能读到），读不到再回退到 `Package` 信息。`App.java` 的 `slf4jVersion()` 已按此实现。

   > 同理：任何靠 `Package.getImplementationVersion()` 做版本展示/校验的代码，打成 fat jar 后都要重新确认一遍。

## 换到别的项目怎么用

把 `settings.xml` 拷到 `~/.m2/settings.xml`（或构建时 `-s` 指定），删掉 `mirrorOf` 里的项目专属假设即可。关键是三块：

- `<mirrors>` 把 `*` 指向 `maven-public`
- `<servers>` 给 mirror 的 id 配账号
- `<pluginRepositories>` 也要指向私服，否则插件仍走外网