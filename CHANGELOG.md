# 变更记录

## 2026-12-10 首次成仓

把原先散落的 6 处文件收成一个仓库 + 单一入口 `wdl`：

- 新增 `bin/wdl`：子命令 `up/down/status/logs/doctor/trace/net/app/renderer/fix-desktop/install`。
- 合并 `waydroid-start.sh` + `waydroid-gui.sh` → `lib/display.sh`。
- 合并 `waydroid-lab-{up,up-all,down,down-all,verify}.sh` → `lib/net*.sh`。
- systemd 单元、桌面入口、NM dispatcher 变成仓库内模板，由 `install.sh` 渲染安装。

### 修

- **关窗 1–2 秒又弹出来**：`lib/weston-run.sh` 原来无条件 `exit 1`，
  把 weston 正常退出（rc=0）当成崩溃。现在「窗口出现过 + rc=0」= 用户关窗，
  停 UI/链路/容器并以 0 退出；非 0 才重启。
- **健康检查修复防抖**：3 分钟内修过一次就只记录，不再连着重启，
  避免在打点进行中反复打断会话。

### 改

- **weston 崩溃也不自动重启**（按需求）：`waydroid-weston-run.sh` 崩溃分支改为记录日志后
  `exit 0`，单元 `Restart=no`。UI 随 weston 停 → 会话与容器也停，
  下次 `wdl up` 冷启动约 43 秒；`CRASH_TEARDOWN=1` 额外显式撤链路/容器。
- **尺寸锁真正生效**：旧 `fix-window.sh` 用 `xprop` 写 `WM_NORMAL_HINTS` 会变成
  `INTEGER` 类型，mutter 忽略（锁从未生效）。改用 Xlib `XSetWMNormalHints`
  （`lib/x11-sizehints.py`）。实测 `_NET_WM_ALLOWED_ACTIONS` 里 RESIZE/MAXIMIZE/FULLSCREEN
  消失，`xdotool windowsize` 也被钳回 1280x800。
- **`waydroid-ui` 改 `Restart=no`**：它带 `Requires=weston`，自动重启会把 weston 一起拉起，
  表现为「安卓自己重新进入 weston」。`waydroid-lab-network` 去掉 `Wants=ui`。

### 新增

- `lib/doctor.sh`：`wdl doctor` 现场快照、`wdl trace` 盯现场自动取证
  （针对「打点卡死」这类会冲掉 logcat 的问题）。
- `tests/smoke.sh`：不依赖机器人的冒烟检查。
- `docs/troubleshooting.md`：记录两条已定位的崩溃链（关窗重启、打点卡死）
  与 tombstone/ANR 读法。

### 已知未决

- 「打点卡死」的**触发源**还需用 `wdl trace` 复现一次确认：
  是 weston 重启连带、打点渲染负载、还是宿主内存/IO 压力。
