# jenkins-pipeline —— 两个仓库的本地副本

这里放的是 GitLab 上两个仓库的**镜像副本**，方便离线查看和本地调试。真正生效的是 GitLab 仓库：Jenkins 构建时从远端 clone，改这里的文件不会自动同步过去。

| 目录 | 对应仓库 | 什么时候用 |
| --- | --- | --- |
| `demo-maven/` | `http://192.168.200.12/root/demo-maven.git` | 看 8 阶段 Jenkinsfile、chart、settings.xml |
| `shared-library/` | `http://192.168.200.12/root/jenkins-shared-library.git` | 改共享库步骤，先在 `local-test/` 里跑通再推 |
| `hello-nexus/` | Nexus 联调用的小工程 | 验证 Maven 私服能否拉到依赖 |

## 同步方式

```bash
# 拉最新（覆盖本地副本，注意别把本地未推送的改动冲掉）
cd demo-maven && git pull
cd shared-library && git pull
```

如果本地副本和远端已经分叉（比如远端有别人推的修复，本地是旧版），以远端为准重新 clone，不要整体覆盖 —— 共享库曾经因为本地副本较旧、整体覆盖回退了 `publishToNexus` 的两个修复。

## 共享库的本地调试

`shared-library/local-test/` 不用 Jenkins 就能跑通 `vars` 与 `src`：

```powershell
cd shared-library\local-test
.\run.ps1 list                                # 列出可调试的步骤
.\run.ps1 check                               # 语法 + 结构检查（12 个文件）
.\run.ps1 vars mavenPackage -Cfg '{"appName":"maven-demo","version":"1.0.1"}'
.\run.ps1 vars helmDeploy -Cfg '{"environment":"staging","version":"1.0.1"}'   # 故意传非法环境，看报错
```

`local-test/lib/*.jar` 是 Groovy 运行时，体积较大但必须保留，否则 `run.ps1` 起不来。

## demo-maven 的结构

```
demo-maven/
├── Jenkinsfile               # 8 阶段流水线
├── pom.xml                   # Java 21
├── settings.xml              # Maven 走 Nexus
├── Dockerfile                # 从源码构建（本地手搓镜像用）
├── Dockerfile.runtime        # 从制品 jar 构建（流水线用这个）
├── helm/maven-demo/          # chart，四个 values
├── deploy/                   # 改造前的 kubectl 清单，已停用
└── src/
```

流水线用的两个文件（`settings.xml`、`Dockerfile.runtime`）都在仓库根，`⑥` 阶段会把 `Dockerfile.runtime` 复制进 `runtime/` 目录再交给 Kaniko。

## 改完怎么验证

```bash
# chart 语法
helm lint helm/maven-demo
helm template maven-demo helm/maven-demo -n dev-app -f helm/maven-demo/values-dev.yaml --set image.tag=test

# 共享库语法（不用 Jenkins）
cd ../shared-library/local-test && ./run.ps1 check
```

推远端的顺序：先推共享库（`main`），再推业务仓库 —— 业务仓库的 Jenkinsfile 依赖新的 `vars` 步骤，顺序反了会报 `No such DSL method`。