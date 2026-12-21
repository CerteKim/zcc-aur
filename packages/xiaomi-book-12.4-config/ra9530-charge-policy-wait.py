#!/usr/bin/env python3
"""阻塞等待 pen_present sysfs 通知与 input 子系统 add uevent —— 给 ra9530-charge-policy.sh 使用。

内核的契约写在 kernfs_generic_poll() 上面那段注释里（fs/kernfs/file.c）：

  * 先把内容读一次（快照），然后 poll/select 等变化；
  * 驱动侧调 sysfs_notify() 时，poll 会额外置上 EPOLLERR|EPOLLPRI；
  * **只能请求 POLLPRI** —— sysfs 属性永远返回 DEFAULT_POLLMASK（可读），
    请求 POLLIN 会让 poll 立刻返回，等于空转；
  * 唤醒之后必须 close+reopen，或者 seek 回 0 再读一次，否则不会再次通知。

同时监听内核 NETLINK_KOBJECT_UEVENT：当 HID 触摸/笔在启动、复位或挂起恢复后
重新探测出新的 inputN 节点时，立刻吐出一条 "input" 通知上层补写 inhibited=1，
从而不再需要 1 Hz 定时轮询兜底。

路径不存在时（驱动还没加载）不退出，等着重试；属性被移除（模块重载）才退出，
交给调用方重新解析路径再起一个。
"""

import os
import select
import socket
import sys
import time


# Linux ABI (<linux/netlink.h>): Python 标准库 socket 模块未导出该常量。
NETLINK_KOBJECT_UEVENT = getattr(socket, "NETLINK_KOBJECT_UEVENT", 15)


def open_input_uevent_socket():
    """打开内核 kobject uevent netlink 套接字；失败时返回 None（退化为仅等 sysfs）。"""
    try:
        sock = socket.socket(
            socket.AF_NETLINK, socket.SOCK_RAW, NETLINK_KOBJECT_UEVENT
        )
        sock.bind((0, 1))  # group 1 = kernel uevents
        sock.setblocking(False)
        return sock
    except OSError:
        return None


def drain_input_add_events(sock) -> bool:
    """排空当前待读的 netlink 报文，若有 inputN 设备新增事件则返回 True。"""
    matched = False
    while True:
        try:
            data = sock.recv(8192)
        except BlockingIOError:
            break
        except OSError:
            break

        if not data:
            break

        fields = data.split(b"\x00")
        has_add = False
        has_input = False
        has_name = False
        for f in fields:
            if f == b"ACTION=add":
                has_add = True
            elif f == b"SUBSYSTEM=input":
                has_input = True
            elif f.startswith(b"NAME="):
                has_name = True
        if has_add and has_input and has_name:
            matched = True

    return matched


def main() -> int:
    if len(sys.argv) < 2:
        print("用法: ra9530-charge-policy-wait.py <sysfs 属性> [重试间隔秒]", file=sys.stderr)
        return 2

    path = sys.argv[1]
    retry = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0

    fd = None
    while fd is None:
        try:
            fd = os.open(path, os.O_RDONLY)
        except OSError:
            # 驱动可能还没加载 / 设备不在；等一会儿再看
            time.sleep(retry)

    nl_sock = open_input_uevent_socket()
    nl_fd = nl_sock.fileno() if nl_sock is not None else -1

    poller = select.poll()
    poller.register(fd, select.POLLPRI)
    if nl_fd >= 0:
        poller.register(nl_fd, select.POLLIN)

    # 先读一次快照武装 POLLPRI
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        os.read(fd, 4096)
    except OSError:
        print("reload", flush=True)
        return 1

    while True:
        try:
            events = poller.poll()             # 阻塞到 sysfs_notify() 或 input uevent
        except OSError:
            print("reload", flush=True)
            return 1

        for ev_fd, _mask in events:
            if ev_fd == fd:
                try:
                    os.lseek(fd, 0, os.SEEK_SET)
                    value = os.read(fd, 4096)  # 读新值并重新武装 POLLPRI
                except OSError:
                    print("reload", flush=True)
                    return 1                   # 属性没了：立刻通知调用方重来
                if not value:
                    print("reload", flush=True)
                    return 1
                print(
                    f"pen:{value.strip().decode(errors='replace')}",
                    flush=True,
                )
            elif ev_fd == nl_fd and nl_sock is not None:
                if drain_input_add_events(nl_sock):
                    print("input", flush=True)


if __name__ == "__main__":
    sys.exit(main())
