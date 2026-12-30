# 排障手册

## 0. 先做这一步

```bash
wdl status                 # 现状
wdl trace 10               # 复现前开，冻结点自动抓现场
wdl doctor                 # 手动抓一次（.runtime/reports/<时间戳>/）
```

报告里有：宿主内存/swap/IO 压力、单元状态、日志、安卓 logcat、SurfaceFlinger、
最新 ANR 与 tombstone 头 80 行。**卡死这种问题没有现场就不要猜。**

---

## 1. 关窗口 1–2 秒又弹出一个新窗口（2026-12-10 已修）

### 现象与证据

```
13:43:23 weston 启动
13:43:26 [wd-weston] weston 自行退出 rc=0（按失败处理，交给 systemd 重启）
13:43:26 waydroid-weston.service: Failed with result 'exit-code'
13:43:28 Scheduled restart job, restart counter is at 3
```

### 根因

weston 13 的 x11 后端在窗口被关掉时**自己正常退出（rc=0）**。
旧 `waydroid-weston-run.sh` 收尾无条件 `exit 1`，于是 systemd 认为失败 →
`Restart=on-failure` + `RestartSec=2` 立刻拉起新窗口。

旧版本来想用「xdotool 连续 5 秒找不到窗口」判定关窗，但 weston 是**立刻**退出的，
进程一死循环就结束，永远攒不满 5 秒——那段判断实际是死代码。

### 现在的判据

| 情况 | 判定 | 结果 |
|---|---|---|
| 窗口出现过 + `rc=0` | 用户关窗 | 停 UI/链路/容器，`exit 0`，不再拉起 |
| 连续 5 秒窗口消失但进程还在 | 用户关窗（兜底） | 同上 |
| `rc≠0`（SIGSEGV / SIGKILL / 启动失败） | 崩溃 | 只记录，`exit 0`，**不自动拉起**（`Restart=no`） |

> 2026-12-10 起：崩溃也不自动重启。UI 会随 weston 停（`Requires`），会话与容器随之停，
> 下次 `wdl up` 是冷启动（约 43 秒），和关窗效果基本相同；
> `CRASH_TEARDOWN=1` 只是让崩溃时额外显式撤链路/容器。
> 想恢复「崩溃自动恢复」的旧行为：单元 `Restart=` 改回 `on-failure`，
> 并把 `lib/weston-run.sh` 末尾的 `exit 0` 改回 `exit 1`。

> 同一策略也应用到了 `waydroid-ui.service`（`Restart=no`）：它带 `Requires=weston`，
> 一旦自动重启就会把 weston 一起拉起来，表现为「安卓又自己回到 weston 窗口里」。
> `waydroid-lab-network.service` 也去掉了 `Wants=waydroid-ui`，避免重启链路时连带拉起显示层。

> ⚠️ 改 `weston-run.sh` 时不要在它运行中原地改：bash 会继续从文件里往后读，
> 可能读到改了一半的内容，直接报「未找到命令 / 未绑定的变量」并退出
> （2026-12-10 14:00 实测踩过）。改完先 `systemctl --user restart waydroid-weston`。

---

## 2. 进 TarsLink「打点」就卡死（2026-12-10 现场分析）

### 结论

**不是 App 卡住，是安卓图形栈崩了在整机重启。**

### 证据链

```
1) /data/tombstones/tombstone_26、28（03:28–03:29、05:40–05:43 各一对）
     #01 hwcomposer.waydroid.so (hwc_wayland_thread+410) → abort

2) /data/tombstones/tombstone_27（surfaceflinger）
     setLayerGenericMetadata → HIDL return_status::assertOk
     Abort message: Status(EX_TRANSACTION_FAILED): 'DEAD_OBJECT'
   （composer 已死，SF 下一次 present 就 abort）

3) /data/anr/anr_2026-12-10-02-2x（6 份，每 36 秒一份，system_server 看门狗）
     "main" 线程卡在：
       ServiceManagerShim::waitForService("SurfaceFlinger")
       ← ComposerService::connectLocked()
       ← DisplayManagerService.<init>
       ← SystemServer.startBootstrapServices
   = 安卓正在启动，但 SurfaceFlinger 一直没注册上 → 启动卡住 → watchdog

4) App 自己的日志目录时间线（= 每次启动时间）
   02:29 → 02:56 → 03:07 → 03:29 → 03:36 → 04:04 → 04:07 → 04:08 → 04:09 → 04:36
   其中 04:04–04:09 五分钟连开五次 = 崩溃-重开在打转
```

关键判断依据：**TarsLink 自己没有任何 ANR / tombstone**，崩的是 composer 和 surfaceflinger。
屏幕停在最后一帧，是因为 SF 已经死了、没人再合成新帧。

### 触发源（按可能性排序，需复现验证）

1. **weston 被重启**（关窗 bug / 健康检查 / 崩溃）→ 容器里 composer 的 Wayland 连接断开 → abort。
   这条和「关窗又弹出来」是同一个根，所以先修关窗。
2. 打点页面渲染负载高，在 pixman 软合成 + 内存压力下触到同一 abort。
3. 宿主机内存/swap 压力（实测 swap 用 14.8G、IO 阻塞 full 4.7%）把渲染链路拖死。

### 复现与取证

```bash
wdl up com.tars.link
wdl trace 10          # 另开一个终端，然后进打点
```

`wdl trace` 每 2 秒检查会话与 surfaceflinger PID，一旦 PID 变化（= 图形栈崩过）或会话掉线，
立即把宿主 + 安卓现场落到 `.runtime/reports/`。

### 候选缓解（按优先级）

1. `wdl renderer gl` 后用 `wdl down && wdl up`（硬加速合成，降 CPU；`xwd` 截图会变白但人眼正常）；
2. 打点时不要用 `Super+←/→` 平铺、不要拖边框（见第 4 节）；
3. 给机器留内存：关掉 Chrome/Firefox/飞书这类大户，或给容器加 `lxc.cgroup2.memory.max`（有 OOM 风险）；
4. 确认健康检查没有在反复重启 UI（`wdl logs waydroid-health`）。

---

## 3. 拖窗口边框 / 平铺 → 安卓重启（2026-12-10 找到真因并修复）

```
窗口尺寸变化
   │
   ▼
Wayland 输出尺寸变化
   │
   ▼
安卓 composer (hwcomposer.waydroid.so) dump core
   │
   ▼
surfaceflinger abort（DEAD_OBJECT）→ Android 整机重启
   │
   ▼
屏幕停在最后一帧 / 过一会儿「重新进入 weston」
```

### 之前为什么没挡住

旧 `fix-window.sh` 用 `xprop -f WM_NORMAL_HINTS 32i -set ...` 设 min=max。
`xprop` 只能写 `INTEGER` / `ATOM` / `STRING` 类型，而 `WM_NORMAL_HINTS` 必须是
**`WM_SIZE_HINTS`** 类型 —— 写完之后属性变成 `WM_NORMAL_HINTS(INTEGER)`，
mutter 直接忽略，尺寸锁**从未生效**。实测：

```
设锁后：WM_NORMAL_HINTS(INTEGER) = 48, 0, 0, 1280, 800, ...
_NET_WM_ALLOWED_ACTIONS = … _NET_WM_ACTION_RESIZE, _NET_WM_ACTION_MAXIMIZE_HORZ …
xdotool windowsize 1000x700  →  真的变成 1000x700   ← 锁是空的
```

### 现在怎么修的

改成调用 Xlib 的 `XSetWMNormalHints`（`lib/x11-sizehints.py`，python3 ctypes，无额外依赖）。
实测同一套动作：

```
WM_NORMAL_HINTS(WM_SIZE_HINTS):
    program specified minimum size: 1280 by 800
    program specified maximum size: 1280 by 800
_NET_WM_ALLOWED_ACTIONS = MOVE, MINIMIZE, CHANGE_DESKTOP, CLOSE, ABOVE, BELOW
                          （RESIZE / MAXIMIZE / FULLSCREEN 都没了）
xdotool windowsize 1000x700  →  仍然是 1280x800   （被钳住）
```

生效时机：`waydroid-weston.service` 的 `ExecStartPost`，以及健康检查每分钟兜底。

### 仍然可能绕过的操作

- 直接改显示器分辨率/缩放（`xrandr`、GNOME 显示设置）；
- 用 `wmctrl -e`/`xrandr` 之类在窗口层面强推（会被钳，但值得留意）。

想要「怎么缩放都不影响安卓」，只能换显示通路：weston headless 固定输出 + wayvnc。

---

## 4. 已知坑（本机实测）

1. **ufw 会挡容器**：`deny (routed)` + `deny (incoming)` 会让容器拿不到 DHCP、也上不了网。
   需要：`ufw allow in on waydroid0 to any port 67 proto udp`、`port 53`、
   `ufw route allow in on waydroid0 out on enp2s0`（wlo1 同理）、`ufw allow in on waydroid0`。
2. **TarsLink 只有 arm64-v8a**：x86_64 镜像直装会 `INSTALL_FAILED_NO_MATCHING_ABIS`，需要 ARM 转译层（本机永久使用 libhoudini，见 `wdl bridge`）。
   代价是 arm 代码在 CPU 上转译执行，重计算页面会明显更慢。
3. **`waydroid app install` 不可用**（要 binder 平台服务，会话 FROZEN 时静默失败）：
   用 `wdl app install <apk>`（内部走 `pm install -r -g`）。
4. **`waydroid shell` 需要 root**：`sudo waydroid shell -- ...`；少了 `--` 参数会被 waydroid 自己吃掉。
5. **窗口空白 ≠ 没显示**：GL 渲染时 `xwd` 截图是白的，人眼正常；要截图验证用 pixman。
6. **容器 freeze**：没有 UI 客户端时容器会 freeze（`suspend_action=freeze`），看起来像卡住；
   保持 `waydroid-ui` 在跑即可。
7. **容器重建后 `.201/.252` 会丢**：veth 是容器 netns 里的运行时对象，LXC 配置会被 waydroid 覆盖。
   由 `waydroid-lab-network.service` + NM dispatcher 自动补；手动补 `wdl net up`。
8. **`wlo1` 若是 AP 模式**（本机自己开热点、地址 10.42.0.1）会和机器人 AP 撞地址，
   此时 `ping 10.42.0.1` 通的是本机。验收前确认：
   `nmcli -t -f DEVICE,STATE,CONNECTION dev | grep wlo1`。
9. **App 写日志报 `errno=13`**（EACCES），Unity 侧误报「磁盘空间不足 code=6601」——
   waydroid scoped storage 限制，功能正常，但 App 的 log 目录里文件永远是 0 字节。

---

## 5. 怎么读现场文件

| 文件 | 看什么 |
|---|---|
| `/data/anr/anr_*` | 第一行 `Subject:`（谁被卡住）；`"main"` 线程栈（卡在哪个调用） |
| `/data/tombstones/tombstone_*` | `Cmdline:`（谁崩的）、`signal`/`Abort message`、`backtrace` 前 3 帧 |
| `logcat -b crash -d` | Java 层崩溃/ANR 上下文 |
| `/data/system/dropbox/` | `system_server_wtf@*`（系统级异常记录） |
| `journalctl --user -u waydroid-weston` | weston 启动/退出/重启次数（`NRestarts`） |

常用命令：

```bash
wdl doctor
sudo waydroid shell -- ls -la /data/anr /data/tombstones | tail
sudo waydroid shell -- dumpsys SurfaceFlinger | head -40    # 看 HWC composition / GLES
systemctl --user show waydroid-weston -p NRestarts
```

---

## 6. 性能与内存

- 默认 `pixman` 软合成：稳、可截图，但吃 CPU；`gl` 走 iris 硬加速。
- 容器**没有内存上限**，安卓里 `top` 看到的是宿主内存。
- 宿主机 swap 长期打满时，任何图形操作都可能被拖到看起来像卡死；
  先 `free -h`、`cat /proc/pressure/io` 看一眼再归因。

---

## 7. 容器启动后登录报「连接超时」（2026-12-21 定位）

**现象**：登录页点「连接机器人」后，App 能收到机器人遥测，WebSocket 8788 / KCP 7788 都正常，
但约 20 秒提示「连接超时，请检查机器人 IP 与网络后重试」；宿主抓包看到 App 的 UDP 9788 源地址是
`192.168.240.112`（容器 `eth0` NAT 成宿主 IP），机器人回包发到宿主 `:9788` 后进不了容器。

**根因**：容器启动时 Android `netd` 会重刷策略路由表，把 `waydroid-lab-network` 在容器内添加的
`pref 3000 to 10.88.62.0/23 lookup 4244` 等规则清掉（表 4244 里的路由还在，规则没了）。

**新机器人网段连不上（例：10.88.163.106）**：容器内没有该网段的 pref 3000 规则时会回落到
`eth0` NAT（源地址 192.168.240.x），TarsLink 会打印 `localIp=10.88.62.252` 但机器人回包
进不了容器，表现为连接失败。先在宿主机 `ip route get <机器人IP>` 确认经 `enp2s0` 可达，
再把机器人所在网段加入 `lib/net-up-all.sh` 的 `EXTRA_SUBNETS`（以及 `net-down-all.sh`、
`net-heal-rules.sh`），执行 `wdl net up`；验证：
`sudo waydroid shell -- ip route get 10.88.163.106` 应显示 `dev wdv3 src 10.88.62.252`。
于是 App 的 UDP 9788 落回 `eth0` 默认网络，源地址变成 `192.168.240.112`；KCP 7788 尚可工作，
但 UDP 9788 的握手 ack 永远收不到（日志里 `GlobalUdpApplication send connection message` 反复重发）。

**修复**：
- `wdl net heal`（`lib/net-heal-rules.sh`）：只检查并补回 3 条 `pref 3000` 规则；
- `wdl up` 挂完链路后立即 heal 一次；
- `waydroid-health.timer` 每分钟检查补回；
- `wdl app install` 装包前也 heal 一次。

**自检**：

```bash
wdl status | sed -n '/容器内策略路由/,/SSH/p'
sudo waydroid shell -- ip rule show | grep '^3000:'
sudo waydroid shell -- ip route get 10.88.62.136   # 应 dev wdv3 src 10.88.62.252
```

---

## 8. 首次登录 30 秒超时（X1-336 回退 X-194，2026-12-17 定位）

**现象**：冷启动后第一次登录，登完 30 秒弹「进入主页面超时，请重新连接」退回登录页；
同进程第二次登录 2～6 秒正常进首页。日志出现：

```
[URDFLoader] 型号目录 X1-336 未找到可用 URDF，自动回退到默认型号 X-194
[URDFLoader] STL 加载异常: Index was outside the bounds of the array.
```

**因果链**：
1. `AWE_Business_MainEntry` 等待 30 秒内连续 2 帧满足 `IsPresentationReady`；
2. `X1-336` 无内置/缓存 URDF → 回退内置 `X-194`（29 个 STL，含 8MB+ 大网格）；
3. Waydroid（x86_64 + ndk_translation + 软渲染）冷启动首次并发解析 STL 时偶发
   `IndexOutOfRangeException`（不固定文件），失败网格 `sharedMesh == null`；
4. `URDFLoader.IsVisualReady` 要求所有 `MeshFilter.sharedMesh != null` → 永远 false；
5. 同时主线程解析/焊接顶点卡顿约 29 秒 → KCP 心跳超时 → 30 秒兜底超时退回登录页。

**结论/规避**：
- 真机原生 ARM64 + GPU 不会触发 30 秒阈值，这是 App 侧防呆不足 + Waydroid 环境性能问题；
- 临时：第二次登录即可成功；或用真机 `URDFCache/X1-336` 同步到
  `~/.local/share/waydroid/data/media/0/Android/data/com.tars.link/files/URDFCache/X1-336/`
  （`wdl app sync-urdf <本地目录> X1-336`），避免回退到笨重的 `X-194`；
- 根治需 App 修复：单网格失败不阻塞 `IsVisualReady`、异常打印完整堆栈/文件名、大网格分帧解析；
- **2026-12-22 补充**：STL/Weld 异常已定位到 x86_64 + `libndk_translation 0.2.3`，本机永久切 `libhoudini` 后 20/20 通过（见第 10 节）。

---

## 9. 模拟器连不上 143（宿主 WiFi DHCP /32 路由 + ufw 转发被丢，2026-12-21 定位）

**现象**：宿主 PC 能连 `10.88.60.143`，但 Waydroid 里的 TarsLink 连同一台机器人失败：
登录页反复 `AweWebService 开始第 N/10 次自动重连: 10.88.60.143`，
`ws://10.88.60.143:8788` 每次约 6.7 秒报 `Unable to connect to the remote server`；
但容器里 `ping 10.88.60.143` 却是通的。

**根因链**：
1. WiFi 连接（如 `yunshu_Staff-office`）的 DHCP 下发一条静态路由
   `10.88.60.143/32 via <wifi网关> dev wlo1`（metric 0），
   优先于有线 `10.88.60.0/23 dev enp2s0`（metric 100）；
2. 容器内策略路由把去 `10.88.60.143` 的流量从 `wdv3(10.88.62.252)` 交给宿主 `wdb1`；
3. 宿主转发按主路由表命中 /32 → 出口变成 wlo1；而 ufw 只放行 `wdb1 ↔ enp2s0`
   （`deny (routed)`）→ 包在宿主被丢：
   `kernel: [UFW BLOCK] IN=wdb1 OUT=wlo1 SRC=10.88.62.252 DST=10.88.60.143 ... DPT=8788`；
4. 143 完全收不到 SYN，TCP 8788 / UDP 9788 等全部超时。

> 两个“看起来通”的假象：容器里 `ping 143` 通，是因为 `ufw-before-forward` 无条件放行 ICMP echo；
> 容器里测 `tcp/22` 通，是因为 `PREROUTING -i wdb1 --dport 22 REDIRECT --to-ports 12222`
> 把它交给了宿主 SSH 代理，代理自己从宿主走 wlo1 连 143，并没有走容器的转发路径。

**修复**：宿主侧加独立表 4250 + 只匹配 `iif wdb1` 的策略规则，把去 `10.88.60.0/23`
的转发强制走 enp2s0，不改变宿主自己访问 143 的路由（仍走 wlo1）。
已固化进 `lib/net-up.sh`（有线链路 `ONLINK_SUBNETS`/`HOST_TABLE`）、`lib/net-down.sh`
与 `lib/net-heal-rules.sh`（每分钟 health 补回）。

**自检**：

```bash
ip rule show | grep 'iif wdb1'                 # 期望: 100: from all to 10.88.60.0/23 iif wdb1 lookup 4250
ip route show table 4250                      # 期望: 10.88.60.0/23 dev enp2s0 scope link
sudo waydroid shell -- nc -w 2 10.88.60.143 8788 </dev/null && echo ok
journalctl -k -n 50 | grep 'UFW BLOCK'        # 应不再出现 IN=wdb1 OUT=wlo1
```

---

## 10. 登录 143 偶发 STL/Weld 异常（libndk 0.2.3，2026-12-22 定位并切 libhoudini）

**现象**：冷启动登录 143 时偶发 `STL 加载异常`，日志总在
`URDFLoader.WeldStlVerticesAndRecalculateNormals`：
`stage=5.beforeWeld` 正常，`stage=5.afterWeld` 变成 `newVerts=1`、`remap` 长度为顶点数一半，
随后 `URDFLoader.cs:787 op=remap` 越界；也有 `NullReferenceException`、
`URDFLoader.cs:764 op=dictionary lookup index=-1`，偶发 `UnityMain` 在
`libndk_translation.so` 内 SIGSEGV/SIGABRT。

**对照结论**（同一 APK 1.0.27019、同一登录流程、每轮冷启动、失败不中断）：

| 模式 | 有效轮次 | 成功 | STL_FAIL | NATIVE_CRASH | 其他关闭 | STL 相关异常 |
|---|---:|---:|---:|---:|---:|---:|
| 默认 libndk two-gear（基线） | 20 | 11 | 7 | 1 | 1 | **8/20** |
| `ndk_translation.mode=light-translate-or-interpret` | 20 | 7 | 11 | 0 | 2 | **11/20** |
| `ro.ndk_translation.flags=accurate-sigsegv` | 20 | 11 | 8 | 1 | 0 | **9/20** |
| `ro.ndk_translation.flags=enable-disjoint-regions-translation` | 20 | 10 | 8 | 1 | 1 | **9/20** |
| **libhoudini（houdini `14.0.0_z.GoogleGame_com1.3`）** | **20** | **20** | **0** | **0** | **0** | **0/20** |

- `interpret-only` 纯解释执行太慢（冷启动约 90–130s，100s 内到不了 STL 加载阶段），已中止不可评估；
- 基线 vs Houdini：STL 相关异常 8/20 vs 0/20（Fisher 双侧 p≈0.0033），登录成功 11/20 vs 20/20（p≈0.0012）；
- Houdini 每轮日志确认 `mappedBridge=libhoudini.so`，`Weld` 的 `beforeWeld/afterWeld` 正常；
  成功轮 fallback→close 中位数约 2.6s（libndk 基线约 3.7s）。

**因果链**：

```
x86_64 Waydroid + libndk_translation 0.2.3
  ├─ heavy optimizer / accurate-sigsegv / disjoint-regions → 均无关
  └─ 换 libhoudini（同一 APK、同一 Unity/IL2CPP/GC、同一批 STL）→ 20/20 通过
        │
        ▼
问题在 libndk 转译层（或其与 Unity/IL2CPP/GC 的交互）
        │
        ▼
Weld 期间 remap/顶点/托管对象状态被破坏 → 越界 / NullRef / 原生崩溃
```

**永久修复（本机测试机）**：切到 `libhoudini`，把安装/切换/回滚固化进仓库：

```bash
wdl bridge status
wdl bridge install libhoudini                 # 自动下载+校验 MD5+备份+安装+切属性+重启验证
wdl bridge rollback                           # 需要时用最近备份恢复 libndk 原状
sudo waydroid shell -- getprop ro.dalvik.vm.native.bridge   # 应输出 libhoudini.so
```

**自检**：
- `wdl bridge status`：`waydroid_base.prop`、`waydroid.cfg` 与容器实际值都为 `libhoudini.so`，
  overlay 有 `lib64/libhoudini.so`、`bin/houdini64`；
- App 日志 `[URDFLoader][WeldEnv] ... mappedBridge=libhoudini.so`；
- 冷启动登录 143 不再出现 `remap` 越界 / `newVerts=1` / `NullReferenceException`。
