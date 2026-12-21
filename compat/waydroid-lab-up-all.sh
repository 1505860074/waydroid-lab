#!/usr/bin/env bash
# compat/waydroid-lab-up-all.sh —— 兼容旧命令路径的薄包装（install.sh 会建 ~/.local/bin/waydroid-lab-up-all.sh -> 本文件）
set -euo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
exec "$ROOT/lib/net-up-all.sh" "$@"
