# shellcheck shell=bash
# display.sh —— 显示层 + 会话的起停（原 waydroid-start.sh / waydroid-gui.sh 合并）
# 被 `wdl up|down|renderer` source。

# 起整套（幂等）。$1 = 可选包名
display_up() {
    local pkg=${1:-} ok=0

    # 1) 容器（system 级单元，按需显式启动，绕开 D-Bus 激活的时序问题）
    if [ "$(systemctl is-active waydroid-container 2>/dev/null)" != "active" ]; then
        log "启动 waydroid-container"
        asroot systemctl start waydroid-container 2>/dev/null || true
        for _ in $(seq 1 30); do
            [ "$(systemctl is-active waydroid-container 2>/dev/null)" = "active" ] && break
            sleep 1
        done
    fi
    [ "$(systemctl is-active waydroid-container 2>/dev/null)" = "active" ] \
        || die "waydroid-container 起不来：journalctl -u waydroid-container -n 50"

    # 2) 显示后端 weston
    if ! unit_active waydroid-weston; then
        log "启动 weston（socket=$SOCK）"
        systemctl --user start waydroid-weston \
            || die "weston 起不来：journalctl --user -u waydroid-weston -n 50"
    fi
    for _ in $(seq 1 60); do [ -S "$XDG_RUNTIME_DIR/$SOCK" ] && break; sleep 0.5; done
    [ -S "$XDG_RUNTIME_DIR/$SOCK" ] \
        || die "wayland socket 没出现：$XDG_RUNTIME_DIR/$SOCK"

    # 3) 全屏 UI（会话由 show-full-ui 自己启动）
    if ! unit_active waydroid-ui; then
        log "启动 waydroid-ui"
        systemctl --user start waydroid-ui \
            || die "UI 起不来：journalctl --user -u waydroid-ui -n 50"
    fi

    # 4) 等 Android 真正可用：Session RUNNING 且平台服务能响应
    for _ in $(seq 1 90); do
        if "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING' \
           && timeout 8 "$WAYDROID_BIN" app list >/dev/null 2>&1; then
            ok=1; break
        fi
        sleep 2
    done
    [ "$ok" = 1 ] && log "Android 已就绪" || warn "Android 未在 180 秒内就绪，仍继续尝试"

    # 5) 真实地址链路
    #    注意：oneshot 单元 RemainAfterExit=yes，容器重建后它的 unit 状态仍是 active，
    #    但 veth 已经随旧 netns 消失。所以必须以「容器里真的有 wdv1/wdv3」为准，
    #    不能只看 unit 状态（2026-12-10 实测踩过：状态 active、链路其实断了）。
    if ! unit_active waydroid-lab-network; then
        log "挂真实地址链路（10.42.0.201 / 10.88.62.252）"
        systemctl --user start waydroid-lab-network 2>/dev/null || warn "链路单元启动失败，见 wdl logs"
    fi
    local cpid
    cpid=$(container_pid)
    if [ -n "${cpid:-}" ] && {
           ! asroot nsenter -t "$cpid" -n -- ip link show wdv1 >/dev/null 2>&1 ||
           ! asroot nsenter -t "$cpid" -n -- ip link show wdv3 >/dev/null 2>&1; }; then
        log "容器里缺 wdv1/wdv3（容器重建过），重挂链路"
        systemctl --user restart waydroid-lab-network 2>/dev/null || warn "链路重挂失败，见 wdl logs"
    fi

    # 5a) 容器启动时 Android netd 可能清掉容器内 pref 3000 策略路由（2026-12-21 实测），
    #     规则一丢 app 的 UDP 会走 eth0 NAT → 机器人回包到不了容器 → 登录连接超时。
    #     这里立即补一次；之后由 waydroid-health.timer 每分钟兜底。
    "$WDL_ROOT/bin/wdl" net heal 2>/dev/null || true

    # 5b) 健康检查定时器：只在本环境运行期间开，关窗时由 display_down 停掉
    systemctl --user start waydroid-health.timer 2>/dev/null || true

    # 6) 拉起 app 并确认真的到前台
    if [ -n "$pkg" ]; then
        local attempt
        for attempt in 1 2 3 4; do
            "$WAYDROID_BIN" app launch "$pkg" >/dev/null 2>&1
            for _ in $(seq 1 10); do
                sleep 3
                if csh dumpsys window | grep -q "$pkg"; then
                    # waydroid app launch 会把 waydroid.active_apps 设为包名（单窗口模式）；
                    # 该模式下 Waydroid HWC 把 Launcher3 列入黑名单，app 更新/被杀回到桌面时
                    # 会清空窗口导致整个界面空白。切回全屏 UI 模式（active_apps=Waydroid），
                    # 桌面始终可见（2026-12-28 实测）。注意必须用 /usr/bin/waydroid，避免命中 wdl shim。
                    "$WAYDROID_BIN" show-full-ui >/dev/null 2>&1 \
                        || warn "切回全屏 UI 模式失败（waydroid.active_apps 可能仍是 $pkg）"
                    log "$pkg 已在前台（第 $attempt 次尝试）"
                    return 0
                fi
            done
            log "$pkg 未到前台，重试（$attempt/4）"
        done
        die "启动 $pkg 失败：wdl doctor 抓现场"
    fi
    return 0
}

# 停整套（含容器，释放内存。按需模式的意义所在）
display_down() {
    systemctl --user stop waydroid-health.timer 2>/dev/null
    systemctl --user stop waydroid-lab-network 2>/dev/null
    systemctl --user stop waydroid-ui 2>/dev/null
    WAYLAND_DISPLAY=$SOCK "$WAYDROID_BIN" session stop 2>/dev/null
    systemctl --user stop waydroid-weston 2>/dev/null
    asroot systemctl stop waydroid-container 2>/dev/null
    log "已停止 waydroid-lab-network / waydroid-ui / waydroid-weston / 容器"
}

# 切换渲染后端：写成 drop-in，避免复制两份 ExecStart
renderer_main() {
    local r=${1:-}
    case "$r" in
        gl|pixman) ;;
        *) die "用法: wdl renderer gl|pixman" ;;
    esac
    local dropin="$HOME/.config/systemd/user/waydroid-weston.service.d/renderer.conf"
    mkdir -p "$(dirname "$dropin")"
    printf '[Service]\nEnvironment=RENDERER=%s\n' "$r" > "$dropin"
    systemctl --user daemon-reload
    log "已切到 $r 渲染（$dropin）；下次 wdl up 生效"
    if unit_active waydroid-weston; then
        warn "weston 正在运行，需 wdl down && wdl up 才会用新渲染"
    fi
}
