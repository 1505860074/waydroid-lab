#!/usr/bin/env bash
# net-up-all.sh —— 一次挂上容器需要的全部「真实地址」链路：
#   ① 热点侧：10.42.0.201/24  on wlo1    （bridge wdb0, veth wdv0/wdv1, table 4243）
#   ② 有线侧：10.88.62.252/23 on enp2s0  （bridge wdb1, veth wdv2/wdv3, table 4244）
#
# 单条链路失败不影响另一条；任一条失败则整体退出码非 0（便于 systemd 记录）。
# 可用 ONLY=hotspot|wired 只做一条。
set -uo pipefail
DIR=$(dirname "$(readlink -f "$0")")
ONLY=${ONLY:-all}
rc=0

run_link() {
    local name="$1"; shift
    if [ "$ONLY" != "all" ] && [ "$ONLY" != "$name" ]; then return 0; fi
    if ! env SKIP_SESSION_CHECK="${SKIP_SESSION_CHECK:-0}" "$@" "$DIR/net-up.sh"; then
        echo "[wdl-net] 链路 $name 失败: $*" >&2
        rc=1
    fi
}

run_link hotspot \
    BR=wdb0 HIP=10.42.0.254 GIP=10.42.0.201 SUBNET=10.42.0.0/24 \
    UPIF=wlo1 VHOST=wdv0 VGUEST=wdv1 TABLE=4243 STATE=/run/waydroid-lab.state

run_link wired \
    BR=wdb1 HIP=10.88.61.251 GIP=10.88.62.252 SUBNET=10.88.62.0/23 \
    EXTRA_SUBNETS="10.88.60.0/23 10.88.162.0/23" \
    UPIF=enp2s0 VHOST=wdv2 VGUEST=wdv3 TABLE=4244 \
    ONLINK_SUBNETS="10.88.60.0/23" HOST_TABLE=4250 STATE=/run/waydroid-lab-wired.state

# 容器启动时 netd 可能晚一点再刷掉策略规则；这里做一次补规则校验（幂等）。
"$DIR/net-heal-rules.sh" || true

exit "$rc"
