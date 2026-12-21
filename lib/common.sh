# shellcheck shell=bash
# common.sh —— 所有子命令共享的环境、日志与常用探测。
# 被 bin/wdl 和其它 lib 脚本 source；不要直接执行。

WDL_ROOT=${WDL_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
export WDL_ROOT
WAYDROID_BIN=${WAYDROID_BIN:-/usr/bin/waydroid}
SOCK=${WDL_SOCK:-waydroid-weston}
TARS_PKG=${TARS_PKG:-com.tars.link}

# 桌面会话（X11）里这些变量不一定有，统一补齐；已设置的不覆盖。
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/1000}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-$SOCK}"
export DISPLAY="${DISPLAY:-:1}"
export XAUTHORITY="${XAUTHORITY:-$XDG_RUNTIME_DIR/gdm/Xauthority}"

log()  { printf '[wdl] %s\n' "$*"; }
warn() { printf '[wdl] 警告: %s\n' "$*" >&2; }
die()  { printf '[wdl] 失败: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# sudo 一律非交互：没配免密就立刻失败，不要挂在密码提示上
asroot() { sudo -n "$@"; }

# 容器（LXC）PID；没跑时输出空
container_pid() {
    asroot lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null \
        | awk -F: '{print $2}' | tr -d ' '
}

unit_active() { systemctl --user is-active --quiet "$1" 2>/dev/null; }

# 容器内执行（带超时，避免卡死时把调用方一起拖死）
# 注意：不能写成 `timeout … asroot …`——asroot 是 shell 函数，timeout 没法执行函数（rc=127）。
csh() {
    local t=${CSH_TIMEOUT:-10}
    timeout "$t" sudo -n "$WAYDROID_BIN" shell -- "$@" 2>/dev/null
}

report_dir() {
    local d="$WDL_ROOT/.runtime/reports/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$d"
    printf '%s\n' "$d"
}
