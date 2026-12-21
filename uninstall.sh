#!/usr/bin/env bash
# uninstall.sh —— 卸载本项目在用户侧/系统侧留下的痕迹
#
# 默认不删：仓库、Waydroid 本体与镜像（/var/lib/waydroid）、安卓数据（~/.local/share/waydroid）、已装 APK。
# 加 --purge 才会连 waydroid 镜像/数据一起删除（不可恢复）。
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
PURGE=0
for a in "$@"; do
    case "$a" in
        --purge) PURGE=1 ;;
        -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
        *) echo "未知参数: $a" >&2; exit 1 ;;
    esac
done

say() { printf '[uninstall] %s\n' "$*"; }
if [ "$(id -u)" -eq 0 ]; then
    echo "请不要用 sudo/root 运行 uninstall.sh（它只操作当前用户与免密 sudo 的系统项）" >&2
    exit 1
fi

# 1. 停整套（含链路清理）
"$ROOT/bin/wdl" down >/dev/null 2>&1 || true

# 2. 用户级单元
systemctl --user disable --now waydroid-weston waydroid-ui waydroid-lab-network waydroid-health.timer 2>/dev/null || true
for f in "$ROOT"/units/*; do
    [ -f "$f" ] || continue
    rm -f "$HOME/.config/systemd/user/$(basename "$f")"
done
systemctl --user daemon-reload 2>/dev/null || true
say "已删用户 systemd 单元"

# 3. 系统级 SSH 握手保护代理
if [ -f /etc/systemd/system/waydroid-ssh-proxy.service ]; then
    if sudo -n systemctl disable --now waydroid-ssh-proxy 2>/dev/null && \
       sudo -n rm -f /etc/systemd/system/waydroid-ssh-proxy.service; then
        sudo -n systemctl daemon-reload 2>/dev/null || true
        say "已删系统级 waydroid-ssh-proxy.service"
    else
        say "需手动删 ssh-proxy 服务: sudo systemctl disable --now waydroid-ssh-proxy && sudo rm -f /etc/systemd/system/waydroid-ssh-proxy.service"
    fi
fi

# 4. 只删本项目的软链（不碰用户自己的普通文件）
names=(wdl waydroid waydroid-ssh-proxy.py)
[ -d "$ROOT/compat" ] && for f in "$ROOT"/compat/*; do
    [ -f "$f" ] && names+=("$(basename "$f")")
done
removed=0
for n in "${names[@]}"; do
    if [ -L "$HOME/.local/bin/$n" ]; then
        rm -f "$HOME/.local/bin/$n" && removed=$((removed + 1))
    fi
done
say "已删 $removed 个软链（~/.local/bin）"

# 5. 桌面入口
rm -f "$HOME/.local/share/applications/Waydroid.desktop"
say "已删桌面入口"

# 6. NM dispatcher
if sudo -n rm -f /etc/NetworkManager/dispatcher.d/60-waydroid-lab 2>/dev/null; then
    say "已删 NM dispatcher"
else
    say "NM dispatcher 需要 sudo 手动删: sudo rm -f /etc/NetworkManager/dispatcher.d/60-waydroid-lab"
fi

# 7. 清掉可能残留的 SSH guard iptables/ufw 规则（幂等）
for br in wdb0 wdb1; do
    for _ in 1 2 3; do
        sudo -n iptables -t nat -D PREROUTING -i "$br" -p tcp --dport 22 \
            -j REDIRECT --to-ports 12222 2>/dev/null || break
    done
done
say "已清理残留 iptables SSH guard 规则"

# 8. 可选：彻底清理 waydroid 镜像与数据
if [ "$PURGE" = 1 ]; then
    say "--purge：删除 /var/lib/waydroid 与 ~/.local/share/waydroid（不可恢复）"
    sudo -n rm -rf /var/lib/waydroid 2>/dev/null || say "删除 /var/lib/waydroid 需要 sudo"
    rm -rf "$HOME/.local/share/waydroid"
    sudo -n rm -f /etc/apt/sources.list.d/waydroid.list 2>/dev/null || true
    say "purge 完成（apt 包 waydroid/lxc 如需卸载请手动 apt remove）"
else
    say "保留 Waydroid 本体、镜像与安卓数据（需要清数据加 --purge）"
fi

say "完成（仓库仍在 $ROOT；旧文件备份在 $ROOT/.legacy/）"
