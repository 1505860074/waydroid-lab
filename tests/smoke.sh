#!/usr/bin/env bash
# smoke.sh —— 不依赖机器人的冒烟检查（机器人侧验收见 wdl net verify）
# 用法: tests/smoke.sh [--net]
set -uo pipefail
ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
WDL="$ROOT/bin/wdl"
ok=0; bad=0
pass() { printf '  [OK]   %s\n' "$*"; ok=$((ok + 1)); }
fail() { printf '  [FAIL] %s\n' "$*"; bad=$((bad + 1)); }
chk()  { if eval "$1" >/dev/null 2>&1; then pass "$2"; else fail "$2"; fi; }

echo "== 1) 单元 =="
for u in waydroid-weston waydroid-ui waydroid-lab-network; do
    chk "systemctl --user is-active --quiet $u" "$u 在跑"
done
chk "systemctl is-active --quiet waydroid-container" "waydroid-container 在跑"

echo "== 2) 会话与显示 =="
chk "/usr/bin/waydroid status | grep -q 'Session:.*RUNNING'" "Session RUNNING"
chk "[ -S /run/user/1000/waydroid-weston ]" "wayland socket 存在"
chk "xdotool search --class weston | head -1 | grep -q ." "weston 窗口存在"

echo "== 3) 真实地址链路 =="
chk "ip route show 10.42.0.201/32 | grep -q ." "宿主路由 10.42.0.201/32"
chk "ip route show 10.88.61.252/32 | grep -q ." "宿主路由 10.88.61.252/32"
chk "ip neigh show proxy | grep -q 10.42.0.201" "定点代理 10.42.0.201"
chk "ip neigh show proxy | grep -q 10.88.61.252" "定点代理 10.88.61.252"

echo "== 4) 容器内 =="
CPID=$(sudo -n lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null | awk -F: '{print $2}' | tr -d ' ')
if [ -n "${CPID:-}" ]; then
    chk "sudo -n nsenter -t $CPID -n -- ip link show wdv1" "wdv1 存在"
    chk "sudo -n nsenter -t $CPID -n -- ip link show wdv3" "wdv3 存在"
    chk "sudo -n nsenter -t $CPID -n -- ip rule show | grep -q 'lookup 424'" "策略路由 pref 3000（lookup 4243/4244）"
else
    fail "拿不到容器 PID"
fi

if [ "${1:-}" = "--net" ]; then
    echo "== 5) 端到端（netns 冒充机器人）=="
    "$ROOT/lib/net-verify.sh"
fi

echo
printf '合计: %d 通过, %d 失败\n' "$ok" "$bad"
[ "$bad" -eq 0 ]
