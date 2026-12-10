#!/usr/bin/env bash
# uninstall.sh —— 卸载本项目在用户侧/系统侧留下的痕迹（不删仓库、不动 waydroid 本体）
set -uo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
say() { printf '[uninstall] %s\n' "$*"; }

"$ROOT/bin/wdl" down >/dev/null 2>&1 || true
systemctl --user disable --now waydroid-weston waydroid-ui waydroid-lab-network waydroid-health.timer 2>/dev/null

rm -f "$HOME/.local/bin/wdl"
if [ -L "$HOME/.local/bin/waydroid" ]; then
    rm -f "$HOME/.local/bin/waydroid"
    say "已删 waydroid shim（桌面安卓图标会失去落点，需要时可重装）"
fi

for f in "$ROOT"/units/*; do
    rm -f "$HOME/.config/systemd/user/$(basename "$f")"
done
systemctl --user daemon-reload

rm -f "$HOME/.local/share/applications/Waydroid.desktop"
say "已删 systemd 单元与桌面入口"

if sudo -n rm -f /etc/NetworkManager/dispatcher.d/60-waydroid-lab 2>/dev/null; then
    say "已删 NM dispatcher"
else
    say "NM dispatcher 需要 sudo 手动删: sudo rm -f /etc/NetworkManager/dispatcher.d/60-waydroid-lab"
fi

say "完成（仓库仍在 $ROOT；waydroid 本体与镜像未动）"
