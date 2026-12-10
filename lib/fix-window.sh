# shellcheck shell=bash
# fix-window.sh —— 把 weston 的 X11 窗口钉成固定尺寸
#
# 背景：Android 的 surfaceflinger 在「显示尺寸变化」时会崩
#       （createOutputLayer 段错误，tombstone 里能看到），SF 一死整个 Android 重启。
#       所以给窗口设置 WM_NORMAL_HINTS 的 min=max，禁止交互式改大小。
#
# 用法: wdl _fix-window [宽 高]      NODECOR=1 连窗口装饰一起去掉

fix_window() {
    local W=${1:-1280} H=${2:-800} WIN=""
    have xdotool || return 0
    have xprop   || return 0

    for _ in $(seq 1 60); do
        WIN=$(xdotool search --class weston 2>/dev/null | head -1)
        [ -n "$WIN" ] && break
        sleep 0.5
    done
    [ -n "$WIN" ] || return 0

    # PMinSize(16) | PMaxSize(32) = 48：x, y, w, h, minw, minh, maxw, maxh
    xprop -id "$WIN" -f WM_NORMAL_HINTS 32i \
          -set WM_NORMAL_HINTS "48, 0, 0, $W, $H, $W, $H, $W, $H" >/dev/null 2>&1

    if [ "${NODECOR:-0}" = "1" ]; then
        xprop -id "$WIN" -f _MOTIF_WM_HINTS 32i \
              -set _MOTIF_WM_HINTS "2, 0, 0, 0, 0" >/dev/null 2>&1
    fi

    # 顺带拉回固定尺寸（可能被之前的拖拽改过）
    xdotool windowsize "$WIN" "$W" "$H" >/dev/null 2>&1
    return 0
}
