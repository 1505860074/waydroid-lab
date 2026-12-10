# shellcheck shell=bash
# fix-desktop.sh —— 把 waydroid 生成的桌面入口 Exec 指回本项目 shim
# waydroid 每次 session start 都可能重写这些 .desktop，重跑即可恢复（wdl fix-desktop）。

fix_desktop() {
    local shim="$HOME/.local/bin/waydroid" n=0 f
    for f in "$HOME"/.local/share/applications/waydroid*.desktop; do
        [ -f "$f" ] || continue
        # 只处理相对命令；已是绝对路径的（本脚本之前改过的）不动
        if grep -q '^Exec=waydroid ' "$f"; then
            sed -i "s|^Exec=waydroid |Exec=$shim |" "$f"
            n=$((n + 1))
        fi
    done
    log "已修正 $n 个桌面入口 -> $shim"
}
