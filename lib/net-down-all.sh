#!/usr/bin/env bash
# net-down-all.sh —— 回退 up-all 挂上的两条链路（参数与 up-all 一一对应）。
# 用法: net-down-all.sh [--rm-bridge]   传 --rm-bridge 时连两个 bridge 一起删
set -uo pipefail
DIR=$(dirname "$(readlink -f "$0")")
EXTRA=()
[ "${1:-}" = "--rm-bridge" ] && EXTRA=(--rm-bridge)

env BR=wdb0 GIP=10.42.0.201 SUBNET=10.42.0.0/24 UPIF=wlo1 VHOST=wdv0 \
    STATE=/run/waydroid-lab.state "$DIR/net-down.sh" "${EXTRA[@]}"
env BR=wdb1 GIP=10.88.62.252 SUBNET=10.88.62.0/23 EXTRA_SUBNETS="10.88.60.0/23 10.88.162.0/23" UPIF=enp2s0 VHOST=wdv2 \
    ONLINK_SUBNETS="10.88.60.0/23" HOST_TABLE=4250 \
    STATE=/run/waydroid-lab-wired.state "$DIR/net-down.sh" "${EXTRA[@]}"
