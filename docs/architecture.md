# 架构

## 图：整体分层

```
                    ┌──────────────────────── 宿主机（Ubuntu/X11）────────────────────────┐
桌面图标 ──────────▶│ bin/wdl ──┬─ lib/display.sh ── systemd --user 单元                    │
                    │           │     ├─ waydroid-weston.service  →  lib/weston-run.sh     │
                    │           │     └─ waydroid-ui.service      →  /usr/bin/waydroid     │
                    │           ├─ lib/net.sh ── net-up-all.sh ── net-up.sh（ip/veth/路由）│
                    │           ├─ lib/health.sh（timer 每分钟）                            │
                    │           └─ lib/doctor.sh（现场采集/盯现场）                          │
                    │                                                        │             │
                    │   weston(X11 后端, socket=waydroid-weston) ◀──────────┘             │
                    │        ▲                                                            │
                    │        │ Wayland                                                    │
                    │   show-full-ui（waydroid-ui）                                        │
                    │        │ binder/wayland                                             │
                    └────────┼────────────────────────────────────────────────────────────┘
                             ▼
                    ┌──────────────── Waydroid 容器（LXC, Android 13）────────────────┐
                    │ surfaceflinger ← composer@2.1 (hwcomposer.waydroid.so)          │
                    │ TarsLink (arm64 APK → libhoudini 转译，wdl bridge 管理)           │
                    │ wdv1=10.42.0.201/24   wdv3=10.88.62.252/23   eth0=192.168.240.x │
                    └─────────────────────────────────────────────────────────────────┘
```

## 图：启动顺序（`wdl up`）

```
1. waydroid-container（system 单元）
        │
2. waydroid-weston（user）──▶ wayland socket: /run/user/1000/waydroid-weston
        │                       └ ExecStartPost: 钉死窗口 1280x800
3. waydroid-ui（Requires weston）──▶ waydroid show-full-ui（会话随它启动）
        │
4. 等 Session RUNNING 且 `waydroid app list` 有响应
        │
5. waydroid-lab-network（oneshot）
        ├─ bridge wdb0 / wdb1 + ip_forward + proxy_arp
        ├─ 定点代理 ARP：ip neigh proxy 10.42.0.201 dev wlo1
        ├─ 宿主路由：10.42.0.201/32 dev wdb0
        └─ veth 进容器 netns + 容器内 pref 3000 策略路由
        │
6. （可选）拉起 app 并确认在 dumpsys window 里到前台
```

## 图：关窗（`x` 按钮）

```
你点 x
  │
  ▼
weston 进程自己正常退出 rc=0
  │
  ▼
lib/weston-run.sh：SEEN=1 且 rc=0 → 判定用户关闭
  ├─ systemctl --user stop waydroid-ui waydroid-lab-network
  ├─ sudo systemctl stop waydroid-container（释放内存）
  └─ exit 0  →  Restart=no / on-failure 都不触发，窗口不会自己回来
```

对比：weston 崩溃（rc≠0）→ 只记日志、`exit 0`；单元 `Restart=no` 也不会拉起。
默认不撤链路/容器（UI 会随 weston 停，会话与容器随之停，重启是冷启动约 43 秒）；
`CRASH_TEARDOWN=1` 会在崩溃时额外显式停 UI / 链路 / 容器。

## 单元依赖

```
graphical-session.target
  ├─ waydroid-weston.service      PartOf
  ├─ waydroid-ui.service          Requires=weston（刻意不用 BindsTo）
  └─ waydroid-lab-network.service After/Wants=ui
waydroid-container.service        （system 级，按需 start）
timers.target
  └─ waydroid-health.timer → waydroid-health.service
```

## 网络两条真实地址链路

```
① 热点（机器人自开 10.42.0.1）
机器人 10.42.0.1 ─ wlo1 ─ 宿主(proxy-arp 10.42.0.201, route /32→wdb0)
                              └ wdb0(10.42.0.254/32) ─ wdv0 ─ 容器 wdv1=10.42.0.201/24

② 有线（机器人 10.88.62.85 经公司路由可达）
机器人 10.88.62.85 ─ enp2s0(10.88.61.248/23) ─ 宿主(proxy-arp 10.88.62.252, route /32→wdb1)
                              └ wdb1(10.88.61.251/32) ─ wdv2 ─ 容器 wdv3=10.88.62.252/23
```

容器内策略路由（pref 3000，早于 Android netd 的 10000+ 规则）：

```
to 10.42.0.0/24  lookup 4243  → wdv1, src 10.42.0.201
to 10.88.60.0/23 lookup 4244  → wdv3, src 10.88.62.252
to 10.88.62.0/23 lookup 4244  → wdv3, src 10.88.62.252
to 10.88.162.0/23 lookup 4244 → wdv3, src 10.88.62.252
```

不用全局 `proxy_arp`；只对这两个地址做定点代理，避免本机替整个网段应答 ARP。
