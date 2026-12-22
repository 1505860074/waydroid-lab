#!/usr/bin/env bash
# install.sh —— 幂等安装本项目到当前用户/系统（默认「按需模式」，不 enable 常驻用户单元）
#
# 做的事：
#   ~/.local/bin/wdl                    → 本仓库 bin/wdl（软链）
#   ~/.local/bin/waydroid               → 本仓库 lib/shim.sh（桌面图标 Exec 的落点）
#   ~/.local/bin/waydroid-*.sh / .py    → 本仓库 compat/*（兼容旧命令路径，原文件归档到 .legacy/）
#   ~/.config/systemd/user/waydroid-*   → units/ 渲染后写入 + daemon-reload
#   ~/.local/share/applications/Waydroid.desktop
#   /etc/systemd/system/waydroid-ssh-proxy.service（系统级 SSH 握手保护代理）
#   /etc/NetworkManager/dispatcher.d/60-waydroid-lab（换网自动重建链路，需要 sudo 免密）
#
# 用法: ./install.sh [--enable] [--bootstrap] [--migrate]
#   --enable     同时 enable 全部用户单元（全常驻模式）
#   --bootstrap  用 apt 安装缺失的依赖（waydroid/lxc/weston/xdotool/x11-utils/wmctrl/python3-xlib）
#   --migrate    兼容旧参数：总是会把旧的普通文件（非软链）归档到 .legacy/
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
ENABLE=0
BOOTSTRAP=0
for a in "$@"; do
    case "$a" in
        --enable)    ENABLE=1 ;;
        --bootstrap) BOOTSTRAP=1 ;;
        --migrate)   : ;;
        -h|--help)   sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "未知参数: $a" >&2; exit 1 ;;
    esac
done

say() { printf '[install] %s\n' "$*"; }
warn() { printf '[install] 警告: %s\n' "$*" >&2; }
die() { printf '[install] 失败: %s\n' "$*" >&2; exit 1; }

USER_BIN="$HOME/.local/bin"
UNIT_DIR="$HOME/.config/systemd/user"
APP_DIR="$HOME/.local/share/applications"
DISPATCHER=/etc/NetworkManager/dispatcher.d/60-waydroid-lab
PROXY_UNIT=/etc/systemd/system/waydroid-ssh-proxy.service

[ -f "$ROOT/bin/wdl" ] || die "找不到 $ROOT/bin/wdl（请在仓库里运行）"
mkdir -p "$USER_BIN" "$UNIT_DIR" "$APP_DIR" "$ROOT/.legacy"

# ---- 0. 依赖检查（Waydroid 本体/镜像/转译层不自动安装，见 README「外部依赖」）----
MISSING_PKGS=()
need_cmd() { command -v "$1" >/dev/null 2>&1 || MISSING_PKGS+=("$2"); }
need_cmd waydroid waydroid
need_cmd lxc-info lxc
need_cmd weston weston
need_cmd xdotool xdotool
need_cmd xprop x11-utils
need_cmd wmctrl wmctrl
command -v python3 >/dev/null 2>&1 && python3 -c 'import Xlib' 2>/dev/null || MISSING_PKGS+=(python3-xlib)

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
    # 去重
    mapfile -t MISSING_PKGS < <(printf '%s\n' "${MISSING_PKGS[@]}" | sort -u)
    if [ "$BOOTSTRAP" = 1 ]; then
        say "安装缺失依赖：${MISSING_PKGS[*]}"
        sudo -n apt-get update || die "apt-get update 失败（需要免密 sudo 或手动安装）"
        sudo -n apt-get install -y "${MISSING_PKGS[@]}" || die "apt-get install 失败: ${MISSING_PKGS[*]}"
    else
        warn "缺少依赖包：${MISSING_PKGS[*]}"
        warn "可加 --bootstrap 自动 apt 安装，或手动: sudo apt-get install -y ${MISSING_PKGS[*]}"
    fi
fi
if ! command -v waydroid >/dev/null 2>&1; then
    warn "未检测到 waydroid，安装后仍需初始化安卓镜像与转译层（见 README「外部依赖」）"
fi

# ---- 1. 归档旧的普通文件（非软链）并建兼容软链 ----
archive_and_link() {
    local name=$1 target=$2
    if [ -e "$USER_BIN/$name" ] && [ ! -L "$USER_BIN/$name" ]; then
        mv "$USER_BIN/$name" "$ROOT/.legacy/$name.$(date +%Y%m%d-%H%M%S)"
        say "旧文件已归档: $name -> .legacy/"
    fi
    ln -sfn "$target" "$USER_BIN/$name" || die "安装 $name 失败"
}

chmod +x "$ROOT"/bin/wdl "$ROOT"/lib/*.sh "$ROOT"/lib/*.py "$ROOT"/compat/*.sh "$ROOT"/*.sh 2>/dev/null

archive_and_link wdl "$ROOT/bin/wdl"
say "wdl -> $ROOT/bin/wdl"

archive_and_link waydroid "$ROOT/lib/shim.sh"
say "waydroid -> $ROOT/lib/shim.sh"

for f in "$ROOT"/compat/*; do
    [ -f "$f" ] || continue
    archive_and_link "$(basename "$f")" "$f"
done
say "兼容入口已链接：compat/* ($(ls "$ROOT/compat" | wc -l) 个)"

archive_and_link waydroid-ssh-proxy.py "$ROOT/lib/waydroid-ssh-proxy.py"

# ---- 2. systemd 用户单元 ----
for f in "$ROOT"/units/*; do
    [ -f "$f" ] || continue
    sed "s|__WDL_ROOT__|$ROOT|g" "$f" > "$UNIT_DIR/$(basename "$f")"
    say "单元 $(basename "$f")"
done
systemctl --user daemon-reload || die "daemon-reload 失败"

if [ "$ENABLE" = 1 ]; then
    systemctl --user enable waydroid-weston waydroid-ui waydroid-lab-network waydroid-health.timer
    sudo -n systemctl enable waydroid-container 2>/dev/null || say "（容器 enable 需要 sudo，跳过）"
    say "已 enable（全常驻模式）"
else
    say "未 enable 任何用户单元（按需模式：wdl up 才起）"
fi

# ---- 3. 系统级 SSH 握手保护代理 ----
if [ -f "$ROOT/system/waydroid-ssh-proxy.service" ]; then
    tmp=$(mktemp)
    sed "s|__WDL_ROOT__|$ROOT|g" "$ROOT/system/waydroid-ssh-proxy.service" > "$tmp"
    if sudo -n install -m 0644 -o root -g root "$tmp" "$PROXY_UNIT" 2>/dev/null; then
        sudo -n systemctl daemon-reload 2>/dev/null || true
        sudo -n systemctl enable --now waydroid-ssh-proxy 2>/dev/null \
            && say "ssh-proxy 服务 -> $PROXY_UNIT（已 enable --now）" \
            || warn "ssh-proxy 单元已写但 enable/start 失败（检查 sudo 权限/journalctl -u waydroid-ssh-proxy）"
    else
        warn "跳过 ssh-proxy 系统单元（需要 sudo 免密；手动安装：sudo install -m644 $tmp $PROXY_UNIT）"
    fi
    rm -f "$tmp"
fi

# ---- 4. 桌面入口 ----
sed "s|__WDL_ROOT__|$ROOT|g" "$ROOT/desktop/Waydroid.desktop" > "$APP_DIR/Waydroid.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APP_DIR" 2>/dev/null
say "桌面入口 Waydroid.desktop"

# ---- 5. NetworkManager dispatcher（换网自动重建链路）----
if [ -f "$ROOT/system/60-waydroid-lab" ]; then
    tmp=$(mktemp)
    sed -e "s|__WDL_ROOT__|$ROOT|g" -e "s|__WDL_USER__|$(id -un)|g" \
        "$ROOT/system/60-waydroid-lab" > "$tmp"
    if sudo -n install -m 0755 -o root -g root "$tmp" "$DISPATCHER" 2>/dev/null; then
        say "dispatcher -> $DISPATCHER"
    else
        say "跳过 dispatcher（需要 sudo 免密；手动装：sudo install -m755 $tmp $DISPATCHER）"
    fi
    rm -f "$tmp"
fi

# ---- 6. 修一次桌面图标 ----
"$ROOT/bin/wdl" fix-desktop || true

say "完成。下一步："
say "  wdl status     看现状"
say "  wdl up         起整套（冷启动约 43 秒）"
say "  wdl bridge status                         看转译层（本机永久使用 libhoudini）"
say "  wdl app install <apk> [--sha256 <hash>]   安装/升级 TarsLink"
say "  wdl doctor     出问题时抓现场"
