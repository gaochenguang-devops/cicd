#!/usr/bin/env bash
# release —— 校验 GitLab 制品包（结构 + 清单 + md5）
# 用法：./release-verify.sh maven-demo-1.0.73-73e98b6a.tar.gz
# 期望结构：
#   release/ ├── bin/ │   └── myapp        ├── docs/ install|upgrade|rollback|README
#            ├── manifest.txt             └── md5sum.txt
set -u
PKG="${1:-}"
[ -z "$PKG" ] && { echo "用法：$0 <制品包.tar.gz>"; exit 2; }
[ -f "$PKG" ] || { echo "找不到 $PKG"; exit 2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
tar -xzf "$PKG" -C "$WORK" || { echo "FAIL 解包失败（包损坏）"; exit 1; }

# 兼容包内是否带 release/ 前缀
ROOT="$WORK"
[ -d "$WORK/release" ] && ROOT="$WORK/release"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  OK   %s\n' "$*"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$*"; }

echo "== 1. 必需路径 =="
for p in bin docs manifest.txt md5sum.txt; do
  [ -e "$ROOT/$p" ] && ok "$p 存在" || bad "$p 缺失"
done
for f in docs/README.md docs/install.md docs/upgrade.md docs/rollback.md; do
  [ -f "$ROOT/$f" ] && ok "$f 存在" || bad "$f 缺失"
done
BIN=$(ls "$ROOT/bin" 2>/dev/null | head -1)
[ -n "$BIN" ] && ok "bin/ 有可执行文件：$BIN" || bad "bin/ 为空"

echo "== 2. manifest.txt 内容 =="
if [ -f "$ROOT/manifest.txt" ]; then
  head -8 "$ROOT/manifest.txt" | sed 's/^/    /'
  for k in VERSION COMMIT BUILD_TIME IMAGE; do
    grep -q "^$k" "$ROOT/manifest.txt" && ok "含 $k" || bad "缺 $k"
  done
fi

echo "== 3. md5 校验（逐条比对）=="
if [ -f "$ROOT/md5sum.txt" ]; then
  ( cd "$ROOT" && md5sum -c md5sum.txt --quiet ) && ok "$(wc -l < "$ROOT/md5sum.txt") 条 md5 全部一致" || bad "md5 校验失败"
fi

echo
echo "结论：PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
