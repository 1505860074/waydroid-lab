# shellcheck shell=bash
# status.sh —— 一眼看全：单元 / 会话 / 显示 / 链路

status_main() {
    local u r w
    echo "== 单元 =="
    for u in waydroid-weston waydroid-ui waydroid-lab-network waydroid-health.timer; do
        printf '  %-26s %s\n' "$u" "$(systemctl --user is-active "$u" 2>/dev/null)"
    done
    printf '  %-26s %s\n' waydroid-container "$(systemctl is-active waydroid-container 2>/dev/null)"

    echo
    echo "== 会话 =="
    "$WAYDROID_BIN" status 2>/dev/null | sed 's/^/  /' || echo "  waydroid status 失败"

    echo
    echo "== 转译层 =="
    local base_br cfg_br live_br
    base_br=$(asroot grep -m1 '^ro\.dalvik\.vm\.native\.bridge=' /var/lib/waydroid/waydroid_base.prop 2>/dev/null | sed 's/^[^=]*=//' | tr -d '\r')
    cfg_br=$(asroot grep -m1 '^ro\.dalvik\.vm\.native\.bridge[[:space:]]*=' /var/lib/waydroid/waydroid.cfg 2>/dev/null | sed 's/^[^=]*=[[:space:]]*//' | tr -d '\r')
    if "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
        live_br=$(asroot timeout 8 "$WAYDROID_BIN" shell -- getprop ro.dalvik.vm.native.bridge 2>/dev/null | tr -d '\r\n')
    fi
    printf '  %-26s %s\n' base.prop "${base_br:-（空）}"
    printf '  %-26s %s\n' waydroid.cfg "${cfg_br:-（空）}"
    printf '  %-26s %s\n' 容器实际 "${live_br:-（未运行）}"

    echo
    echo "== 显示 =="
    if [ -S "$XDG_RUNTIME_DIR/$SOCK" ]; then
        echo "  socket:  $XDG_RUNTIME_DIR/$SOCK（在）"
    else
        echo "  socket:  $XDG_RUNTIME_DIR/$SOCK（不在）"
    fi
    if have xdotool; then
        w=$(xdotool search --class weston 2>/dev/null | head -1)
        echo "  窗口:    ${w:-无}"
    fi
    r=$(systemctl --user show waydroid-weston -p Environment --value 2>/dev/null \
        | tr ' ' '\n' | sed -n 's/^RENDERER=//p')
    echo "  渲染:    ${r:-pixman（默认）}"

    echo
    echo "== 真实地址链路 =="
    ip route show 10.42.0.201/32 2>/dev/null | sed 's/^/  /'
    ip route show 10.88.62.252/32 2>/dev/null | sed 's/^/  /'
    ip neigh show proxy 2>/dev/null | grep -E '10\.42\.0\.201|10\.88\.62\.252' | sed 's/^/  /' \
        || echo "  （无定点代理 ARP）"
    echo "  宿主入向转发策略（wdb1 入向绕过 WiFi /32 路由，表 4250）："
    { ip rule show 2>/dev/null | grep -E 'iif wdb[0-9]+ ' | sed 's/^/    /'; } \
        || echo "    （无）"

    echo
    echo "== 容器内策略路由（pref 3000，丢了会导致登录连接超时）=="
    local cpid
    cpid=$(container_pid 2>/dev/null || true)
    if [ -n "${cpid:-}" ]; then
        asroot nsenter -t "$cpid" -n -- ip rule show 2>/dev/null | grep '^3000:' | sed 's/^/  /' \
            || echo "  （无 3000 规则！跑 wdl net heal）"
    else
        echo "  （容器未运行）"
    fi

    echo
    echo "== SSH 握手保护代理 =="
    printf '  %-26s %s\n' waydroid-ssh-proxy "$(systemctl is-active waydroid-ssh-proxy 2>/dev/null)"
    asroot iptables -t nat -S PREROUTING 2>/dev/null | grep 12222 | sed 's/^/  /' \
        || echo "  （无 12222 重定向）"
}

logs_main() {
    local units=("$@")
    [ ${#units[@]} -eq 0 ] && units=(waydroid-weston waydroid-ui waydroid-lab-network waydroid-health)
    local args=() u
    for u in "${units[@]}"; do args+=(-u "$u"); done
    journalctl --user "${args[@]}" -n 80 --no-pager
    echo
    echo "== 换网时的链路重建日志（/var/log/waydroid-lab-dispatcher.log）=="
    asroot tail -20 /var/log/waydroid-lab-dispatcher.log 2>/dev/null || echo "（无）"
}
