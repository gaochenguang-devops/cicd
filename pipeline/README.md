# pipeline/ —— CI/CD 配置与模板

流水线本体（Jenkins 共享库、示例项目、GitLab 侧配置、新项目模板）全部收在这里。**运行时真正执行的代码在 GitLab 仓库里**，本目录是它们的源与快照。

## 1. 三个子目录

| 子目录 | 原位置 | 文件 | 是什么 | 怎么用 |
|---|---|---|---|---|
| `jenkins/shared-library/` | `jenkins-pipeline/shared-library/` | 19 | Jenkins 全局共享库：`vars/` 里 12 个阶段步骤（`checkImageScan`、`buildReleasePackage`、`publishReleaseToGitLab` 等） | Jenkins 已配置从 GitLab 的 `shared-library` 仓库加载；改完要 push 到 GitLab 才生效 |
| `jenkins/demo-maven/` | `jenkins-pipeline/demo-maven/` | 28 | 示例微服务工程 + `Jenkinsfile`（12 阶段主链路）+ Helm chart | 打 tag 触发流水线的那个仓库 |
| `jenkins/hello-nexus/` | `jenkins-pipeline/hello-nexus/` | 1312 | 另一条示例流水线（Nexus 制品链路，早期验证用），含大量历史快照 | 查历史用，非现役 |
| `gitlab-overlay/` | `repo-overlay/` | 3 | 要 **push 到 GitLab 项目仓库**的文件：`.gitlab-ci.yml`、`ci/publish-artifact.sh`、`sonar-project.properties` | MR 流水线（代码检查/单测/扫描）由这套配置驱动 |
| `templates/` | `ci-templates/` | 3 | 新项目脚手架：`demo-maven/{pom.xml,.gitlab-ci.yml,ci/mr-summary.py}` | 新项目照着复制 |

## 2. 一条流水线涉及哪几个地方

```
GitLab 项目仓库  .gitlab-ci.yml          ← pipeline/gitlab-overlay/.gitlab-ci.yml
      ↓ MR 触发
GitLab Runner    ci/ 脚本                ← pipeline/gitlab-overlay/ci/
      ↓ tag 触发
Jenkins          共享库 vars/*.groovy    ← pipeline/jenkins/shared-library/vars/
      ↓ 打包
制品包 bin/ docs/ manifest.txt md5sum.txt
```

改任何一环，**先改本目录，再 push 到对应 GitLab 仓库**。只改本地不会生效，这是最容易踩的坑。

## 3. 版本规则

- 镜像 tag 与制品版本统一为 `<tag>-<sha8>`（如 `1.0.74-73e98b6a`），**不含 Jenkins 构建号**
- 制品下载地址统一 `https://gitlab.corp.local/`，不用 IP
- 只在 push 带 tag 的提交时触发构建，无定时构建

## 4. 相关文档

- 流水线设计与 12 阶段说明：`docs/30-交付流水线/jenkins/08-设计/`
- 制品包结构与上传：`docs/30-交付流水线/release/`
- 共享库改动后的验证：`docs/30-交付流水线/jenkins/06-排障/`
