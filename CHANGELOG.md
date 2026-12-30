# 变更记录

## 2026-12-30 有线链路新增机器人网段 10.88.162.0/23

### 修

- **Waydroid 连 10.88.163.106 等 10.88.162.0/23 机器人失败**：容器内缺少该网段的
  真实地址策略路由，流量回落到 `eth0` NAT 导致机器人无法回包。已在
  `lib/net-up-all.sh`（`EXTRA_SUBNETS`）、`lib/net-down-all.sh`、
  `lib/net-heal-rules.sh`（有线侧 table 4244）加入 `10.88.162.0/23`，并补充文档说明。

## 2026-12-28 修复更新后界面消失

### 修

- **`wdl up <包名>` 启动后固定回全屏 UI 模式**（`lib/display.sh`）：
  `waydroid app launch` 会把 `waydroid.active_apps` 设为包名（单窗口模式），
  而该模式下 Waydroid HWC 将 `com.android.launcher3` 列入黑名单。TarsLink 自更新
  被杀进程回到桌面时，HWC 直接清空窗口，连 Android 桌面都不显示。现在 app 到前台后
  再调用 `/usr/bin/waydroid show-full-ui` 把属性切回 `Waydroid`，桌面始终可见。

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

## 2026-12-21 同步线上方案 + 公共仓库化

- **同步 12-15 线上改动**：有线真实地址改为 `10.88.62.252/23`（额外 `10.88.60.0/23`），
  新增 `lib/waydroid-ssh-proxy.py` 与 `system/waydroid-ssh-proxy.service`；`net-up/net-down`
  对称加入 12222 SSH guard iptables REDIRECT 与 ufw 放行。
- **新增 netd 策略路由自愈**：`lib/net-heal-rules.sh`（`wdl net heal`），接入 `wdl up`、
  `waydroid-health`、`wdl app install`；避免容器启动后 netd 清掉 `pref 3000` 规则导致登录连接超时。
- **固化 TarsLink 部署链路**：`wdl app install <apk> [--sha256 <hash>]`（force-stop →
  cp → `pm install -r -g` → 版本校验 → 清临时文件）；新增 `wdl app sync-urdf`、`wdl app force-stop`。
- **install.sh / uninstall.sh 增强**：依赖检查与 `--bootstrap`；安装/卸载系统级 ssh-proxy 单元；
  `compat/` 兼容旧命令路径（归档旧的普通文件到 `.legacy/`）；卸载仅删本项目软链，`--purge` 才删数据。
- **状态/测试/文档**：`wdl status` 增加容器策略路由与 SSH 代理；`tests/smoke.sh` 覆盖新地址与规则；
  新增 `docs/runbook.md` 与 `docs/verification.md`（2026-12-21 安装/卸载闭环验证），补充排障第 7/8 节。

### 修：容器访问 10.88.60.143 被 WiFi DHCP /32 路由劫持（12-21 补）

- **现象**：宿主能连 143，但容器里 TarsLink 连不上（`ws://10.88.60.143:8788` 约 6.7 秒超时）。
- **根因**：WiFi 的 DHCP 下发 `10.88.60.143/32 via 10.88.156.1 dev wlo1`（metric 0），
  抢占有线 `/23` 路由；容器经 wdb1 转发的包被带出 wlo1，ufw 默认 `deny (routed)` 丢弃（`[UFW BLOCK]`）。
- **修复**：宿主新增仅匹配 `iif wdb1` 的策略路由（表 4250 → `10.88.60.0/23 dev enp2s0`），
  固化进 `net-up.sh` / `net-down.sh` / `net-heal-rules.sh`；`wdl status`、`tests/smoke.sh`、
  排障第 9 节同步更新。

### 改：隐藏 Weston 顶栏面板

- 新增 `weston.ini`：`[shell] panel-position=none`，隐藏 desktop-shell 自带的终端图标 + 时钟面板。
- `lib/weston-run.sh` 启动 weston 时显式传 `--config="$WDL_ROOT/weston.ini"`，配置随仓库管理。

## 2026-12-22 新增 `wdl bridge`，转译层永久切到 libhoudini

- **定位**：登录 143 偶发 STL/Weld 异常（`remap` 半长、`newVerts=1`、`NullReferenceException`、
  `libndk_translation.so` SIGSEGV/SIGABRT）在 x86_64 Waydroid + `libndk_translation 0.2.3` 下稳定复现；
  关 heavy optimizer（light 11/20）、加 `accurate-sigsegv`（9/20）、加
  `enable-disjoint-regions-translation`（9/20）均与基线（8/20）无显著差异；
  `interpret-only` 太慢无法评估。换 `libhoudini` 后同 APK 同流程 **20/20 全部成功（STL 异常 0/20）**，
  基线 vs Houdini STL 相关异常 Fisher p≈0.0033；成功轮 fallback→close 中位数 2.6s（基线 3.7s）。
- **新增 `wdl bridge`**（`lib/bridge.sh`）：
  - `wdl bridge status`：查看 base.prop/cfg/容器实际 native.bridge、ndk flags/mode、overlay 文件、最近备份；
  - `wdl bridge install libhoudini [--zip <zip>] [--no-restart]`：下载/校验 MD5 → 停容器 → 备份
    overlay+配置到 `~/.local/share/waydroid-lab/backups/bridge-*` → 复制 libhoudini 到 overlay → 写属性 →
    重启并校验 `getprop ro.dalvik.vm.native.bridge == libhoudini.so`；
  - `wdl bridge rollback [备份目录]`：完整恢复 overlay 与配置文件并重启。
- **本机永久切换**：测试机已执行 `wdl bridge install libhoudini`，`waydroid_base.prop`/`waydroid.cfg`
  与容器实际值均切到 `libhoudini.so`；`wdl status`、`tests/smoke.sh` 增加转译层检查。
- **文档**：README/运行手册/架构/验证记录补充说明；`docs/troubleshooting.md` 新增第 10 节完整对照与结论。
