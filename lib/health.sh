#!/usr/bin/env bash
# health.sh —— 显示层/会话/链路健康检查（waydroid-health.timer 每分钟调用）
#
# 与旧版的差别：
#   * 加入「修复防抖」：3 分钟内已经修过一次就只记录，不再连着重启，
#     避免在负载高、打点进行中被反复重启 UI 打断（重启一次 = 安卓会话重来）。
#   * 所有动作都打日志，事后能回答“这一分钟它到底动没动”。
set -uo pipefail

WDL_ROOT=${WDL_ROOT:-$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)}
# shellcheck source=./common.sh
. "$WDL_ROOT/lib/common.sh"

COOLDOWN=${WDL_HEALTH_COOLDOWN:-180}
STAMP=/run/user/1000/wdl-health.last-repair

# 0) 用户主动关了（weston 不在）→ 什么也不做，别把它拉起来
unit_active waydroid-weston || exit 0

repair_allowed() {
    local now last=0
    now=$(date +%s)
    [ -f "$STAMP" ] && last=$(cat "$STAMP" 2>/dev/null || echo 0)
    [ $((now - last)) -ge "$COOLDOWN" ] || return 1
    echo "$now" > "$STAMP"
    return 0
}

want_repair() {
    if repair_allowed; then
        return 0
    fi
    warn "$1（${COOLDOWN}s 内已修过一次，本轮只记录不动手）"
    return 1
}

# 1) 显示后端在、但 socket 丢了 → 重启 weston（老 UI 连的是死 socket，必须一起重启）
if [ ! -S "$XDG_RUNTIME_DIR/$SOCK" ]; then
    if want_repair "wayland socket 丢失"; then
        log "重启 weston（并连带重启 UI）"
        systemctl --user restart waydroid-weston
        for _ in $(seq 1 40); do [ -S "$XDG_RUNTIME_DIR/$SOCK" ] && break; sleep 0.25; done
        systemctl --user restart waydroid-ui 2>/dev/null
    fi
fi

# 1b) 窗口尺寸钉死（重启后 WM_NORMAL_HINTS 会丢，需重新设置）
"$WDL_ROOT/bin/wdl" _fix-window >/dev/null 2>&1

# 2) UI 不在 → 拉起
if ! unit_active waydroid-ui; then
    if want_repair "waydroid-ui 不在"; then
        log "拉起 waydroid-ui"
        systemctl --user start waydroid-ui
    fi
fi

# 3) 会话 STOPPED 但 UI 进程在 → 重启 UI 单元来重建会话
for _ in $(seq 1 20); do
    "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING' && break
    sleep 1
done
if ! "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
    if want_repair "会话未 RUNNING"; then
        log "重启 waydroid-ui 以重建会话"
        systemctl --user restart waydroid-ui
    fi
fi

# 4) 真实地址链路：veth 随容器 netns 重建而消失，不能只看 unit 状态
CPID=$(container_pid)
if [ -n "${CPID:-}" ]; then
    need=0
    asroot nsenter -t "$CPID" -n -- ip link show wdv1 >/dev/null 2>&1 || need=1
    asroot nsenter -t "$CPID" -n -- ip link show wdv3 >/dev/null 2>&1 || need=1
    if [ "$need" = 1 ] && want_repair "容器里缺 wdv1/wdv3"; then
        log "重挂两条真实地址链路"
        systemctl --user restart waydroid-lab-network
    fi
    # 4b) 容器内 pref 3000 策略路由：netd 可能在容器启动时清掉规则（2026-12-21 实测）。
    #     丢失后 app 的 UDP 会走 eth0 NAT，机器人回包进不来 → 登录连接超时。
    #     只补规则，不动 UI/不占修复防抖。
    "$WDL_ROOT/bin/wdl" net heal 2>/dev/null || true
fi

# 5) SSH 握手保护代理（系统级常驻服务；不在就拉起）
if ! systemctl is-active --quiet waydroid-ssh-proxy 2>/dev/null; then
    asroot systemctl start waydroid-ssh-proxy 2>/dev/null || true
fi
exit 0
