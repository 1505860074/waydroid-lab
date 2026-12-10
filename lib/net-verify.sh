#!/usr/bin/env bash
# net-verify.sh —— 在没有真机器人（wlo1 不在 10.42.0.0/24）时，用一个 netns 冒充机器人，
# 完整验证「机器人 → 10.42.0.201 → Waydroid 容器」这条真实地址链路的转发与 UDP 被动收包。
# 只在测试期间创建 fr0/fakerobot，结束自动清理；不碰 wlo1/enp2s0。
set -uo pipefail
NS=fakerobot
FR0=fr0
GIP=10.42.0.201
BR=wdb0
PORT=${PORT:-19788}  # 验证用 UDP 端口：默认 19788，避免抢 app 真正监听的 9788
TPORT=${TPORT:-8788}

asroot(){ sudo -n "$@"; }
ok(){ printf '  [OK] %s\n' "$*"; }
bad(){ printf '  [FAIL] %s\n' "$*"; }

CPID=$(asroot lxc-info -P /var/lib/waydroid/lxc -n waydroid -p 2>/dev/null | awk -F: '{print $2}' | tr -d ' ')
[ -n "${CPID:-}" ] || { echo "容器没跑"; exit 1; }

cleanup(){
  asroot ufw route delete allow in on $FR0 out on $BR >/dev/null 2>&1
  asroot ufw route delete allow in on $BR out on $FR0 >/dev/null 2>&1
  asroot ip netns del $NS 2>/dev/null
  asroot ip link del $FR0 2>/dev/null
}
trap cleanup EXIT

# 0. 清掉可能的残留
cleanup

# 1. “机器人” netns：fr1=10.42.0.99/24；宿主 fr0=10.42.0.1/24（代 wlo1）
asroot ip netns add $NS
asroot ip link add $FR0 type veth peer name fr1
asroot ip link set fr1 netns $NS
asroot ip addr replace 10.42.0.1/24 dev $FR0
asroot ip link set $FR0 up
asroot ip netns exec $NS ip addr replace 10.42.0.99/24 dev fr1
asroot ip netns exec $NS ip link set fr1 up
asroot ip netns exec $NS ip link set lo up
asroot sysctl -qw net.ipv4.conf.$FR0.proxy_arp=1
asroot ufw route allow in on $FR0 out on $BR >/dev/null 2>&1
asroot ufw route allow in on $BR out on $FR0 >/dev/null 2>&1
echo "== 拓扑: fakerobot(10.42.0.99) -- fr0(10.42.0.1) -- 宿主 -- $BR -- 容器($GIP) =="

echo "== 1) 机器人 -> 容器 ping（考 proxy_arp + 转发）=="
asroot ip netns exec $NS ping -c3 -W1 -I 10.42.0.99 $GIP | tail -2
asroot ip netns exec $NS ping -c3 -W1 -I 10.42.0.99 $GIP >/dev/null 2>&1 && ok "机器人能 ping 通 $GIP" || bad "机器人 ping 不通 $GIP"

echo "== 2) 容器 -> 机器人 ping（考容器内策略路由/源地址）=="
asroot nsenter -t "$CPID" -n -- ping -c3 -W1 -I $GIP 10.42.0.99 | tail -2

echo "== 3) 机器人主动向容器 UDP $PORT 发包（被动收包；不自带 app 的 9788）=="
# 容器 netns 内起一个 UDP 监听（证明包进入了容器的网卡与协议栈）
asroot env PORT="$PORT" nsenter -t "$CPID" -n -- timeout 8 python3 - <<'PY' > /tmp/opencode/wd-udp-recv.log 2>&1 &
import socket
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
s.bind(("0.0.0.0",int(__import__("os").environ.get("PORT","9788"))))
s.settimeout(6)
print("listening",flush=True)
try:
    while True:
        d,a=s.recvfrom(2048); print("GOT",a,d[:32],flush=True)
except Exception as e:
    print("end",e,flush=True)
PY
sleep 1
asroot env PORT="$PORT" ip netns exec $NS python3 - <<'PY'
import socket,time
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
s.bind(("10.42.0.99",0))
for i in range(3):
    s.sendto(b"robot-udp-%d"%i,("10.42.0.201",int(__import__("os").environ.get("PORT","9788")))); time.sleep(0.2)
print("sent 3 udp")
PY
sleep 2
cat /tmp/opencode/wd-udp-recv.log
grep -c GOT /tmp/opencode/wd-udp-recv.log | grep -qx 3 && ok "容器在 10.42.0.201:$PORT 收到机器人 UDP" || bad "UDP 未全部到达"

echo "== 3b) 机器人 TCP 连容器 $TPORT（app 的 TCP 口）=="
asroot env TPORT="$TPORT" nsenter -t "$CPID" -n -- timeout 6 python3 -u -c "
import socket
s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
s.bind(('0.0.0.0',int(__import__('os').environ.get('TPORT','8788'))));s.listen(1);s.settimeout(4);print('listen',flush=True)
try:
    c,a=s.accept();print('ACCEPT',a,flush=True);c.close()
except Exception: print('end',flush=True)
" > /tmp/opencode/wd-tcp.log 2>&1 &
sleep 1
asroot env TPORT="$TPORT" ip netns exec $NS timeout 3 python3 -c "
import socket
s=socket.socket();s.settimeout(2)
try: s.connect(('$GIP',int(__import__('os').environ.get('TPORT','8788')))); print('connect ok')
except Exception as e: print('connect fail',e)"
sleep 1; cat /tmp/opencode/wd-tcp.log

echo "== 4) 容器 -> 外网（宿主有外网时）=="
asroot nsenter -t "$CPID" -n -- ping -c2 -W2 223.5.5.5 >/dev/null 2>&1 && ok "容器可访问外网" || bad "容器访问外网失败"
echo "== 完成 =="
