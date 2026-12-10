#!/usr/bin/env bash
# shim.sh —— 安装为 ~/.local/bin/waydroid
#
# 桌面图标里每个安卓 app 的 Exec 是 `waydroid app launch <包名>`，会命中本文件。
# 职责：
#   1) 补齐桌面会话缺的环境（X11 会话没有 WAYLAND_DISPLAY，而我们的 weston 用自定义 socket）；
#   2) 需要显示层的动作（app / show-full-ui / 无参）交给 `wdl up`，由它统一启动并验证前台。
#
# 注意：调用官方命令一律写 /usr/bin/waydroid，否则命中自己造成无限递归
#       （2026-12-10 踩过：几百个 `waydroid app list` 进程，冷启动看起来要 190 秒）。
set -uo pipefail

[ -n "${WAYDROID_SHIM_ACTIVE:-}" ] && exec /usr/bin/waydroid "$@"
export WAYDROID_SHIM_ACTIVE=1

WDL_ROOT=${WDL_ROOT:-$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)}
# shellcheck source=./common.sh
. "$WDL_ROOT/lib/common.sh"

case "${1:-}" in
    ""|show-full-ui)
        exec "$WDL_ROOT/bin/wdl" up
        ;;
    app)
        if [ "${2:-}" = launch ] && [ -n "${3:-}" ]; then
            exec "$WDL_ROOT/bin/wdl" up "$3"
        fi
        ;;
esac

exec /usr/bin/waydroid "$@"
