# shellcheck shell=bash
# app.sh —— 安卓侧的日常动作（含固化后的 TarsLink 部署链路）

# 等待 app 安装后把临时 APK 清理掉；$1=包名
_app_print_version() {
    local pkg=$1 out
    out=$(asroot timeout 15 "$WAYDROID_BIN" shell -- dumpsys package "$pkg" 2>/dev/null | tr -d '\r' | \
        grep -E 'versionCode=|versionName=' | head -2)
    [ -n "$out" ] && printf '%s\n' "$out" | sed 's/^/  /'
}

app_main() {
    local sub=${1:-list} apk pkg="${TARS_PKG:-com.tars.link}"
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
        force-stop)
            [ -n "${1:-}" ] || die "用法: wdl app force-stop <包名>"
            asroot "$WAYDROID_BIN" shell -- am force-stop "$1" || die "force-stop 失败"
            log "已停止 $1"
            ;;
        install)
            local sha="" arg
            while [ $# -gt 0 ]; do
                case "$1" in
                    --sha256)
                        [ -n "${2:-}" ] || die "--sha256 需要哈希参数"
                        sha=$2; shift 2 ;;
                    -*) die "未知参数: $1" ;;
                    *)
                        [ -z "${apk:-}" ] || die "只能指定一个 APK"
                        apk=$1; shift ;;
                esac
            done
            [ -n "${apk:-}" ] || die "用法: wdl app install <apk> [--sha256 <hash>]"
            [ -f "$apk" ] || die "文件不存在: $apk"

            if [ -n "$sha" ]; then
                local got
                got=$(sha256sum "$apk" | awk '{print $1}')
                [ "$got" = "$sha" ] || die "SHA-256 不匹配：期望 $sha，实际 $got"
                log "SHA-256 校验通过"
            fi

            # 没起会话就先起整套（容器 → 显示层 → 真实地址链路）
            if ! "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
                log "会话未 RUNNING，先 wdl up"
                # shellcheck source=./display.sh
                . "$WDL_ROOT/lib/display.sh"
                display_up
            fi

            # 装前自检：确保策略路由规则在（netd 可能刚清掉）
            "$WDL_ROOT/bin/wdl" net heal 2>/dev/null || true

            # 安装前停掉旧进程，避免覆盖安装时仍在使用旧 so/apk
            asroot timeout 15 "$WAYDROID_BIN" shell -- am force-stop "$pkg" >/dev/null 2>&1 || true

            local tmp_host="$HOME/.local/share/waydroid/data/local/tmp/wdl-install.apk"
            local tmp_dev=/data/local/tmp/wdl-install.apk
            asroot cp "$apk" "$tmp_host" || die "复制 APK 到 $tmp_host 失败"
            asroot chmod 644 "$tmp_host" || true

            local out
            out=$(asroot timeout 600 "$WAYDROID_BIN" shell -- pm install -r -g "$tmp_dev" 2>&1 | tr -d '\r')
            asroot rm -f "$tmp_host" 2>/dev/null || true
            if ! printf '%s' "$out" | grep -q '^Success'; then
                printf '%s\n' "$out" >&2
                die "pm install 失败"
            fi
            log "安装成功：$apk"
            log "当前版本："
            _app_print_version "$pkg"
            ;;
        sync-urdf)
            local src=${1:-} model=${2:-} target_pkg=${3:-$pkg}
            [ -n "$src" ] && [ -n "$model" ] || die "用法: wdl app sync-urdf <本地目录> <型号> [包名]"
            [ -d "$src" ] || die "目录不存在: $src"
            [ -f "$src/robot.urdf" ] || die "目录里没有 robot.urdf: $src"
            local data_dir="$HOME/.local/share/waydroid/data"
            local app_files="$data_dir/media/0/Android/data/$target_pkg/files"
            local dst="$app_files/URDFCache/$model"
            [ -d "$app_files" ] || die "找不到 app 数据目录 $app_files（请先启动过 app）"
            asroot mkdir -p "$dst" || die "创建 $dst 失败"
            asroot cp -a "$src"/. "$dst"/ || die "复制 URDF 失败"
            # 属主取 files 目录的，保持与 app 一致（通常 u0_a127 / 10127:1078）
            local owner uid gid
            owner=$(asroot stat -c '%u:%g' "$app_files" 2>/dev/null || echo '10127:1078')
            uid=${owner%%:*}; gid=${owner##*:}
            asroot chown -R "$uid:$gid" "$dst" 2>/dev/null || true
            asroot find "$dst" -type d -exec chmod 2770 {} + 2>/dev/null || true
            asroot find "$dst" -type f -exec chmod 660 {} + 2>/dev/null || true
            log "已同步 URDFCache/$model -> $dst（属主 $owner）"
            ;;
        *)
            die "用法: wdl app list|launch <包名>|install <apk> [--sha256 <hash>]|sync-urdf <目录> <型号> [包名]|force-stop <包名>"
            ;;
    esac
}
