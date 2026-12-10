#!/usr/bin/env bash
# install.sh —— 幂等安装到当前用户（不 enable 任何常驻单元，默认「按需模式」）
#
# 做的事：
#   ~/.local/bin/wdl                    → 本仓库 bin/wdl（软链）
#   ~/.local/bin/waydroid               → 本仓库 lib/shim.sh（桌面图标 Exec 的落点）
#   ~/.config/systemd/user/waydroid-*   → units/ 渲染后写入 + daemon-reload
#   ~/.local/share/applications/Waydroid.desktop
#   /etc/NetworkManager/dispatcher.d/60-waydroid-lab   （需要 sudo 免密）
#
# 用法: ./install.sh [--enable] [--migrate]
#   --enable   同时 enable 全部单元（全常驻模式，秒开）
#   --migrate  把 ~/.local/bin 里旧的 waydroid-*.sh 归档到 .legacy/（不删除）
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
ENABLE=0
MIGRATE=0
for a in "$@"; do
    case "$a" in
        --enable)  ENABLE=1 ;;
        --migrate) MIGRATE=1 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "未知参数: $a" >&2; exit 1 ;;
    esac
done

say() { printf '[install] %s\n' "$*"; }
die() { printf '[install] 失败: %s\n' "$*" >&2; exit 1; }

USER_BIN="$HOME/.local/bin"
UNIT_DIR="$HOME/.config/systemd/user"
APP_DIR="$HOME/.local/share/applications"
DISPATCHER=/etc/NetworkManager/dispatcher.d/60-waydroid-lab

[ -f "$ROOT/bin/wdl" ] || die "找不到 $ROOT/bin/wdl（请在仓库里运行）"
mkdir -p "$USER_BIN" "$UNIT_DIR" "$APP_DIR" "$ROOT/.legacy"

# ---- 0. 归档旧脚本（可选）----
if [ "$MIGRATE" = 1 ]; then
    n=0
    for f in "$USER_BIN"/waydroid-*.sh "$USER_BIN"/waydroid "$USER_BIN"/waydroid-lab-*.sh; do
        [ -e "$f" ] || continue
        [ -L "$f" ] && continue
        mv "$f" "$ROOT/.legacy/$(basename "$f").$(date +%Y%m%d-%H%M%S)" && n=$((n + 1))
    done
    say "已归档 $n 个旧脚本到 $ROOT/.legacy/"
fi

# ---- 1. 入口命令 ----
chmod +x "$ROOT"/bin/wdl "$ROOT"/lib/*.sh "$ROOT"/*.sh 2>/dev/null
ln -sfn "$ROOT/bin/wdl" "$USER_BIN/wdl" || die "安装 wdl 失败"
say "wdl -> $ROOT/bin/wdl"

# ---- 2. 桌面 shim（waydroid 命令的落点）----
if [ -e "$USER_BIN/waydroid" ] && [ ! -L "$USER_BIN/waydroid" ]; then
    mv "$USER_BIN/waydroid" "$ROOT/.legacy/waydroid.$(date +%Y%m%d-%H%M%S)"
    say "旧 shim 已归档"
fi
ln -sfn "$ROOT/lib/shim.sh" "$USER_BIN/waydroid" || die "安装 shim 失败"
say "waydroid -> $ROOT/lib/shim.sh"

# ---- 3. systemd 用户单元 ----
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
    say "未 enable 任何单元（按需模式：wdl up 才起）"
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
say "  wdl doctor     出问题时抓现场"
