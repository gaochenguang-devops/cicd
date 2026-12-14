#!/usr/bin/env bash
# 132.sh —— 校验入口薄壳，真正逻辑在同目录 132-verify.py
# 用 Python 是因为 bash 在 zstd/kubectl 管道上会卡死（实测 wchan=pipe_read）。
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="$HERE/132-verify.py"
[ -f "$PY" ] || PY="$HERE/132.py"
[ -f "$PY" ] || { echo "找不到 132-verify.py"; exit 2; }

if [ -x /usr/bin/python3 ]; then
  exec /usr/bin/python3 "$PY" "$@"
else
  exec python3 "$PY" "$@"
fi