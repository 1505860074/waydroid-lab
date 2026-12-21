#!/usr/bin/env bash
# compat/waydroid-fix-window.sh —— 兼容旧命令路径的薄包装（install.sh 会建 ~/.local/bin/waydroid-fix-window.sh -> 本文件）
set -euo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
exec "$ROOT/bin/wdl" _fix-window "$@"
