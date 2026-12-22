# shellcheck shell=bash
# bridge.sh —— ARM 转译层（libhoudini / libndk）状态、安装与回滚
# 本机（Intel）永久使用 libhoudini：同一 APK 在 libndk 0.2.3 下偶发 STL/Weld 异常，
# 切到 libhoudini 后对照 20 轮全部正常（见 docs/troubleshooting.md 第 10 节）。

WDL_BRIDGE_OVERLAY=${WDL_BRIDGE_OVERLAY:-/var/lib/waydroid/overlay}
WDL_WAYDROID_DIR=${WDL_WAYDROID_DIR:-/var/lib/waydroid}
WDL_HOUDINI_URL="https://github.com/supremegamers/vendor_intel_proprietary_houdini/archive/2f8f088671182e17e67321e098e8411a3972a628.zip"
WDL_HOUDINI_MD5="37fe0899f1e4da7f9a724cca1c1ab1ea"
WDL_CACHE_DIR=${WDL_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/waydroid-lab/downloads}
WDL_BACKUP_DIR=${WDL_BACKUP_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/waydroid-lab/backups}

_bridge_backup_root() {
    printf '%s' "$WDL_BACKUP_DIR"
}

# 从 prop/cfg 文件读取 key 的值（文件可能是 root 只读）
_bridge_read_prop() {
    local file=$1 key=$2
    asroot grep -m1 -E "^[[:space:]]*${key//./\\.}[[:space:]]*=" "$file" 2>/dev/null \
        | tail -1 | sed 's/^[^=]*=[[:space:]]*//' | tr -d '\r'
}

_bridge_status_main() {
    local base="$WDL_WAYDROID_DIR/waydroid_base.prop"
    local cfg="$WDL_WAYDROID_DIR/waydroid.cfg"
    local p_base p_cfg live mode flags spec

    p_base=$(_bridge_read_prop "$base" ro.dalvik.vm.native.bridge)
    p_cfg=$(_bridge_read_prop "$cfg" ro.dalvik.vm.native.bridge)

    echo "== 转译层属性（配置文件）=="
    printf '  %-38s %s\n' "$base" "${p_base:-（缺失/无此键）}"
    printf '  %-38s %s\n' "$cfg" "${p_cfg:-（缺失/无此键）}"

    echo
    echo "== 容器内实际生效（Session RUNNING 时）=="
    if "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
        live=$(asroot timeout 8 "$WAYDROID_BIN" shell -- getprop ro.dalvik.vm.native.bridge 2>/dev/null | tr -d '\r\n')
        flags=$(asroot timeout 8 "$WAYDROID_BIN" shell -- getprop ro.ndk_translation.flags 2>/dev/null | tr -d '\r\n')
        mode=$(asroot timeout 8 "$WAYDROID_BIN" shell -- getprop ndk_translation.mode 2>/dev/null | tr -d '\r\n')
        printf '  %-38s %s\n' "ro.dalvik.vm.native.bridge" "${live:-（空）}"
        printf '  %-38s %s\n' "ro.ndk_translation.flags" "${flags:-（空）}"
        printf '  %-38s %s\n' "ndk_translation.mode" "${mode:-（空）}"
    else
        echo "  （会话未 RUNNING；先 wdl up 再看实际生效值）"
    fi

    echo
    echo "== overlay 文件 =="
    for spec in \
        "lib64/libhoudini.so" \
        "lib/libhoudini.so" \
        "bin/houdini64" \
        "bin/houdini" \
        "etc/init/houdini.rc" \
        "lib64/libndk_translation.so" \
        "lib/libndk_translation.so" \
        "etc/init/ndk_translation.rc"; do
        if asroot test -f "$WDL_BRIDGE_OVERLAY/system/$spec"; then
            printf '  [x] %s\n' "$spec"
        else
            printf '  [ ] %s\n' "$spec"
        fi
    done

    echo
    echo "== 最近备份 =="
    local backups=()
    mapfile -t backups < <(ls -1dt "$(_bridge_backup_root)"/bridge-* 2>/dev/null | head -5 || true)
    if [ ${#backups[@]} -gt 0 ]; then
        printf '  %s\n' "${backups[@]}"
        echo "  回滚: wdl bridge rollback [备份目录]"
    else
        echo "  （无）"
    fi
}

# 把 libhoudini 所需的 props 写入 waydroid_base.prop（style=base）或 waydroid.cfg（style=cfg）
_bridge_write_houdini_props() {
    local file=$1 style=$2
    asroot test -f "$file" || die "找不到 $file（Waydroid 尚未初始化？）"
    asroot python3 - "$file" "$style" <<'PY'
import re
import sys

path, style = sys.argv[1], sys.argv[2]
props = {
    "ro.product.cpu.abilist": "x86_64,x86,arm64-v8a,armeabi-v7a,armeabi",
    "ro.product.cpu.abilist32": "x86,armeabi-v7a,armeabi",
    "ro.product.cpu.abilist64": "x86_64,arm64-v8a",
    "ro.dalvik.vm.native.bridge": "libhoudini.so",
    "ro.enable.native.bridge.exec": "1",
    "ro.vendor.enable.native.bridge.exec": "1",
    "ro.vendor.enable.native.bridge.exec64": "1",
    "ro.dalvik.vm.isa.arm": "x86",
    "ro.dalvik.vm.isa.arm64": "x86_64",
}
sep = " = " if style == "cfg" else "="

lines = open(path, "r", encoding="utf-8").read().splitlines()
seen = set()
key_re = re.compile(r"^\s*([^#;\[\s][^=]*?)\s*=")
for i, line in enumerate(lines):
    m = key_re.match(line)
    if not m:
        continue
    key = m.group(1).strip()
    if key in props:
        lines[i] = f"{key}{sep}{props[key]}"
        seen.add(key)

missing = [f"{k}{sep}{props[k]}" for k in props if k not in seen]
if missing:
    if style == "cfg":
        idx = None
        for i, line in enumerate(lines):
            if line.strip() == "[properties]":
                idx = i
                break
        if idx is None:
            lines.extend(["", "[properties]"])
            idx = len(lines) - 1
        end = len(lines)
        for i in range(idx + 1, len(lines)):
            if re.match(r"^\s*\[", lines[i]):
                end = i
                break
        lines[end:end] = missing
    else:
        lines.extend(missing)

with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")
PY
}

# 校验/下载 libhoudini 压缩包，stdout 输出可用路径
_bridge_resolve_houdini_zip() {
    local zip=${1:-} cached got
    if [ -n "$zip" ]; then
        [ -f "$zip" ] || die "找不到 libhoudini 包：$zip"
    else
        cached="$WDL_CACHE_DIR/libhoudini-a13.zip"
        if [ -f "$cached" ] && [ "$(md5sum "$cached" | awk '{print $1}')" = "$WDL_HOUDINI_MD5" ]; then
            zip=$cached
            log "使用已缓存的 libhoudini 包：$zip" >&2
        else
            mkdir -p "$WDL_CACHE_DIR" || die "创建缓存目录失败：$WDL_CACHE_DIR"
            zip=$cached
            log "下载 libhoudini（Android 13，约 72MB）：$WDL_HOUDINI_URL" >&2
            if have curl; then
                curl -L --fail --retry 2 -o "$zip.part" "$WDL_HOUDINI_URL" \
                    || { rm -f "$zip.part"; die "下载 libhoudini 失败（可手动下载后用 --zip 指定）"; }
            elif have wget; then
                wget -O "$zip.part" "$WDL_HOUDINI_URL" \
                    || { rm -f "$zip.part"; die "下载 libhoudini 失败（可手动下载后用 --zip 指定）"; }
            else
                die "需要 curl 或 wget 下载 libhoudini；也可用 --zip 指定本地包"
            fi
            mv -f "$zip.part" "$zip" || die "保存下载包失败：$zip"
        fi
    fi
    got=$(md5sum "$zip" | awk '{print $1}')
    [ "$got" = "$WDL_HOUDINI_MD5" ] \
        || die "libhoudini 包 MD5 不匹配：期望 $WDL_HOUDINI_MD5，实际 $got（文件 $zip）"
    printf '%s' "$zip"
}

_bridge_install_main() {
    local target=${1:-}
    [ -n "$target" ] || die "用法: wdl bridge install libhoudini [--zip <zip>] [--no-restart]"
    shift || true
    [ "$target" = "libhoudini" ] || die "目前只支持: wdl bridge install libhoudini（或 wdl bridge rollback 回滚）"

    local zip_arg="" no_restart=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --zip)
                [ -n "${2:-}" ] || die "--zip 需要文件路径"
                zip_arg=$2; shift 2 ;;
            --no-restart)
                no_restart=1; shift ;;
            *) die "未知参数: $1" ;;
        esac
    done

    asroot true 2>/dev/null || die "需要免密 sudo（操作 /var/lib/waydroid）"
    have unzip || die "缺少 unzip（sudo apt install unzip）"
    asroot test -f "$WDL_WAYDROID_DIR/waydroid_base.prop" \
        || die "找不到 $WDL_WAYDROID_DIR/waydroid_base.prop（Waydroid 尚未初始化？）"
    asroot test -f "$WDL_WAYDROID_DIR/waydroid.cfg" \
        || die "找不到 $WDL_WAYDROID_DIR/waydroid.cfg（Waydroid 尚未初始化？）"

    local zipfile backup tmp pb
    zipfile=$(_bridge_resolve_houdini_zip "$zip_arg") || exit 1
    log "libhoudini 包校验通过：$zipfile（MD5 $WDL_HOUDINI_MD5）"

    # 先停 App 与整套容器，避免替换 overlay 时仍有进程占用翻译层
    if "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
        asroot timeout 15 "$WAYDROID_BIN" shell -- am force-stop "${TARS_PKG:-com.tars.link}" >/dev/null 2>&1 || true
        sleep 1
    fi
    log "停止 Waydroid 容器/显示层（替换 overlay 前）"
    "$WDL_ROOT/bin/wdl" down >/dev/null 2>&1 || true

    backup="$(_bridge_backup_root)/bridge-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$backup" || die "创建备份目录失败：$backup"
    log "备份 overlay 与配置 -> $backup"
    asroot tar -C "$WDL_WAYDROID_DIR" -czf "$backup/overlay.tar.gz" overlay \
        || die "备份 overlay 失败"
    asroot cp -a "$WDL_WAYDROID_DIR/waydroid.cfg" "$backup/waydroid.cfg" \
        || die "备份 waydroid.cfg 失败"
    asroot cp -a "$WDL_WAYDROID_DIR/waydroid_base.prop" "$backup/waydroid_base.prop" \
        || die "备份 waydroid_base.prop 失败"
    printf 'created=%s\ntarget=libhoudini\nzip_md5=%s\nsource_zip=%s\n' \
        "$(date -Is)" "$WDL_HOUDINI_MD5" "$zipfile" > "$backup/meta.txt"
    asroot chown -R "$(id -u):$(id -g)" "$backup" 2>/dev/null || true

    tmp=$(mktemp -d) || die "创建临时目录失败"
    if ! unzip -q "$zipfile" -d "$tmp"; then
        rm -rf "$tmp"
        die "解压 libhoudini 包失败：$zipfile"
    fi
    pb=$(find "$tmp" -maxdepth 3 -type d -name prebuilts | head -1)
    if [ -z "${pb:-}" ]; then
        rm -rf "$tmp"
        die "libhoudini 包里找不到 prebuilts 目录"
    fi
    log "复制 libhoudini 到 $WDL_BRIDGE_OVERLAY/system"
    asroot mkdir -p "$WDL_BRIDGE_OVERLAY/system" || { rm -rf "$tmp"; die "创建 overlay/system 失败"; }
    asroot cp -a "$pb"/. "$WDL_BRIDGE_OVERLAY/system/" || { rm -rf "$tmp"; die "复制 libhoudini 文件失败"; }
    rm -rf "$tmp"

    # 统一属主/权限（bin 755；库/rc/binfmt 644；arm 库目录 755/644）
    local key_paths=(
        "$WDL_BRIDGE_OVERLAY/system/bin/houdini"
        "$WDL_BRIDGE_OVERLAY/system/bin/houdini64"
        "$WDL_BRIDGE_OVERLAY/system/lib/libhoudini.so"
        "$WDL_BRIDGE_OVERLAY/system/lib64/libhoudini.so"
        "$WDL_BRIDGE_OVERLAY/system/etc/init/houdini.rc"
        "$WDL_BRIDGE_OVERLAY/system/etc/binfmt_misc"
        "$WDL_BRIDGE_OVERLAY/system/lib/arm"
        "$WDL_BRIDGE_OVERLAY/system/lib64/arm64"
    )
    asroot chown -R root:root "${key_paths[@]}" 2>/dev/null || true
    asroot chmod 755 \
        "$WDL_BRIDGE_OVERLAY/system/bin/houdini" \
        "$WDL_BRIDGE_OVERLAY/system/bin/houdini64" 2>/dev/null || true
    local f
    for f in \
        "$WDL_BRIDGE_OVERLAY/system/lib/libhoudini.so" \
        "$WDL_BRIDGE_OVERLAY/system/lib64/libhoudini.so" \
        "$WDL_BRIDGE_OVERLAY/system/etc/init/houdini.rc" \
        "$WDL_BRIDGE_OVERLAY/system/etc/binfmt_misc/arm_exe" \
        "$WDL_BRIDGE_OVERLAY/system/etc/binfmt_misc/arm_dyn" \
        "$WDL_BRIDGE_OVERLAY/system/etc/binfmt_misc/arm64_exe" \
        "$WDL_BRIDGE_OVERLAY/system/etc/binfmt_misc/arm64_dyn"; do
        [ -e "$f" ] && asroot chmod 644 "$f" 2>/dev/null || true
    done
    asroot find "$WDL_BRIDGE_OVERLAY/system/lib/arm" "$WDL_BRIDGE_OVERLAY/system/lib64/arm64" \
        -type d -exec chmod 755 {} + 2>/dev/null || true
    asroot find "$WDL_BRIDGE_OVERLAY/system/lib/arm" "$WDL_BRIDGE_OVERLAY/system/lib64/arm64" \
        -type f -exec chmod 644 {} + 2>/dev/null || true

    log "写入转译层属性：ro.dalvik.vm.native.bridge=libhoudini.so"
    _bridge_write_houdini_props "$WDL_WAYDROID_DIR/waydroid_base.prop" base \
        || die "写 waydroid_base.prop 失败（备份在 $backup）"
    _bridge_write_houdini_props "$WDL_WAYDROID_DIR/waydroid.cfg" cfg \
        || die "写 waydroid.cfg 失败（备份在 $backup）"

    if [ "$no_restart" = 0 ]; then
        log "重启 Waydroid 使新转译层生效"
        if ! "$WDL_ROOT/bin/wdl" up; then
            die "wdl up 失败；可执行 wdl bridge rollback $backup 回滚"
        fi
        local live
        live=$(asroot timeout 10 "$WAYDROID_BIN" shell -- getprop ro.dalvik.vm.native.bridge 2>/dev/null | tr -d '\r\n')
        if [ "$live" != "libhoudini.so" ]; then
            die "属性未生效（实际=$live）；可执行 wdl bridge rollback $backup 回滚"
        fi
        log "已生效：ro.dalvik.vm.native.bridge=$live"
    else
        log "已写入配置（--no-restart，未重启；下次 wdl up / 重启容器后生效）"
    fi
    log "完成。回滚备份：$backup"
    log "回滚命令：wdl bridge rollback $backup"
}

_bridge_rollback_main() {
    local backup=${1:-} backups=()
    if [ -z "$backup" ]; then
        mapfile -t backups < <(ls -1dt "$(_bridge_backup_root)"/bridge-* 2>/dev/null || true)
        backup=${backups[0]:-}
    fi
    [ -n "$backup" ] && [ -d "$backup" ] \
        || die "找不到备份目录；用法: wdl bridge rollback [备份目录]（备份在 $(_bridge_backup_root)）"
    [ -f "$backup/overlay.tar.gz" ] && [ -f "$backup/waydroid.cfg" ] && [ -f "$backup/waydroid_base.prop" ] \
        || die "备份目录不完整：$backup"

    asroot true 2>/dev/null || die "需要免密 sudo（操作 /var/lib/waydroid）"
    log "回滚转译层：$backup"
    if "$WAYDROID_BIN" status 2>/dev/null | grep -q 'Session:.*RUNNING'; then
        asroot timeout 15 "$WAYDROID_BIN" shell -- am force-stop "${TARS_PKG:-com.tars.link}" >/dev/null 2>&1 || true
        sleep 1
    fi
    "$WDL_ROOT/bin/wdl" down >/dev/null 2>&1 || true
    asroot rm -rf "$WDL_WAYDROID_DIR/overlay" || die "删除当前 overlay 失败"
    asroot tar -C "$WDL_WAYDROID_DIR" -xzf "$backup/overlay.tar.gz" || die "恢复 overlay 失败"
    asroot cp -a "$backup/waydroid.cfg" "$WDL_WAYDROID_DIR/waydroid.cfg" || die "恢复 waydroid.cfg 失败"
    asroot cp -a "$backup/waydroid_base.prop" "$WDL_WAYDROID_DIR/waydroid_base.prop" \
        || die "恢复 waydroid_base.prop 失败"
    log "重启 Waydroid"
    "$WDL_ROOT/bin/wdl" up || die "回滚后 wdl up 失败，请检查 $WDL_WAYDROID_DIR 与备份 $backup"
    local live
    live=$(asroot timeout 10 "$WAYDROID_BIN" shell -- getprop ro.dalvik.vm.native.bridge 2>/dev/null | tr -d '\r\n')
    log "回滚完成，当前 ro.dalvik.vm.native.bridge=${live:-（空）}"
}

bridge_main() {
    local sub=${1:-status}
    shift || true
    case "$sub" in
        status)
            _bridge_status_main "$@" ;;
        install)
            _bridge_install_main "$@" ;;
        rollback)
            _bridge_rollback_main "$@" ;;
        -h|--help|help)
            cat <<'EOF'
wdl bridge —— 查看/安装/回滚 ARM 转译层（libhoudini / libndk）

  wdl bridge status
      查看配置与容器内实际 native.bridge、ndk_translation flags/mode、overlay 文件、最近备份

  wdl bridge install libhoudini [--zip <zip>] [--no-restart]
      备份 overlay+配置后安装 libhoudini（下载并校验 MD5；--zip 可指定本地包），
      写入 ro.dalvik.vm.native.bridge=libhoudini.so，并重启 Waydroid 验证生效

  wdl bridge rollback [备份目录]
      从 ~/.local/share/waydroid-lab/backups/bridge-*（默认最新一份）完整恢复 overlay 与配置文件并重启
EOF
            ;;
        *)
            die "用法: wdl bridge status|install libhoudini [--zip <zip>] [--no-restart]|rollback [备份目录]" ;;
    esac
}
