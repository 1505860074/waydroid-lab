# waydroid-lab —— 虚拟系统（Waydroid + TarsLink）工程化封装

把原先散在 `~/.local/bin/*.sh`、`~/.config/systemd/user/`、`/etc/NetworkManager/dispatcher.d/`、
桌面入口和一份 320 行手册里的东西，收成一个仓库 + 一个命令 `wdl`。

- 目标：在本机用安卓容器跑 TarsLink，并让机器人能通过**真实局域网地址**（`10.42.0.201` / `10.88.61.252`）主动连进来。
- 不在本仓库内：waydroid 本体、安卓镜像、TarsLink APK、libndk 转译层（见「外部依赖」）。

## 快速开始

```bash
./install.sh            # 软链 wdl、写 systemd 单元、桌面入口、NM dispatcher（幂等）
wdl status              # 看现状
wdl up com.tars.link    # 起整套并确认 TarsLink 到前台（冷启动约 43 秒）
wdl down                # 全停（含容器，释放内存）
```

关窗口 = 停整套（`waydroid-weston-run.sh` 判定后以 0 退出）；
**weston 崩溃也不自动拉起**（单元 `Restart=no`）。想再用就 `wdl up`——
崩溃也不自动拉起（单元 `Restart=no`）：UI 随 weston 停 → 会话与容器也停，
下次 `wdl up` 是冷启动（约 43 秒）；关窗同理。

## 命令

| 命令 | 作用 |
|---|---|
| `wdl up [包名]` | 容器 → weston → UI → 真实地址链路 →（可选）app 到前台，幂等 |
| `wdl down` | 停链路 / UI / weston / 容器 |
| `wdl status` | 单元、会话、socket、窗口、渲染后端、链路一屏看完 |
| `wdl logs [单元…]` | 四件套日志 + NM dispatcher 日志 |
| `wdl doctor` | 现场快照：宿主（内存/IO/压力）+ 安卓（logcat/ANR/tombstone/SF） |
| `wdl trace [分钟]` | 盯现场，检测到 surfaceflinger 重启或会话掉线就抓快照 |
| `wdl app list / launch <包名> / install <apk>` | 安卓侧动作 |
| `wdl net up / down / verify` | 两条真实地址链路；`verify` 用 netns 冒充机器人做端到端验收 |
| `wdl renderer gl\|pixman` | 切换渲染后端（gl 流畅；pixman 稳、可 `xwd` 截图） |
| `wdl fix-desktop` | waydroid 重写桌面入口后，把它们指回本仓库 shim |

## 目录

```
bin/wdl              唯一入口（子命令分发，"_" 开头是 systemd 内部入口）
lib/                 子命令实现；一个文件一类职责
units/               systemd 用户单元模板（install.sh 渲染 __WDL_ROOT__ 后写入）
desktop/             桌面入口模板
system/              NetworkManager dispatcher（换网自动重建链路）
tests/smoke.sh       不依赖机器人的冒烟检查
docs/                架构、排障（崩溃链怎么读）
.runtime/            运行产物：doctor 报告等（已 gitignore）
```

## 单元与职责

| 单元 | 作用 | 重启策略 |
|---|---|---|
| `waydroid-weston.service` | X11 上叠 weston（Wayland 合成器），给安卓当显示后端 | `Restart=no`：关窗、崩溃都不拉起，手动 `wdl up` |
| `waydroid-ui.service` | `waydroid show-full-ui`，桌面上那个安卓窗口 | `Restart=no`；`Requires=weston`（不用 BindsTo） |
| `waydroid-lab-network.service` | veth + 真实地址 + 定点代理 ARP + 策略路由 | oneshot，随 UI 起 |
| `waydroid-health.service/.timer` | 每分钟查 weston/UI/会话/容器内 wdv1+wdv3 | 带 180 秒修复防抖 |

## 三种运行模式

| 模式 | 做法 | 首次打开 | 常驻内存 |
|---|---|---|---|
| 按需（默认） | 全部 disable，点图标才起；关窗全停 | ~43s | ~0 |
| 半常驻 | `sudo systemctl enable --now waydroid-container` | ~15-20s | ~1GB |
| 全常驻 | `./install.sh --enable` 并 `sudo systemctl enable --now waydroid-container` | 秒开 | 1.5-2GB |

## 外部依赖（不在仓库里）

1. 已安装 waydroid + 安卓镜像（LineageOS 13）、`lxc`、`weston`、`xdotool`、`xprop`、`wmctrl`；
2. **libndk 转译层**：TarsLink 只有 `arm64-v8a`，x86_64 镜像直装会 `INSTALL_FAILED_NO_MATCHING_ABIS`；
3. APK 在 `~/下载/`，用 `wdl app install` 装；
4. `sudo` 需要免密执行 `systemctl` / `lxc-info` / `nsenter` / `ip` / `ufw` / `install`。

## 排障

先看 [docs/troubleshooting.md](docs/troubleshooting.md)，重点是：

- 「关窗 1–2 秒又弹出来」的成因与修复（rc=0 被当成崩溃）；
- 「打点卡死」= composer → surfaceflinger → 安卓重启 的崩溃链，以及怎么读 tombstone / ANR；
- 拖窗口边框 → 安卓重启（尺寸变化打崩 surfaceflinger）——已用真正的 `WM_SIZE_HINTS` 锁住（见排障第 3 节）。

```bash
wdl trace 10      # 复现前先开这个，冻结点上自动抓现场
```

## 迁移说明

本仓库取代了以下旧文件（`install.sh --migrate` 会把它们归档到 `.legacy/`）：

`~/.local/bin/waydroid`（shim）、`waydroid-start.sh`、`waydroid-gui.sh`、`waydroid-weston-run.sh`、
`waydroid-health.sh`、`waydroid-fix-window.sh`、`waydroid-fix-desktop.sh`、
`waydroid-lab-up.sh`、`waydroid-lab-up-all.sh`、`waydroid-lab-down.sh`、`waydroid-lab-down-all.sh`、
`waydroid-lab-verify.sh`、`~/waydroid-lab-README.md`。
