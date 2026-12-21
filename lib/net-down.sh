#!/usr/bin/env bash
# net-down.sh —— 完整回退 net-up.sh 做的所有系统侧改动（单链路，参数化）。
# 用法: net-down.sh [--rm-bridge]
#   BR=wdb0 GIP=10.42.0.201 SUBNET=10.42.0.0/24 UPIF=wlo1 VHOST=wdv0 STATE=/run/waydroid-lab.state
#   BR=wdb1 GIP=10.88.62.252 SUBNET=10.88.62.0/23 EXTRA_SUBNETS=10.88.60.0/23 UPIF=enp2s0 VHOST=wdv2 STATE=/run/waydroid-lab-wired.state
set -uo pipefail

BR=${BR:-wdb0}
GIP=${GIP:-10.42.0.201}
SUBNET=${SUBNET:-10.42.0.0/24}
EXTRA_SUBNETS=${EXTRA_SUBNETS:-}
VHOST=${VHOST:-wdv0}
UPIF=${UPIF:-wlo1}
ONLINK_SUBNETS=${ONLINK_SUBNETS:-}
HOST_TABLE=${HOST_TABLE:-4250}
STATE=${STATE:-/run/waydroid-lab.state}

log() { printf '[wdl-net:%s] %s\n' "$BR" "$*"; }
asroot() { sudo -n "$@"; }

# 1. 容器内策略规则（能进 netns 就删；进不去也不影响，netns 销毁后自然失效）
CPID=$(asroot lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null | awk -F: '{print $2}' | tr -d ' ')
if [ -n "${CPID:-}" ] && [ -d "/proc/$CPID" ]; then
    for s in $SUBNET ${EXTRA_SUBNETS:-}; do
        asroot nsenter -t "$CPID" -n -- ip rule del pref 3000 to "$s" 2>/dev/null || true
    done
fi

# 2. veth（删宿主端，容器端随之消失）
asroot ip link del "$VHOST" 2>/dev/null && log "veth $VHOST 已删除"

# 3. 宿主路由 + 定点代理 ARP + ip_forward（恢复原值）
asroot ip route del "$GIP/32" dev "$BR" 2>/dev/null
asroot ip neigh del proxy "$GIP" dev "$UPIF" 2>/dev/null
for s in ${ONLINK_SUBNETS:-}; do
    while asroot ip rule del pref 100 iif "$BR" to "$s" lookup "$HOST_TABLE" 2>/dev/null; do :; done
    asroot ip route del "$s" dev "$UPIF" table "$HOST_TABLE" 2>/dev/null || true
done
if [ -f "$STATE" ]; then
    # shellcheck disable=SC1090
    . "$STATE"
    asroot sysctl -qw "net.ipv4.ip_forward=${IP_FORWARD:-1}"
    asroot rm -f "$STATE"
    log "已恢复 ip_forward 原值并删除 $STATE"
fi

# 4. ufw 路由规则
if asroot ufw status 2>/dev/null | grep -q "状态： 激活\|Status: active"; then
    asroot ufw route delete allow in on "$UPIF" out on "$BR" >/dev/null 2>&1 || true
    asroot ufw route delete allow in on "$BR" out on "$UPIF" >/dev/null 2>&1 || true
fi

# 4b. SSH 握手保护代理重定向 + 放行
SSH_GUARD_PORT=${SSH_GUARD_PORT:-12222}
asroot iptables -t nat -D PREROUTING -i "$BR" -p tcp --dport 22 \
    -j REDIRECT --to-ports "$SSH_GUARD_PORT" 2>/dev/null || true
if asroot ufw status 2>/dev/null | grep -q "状态： 激活\|Status: active"; then
    asroot ufw delete allow in on "$BR" from "$GIP" to any port "$SSH_GUARD_PORT" proto tcp \
        >/dev/null 2>&1 || true
fi

# 5. 可选：删 bridge（wdb0 是 12-09 之前 tarslab 留下的空桥，默认保留）
if [ "${1:-}" = "--rm-bridge" ]; then
    asroot ip link del "$BR" 2>/dev/null && log "bridge $BR 已删除"
fi

log "已回退。宿主默认路由/地址未受影响。"
