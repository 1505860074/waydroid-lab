# shellcheck shell=bash
# doctor.sh —— 现场采集（快照 + 盯现场）
#
# 为什么要这个：2026-12-10 打点卡死，事后只能从 /data/anr 和 /data/tombstones 反推，
# 且 logcat 已被容器重启冲掉。下次在冻结点上按一次 `wdl trace`，现场就不会丢。

doctor_main() {
    local mode=${1:-snapshot}
    case "$mode" in
        trace) shift || true; trace_main "$@" ;;
        *) doctor_capture ;;
    esac
}

doctor_capture() {
    local dir stamp f
    stamp=$(date +%Y%m%d-%H%M%S)
    dir="$WDL_ROOT/.runtime/reports/$stamp"
    mkdir -p "$dir"

    { date; echo; uname -a; echo; free -h; echo; vmstat 1 3; echo;
      cat /proc/pressure/cpu /proc/pressure/memory /proc/pressure/io 2>/dev/null; } \
        > "$dir/host.txt" 2>&1

    ps -eo pid,ppid,pcpu,pmem,rss,etime,comm --sort=-rss | head -25 > "$dir/host-top.txt" 2>&1

    { ip -br a; echo; ip route; echo; ip neigh show proxy; echo;
      asroot ufw status verbose 2>/dev/null; } > "$dir/net.txt" 2>&1

    { local u
      for u in waydroid-weston waydroid-ui waydroid-lab-network waydroid-health.timer; do
          echo "===== $u"
          systemctl --user status "$u" --no-pager -l 2>&1 | head -20
      done
      echo "===== waydroid-container"
      systemctl status waydroid-container --no-pager 2>&1 | head -10
    } > "$dir/units.txt" 2>&1

    journalctl --user -u waydroid-weston -u waydroid-ui -u waydroid-lab-network \
        -u waydroid-health -n 200 --no-pager > "$dir/journal-user.txt" 2>&1
    asroot tail -100 /var/log/waydroid-lab-dispatcher.log > "$dir/dispatcher.log" 2>&1

    if [ -n "$(container_pid)" ]; then
        "$WAYDROID_BIN" status > "$dir/android-status.txt" 2>&1
        csh sh -c 'logcat -d -b all -t 800'            > "$dir/logcat.txt" 2>&1
        csh sh -c 'dumpsys SurfaceFlinger | head -80'  > "$dir/surfaceflinger.txt" 2>&1
        csh sh -c 'top -b -n1 -o %CPU | head -30'      > "$dir/android-top.txt" 2>&1
        csh sh -c 'ls -la /data/anr /data/tombstones 2>/dev/null | tail -40' \
            > "$dir/anr-tombstone-index.txt" 2>&1

        f=$(csh sh -c 'ls -t /data/anr/anr_* 2>/dev/null | head -1' | tr -d '\r')
        [ -n "$f" ] && asroot timeout 15 "$WAYDROID_BIN" shell -- head -80 "$f" \
            > "$dir/latest-anr.txt" 2>&1

        f=$(csh sh -c 'ls -t /data/tombstones/tombstone_[0-9]* 2>/dev/null | head -1' | tr -d '\r')
        [ -n "$f" ] && asroot timeout 15 "$WAYDROID_BIN" shell -- head -80 "$f" \
            > "$dir/latest-tombstone.txt" 2>&1
    else
        echo "容器没跑（waydroid-container 未启动）" > "$dir/android-status.txt"
    fi

    log "现场已保存: $dir"
    printf '%s\n' "$dir"
    return 0
}

# 盯现场：每 2 秒看一次会话与 surfaceflinger PID，异常即抓快照
trace_main() {
    local mins=${1:-10} end sf sf_prev="" st i=0
    case "$mins" in ''|*[!0-9]*) mins=10 ;; esac
    end=$(( $(date +%s) + mins * 60 ))
    log "开始盯现场（${mins} 分钟）。现在去 App 里进打点；检测到图形栈重启/会话掉线会立即抓快照。"

    while [ "$(date +%s)" -lt "$end" ]; do
        st=$("$WAYDROID_BIN" status 2>/dev/null | tr -d '\r')
        if ! printf '%s' "$st" | grep -q 'Session:.*RUNNING'; then
            warn "检测到会话掉线（Android 正在重启）"
            doctor_capture
            return 0
        fi

        sf=$(csh sh -c 'pidof surfaceflinger 2>/dev/null || pgrep -f "/system/bin/surfaceflinger"' | tr -d '\r ')
        if [ -z "$sf" ]; then
            warn "surfaceflinger 不在了"
            doctor_capture
            return 0
        fi
        if [ -n "$sf_prev" ] && [ "$sf" != "$sf_prev" ]; then
            warn "surfaceflinger 重启（PID $sf_prev → $sf）= 图形栈崩过"
            doctor_capture
            return 0
        fi
        sf_prev=$sf

        i=$((i + 1))
        if [ $((i % 15)) -eq 0 ]; then
            log "运行中… 宿主 swap 已用 $(free -m | awk '/交换|Swap/ {print $3}')MB，负载 $(cut -d' ' -f1-3 /proc/loadavg)"
        fi
        sleep 2
    done
    log "时间到，未检测到崩溃。复现了但没抓到时，把窗口加大：wdl trace 20"
}
