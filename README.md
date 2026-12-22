# waydroid-lab —— 虚拟系统（Waydroid + TarsLink）工程化封装

<!-- pm:begin -->
> **项目状态**：进度、功能台账与目录说明统一维护在 `.pm/`（由 pm 管理）。速查 `pm show` · 结构 `pm tree`
<!-- pm:end -->

把原先散在 `~/.local/bin/*.sh`、`~/.config/systemd/user/`、`/etc/systemd/system/`、
`/etc/NetworkManager/dispatcher.d/`、桌面入口和一份 320 行手册里的东西，收成一个仓库 + 一个命令 `wdl`。

- 目标：用 Waydroid 安卓容器跑 TarsLink，并让机器人通过**真实局域网地址**（`10.42.0.201` / `10.88.62.252`）主动连进来。
- 不在本仓库内：waydroid 本体、安卓镜像、TarsLink APK、转译层二进制（见「外部依赖」；本机用 `wdl bridge install libhoudini` 安装并永久切到 libhoudini）。
- 配套文档：[运行手册](docs/runbook.md)、[架构](docs/architecture.md)、[排障](docs/troubleshooting.md)。

## 快速开始

```bash
./install.sh            # 软链 wdl/兼容入口、写 systemd 单元与系统 SSH 代理、桌面入口、NM dispatcher（幂等）
wdl status              # 看现状（含转译层、容器内策略路由与 SSH 代理）
wdl bridge status       # 看转译层（base.prop/cfg/容器实际值 + overlay 文件 + 最近备份）
wdl up com.tars.link    # 起整套并确认 TarsLink 到前台（冷启动约 43 秒）
wdl app install ~/下载/TarsLink.apk --sha256 <hash>   # 固化后的 APK 升级流程
wdl down                # 全停（含容器，释放内存）
```

关窗口 = 停整套（weston 判定后以 0 退出）；**weston 崩溃也不自动拉起**（单元 `Restart=no`）。
想再用就 `wdl up`——下次是冷启动（约 43 秒）。

## 命令

| 命令 | 作用 |
|---|---|
| `wdl up [包名]` | 容器 → weston → UI → 真实地址链路 → 策略路由自愈 →（可选）app 到前台，幂等 |
| `wdl down` | 停链路 / UI / weston / 容器 |
| `wdl status` | 单元、会话、socket、窗口、渲染后端、链路、策略路由、SSH 代理一屏看完 |
| `wdl logs [单元…]` | 四件套日志 + NM dispatcher 日志 |
| `wdl doctor` / `wdl trace [分钟]` | 现场快照 / 盯现场，图形栈重启或会话掉线立即抓快照 |
| `wdl app list` / `launch <包名>` / `force-stop <包名>` | 安卓侧动作 |
| `wdl app install <apk> [--sha256 <hash>]` | 固化安装流程：force-stop → `pm install -r -g` → 校验版本 → 清临时文件 |
| `wdl app sync-urdf <目录> <型号> [包名]` | 同步 URDF 模型到 `URDFCache/<型号>/` 并修正属主（默认 `com.tars.link`） |
| `wdl bridge status` | 查看 native.bridge、ndk flags/mode、overlay 文件与最近备份 |
| `wdl bridge install libhoudini [--zip <zip>] [--no-restart]` | 备份 overlay+配置后安装 libhoudini、切 `ro.dalvik.vm.native.bridge=libhoudini.so` 并重启验证 |
| `wdl bridge rollback [备份目录]` | 从 `~/.local/share/waydroid-lab/backups/bridge-*` 完整恢复 overlay 与配置并重启 |
| `wdl net up / down / verify / heal` | 真实地址链路；`heal` 只补回被 netd 清掉的 `pref 3000` 策略路由 |
| `wdl renderer gl\|pixman` | 切换渲染后端（gl 流畅；pixman 稳、可 `xwd` 截图） |
| `wdl fix-desktop` | waydroid 重写桌面入口后，把它们指回本仓库 shim |
| `wdl install` / `uninstall [--purge]` | 安装/卸载胶水层 |

## 目录

```
bin/wdl              唯一入口（子命令分发，"_" 开头是 systemd 内部入口）
lib/                 子命令实现（display/net*/health/weston/app/bridge/doctor/ssh-proxy.py ...）
compat/              旧命令名的薄包装（install.sh 软链到 ~/.local/bin/）
units/               systemd 用户单元模板（install.sh 渲染 __WDL_ROOT__ 后写入）
system/              系统级模板：waydroid-ssh-proxy.service、NM dispatcher
desktop/             桌面入口模板
tests/smoke.sh       不依赖机器人的冒烟检查
docs/                runbook / architecture / troubleshooting
.legacy/             旧 ~/.local/bin 文件归档（gitignore）
.runtime/            doctor 报告等运行产物（gitignore）
```

## 安装 / 卸载

`install.sh` 只安装「项目胶水层」，**不安装** Waydroid/镜像/转译层（转译层用 `wdl bridge install libhoudini` 单独安装，见下节外部依赖）：

- 软链 `~/.local/bin/wdl`、`~/.local/bin/waydroid`（shim）和 `compat/` 下所有旧命令入口；
- 渲染用户级 systemd 单元到 `~/.config/systemd/user/`；
- 渲染系统级 `/etc/systemd/system/waydroid-ssh-proxy.service` 并 `enable --now`；
- 渲染桌面入口与 `/etc/NetworkManager/dispatcher.d/60-waydroid-lab`；
- 旧的普通文件自动归档到 `.legacy/`；`--bootstrap` 可用 apt 自动装缺失依赖；`--enable` 切全常驻。

`uninstall.sh` 对称清理以上内容（仅删除指向本仓库的软链，保留 Waydroid 镜像/数据/APK）；
加 `--purge` 才会连 `/var/lib/waydroid` 和 `~/.local/share/waydroid` 一起删。

## 单元与职责

| 单元 | 作用 | 重启策略 |
|---|---|---|
| `waydroid-weston.service` | X11 上叠 weston（Wayland 合成器），给安卓当显示后端 | `Restart=no`：关窗、崩溃都不拉起，手动 `wdl up` |
| `waydroid-ui.service` | `waydroid show-full-ui`，桌面上那个安卓窗口 | `Restart=no`；`Requires=weston`（不用 BindsTo） |
| `waydroid-lab-network.service` | veth + 真实地址 + 定点代理 ARP + 策略路由 + SSH guard 重定向 | oneshot，随 UI 起 |
| `waydroid-health.service/.timer` | 每分钟查 weston/UI/会话/容器内 wdv1+wdv3、补 `pref 3000` 规则、拉起 SSH 代理 | 带 180 秒修复防抖 |
| `waydroid-ssh-proxy.service` | 系统级 SSH 握手保护代理（`:12222`，规避 SSHJ 0.37 卡 30s） | `Restart=always` |

## 三种运行模式

| 模式 | 做法 | 首次打开 | 常驻内存 |
|---|---|---|---|
| 按需（默认） | 用户单元全部 disable，点图标/`wdl up` 才起；关窗全停 | ~43s | ~0 |
| 半常驻 | `sudo systemctl enable --now waydroid-container` | ~15-20s | ~1GB |
| 全常驻 | `./install.sh --enable` 并 `sudo systemctl enable --now waydroid-container` | 秒开 | 1.5-2GB |

## 外部依赖（不在仓库里）

1. 已安装 waydroid + 安卓镜像（LineageOS 13）、`lxc`、`weston`、`xdotool`、`xprop`/`wmctrl`、`python3-xlib`；
2. **ARM 转译层**：TarsLink 只有 `arm64-v8a`，x86_64 镜像直装会 `INSTALL_FAILED_NO_MATCHING_ABIS`；
   本机（Intel）**永久使用 `libhoudini`**，用 `wdl bridge install libhoudini` 安装（自动下载并校验 MD5、备份、切属性、重启验证）；
   `libndk_translation 0.2.3` 在该机登录 143 时偶发 STL/Weld 异常（基线 8/20 vs Houdini 0/20，见排障第 10 节），已弃用；
3. TarsLink APK（约 500MB，不入库），用 `wdl app install` 装；
4. `sudo` 需要免密执行 `systemctl` / `lxc-info` / `nsenter` / `ip` / `ufw` / `iptables` / `install`；
5. ufw 放行容器 DHCP/DNS/转发规则（详见 [docs/troubleshooting.md](docs/troubleshooting.md) 第 4 节）。

本机参考路径：系统状态 `/var/lib/waydroid/`（镜像/rootfs/overlay/转译层），用户数据
`~/.local/share/waydroid/data/`（安卓 `/data`，APK 在 `data/app/`，app 文件在
`data/media/0/Android/data/com.tars.link/files/`）。

## 排障

先看 [docs/troubleshooting.md](docs/troubleshooting.md)，重点是：

- 关窗 1–2 秒又弹出、打点卡死、拖窗口边框 → 安卓重启；
- 容器启动后 `netd` 清掉 `pref 3000` 策略路由 → UDP 9788 走 eth0 NAT → 登录“连接超时”；
- 首次登录 30 秒超时（`X1-336` 无 URDF 回退 `X-194`，Waydroid 上 STL 加载异常 + 卡顿；本机切 `libhoudini` 后 20/20 通过，见第 10 节）。

```bash
wdl trace 10      # 复现前先开这个，冻结点上自动抓现场
```
