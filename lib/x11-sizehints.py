#!/usr/bin/env python3
"""x11-sizehints.py —— 把 X11 窗口钉成固定尺寸（禁止交互式改大小）

为什么不用 xprop：
    xprop 的 -f/-set 只能写 INTEGER / ATOM / STRING 类型的属性，
    而 WM_NORMAL_HINTS 的类型必须是 WM_SIZE_HINTS。用 xprop 写过去会变成
    `WM_NORMAL_HINTS(INTEGER)`，mutter 直接忽略 —— 尺寸锁等于没设。
    （2026-12-10 实测：写完 windowsize 仍能把 1280x800 改成 1000x700）

用法:
    x11-sizehints.py <window-id> <width> <height> [--nodecor]

退出码: 0 成功；2 参数错误；3 连不上 X；4 设置失败
"""
import ctypes
import ctypes.util
import sys

# X11 常量（X.h / xlib.h）
USSize, PSize, PMinSize, PMaxSize = 2, 8, 16, 32
PropModeReplace = 0
XA_CARDINAL = 6
XA_ATOM = 4


class XSizeHints(ctypes.Structure):
    # xlib.h: long flags; int x,y,width,height; int min_width,min_height;
    #         int max_width,max_height; int width_inc,height_inc;
    #         struct { int x,y; } min_aspect, max_aspect;
    #         int base_width,base_height; int win_gravity;
    _fields_ = [
        ("flags", ctypes.c_long),
        ("x", ctypes.c_int), ("y", ctypes.c_int),
        ("width", ctypes.c_int), ("height", ctypes.c_int),
        ("min_width", ctypes.c_int), ("min_height", ctypes.c_int),
        ("max_width", ctypes.c_int), ("max_height", ctypes.c_int),
        ("width_inc", ctypes.c_int), ("height_inc", ctypes.c_int),
        ("min_aspect_x", ctypes.c_int), ("min_aspect_y", ctypes.c_int),
        ("max_aspect_x", ctypes.c_int), ("max_aspect_y", ctypes.c_int),
        ("base_width", ctypes.c_int), ("base_height", ctypes.c_int),
        ("win_gravity", ctypes.c_int),
    ]


def main(argv):
    if len(argv) < 4:
        print("用法: x11-sizehints.py <window-id> <width> <height> [--nodecor]", file=sys.stderr)
        return 2
    win = int(argv[1], 0)
    w, h = int(argv[2]), int(argv[3])
    nodecor = "--nodecor" in argv[4:]

    lib = ctypes.util.find_library("X11") or "libX11.so.6"
    X = ctypes.CDLL(lib)
    X.XOpenDisplay.restype = ctypes.c_void_p
    X.XOpenDisplay.argtypes = [ctypes.c_char_p]
    X.XSetWMNormalHints.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(XSizeHints)]
    X.XInternAtom.restype = ctypes.c_ulong
    X.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
    X.XChangeProperty.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong,
                                  ctypes.c_ulong, ctypes.c_int, ctypes.c_int,
                                  ctypes.c_void_p, ctypes.c_int]
    X.XFlush.argtypes = [ctypes.c_void_p]
    X.XCloseDisplay.argtypes = [ctypes.c_void_p]

    dpy = X.XOpenDisplay(None)
    if not dpy:
        print("连不上 X display", file=sys.stderr)
        return 3

    hints = XSizeHints()
    hints.flags = PSize | PMinSize | PMaxSize
    hints.x = hints.y = 0
    hints.width = hints.min_width = hints.max_width = w
    hints.height = hints.min_height = hints.max_height = h
    X.XSetWMNormalHints(dpy, ctypes.c_ulong(win), ctypes.byref(hints))

    if nodecor:
        # _MOTIF_WM_HINTS: MWM_HINTS_DECORATIONS=2, decorations=0
        atom = X.XInternAtom(dpy, b"_MOTIF_WM_HINTS", 0)
        data = (ctypes.c_ulong * 5)(2, 0, 0, 0, 0)
        X.XChangeProperty(dpy, ctypes.c_ulong(win), atom, atom, 32, PropModeReplace,
                          ctypes.cast(data, ctypes.c_void_p), 5)

    X.XFlush(dpy)
    X.XCloseDisplay(dpy)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
