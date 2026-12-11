#!/usr/bin/python3
# Acts on the Galaxy Book's Fn keys for the logged-in desktop user:
#   Fn+F10 (KEY_MICMUTE)  runs camera-block.sh toggle
#   Fn+F1  (KEY_PROG1)    opens the Galaxy Book settings app (book4e-settings) over
#                         D-Bus; D-Bus starts it first if it is installed but not running
# Both arrive on the "Samsung Galaxy Book EC hotkeys" input device, which only the EC
# driver creates, so the same keys from other keyboards don't count.
# Started by book4e-camera-block-key.service (root, needed to read the input device).
import os, pwd, select, struct, subprocess, time

NAME = "Samsung Galaxy Book EC hotkeys"
TOGGLE = "/usr/local/libexec/book4e/camera-block.sh"
KEY_MICMUTE, KEY_PROG1, EV_KEY = 248, 148, 1
SETTINGS = ["gdbus", "call", "--session", "--timeout", "20",
            "--dest", "io.github.book4e.Settings", "--object-path", "/Settings",
            "--method", "io.github.book4e.Settings.Activate"]
FMT = "llHHi"
SZ = struct.calcsize(FMT)


def find_device():
    for ev in sorted(os.listdir("/sys/class/input")):
        if not ev.startswith("event"):
            continue
        try:
            with open(f"/sys/class/input/{ev}/device/name") as f:
                if f.read().strip() == NAME:
                    return f"/dev/input/{ev}"
        except OSError:
            pass
    return None


def desktop_users():
    """Users with a running session bus and Plasma (where the pop-up goes)."""
    users = []
    for uid in os.listdir("/run/user"):
        if not uid.isdigit() or int(uid) < 1000:
            continue
        if os.path.exists(f"/run/user/{uid}/bus"):
            try:
                users.append((pwd.getpwuid(int(uid)).pw_name, uid))
            except KeyError:
                pass
    return users


def run_as_users(cmd, timeout):
    for user, uid in desktop_users():
        env = {"XDG_RUNTIME_DIR": f"/run/user/{uid}",
               "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus",
               "HOME": pwd.getpwnam(user).pw_dir,
               "PATH": "/usr/bin:/bin"}
        try:
            subprocess.run(["runuser", "-u", user, "--", "env"] +
                           [f"{k}={v}" for k, v in env.items()] + cmd,
                           timeout=timeout, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            pass


def toggle():
    run_as_users(["bash", TOGGLE, "toggle"], 60)


def open_settings():
    # fails quietly when the app is not installed
    run_as_users(SETTINGS, 30)


def main():
    while True:
        dev = find_device()
        if not dev:
            time.sleep(5)
            continue
        try:
            fd = os.open(dev, os.O_RDONLY)
        except OSError:
            time.sleep(5)
            continue
        try:
            while True:
                select.select([fd], [], [])
                data = os.read(fd, SZ * 64)
                mic = settings = False
                for i in range(0, len(data) - SZ + 1, SZ):
                    _, _, ty, code, val = struct.unpack(FMT, data[i:i + SZ])
                    if ty == EV_KEY and val == 1:
                        mic |= code == KEY_MICMUTE
                        settings |= code == KEY_PROG1
                if settings:
                    open_settings()
                if mic:
                    toggle()
                if mic or settings:
                    # drop presses that queued up while toggling
                    while select.select([fd], [], [], 0)[0]:
                        os.read(fd, SZ * 64)
        except OSError:
            pass  # device went away (driver reload): look for it again
        finally:
            os.close(fd)
        time.sleep(1)


if __name__ == "__main__":
    main()
