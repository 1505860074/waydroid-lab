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
2. `libndk` 转译层（TarsLink 只有 arm64-v8a）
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

## 4. 网络与连通性

```bash
wdl net up                # 挂两条真实地址链路（10.42.0.201 / 10.88.62.252）
wdl net heal              # 只补回被 netd 清掉的容器内 pref 3000 策略路由
wdl net verify            # 无机器人时用 netns 冒充机器人做端到端验收
wdl net down [--rm-bridge]
```

- 热点侧：容器 `wdv1=10.42.0.201/24`（table 4243）
- 有线侧：容器 `wdv3=10.88.62.252/23`（table 4244，覆盖 `10.88.62.0/23` + `10.88.60.0/23`）
- SSH 握手保护：宿主机 12222 端口（`waydroid-ssh-proxy.py`），由 net-up 的 iptables REDIRECT 接入
- 关键自检：`wdl status` 里「容器内策略路由（pref 3000）」不能为空；为空时 `wdl net heal`
