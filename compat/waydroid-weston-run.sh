#!/usr/bin/env bash
# compat/waydroid-weston-run.sh —— 兼容旧命令路径的薄包装（install.sh 会建 ~/.local/bin/waydroid-weston-run.sh -> 本文件）
set -euo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
exec "$ROOT/bin/wdl" _weston "$@"
