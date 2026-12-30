# 运行手册（Runbook）

## 1. 安装本项目

```bash
cd ~/tools/waydroid-lab
./install.sh                 # 默认按需模式（不 enable 常驻用户单元）
./install.sh --enable        # 全常驻模式
./install.sh --bootstrap     # 缺失依赖时自动 apt 安装
```

`install.sh` 做的事：
- 软链 `~/.local/bin/wdl`、`~/.local/bin/waydroid`（shim）、旧命令兼容入口 `~/.local/bin/waydroid-*.sh`
- 渲染 `units/*` 到 `~/.config/systemd/user/`，`daemon-reload`
- 安装并启用系统级 `/etc/systemd/system/waydroid-ssh-proxy.service`
- 渲染桌面入口 `~/.local/share/applications/Waydroid.desktop`
- 渲染 `/etc/NetworkManager/dispatcher.d/60-waydroid-lab`
- 旧普通文件自动归档到仓库 `.legacy/`

不包含（外部依赖，需手动准备）：
1. `waydroid` + 安卓镜像（LineageOS 13）/ `lxc` / `weston` / `xdotool` / `xprop(wmctrl)` / `python3-xlib`
2. ARM 转译层（TarsLink 只有 arm64-v8a）：本机用 `wdl bridge install libhoudini` 安装并永久使用 `libhoudini`
3. `sudo` 免密执行 `systemctl` / `lxc-info` / `nsenter` / `ip` / `ufw` / `iptables` / `install`

彻底卸载：

```bash
./uninstall.sh            # 只清胶水层，保留 waydroid 镜像/数据/APK
./uninstall.sh --purge    # 额外删除 /var/lib/waydroid 与 ~/.local/share/waydroid
```

## 2. 日常起停

```bash
wdl up com.tars.link      # 容器 → weston → UI → 真实地址链路 → TarsLink 到前台（冷启动约 43s）
wdl status                # 单元、会话、显示、真实地址链路、容器策略路由、SSH 代理
wdl down                  # 全停（含容器，释放内存）
wdl logs                  # 四件套日志 + NM dispatcher 日志
```

关窗口 = 停整套；weston 崩溃也不自动拉起（`Restart=no`），需要时再 `wdl up`。

## 3. TarsLink APK 安装（固化流程）

```bash
wdl app install /path/to/TarsLink.apk
wdl app install /path/to/TarsLink.apk --sha256 <sha256>
```

内部固定执行：

```
校验 SHA-256（可选）
  → 会话没起则先 wdl up
  → wdl net heal（确保容器内 pref 3000 策略路由在，netd 清掉会导致登录连接超时）
  → am force-stop com.tars.link
  → cp APK 到 ~/.local/share/waydroid/data/local/tmp/wdl-install.apk
  → pm install -r -g /data/local/tmp/wdl-install.apk（不能用 waydroid app install）
  → 打印 versionCode / versionName
  → 删除临时 APK
```

可选：同步真机 URDF 模型到 app 的 `URDFCache/<型号>/`

```bash
wdl app sync-urdf /path/to/X1-336 X1-336
# 目标：~/.local/share/waydroid/data/media/0/Android/data/com.tars.link/files/URDFCache/X1-336/
# 自动把属主/权限对齐到 app 的 files 目录（通常是 10127:1078）
```

## 4. 转译层（libhoudini，本机永久）

本机 Intel CPU 使用 `libhoudini` 跑 ARM64 APK；`libndk_translation 0.2.3` 登录 143 时偶发 STL/Weld 异常，
已通过 20 轮对照确认切到 `libhoudini` 后消除（基线 8/20 → 0/20，见排障第 10 节）。

```bash
wdl bridge status                                      # 看 base.prop / cfg / 容器实际值 / overlay / 备份
wdl bridge install libhoudini                          # 自动下载、校验 MD5、备份、安装、切属性并重启验证
wdl bridge install libhoudini --zip /path/libhoudini-a13.zip
wdl bridge rollback                                    # 用最近一份备份恢复（默认最新）
wdl bridge rollback ~/.local/share/waydroid-lab/backups/bridge-YYYYMMDD-HHMMSS
```

`install libhoudini` 做的事：
- 停止 App 与容器；
- 备份 `/var/lib/waydroid/overlay`、`waydroid.cfg`、`waydroid_base.prop` 到 `~/.local/share/waydroid-lab/backups/bridge-<时间>/`；
- 解压外部包到 `/var/lib/waydroid/overlay/system/`（`libhoudini.so`、`bin/houdini*`、`lib/arm`、`lib64/arm64`、`etc/init/houdini.rc`、`etc/binfmt_misc/*`），并修正所有者/权限；
- 同时写 `waydroid_base.prop` 与 `waydroid.cfg` 的 `[properties]`：
  `ro.dalvik.vm.native.bridge=libhoudini.so`（同时确保 `abilist*`、`enable.native.bridge.exec*`、`isa.arm*` 正确）；
- `wdl up` 重启并校验容器内 `getprop ro.dalvik.vm.native.bridge == libhoudini.so`。

外部包来源（不随仓库提交）：
`https://github.com/supremegamers/vendor_intel_proprietary_houdini/archive/2f8f088671182e17e67321e098e8411a3972a628.zip`
（MD5 `37fe0899f1e4da7f9a724cca1c1ab1ea`，Android 13 / houdini `14.0.0_z.GoogleGame_com1.3`）。
默认缓存到 `~/.cache/waydroid-lab/downloads/libhoudini-a13.zip`，也可用 `--zip` 指定本地包。

## 5. 网络与连通性

```bash
wdl net up                # 挂两条真实地址链路（10.42.0.201 / 10.88.62.252）
wdl net heal              # 只补回被 netd 清掉的容器内 pref 3000 策略路由
wdl net verify            # 无机器人时用 netns 冒充机器人做端到端验收
wdl net down [--rm-bridge]
```

- 热点侧：容器 `wdv1=10.42.0.201/24`（table 4243）
- 有线侧：容器 `wdv3=10.88.62.252/23`（table 4244，覆盖 `10.88.62.0/23` + `10.88.60.0/23` + `10.88.162.0/23`）
- 连不在上述网段的机器人时，把它的网段同时加进 `lib/net-up-all.sh`/`lib/net-down-all.sh` 的 `EXTRA_SUBNETS` 与 `lib/net-heal-rules.sh` 的有线侧列表，再执行 `wdl net up`（或 `wdl net heal`）
- SSH 握手保护：宿主机 12222 端口（`waydroid-ssh-proxy.py`），由 net-up 的 iptables REDIRECT 接入
- 关键自检：`wdl status` 里「容器内策略路由（pref 3000）」不能为空；为空时 `wdl net heal`
