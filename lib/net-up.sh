#!/usr/bin/env bash
# net-up.sh —— 给 Waydroid 容器挂一条「真实局域网地址」链路（单链路，参数化）
#
# 拓扑（以热点为例，有线同理）：
#   机器人 10.42.0.1 ── wlo1 ── 宿主机 ── wdb0(bridge, 10.42.0.254/32) ── wdv0
#                                                                    │
#                                       Waydroid 容器 netns ── wdv1(10.42.0.201/24)
#
# 关键点：
#   * 宿主用**定点**代理 ARP（ip neigh proxy），只替这一个地址回答 ARP
#   * 宿主机 ip_route <GIP>/32 dev <BR>，把包转发进 bridge → 容器
#   * 容器内加 pref 3000 的策略路由（早于 Android netd 的 10000+ 规则），
#     使「去 <SUBNET> 的流量」走该 veth 且源地址固定 <GIP>（回包也能回去）
#
# 两条链路共用本脚本，用环境变量区分：
#   热点: BR=wdb0 GIP=10.42.0.201 SUBNET=10.42.0.0/24 UPIF=wlo1 VHOST=wdv0 VGUEST=wdv1 TABLE=4243
#   有线: BR=wdb1 GIP=10.88.62.252 SUBNET=10.88.62.0/23 EXTRA_SUBNETS=10.88.60.0/23 UPIF=enp2s0 VHOST=wdv2 VGUEST=wdv3 TABLE=4244
#
# 回退：net-down.sh
set -euo pipefail

WAYDROID_BIN=${WAYDROID_BIN:-/usr/bin/waydroid}

BR=${BR:-wdb0}                       # 专用 bridge
HIP=${HIP:-10.42.0.254}              # 宿主在 bridge 上的地址（/32，不占网段路由）
GIP=${GIP:-10.42.0.201}              # 容器在这条链路上的真实地址
SUBNET=${SUBNET:-10.42.0.0/24}       # 该链路的对端网段（容器内策略路由用）
EXTRA_SUBNETS=${EXTRA_SUBNETS:-}     # 额外也要走这条链路的网段（空格分隔）
VHOST=${VHOST:-wdv0}                 # veth 宿主端
VGUEST=${VGUEST:-wdv1}               # veth 容器端
TABLE=${TABLE:-4243}                 # 容器内独立路由表号
UPIF=${UPIF:-wlo1}                   # 宿主侧出口网卡
ONLINK_SUBNETS=${ONLINK_SUBNETS:-}   # 宿主强制从 UPIF 直出的网段（须为 UPIF 直连网段，空格分隔）
HOST_TABLE=${HOST_TABLE:-4250}       # 宿主侧独立路由表（只作用于从 BR 进来的流量）
STATE=${STATE:-/run/waydroid-lab.state}   # 记录原值，供 down 精确回退

log() { printf '[wdl-net:%s] %s\n' "$BR" "$*"; }
asroot() { sudo -n "$@"; }

# ---------------------------------------------------------------- 0. 前置检查
# SKIP_SESSION_CHECK=1 时只要求容器 netns 在（供 systemd 单元 / NM dispatcher 使用）
if [ "${SKIP_SESSION_CHECK:-0}" != "1" ]; then
    "$WAYDROID_BIN" status 2>/dev/null | grep -q "RUNNING" || {
        echo "Waydroid 容器/会话未运行。先: wdl up" >&2
        exit 1
    }
fi
asroot ip link show "$UPIF" >/dev/null 2>&1 || { echo "$UPIF 不存在" >&2; exit 1; }

# --------------------------------------------- 0b. 记录原值，供 down 脚本精确回退
if [ ! -f "$STATE" ]; then
    asroot tee "$STATE" >/dev/null <<EOF
IP_FORWARD=$(cat /proc/sys/net/ipv4/ip_forward)
EOF
    log "已记录原值到 $STATE"
fi

# ------------------------------------------------- 1. bridge / 转发 / 代理 ARP
asroot ip link show "$BR" >/dev/null 2>&1 || asroot ip link add "$BR" type bridge
asroot ip addr replace "$HIP/32" dev "$BR"
asroot ip link set "$BR" up
asroot sysctl -qw net.ipv4.ip_forward=1
# 容器 -> 局域网的 ARP：网桥上必须开 proxy_arp（guest 会直接 ARP 同网段任意地址）
asroot sysctl -qw "net.ipv4.conf.$BR.proxy_arp=1"
# 机器人 -> 容器 的 ARP：只替这一个地址做定点代理，
# 不打开 $UPIF 的全局 proxy_arp（否则本机会替整个网段应答 ARP）
asroot ip neigh replace proxy "$GIP" dev "$UPIF"
asroot ip route replace "$GIP/32" dev "$BR"

# 宿主转发策略（绕开宿主其它接口上更优的 /32 路由）：
# wifi 的 DHCP 可能下发目标 /32 路由（metric 0），比有线直连网段更优先；容器经 BR 转发的包
# 会被带到别的出口，而 ufw 只放行 BR<->UPIF，包直接丢在宿主（2026-12-21 实测 10.88.60.143）。
# 只对「从 BR 进来、目标在 ONLINK_SUBNETS 内」的流量查独立表走 UPIF，不改宿主自身路由。
for s in ${ONLINK_SUBNETS:-}; do
    asroot ip route replace "$s" dev "$UPIF" scope link table "$HOST_TABLE"
    if ! asroot ip rule show 2>/dev/null | grep -qE "^100:[[:space:]].*to $s iif $BR lookup $HOST_TABLE( |$)"; then
        asroot ip rule add pref 100 iif "$BR" to "$s" lookup "$HOST_TABLE"
    fi
done
[ -n "${ONLINK_SUBNETS:-}" ] && log "宿主转发策略: iif $BR to [$ONLINK_SUBNETS] -> table $HOST_TABLE (dev $UPIF)"

# ------------------------------------------------- 2. veth 一端进 bridge，一端进容器 netns
CPID=$(asroot lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null | awk -F: '{print $2}' | tr -d ' ')
[ -n "${CPID:-}" ] && [ -d "/proc/$CPID" ] || { echo "找不到 waydroid 容器的 PID（lxc-info 输出空）" >&2; exit 1; }

if asroot ip link show "$VHOST" >/dev/null 2>&1 && asroot nsenter -t "$CPID" -n -- ip link show "$VGUEST" >/dev/null 2>&1; then
    log "veth $VHOST <-> $VGUEST 已存在，跳过创建"
else
    # 清理可能残留的宿主端（旧容器 netns 销毁后容器端消失、宿主端有时会残留）
    if asroot ip link show "$VHOST" >/dev/null 2>&1; then
        asroot ip link del "$VHOST" 2>/dev/null || true
        log "清理残留 veth $VHOST"
    fi
    asroot ip link add "$VHOST" type veth peer name "$VGUEST"
    asroot ip link set "$VHOST" master "$BR"
    asroot ip link set "$VHOST" up
    asroot ip link set "$VGUEST" netns "$CPID"
    log "veth $VHOST <-> $VGUEST 已创建并接入容器 netns(pid=$CPID)"
fi

# ------------------------------------------------- 3. 容器内配地址 + 策略路由
# Android 的 netd 会给 app socket 打 fwmark 并只查自己的表；pref 3000 的 to-<SUBNET>
# 规则早于 netd 的 10000+ 规则，因此「去该网段」的流量稳定走这张表。
PREFIX=${SUBNET#*/}
asroot nsenter -t "$CPID" -n -- ip link set "$VGUEST" up
asroot nsenter -t "$CPID" -n -- ip addr replace "$GIP/$PREFIX" dev "$VGUEST"
for s in $SUBNET ${EXTRA_SUBNETS:-}; do
    asroot nsenter -t "$CPID" -n -- ip route replace "$s" dev "$VGUEST" src "$GIP" table "$TABLE"
    asroot nsenter -t "$CPID" -n -- ip rule del pref 3000 to "$s" 2>/dev/null || true
    asroot nsenter -t "$CPID" -n -- ip rule add pref 3000 to "$s" lookup "$TABLE"
done
log "容器内: $VGUEST=$GIP/$PREFIX, [$SUBNET ${EXTRA_SUBNETS:-}] -> table $TABLE (pref 3000)"

# ------------------------------------------------- 4. ufw 路由放行（幂等）
# ufw 默认 routed=deny，会挡掉 UPIF<->BR 的转发。只放行本环境这两个方向。
if asroot ufw status 2>/dev/null | grep -q "状态： 激活\|Status: active"; then
    asroot ufw route allow in on "$UPIF" out on "$BR" >/dev/null 2>&1 || true
    asroot ufw route allow in on "$BR" out on "$UPIF" >/dev/null 2>&1 || true
    log "ufw route: $UPIF <-> $BR 已放行"
fi

# ------------------------------------------- 4b. SSH 握手保护代理重定向（规避 SSHJ 0.37 竞态）
# 容器发往任意机器人 22 端口的流量交给 waydroid-ssh-proxy.py 处理：
# 它先放行机器人 banner，等客户端 KEXINIT 发出后再放行机器人 KEXINIT。
# 宿主机服务 waydroid-ssh-proxy.service 监听 12222 并用 SO_ORIGINAL_DST 找真实目标。
SSH_GUARD_PORT=${SSH_GUARD_PORT:-12222}
if asroot iptables -t nat -C PREROUTING -i "$BR" -p tcp --dport 22 \
        -j REDIRECT --to-ports "$SSH_GUARD_PORT" 2>/dev/null; then
    :
else
    asroot iptables -t nat -A PREROUTING -i "$BR" -p tcp --dport 22 \
        -j REDIRECT --to-ports "$SSH_GUARD_PORT"
    log "SSH guard: $BR :22 -> 127.0.0.1:$SSH_GUARD_PORT"
fi
if asroot ufw status 2>/dev/null | grep -q "状态： 激活\|Status: active"; then
    asroot ufw allow in on "$BR" from "$GIP" to any port "$SSH_GUARD_PORT" proto tcp \
        comment 'waydroid ssh guard' >/dev/null 2>&1 || true
fi

# ------------------------------------------------- 5. 自检（不需要机器人也能做的部分）
log "容器内地址:"; asroot nsenter -t "$CPID" -n -- ip -4 -br a show "$VGUEST"
log "宿主路由:"; ip route show "$GIP/32"
log "宿主定点代理: $(ip neigh show proxy 2>/dev/null | awk -v g="$GIP" '$1==g {print "有"}')  (dev $UPIF)"
log "完成。对端($SUBNET) 现在应能 ping $GIP，并向 $GIP:9788 主动发 UDP。"
log "现场验证: 对端 ping $GIP；宿主机 tcpdump -ni $BR 'host $GIP'"
