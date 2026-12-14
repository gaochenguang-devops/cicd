# artifacts/ —— 已下载的制品包

从 GitLab Package Registry 下载回来的验收样本，用来证明制品包可以下载、校验、复现。

| 文件 | 版本 | 大小 | 说明 |
|---|---|---|---|
| `maven-demo-1.0.74-73e98b6a77cd.tar.gz` | 1.0.74-73e98b6a | 36 KB | 最近一次全链路验收的制品包（32 文件） |
| `maven-demo-1.0.9-c18fa270bb5e.tar.gz` | 1.0.9-c18fa270 | 36 KB | 早期版本，保留作对比 |

## 校验方式

```bash
# 结构 + manifest 字段 + md5 逐条比对
bash docs/30-交付流水线/release/10-脚本/release-verify.sh artifacts/maven-demo-1.0.74-73e98b6a77cd.tar.gz
```

看到 `结论：PASS=13 FAIL=0` 即为完整包。

> 这里只放**验收样本**，不放产物仓库。正式的制品下载地址是 `https://gitlab.corp.local/`（GitLab Package Registry），不要从本目录取包上生产。
