#!/usr/bin/env bash
# compat/waydroid-gui.sh —— 兼容旧命令路径的薄包装（install.sh 会建 ~/.local/bin/waydroid-gui.sh -> 本文件）
set -euo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
if [ "${1:-}" = "--stop" ]; then exec "$ROOT/bin/wdl" down; fi
case "${RENDERER:-}" in gl|pixman) "$ROOT/bin/wdl" renderer "$RENDERER" >/dev/null ;; esac
exec "$ROOT/bin/wdl" up
