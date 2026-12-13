---
title: SonarQube 使用手册
service: sonarqube
type: usage
env: [dev, test, prod]
version: 10.7
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/sonarqube/
---

# SonarQube 使用手册

> 主线是「**门禁红了怎么查到具体哪一行**」，外加「**怎么改门禁阈值**」。

## 1. 开始之前

```bash
kubectl -n sonar get pod                                # sonarqube 1/1，sonar-db 1/1
curl -sk -o /dev/null -w '%{http_code}\n' https://sonar.corp.local/api/system/status   # 200
curl -sk -u $SONAR_TOKEN: https://sonar.corp.local/api/authentication/validate | jq .valid
```

**判据**：`{"valid":true}`。Token 无效后面全做不了。

**两个前提**：

| 前提 | 检查 |
|---|---|
| Token 有 `Execute Analysis` 权限 | `My Account → Security` 看 token 的权限 |
| 项目 key 存在 | `curl -u $SONAR_TOKEN: .../api/projects/search?projects=com.corp:maven-demo` |

## 2. 第一次上手：跑一次扫描并读懂结果（8 分钟）

### 第 1 步：手动跑一次扫描

```bash
cd /path/to/maven-demo
mvn clean verify sonar:sonar \
  -Dsonar.projectKey=com.corp:maven-demo \
  -Dsonar.host.url=https://sonar.corp.local \
  -Dsonar.token=$SONAR_TOKEN \
  -Dsonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml
```

**注意 `clean verify`**：只跑 `sonar:sonar` 不会有覆盖率（jacoco 报告没生成）。这是「覆盖率永远 0」最常见的原因。

**成功标志**：末尾出现

```
ANALYSIS SUCCESSFUL, you can find the results at: https://sonar.corp.local/dashboard?id=com.corp%3Amaven-demo
```

### 第 2 步：查门禁结果（流水线就是这么判的）

```bash
curl -sk -u $SONAR_TOKEN: \
  "https://sonar.corp.local/api/qualitygates/project_status?projectKey=com.corp:maven-demo" \
  | jq '{status: .projectStatus.status, conditions: [.projectStatus.conditions[] | {metric: .metricKey, actual: .actualValue, threshold: .errorThreshold, ok: .status}]}'
```

**输出示例**：

```json
{
  "status": "ERROR",
  "conditions": [
    {"metric":"new_coverage","actual":"62.5","threshold":"80","ok":"ERROR"},
    {"metric":"new_duplicated_lines_density","actual":"1.2","threshold":"3","ok":"OK"},
    {"metric":"new_security_rating","actual":"1","threshold":"1","ok":"OK"}
  ]
}
```

**判据**：`status=PASSED` 才允许继续。`ERROR` 时看哪个 `ok=ERROR`，那就是卡点。

### 第 3 步：定位到具体代码行

```bash
curl -sk -u $SONAR_TOKEN: \
  "https://sonar.corp.local/api/issues/search?componentKeys=com.corp:maven-demo&resolved=false&severities=BLOCKER,CRITICAL&ps=20" \
  | jq -r '.issues[] | "\(.severity)\t\(.component):\(.line // "-")\t\(.message)"'
```

**输出示例**：

```
CRITICAL	src/main/java/com/corp/demo/OrderService.java:88	Remove this use of "Thread.sleep"; it is not allowed
BLOCKER	src/main/java/com/corp/demo/PayController.java:41	"password" is hardcoded
```

**判据**：能直接看到「文件:行号 + 问题」。点进 UI 的对应行就能修。

### 第 4 步：看整体趋势

UI 项目页顶部三块：`New Code`（默认，只统计新增）、`Overall Code`（全量）、`Activity`（历史）。

**怎么读**：门禁只看 `New Code`。`Overall Code` 里的红不影响门禁，但影响技术债数字。

## 3. 日常任务

### 任务 A：改质量门禁阈值

```bash
# ① 查现有门禁
curl -sk -u $SONAR_TOKEN: "https://sonar.corp.local/api/qualitygates/list" | jq -r '.[] | "\(.id) \(.name) \(.isDefault)"'

# ② 改某个条件（把新代码覆盖率从 80 降到 60）
curl -sk -u $SONAR_TOKEN: -X POST \
  "https://sonar.corp.local/api/qualitygates/update_condition" \
  -d "gateId=1" -d "id=<condition_id>" -d "metric=new_coverage" -d "op=LT" -d "error=60"
```

**改之前想清楚**：降阈值等于降标准。**不要为了让流水线过而降阈值**——先看是不是代码真有问题。

### 任务 B：给新项目建 key

```bash
curl -sk -u $SONAR_TOKEN: -X POST \
  "https://sonar.corp.local/api/projects/create" \
  -d "project=com.corp:newservice" -d "name=newservice" -d "visibility=private"
```

**成功标志**：返回 JSON 有 `"key":"com.corp:newservice"`。

**命名规范**：`<公司域>:<服务名>`，全部小写，用冒号分隔。别用斜杠（URL 编码麻烦）。

### 任务 C：排除不该扫的目录

项目根加 `sonar-project.properties`：

```properties
sonar.projectKey=com.corp:maven-demo
sonar.sources=src/main/java
sonar.tests=src/test/java
sonar.java.binaries=target/classes
sonar.exclusions=**/generated/**,**/*DTO.java,**/config/**
sonar.coverage.exclusions=**/config/**,**/*Application.java
sonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml
```

| 配置 | 作用 |
|---|---|
| `sonar.sources` | 只扫这些目录，不写会扫整个仓库（含 `node_modules`，极慢） |
| `sonar.exclusions` | 完全不分析（不计入任何指标） |
| `sonar.coverage.exclusions` | 分析但不要求覆盖率 |
| `sonar.java.binaries` | **必填**，否则 Java 规则不生效（Sonar 要读字节码） |

### 任务 D：让覆盖率真的算出来

```bash
mvn clean verify
ls -l target/site/jacoco/jacoco.xml       # 必须存在
```

**没有这个文件** = 没配 jacoco 插件。`pom.xml` 里加：

```xml
<plugin>
  <groupId>org.jacoco</groupId>
  <artifactId>jacoco-maven-plugin</artifactId>
  <version>0.8.12</version>
  <executions>
    <execution><goals><goal>prepare-agent</goal></goals></execution>
    <execution><id>report</id><phase>verify</phase><goals><goal>report</goal></goals></execution>
  </executions>
</plugin>
```

**注意**：`prepare-agent` 必须绑在 `test` 之前，否则 jacoco 拿不到执行数据。

### 任务 E：把结果写回 GitLab MR

Community 版没有 PR 装饰，靠 Jenkins 回写评论：

```groovy
// 共享库里做法
def qg = sh(script: "curl -s -u $SONAR_TOKEN: '${SONAR_URL}/api/qualitygates/project_status?projectKey=${KEY}'", returnStdout: true)
def status = readJSON(text: qg).projectStatus.status
if (status == 'ERROR') {
  gitLabMRComment(body: "❌ Sonar 门禁未通过，详见 ${SONAR_URL}/dashboard?id=${KEY}")
  error("质量门禁失败")
}
```

**效果**：MR 页面出现一条机器人评论，评审人点链接直接到报告。

### 任务 F：Sonar 起不来

```bash
kubectl -n sonar logs deploy/sonarqube --tail=100 | grep -iE 'error|elasticsearch|max_map_count'
kubectl -n sonar exec sonarqube-0 -- sysctl vm.max_map_count
```

**最常见原因**：`vm.max_map_count` 太小（内嵌 ES 要求 ≥ 262144）。

```bash
# 节点上
sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' >> /etc/sysctl.d/99-sonar.conf
```

其他：

| 现象 | 原因 | 修法 |
|---|---|---|
| 日志 `Connection refused` 到 PG | DB 没起 | 查 `sonar-db` |
| 启动 > 5 分钟 | 首次建索引 | 等，看日志有 `Compute Engine starting` |
| UI 502 但 Pod Running | 还在启动 | 等 2 分钟 |
| 扫描报 `Not authorized` | Token 无 `Execute Analysis` | 重建 token |

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| `sonar-administrators` | 全局配置、门禁、用户 |
| `sonar-users` | 看所有项目 |
| 项目级 admin | 改单项目设置 |
| 项目级 code viewer | 只读 |

**建议**：流水线用的 token 只给 `Execute Analysis` + `Browse`，不要给 admin。

## 5. 三条红线

1. **不要为了让流水线过而降门禁阈值**。先把问题修掉；真要降，走评审并留记录。降阈值的债务会在半年后集中爆发。
2. **不要用 `admin/admin` 当服务账号**。`admin` 是 UI 管理员，被拿去做 CI 等于把门禁开关交出去。
3. **不要删 `sonar-db` 的 PG**。项目配置、历史扫描结果、token 全在里面。删了之后所有项目要重建 key，历史趋势全部丢失。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `Project not found` | `api/projects/search?projects=com.corp:maven-demo` | key 不匹配 |
| 覆盖率 0 | `ls target/site/jacoco/jacoco.xml` | 没跑 `verify` / 没配 jacoco |
| 扫描极慢（>10 分钟） | `sonar.sources` 是否写到具体目录 | 扫了整个仓库 |
| 门禁 `ERROR` 但看不出哪项 | `jq '.projectStatus.conditions'` | 没展开条件列表 |
| `insufficient privileges` | `api/authentication/validate` | token 权限不足 |
| Pod `CrashLoopBackOff` | `logs --previous` | `max_map_count` / 内存不足 |

MR 门禁设计见 [`../jenkins/08-design/合并请求门禁流水线.md`](../../jenkins/08-design/合并请求门禁流水线.md)。
