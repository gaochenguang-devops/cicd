---
title: sonarqube 对接
service: sonarqube
type: interop
env: [all]
version: 10.7
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/sonar/
---

# sonarqube 对接

## 1 我在链路里的位置

**L4 的质量门禁。** 流水线把代码交给我，我把「过/不过」还回去。

```
Jenkins ──sonar-scanner──► SonarQube（分析）
                              │ 结果写 postgres
                              │ quality gate 查询
Jenkins ◄──PASSED/FAILED──────┘
                              └── OIDC 登录 → keycloak
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | Jenkins | HTTPS 443（经 gateway）或 9000 | `SONAR_TOKEN` | 扫描步骤红 |
| 上游 | postgres | 5432 | 内部 | Sonar 起不来 |
| 上游 | keycloak | HTTPS | client `sonarqube` | 只能本地 admin |
| 下游 | Jenkins（回调） | — | — | 门禁不阻塞（最坏情况） |
| 被监控 | Prometheus | 未接 `/api/monitoring/metrics` | — | 无趋势（缺口） |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://sonar.corp.local` → `10.96.49.186:9000` | 直连 9000 |
| 项目 key | `com.corp:maven-demo` | 流水线里写死，改项目要同步改 |
| 门禁参数 | `sonar.qualitygate.wait=true` | **不加就是「扫完就过」** |
| 存储 | 10Gi data + 1Gi extensions + 5Gi pg | Longhorn |
| 内存 | 需 ≥2Gi（Elasticsearch 内嵌） | 低于此值启动失败 |

## 4 关键配置

```groovy
// Jenkinsfile 里唯一正确的门禁写法
withSonarQubeEnv('sonar') {
    sh "mvn sonar:sonar -Dsonar.projectKey=com.corp:maven-demo \
        -Dsonar.qualitygate.wait=true -Dsonar.qualitygate.timeout=300"
}
```

`qualitygate.wait=true` 会让 scanner **阻塞**到分析完成并回查结果；不加的话 scanner 提交完就返回 0，无论门禁过不过流水线都是绿——这是最常见的「门禁形同虚设」。

## 5 自检

```bash
# ① 服务活着
curl -s -o /dev/null -w '%{http_code}\n' https://sonar.corp.local/api/system/status
# 看到什么算成功：200

# ② 系统状态
curl -s https://sonar.corp.local/api/system/status | head -c 120
# 看到什么算成功："status":"UP"

# ③ 项目存在
curl -s -u "$SONAR_TOKEN:" 'https://sonar.corp.local/api/projects/search?projects=com.corp:maven-demo' | head -c 200
# 看到什么算成功：返回 components 数组，非空

# ④ 门禁当前结论
curl -s -u "$SONAR_TOKEN:" 'https://sonar.corp.local/api/qualitygates/project_status?projectKey=com.corp:maven-demo' | grep -o '"status":"[A-Z]*"'
# 看到什么算成功："status":"OK"（或 ERROR，说明真的没过）

# ⑤ token 有效
curl -s -u "$SONAR_TOKEN:" https://sonar.corp.local/api/authentication/validate
# 看到什么算成功：{"valid":true}
```

## 6 相关

- [sonarqube 说明](../01-guide/sonarqube-说明.md)
- [SonarQube 与 Artifactory](../02-install/Sonar与Artifactory.md)
- [Jenkins 集成 SonarQube](../../jenkins/07-config/Jenkins集成SonarQube.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [artifactory 对接](../../artifactory/09-interop/artifactory-对接.md)
