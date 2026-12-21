# shellcheck shell=bash
# net.sh —— 真实地址链路的入口分发
net_main() {
    local sub=${1:-up}
    shift || true
    case "$sub" in
        up)     exec "$WDL_ROOT/lib/net-up-all.sh" "$@" ;;
        down)   exec "$WDL_ROOT/lib/net-down-all.sh" "$@" ;;
        verify) exec "$WDL_ROOT/lib/net-verify.sh" "$@" ;;
        heal)   exec "$WDL_ROOT/lib/net-heal-rules.sh" "$@" ;;
        *)      die "用法: wdl net up | down [--rm-bridge] | verify | heal" ;;
    esac
}
