#!/usr/bin/env python3
"""waydroid-ssh-proxy.py — 规避 TarsLink(SSHJ 0.37) 的 SSH key-exchange 竞态。

背景：SSHJ 0.37 在「服务端 KEXINIT 比客户端 KEXINIT 先到」时会踩 Promise.clear()
竞态（上游 PR #912 修复），表现为 SSH 连接随机卡 30 秒后超时，拖住 TarsLink
主线程并触发 KCP 心跳误判，最终退回登录页。

做法：宿主机 iptables 把容器发往任意机器人 22 端口的流量 REDIRECT 到本代理
(默认 0.0.0.0:12222)。代理用 SO_ORIGINAL_DST 找回原目标机器人，再连它：
  1. 先转发机器人 banner（客户端要看到 banner 才会发自己的 KEXINIT）
  2. 暂存机器人后续数据（即 KEXINIT），等客户端把 KEXINIT 发出来后再放行
这样客户端总是先发 KEXINIT，避开竞态。握手之后完全透传。
"""
import os
import select
import socket
import struct
import sys
import threading
import time

LISTEN_PORT = int(os.environ.get("SSH_PROXY_PORT", "12222"))
SO_ORIGINAL_DST = 80
GATE_TIMEOUT = 0.5    # 等客户端 KEXINIT 的上限（秒）
GATE_TAIL = 0.002     # 放行 KEXINIT 前再停一下
# TarsLink 进入主页时会先开一条临时 SSH 连接 A，几十毫秒后主流程把它断开再开真连接 B。
# A 在 kex 未完成时被 disconnect() 会触发 SSHJ 0.37 的悬挂 30s bug。
# 这里让所有新连接在「看到机器人 banner 之前」先等 HANDSHAKE_DELAY：A 期间被应用关掉就
# 立即关闭（让 A 的 connect 快速失败），B 存活过等待后再正常握手。
HANDSHAKE_DELAY = float(os.environ.get("SSH_PROXY_HANDSHAKE_DELAY", "0.25"))


def log(msg):
    print(f"[wd-ssh-proxy] {msg}", flush=True)


def original_dst(sock):
    raw = sock.getsockopt(socket.SOL_IP, SO_ORIGINAL_DST, 16)
    port = struct.unpack("!H", raw[2:4])[0]
    ip = socket.inet_ntoa(raw[4:8])
    return ip, port


def pipe_c2s(csock, ssock, kex_seen, banner_done=False):
    """客户端 -> 机器人：立即转发，并检测客户端是否已发出 banner 之后的数据(KEXINIT)。"""
    banner_done = bool(banner_done)
    try:
        while True:
            data = csock.recv(65536)
            if not data:
                try:
                    ssock.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
                return
            if not banner_done:
                nl = data.find(b"\n")
                if nl >= 0:
                    banner_done = True
                    if nl + 1 < len(data):
                        kex_seen.set()
            else:
                kex_seen.set()
            ssock.sendall(data)
    except OSError:
        try:
            ssock.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def pipe_s2c(csock, ssock, kex_seen):
    """机器人 -> 客户端：先放 banner，再卡住直到客户端 KEXINIT 发出，之后全透传。"""
    buf = b""
    try:
        while b"\n" not in buf:
            data = ssock.recv(65536)
            if not data:
                return
            buf += data
        idx = buf.find(b"\n") + 1
        csock.sendall(buf[:idx])

        # 等客户端把 KEXINIT 发出来（最多 GATE_TIMEOUT），再稍微停一下放行。
        kex_seen.wait(GATE_TIMEOUT)
        time.sleep(GATE_TAIL)

        rest = buf[idx:]
        if rest:
            csock.sendall(rest)
        while True:
            data = ssock.recv(65536)
            if not data:
                try:
                    csock.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
                return
            csock.sendall(data)
    except OSError:
        try:
            csock.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def wait_client_prekex(csock, delay):
    """等待 delay 秒再开始握手，同时预读客户端初始数据；若客户端提前关闭则返回 None。"""
    buf = b""
    deadline = time.monotonic() + delay
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return buf
        r, _, _ = select.select([csock], [], [], remaining)
        if not r:
            continue
        try:
            data = csock.recv(65536)
        except OSError:
            return None
        if not data:
            return None
        buf += data


def handle(csock, caddr):
    ssock = None
    try:
        orig_ip, orig_port = original_dst(csock)
        csock.settimeout(None)
        client_buf = wait_client_prekex(csock, HANDSHAKE_DELAY)
        if client_buf is None:
            return
        ssock = socket.create_connection((orig_ip, orig_port), timeout=5)
        ssock.settimeout(None)
        kex_seen = threading.Event()
        if client_buf:
            ssock.sendall(client_buf)
            nl = client_buf.find(b"\n")
            if nl >= 0 and nl + 1 < len(client_buf):
                kex_seen.set()
        # 若预读阶段已吞掉客户端 banner，c2s 线程需知道 banner 已处理，避免再次等待换行。
        if client_buf and b"\n" in client_buf:
            t1 = threading.Thread(target=pipe_c2s, args=(csock, ssock, kex_seen, True), daemon=True)
        else:
            t1 = threading.Thread(target=pipe_c2s, args=(csock, ssock, kex_seen, False), daemon=True)
        t2 = threading.Thread(target=pipe_s2c, args=(csock, ssock, kex_seen), daemon=True)
        t1.start()
        t2.start()
        t1.join()
        t2.join()
    except OSError as e:
        log(f"conn {caddr} -> fail: {e}")
    finally:
        for s in (csock, ssock):
            if s is not None:
                try:
                    s.close()
                except OSError:
                    pass


def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", LISTEN_PORT))
    srv.listen(128)
    log(f"listening on 0.0.0.0:{LISTEN_PORT}")
    try:
        while True:
            csock, caddr = srv.accept()
            threading.Thread(target=handle, args=(csock, caddr), daemon=True).start()
    except KeyboardInterrupt:
        pass
    finally:
        srv.close()


if __name__ == "__main__":
    main()
