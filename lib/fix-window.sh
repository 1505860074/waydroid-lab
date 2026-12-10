# shellcheck shell=bash
# fix-window.sh —— 把 weston 的 X11 窗口钉成固定尺寸（禁止交互式改大小）
#
# 背景：Android 的 surfaceflinger 在「显示尺寸变化」时会崩
#       （composer / createOutputLayer 段错误），SF 一死整个 Android 重启。
#       所以必须在窗口层面禁止改尺寸。
#
# 2026-12-10 的重要发现：
#       旧实现用 `xprop -f WM_NORMAL_HINTS 32i -set ...`，写出来的是
#       `WM_NORMAL_HINTS(INTEGER)`；而 mutter 只认 `WM_SIZE_HINTS` 类型，
#       于是尺寸锁**从未生效**（实测 xdotool 能把 1280x800 改成 1000x700，
#       _NET_WM_ALLOWED_ACTIONS 里一直有 _NET_WM_ACTION_RESIZE）。
#       改用 Xlib 的 XSetWMNormalHints（lib/x11-sizehints.py）后，
#       RESIZE / MAXIMIZE / FULLSCREEN 从允许动作里消失，外部强改也被钳住。
#
# 用法: wdl _fix-window [宽 高]      NODECOR=1 连窗口装饰一起去掉

fix_window() {
    local W=${1:-1280} H=${2:-800} WIN="" helper
    local root=${WDL_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}

    helper="$root/lib/x11-sizehints.py"
    [ -f "$helper" ] || { warn "找不到 $helper"; return 1; }
    have python3 || { warn "需要 python3 才能设置 WM_SIZE_HINTS"; return 1; }
    have xdotool || return 0

    for _ in $(seq 1 60); do
        WIN=$(xdotool search --class weston 2>/dev/null | head -1)
        [ -n "$WIN" ] && break
        sleep 0.5
    done
    [ -n "$WIN" ] || return 0

    local args=("$WIN" "$W" "$H")
    [ "${NODECOR:-0}" = "1" ] && args+=(--nodecor)
    python3 "$helper" "${args[@]}" || { warn "设置窗口尺寸锁失败（WIN=$WIN ${W}x${H}）"; return 1; }
    return 0
}
