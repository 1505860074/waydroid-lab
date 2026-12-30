#!/usr/bin/env bash
# net-heal-rules.sh —— 只补回容器内被 Android netd 清掉的 pref 3000 策略路由（幂等）
#
# 背景（2026-12-21 实测）：
#   container 刚启动时 netd 会重刷策略路由表，把 waydroid-lab-network 在容器内
#   添加的 `pref 3000 to <SUBNET> lookup <TABLE>` 规则清掉（表里的路由还在，但规则没了）。
#   之后 app 的 UDP 9788 会落回 eth0 + waydroid0 NAT，源地址变成 192.168.240.x，
#   机器人回包回不到容器 → app 登录“连接超时”。
#   这个脚本只做「检查 + 补规则」，不重建 veth、不动 UI，可被 health/display/app 随时调用。
set -uo pipefail

asroot() { sudo -n "$@"; }

CPID=$(asroot lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null | awk -F: '{print $2}' | tr -d ' ')
[ -n "${CPID:-}" ] && [ -d "/proc/$CPID" ] || exit 0

added=0
ensure_link() {
    local guest=$1 subnet=$2 table=$3
    asroot nsenter -t "$CPID" -n -- ip link show "$guest" >/dev/null 2>&1 || return 0
    if asroot nsenter -t "$CPID" -n -- ip rule show 2>/dev/null | grep -qE "to ${subnet} lookup ${table}( |$)"; then
        return 0
    fi
    asroot nsenter -t "$CPID" -n -- ip rule add pref 3000 to "$subnet" lookup "$table" 2>/dev/null
    printf '[wdl-heal] 已补回策略路由: pref 3000 to %s lookup %s\n' "$subnet" "$table"
    added=$((added + 1))
}

# 宿主侧（wired）：wifi 的 DHCP 可能下发 10.88.60.143/32 等更优路由抢占有线直连网段，
# 容器从 wdb1 转发的包会被带出 wlo1 并被 ufw 丢弃（2026-12-21 实测）。
# 只对从 wdb1 进来、目标 10.88.60.0/23 的流量查表 4250 直走 enp2s0，不动宿主自身路由。
ensure_host_link() {
    local br=$1 upif=$2 subnet=$3 table=$4
    asroot ip link show "$br" >/dev/null 2>&1 || return 0
    asroot ip link show "$upif" >/dev/null 2>&1 || return 0
    asroot ip route replace "$subnet" dev "$upif" scope link table "$table" 2>/dev/null
    if asroot ip rule show 2>/dev/null | grep -qE "^100:[[:space:]].*to $subnet iif $br lookup $table( |$)"; then
        return 0
    fi
    asroot ip rule add pref 100 iif "$br" to "$subnet" lookup "$table" 2>/dev/null
    printf '[wdl-heal] 已补回宿主转发策略: pref 100 iif %s to %s lookup %s (dev %s)\n' "$br" "$subnet" "$table" "$upif"
    added=$((added + 1))
}
ensure_host_link wdb1 enp2s0 10.88.60.0/23 4250

# 热点侧
for s in 10.42.0.0/24; do ensure_link wdv1 "$s" 4243; done
# 有线侧（机器人所在网段 + 我们所在网段 + 经公司路由可达的机器人网段）
for s in 10.88.62.0/23 10.88.60.0/23 10.88.162.0/23; do ensure_link wdv3 "$s" 4244; done

[ "$added" -gt 0 ] && exit 0
exit 0
