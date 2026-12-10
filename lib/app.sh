# shellcheck shell=bash
# app.sh —— 安卓侧的日常动作

app_main() {
    local sub=${1:-list} apk
    shift || true
    case "$sub" in
        list)
            "$WAYDROID_BIN" app list
            ;;
        launch)
            [ -n "${1:-}" ] || die "用法: wdl app launch <包名>"
            # shellcheck source=./display.sh
            . "$WDL_ROOT/lib/display.sh"
            display_up "$1"
            ;;
        install)
            apk=${1:-}
            [ -n "$apk" ] || die "用法: wdl app install <apk 路径>"
            [ -f "$apk" ] || die "文件不存在: $apk"
            # 注意：`waydroid app install` 依赖 binder 平台服务，会话 FROZEN 时会静默失败，
            # 所以一律走 pm install（需要 root）。
            "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING' \
                || die "会话没起，先 wdl up"
            asroot cp "$apk" "$HOME/.local/share/waydroid/data/local/tmp/wdl-install.apk" \
                || die "复制 apk 失败"
            asroot "$WAYDROID_BIN" shell -- pm install -r -g /data/local/tmp/wdl-install.apk
            ;;
        *)
            die "用法: wdl app list|launch <包名>|install <apk>"
            ;;
    esac
}
