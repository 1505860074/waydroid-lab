# 安装/卸载复用验证记录（2026-12-21）

验证目标：把现网（`~/tools/waydroid-lab` 之前散落脚本已迁移）的方案收进项目后，
在本机执行「备份快照 → install → uninstall → 再 install → wdl up」闭环，
确认与本机原有成果一致、可完全复用。

## 验证前备份

- 现场胶水层备份：`/tmp/opencode/waydroid-lab-backup-20261221-110114/`
  （旧 `~/.local/bin/waydroid*`、用户单元、`waydroid-ssh-proxy.service`、NM dispatcher、桌面入口）
- 状态快照：`/tmp/opencode/waydroid-lab-snap-before-110208.txt`
- 迁移时旧普通文件归档到仓库 `.legacy/`（gitignore，不随仓库提交）

## 1. `./install.sh`（含幂等重跑与 `--bootstrap`）

结果：PASS

- 旧文件全部归档到 `.legacy/`，`~/.local/bin/wdl`、`waydroid`、`waydroid-*` 变成指向仓库的软链；
- 用户级单元渲染到 `~/.config/systemd/user/`（`ExecStart=~/tools/waydroid-lab/bin/wdl ...`）；
- 系统级 `/etc/systemd/system/waydroid-ssh-proxy.service` 安装并 `enable --now`，进程为
  `/usr/bin/python3 /home/pc/tools/waydroid-lab/lib/waydroid-ssh-proxy.py`；
- NM dispatcher、桌面入口均指向仓库；
- 依赖检查发现本机缺 `wmctrl`、`python3-xlib`，`--bootstrap` 成功 apt 安装；
- `wdl status`：5 个单元 active、Session RUNNING、两条真实地址链路、3 条 `pref 3000` 策略路由、
  SSH 代理 active + 两条 12222 REDIRECT；
- `tests/smoke.sh`：25/25 通过；
- `wdl app install <apk> --sha256 ...`：SHA-256 校验通过 → force-stop → `pm install -r -g` →
  `versionCode=17 / versionName=1.0.27016` → 临时 APK 清理，全部通过。

## 2. `./uninstall.sh`

结果：PASS

- `wdl down` 停掉容器/UI/weston/链路，`waydroid-container`、`waydroid-ssh-proxy` 均为 inactive；
- 14 个 `~/.local/bin` 软链删除；用户单元、系统 ssh-proxy 单元、NM dispatcher、桌面入口全部删除；
- iptables 12222 残留规则清理干净（无残留）；
- 数据保留：`/var/lib/waydroid/rootfs`、`~/.local/share/waydroid/data/app/.../com.tars.link-*`
  与系统镜像均未动。

## 3. 再 `./install.sh` + `wdl up com.tars.link`

结果：PASS

- 重装幂等，所有软链/单元/系统服务/dispatcher/桌面入口恢复；
- `wdl up com.tars.link` 冷启动成功：容器 → weston → UI → Android 就绪 → 两条真实地址链路 →
  `wdl net heal` → app 到前台（第 2 次尝试成功）；
- 重装后 `tests/smoke.sh` 25/25 通过，`wdl status` 与验证前等价；
- `wdl app launch com.tars.link` / `wdl _fix-window` / `wdl net heal` 均正常。

## 4. 已知差异 / 说明

- 安装后比旧方案多了 `net heal`（netd 清 `pref 3000` 自愈）、SSH 代理纳入仓库、`wdl app install/sync-urdf` 固化流程，属于增量增强；
- `--bootstrap` 顺带补齐了本机原先缺失的 `wmctrl` / `python3-xlib`（窗口尺寸锁 helper 需要）；
- 冷启动后首次登录曾复现 App 自身已知问题：`X1-336` 无 URDF 回退 `X-194`，Waydroid 下出现
  `STL 加载异常` 或 ndk_translation SIGSEGV，随后 30 秒超时/重启；网络链路本身正常
  （UDP 9788 `session connected`、SSH 922ms 连接成功），与项目安装/卸载无关。
  详见 [troubleshooting.md](troubleshooting.md) 第 8 节。
  **2026-12-22 已定位并规避**：x86_64 + `libndk_translation 0.2.3` 下 STL/Weld 偶发异常，
  永久切换到 `libhoudini` 后同流程 20/20 全部成功（见排障第 10 节与 `wdl bridge`）。
- 卸载不会自动还原 `.legacy/` 里的旧独立脚本；需要时手动拷回。
