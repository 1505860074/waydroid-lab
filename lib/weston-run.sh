#!/usr/bin/env bash
# weston-run.sh —— waydroid-weston.service 的 ExecStart
#
# 策略（2026-12-10 定）：
#   * 用户关窗口：weston 13 的 x11 后端会自己正常退出（rc=0）→ 停 UI/链路/容器，exit 0。
#   * weston 崩溃（rc≠0）→ **也不自动重启**（单元 Restart=no），只记录日志后 exit 0。
#     UI 会随 weston 停（Requires），会话与容器随之停，下次 wdl up 是冷启动（约 43 秒）；
#     CRASH_TEARDOWN=1 会额外显式撤链路/容器。
#
# 历史坑：
#   - 旧版收尾无条件 exit 1，导致「关一次弹一次」；
#   - 旧版想用「xdotool 连续 5 秒找不到窗口」判定关窗，但 weston 是立刻退出的，
#     进程一死循环就结束，永远攒不满 5 秒，那段判断实际是死代码。
#   - xdotool 在负载高时会偶发查不到窗口，所以仍要求“连续多秒”才走这条兜底路径。
set -uo pipefail

WDL_ROOT=${WDL_ROOT:-$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)}
# shellcheck source=./common.sh
. "$WDL_ROOT/lib/common.sh"

RENDERER=${RENDERER:-pixman}
GONE_LIMIT=${GONE_LIMIT:-5}   # 连续多少秒查不到窗口才认定被关闭

window_present() {
    # 三种方式任一命中就算“窗口在”，减少单点误判
    [ -n "$(xdotool search --class weston 2>/dev/null || true)" ] && return 0
    [ -n "$(xdotool search --name '^weston' 2>/dev/null || true)" ] && return 0
    have wmctrl && wmctrl -l 2>/dev/null | grep -qi weston && return 0
    return 1
}

/usr/bin/weston --backend=x11-backend.so --renderer="$RENDERER" --socket="$SOCK" \
    --config="$WDL_ROOT/weston.ini" \
    --width=1280 --height=800 --idle-time=0 &
WPID=$!

# systemd 主动 stop/restart 本单元时干净退出，别走“用户关窗口”分支
trap 'kill "$WPID" 2>/dev/null; wait "$WPID" 2>/dev/null; exit 0' TERM INT

SEEN=0
GONE=0
CLOSED=0
while kill -0 "$WPID" 2>/dev/null; do
    if window_present; then
        SEEN=1; GONE=0
    else
        GONE=$((GONE + 1))
    fi
    if [ "$SEEN" = 1 ] && [ "$GONE" -ge "$GONE_LIMIT" ]; then
        log "窗口已连续 ${GONE} 秒不存在 → 判定为用户关闭"
        CLOSED=1
        kill "$WPID" 2>/dev/null
        wait "$WPID" 2>/dev/null
        break
    fi
    sleep 1
done

if [ "$CLOSED" = 0 ]; then
    wait "$WPID" 2>/dev/null
    rc=$?
else
    rc=0
fi

if [ "$CLOSED" = 1 ] || { [ "$SEEN" = 1 ] && [ "$rc" = 0 ]; }; then
    log "判定为用户关闭窗口（rc=$rc）→ 停 UI / 链路 / 容器，不重启"
    systemctl --user stop waydroid-ui waydroid-lab-network 2>/dev/null
    asroot systemctl stop waydroid-container 2>/dev/null
    exit 0
fi

log "weston 崩溃退出 rc=$rc → 不自动重启（Restart=no）"
if [ "${CRASH_TEARDOWN:-0}" = "1" ]; then
    log "CRASH_TEARDOWN=1：崩溃后显式撤链路/容器"
    systemctl --user stop waydroid-ui waydroid-lab-network 2>/dev/null
    asroot systemctl stop waydroid-container 2>/dev/null
fi
# 一律 0 退出：即使单元里误配成 Restart=always 也不会被拉起。
# 真正的「不重启」由 waydroid-weston.service 的 Restart=no 兜底。
exit 0
