"""Control one background caffeinate and the macOS system sleep switch."""
import fcntl
import os
import re
import signal
import subprocess
import sys
import time

TAG = "dotfiles-awake"


def disabled():
    info = subprocess.check_output(
        ["/usr/sbin/ioreg", "-r", "-n", "IOPMrootDomain", "-d", "1"], text=True)
    flag = re.search(r'"SleepDisabled"\s*=\s*(Yes|No)', info)
    if not flag:
        raise RuntimeError("无法读取系统休眠开关")
    return flag[1] == "Yes"


def workers():
    # Match our private argv[0] and user, never another app's caffeinate.
    result = subprocess.run(["/usr/bin/pgrep", "-u", str(os.getuid()), "-fx", TAG + " -di"],
                            stdout=subprocess.PIPE, text=True)
    if result.returncode not in (0, 1):
        result.check_returncode()
    return {int(pid) for pid in result.stdout.split()}


def start():
    detach = [(os.POSIX_SPAWN_OPEN, fd, os.devnull, os.O_RDWR, 0) for fd in range(3)]
    return os.posix_spawn("/usr/bin/caffeinate", [TAG, "-di"], os.environ,
                          setsid=True, file_actions=detach)


def stop(pids):
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass


def switch(command):
    active = workers()
    locked = disabled()
    want_lock = command == "superawake"
    new_pid = start() if command != "rest" and not active else None
    try:
        if new_pid and new_pid not in workers():
            raise RuntimeError("未能确认 caffeinate 启动")
        if locked != want_lock:
            subprocess.run(["/usr/bin/sudo", "/usr/bin/pmset", "-a", "disablesleep",
                            "1" if want_lock else "0"], check=True)
    except (OSError, RuntimeError, subprocess.CalledProcessError, KeyboardInterrupt):
        if new_pid:
            stop([new_pid])
        raise
    if command == "rest":
        # Recheck ownership after a potential password prompt.
        stop(active & workers())

    # Both the kernel switch and SIGTERM can take a moment to settle.
    for _ in range(20):
        if disabled() == want_lock and bool(workers()) == (command != "rest"):
            return
        time.sleep(0.05)
    raise RuntimeError("未能确认切换结果，请运行 sleepstat 查看")


def show():
    locked = disabled()
    if locked or workers():
        print("☕ awake：已开启（caffeinate 正在阻止空闲睡眠）")
    else:
        print("💤 awake：未开启（caffeinate 未阻止空闲睡眠）")
    if locked:
        print("🔒 禁止休眠：已开启（合盖不睡，出门前记得 rest）")
    else:
        print("💤 禁止休眠：未开启（合盖会睡眠）")


def main(args):
    if len(args) != 1 or args[0] not in ("awake", "superawake", "rest", "sleepstat"):
        raise ValueError("请直接运行 awake、superawake、rest 或 sleepstat，无需参数")
    if args[0] != "sleepstat":
        # Serialize switches from different terminals without a state or PID file.
        with open(__file__, "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            switch(args[0])
    show()


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        sys.exit(f"防休眠操作失败 · {exc}")
