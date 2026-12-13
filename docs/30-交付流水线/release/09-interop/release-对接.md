---
title: release 对接
service: release
type: interop
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/release/
  - scripts/release/
---

# release 对接

## 1 我在链路里的位置

**L4 的「最后一公里」：把一次构建变成可交付、可下载的制品包。** 我不部署，只打包与归档。

```
Jenkins（构建完成，等待确认）
   │ 人工点「确认构建制品」
   ▼
release（打包脚本）
   ├── 取镜像引用 → manifest.txt
   ├── 取 docs（README/install/upgrade/rollback）
   ├── 取脚本（install/upgrade/rollback）
   ├── 生成 md5sum.txt
   └── tar.gz → GitLab 通用包仓库
        ▼
   https://gitlab.corp.local/.../packages  （可下载，md5 可校验）
```

## 2 上下游

| 方向 | 对象 | 接口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | Jenkins | 构建产物 + 版本号 | — | 无包可打 |
| 上游 | Harbor | 镜像 tag 存在性 | robot | manifest 指向不存在的镜像 |
| 上游 | 代码仓库 | `docs/`、`bin/`、脚本 | — | 包内文档缺失 |
| 下游 | GitLab 包仓库 | `POST /packages/generic/release/<ver>/<file>` | `GITLAB_PAT` | 上传 404/401 |
| 下游 | 用户/客户 | 下载 + `md5sum -c` | GitLab 登录 | — |

## 3 制品包结构（固化）

```
maven-demo-v1.2.6-c18fa270/
├── bin/
│   └── myapp
├── docs/
│   ├── README.md
│   ├── install.md
│   ├── upgrade.md
│   └── rollback.md
├── manifest.txt
└── md5sum.txt
```

| 文件 | 必须写什么 |
|---|---|
| `manifest.txt` | 每个文件的用途 + 镜像完整引用 + 版本号来源（tag@sha） |
| `md5sum.txt` | `md5sum` 输出格式，可直接 `md5sum -c md5sum.txt` |
| `docs/install.md` | 覆盖二进制 / docker / k8s / helm 四种部署方式 |
| `docs/upgrade.md` | 从上一版本升到当前版本，含回退触发条件 |
| `docs/rollback.md` | 回到指定版本，含数据兼容性判断 |

## 4 关键配置

```bash
# 打包（版本号只来自 tag + sha8）
VER="v1.2.6-$(git rev-parse --short=8 HEAD)"
tar czf maven-demo-$VER.tar.gz -C staging .
(cd staging && md5sum $(find . -type f | sed 's|^\./||' | sort) > md5sum.txt)

# 上传（必须用域名，不用 IP）
curl --fail --header "PRIVATE-TOKEN: $GITLAB_PAT" \
  --upload-file maven-demo-$VER.tar.gz \
  "https://gitlab.corp.local/api/v4/projects/$PROJECT_ID/packages/generic/release/$VER/maven-demo-$VER.tar.gz"
# 看到什么算成功：HTTP 201 + {"message":"201 Created"}
```

## 5 自检

```bash
# ① 包在不在
curl -s -H "PRIVATE-TOKEN: $GITLAB_PAT" \
  "https://gitlab.corp.local/api/v4/projects/$PROJECT_ID/packages?package_type=generic" \
  | grep -o "\"version\":\"$VER\""
# 看到什么算成功：输出该版本

# ② 能下载且大小一致
curl -s -H "PRIVATE-TOKEN: $GITLAB_PAT" -o /tmp/x.tar.gz \
  "https://gitlab.corp.local/api/v4/projects/$PROJECT_ID/packages/generic/release/$VER/maven-demo-$VER.tar.gz"
ls -l /tmp/x.tar.gz
# 看到什么算成功：大小与打包时一致，不是 0 或 HTML 错误页

# ③ 包内结构正确
tar tzf /tmp/x.tar.gz | head -10
# 看到什么算成功：bin/ docs/ manifest.txt md5sum.txt 齐全

# ④ md5 自校验
tar xzf /tmp/x.tar.gz -C /tmp/rel && (cd /tmp/rel && md5sum -c md5sum.txt | tail -3)
# 看到什么算成功：全部 OK

# ⑤ 版本号里没有构建号
echo $VER | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+-[0-9a-f]{8}$' && echo OK
# 看到什么算成功：OK
```

## 6 相关

- [release 说明](../01-guide/release-说明.md)
- [部署与回滚](../06-runbook/部署与回滚.md)
- [制品交付与端到端验收](../08-design/制品交付与端到端验收.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [jenkins 对接](../../jenkins/09-interop/jenkins-对接.md)
