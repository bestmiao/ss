#!/usr/bin/env python3
"""Run install.sh under a pty in the stub test env and capture full output.

Usage: pty-menu.py <mode> <outfile>
  mode: menu            -> no ACTION, feed Enter (default 2 = view) then 7 (exit)
        menu-loop       -> no ACTION, feed 2 (view, no node) then 7 (exit)
        google          -> no ACTION, needs a node: feed 6 (toggle google) then 7 (exit)
        google-nonode   -> no ACTION, no node: feed 6 (toggle flag only) then 7 (exit)
        traffic-settings-> no ACTION, needs a node: feed 5, then 6 values, then 7 (exit)
        edit            -> ACTION=edit, feed 8443 (new port) then Enter (keep user) then Enter (keep pass)
        delete          -> ACTION=delete, feed Enter (default N = cancel, keeps node)
"""
import os
import pty
import sys
import time

T = "/tmp/vx-traffic-test"
ENV = dict(os.environ)
ENV.update({
    "TQ_TEST_ROOT": f"{T}/run",
    "TQ_SYSFS_ROOT": f"{T}/run/sysfs",
    "TQ_IFACE": "eth0",
    "PATH": f"{T}/bin:" + ENV.get("PATH", ""),
    "HOME": f"{T}/home",
    "LC_ALL": "C",
    "TZ": "UTC",
    "S5_BIN": f"{T}/s5bin/s5",
    "S5_BACKUP": f"{T}/s5bin/s5-install.sh",
})

# fresh stub run dir (like setup_run, but keep the installed node)
os.system(f"rm -rf {T}/run {T}/home/.acme.sh")
os.makedirs(f"{T}/run/sysfs/eth0/statistics", exist_ok=True)
os.makedirs(f"{T}/home", exist_ok=True)
os.makedirs(f"{T}/s5bin", exist_ok=True)
for name, val in [("sing-box.active", "1"), ("tc.root", "0"), ("tc.ingress", "0")]:
    open(f"{T}/run/{name}", "w").write(val)
for name in ["log", "ipt.rules", "ipt.counters"]:
    open(f"{T}/run/{name}", "w").write("")
open(f"{T}/run/sysfs/eth0/statistics/rx_bytes", "w").write("0")
open(f"{T}/run/sysfs/eth0/statistics/tx_bytes", "w").write("0")

mode = sys.argv[1]
outfile = sys.argv[2]
if mode == "delete":
    ENV["ACTION"] = "delete"
if mode == "edit":
    ENV["ACTION"] = "edit"
if mode == "update":
    open(f"{T}/run/fake-install.sh", "w").write(
        "#!/usr/bin/env bash\necho FAKE-NEW-S5-SCRIPT\n"
    )

FEEDS = {
    "menu": [b"\n", b"8\n"],
    "menu-loop": [b"2\n", b"8\n"],
    "google": [b"6\n", b"8\n"],
    "google-nonode": [b"6\n", b"8\n"],
    "traffic-settings": [b"5\n", b"max\n", b"quarterly\n", b"15\n", b"throttle\n", b"180G\n", b"250K\n", b"8\n"],
    "update": [b"7\n", b"8\n"],
    "edit": [b"8443\n", b"\n", b"\n"],
    "delete": [b"\n"],
}

pid, fd = pty.fork()
if pid == 0:
    os.execve("/bin/bash", ["bash", "/home/hatch/workspace/vx/install.sh"], ENV)
else:
    time.sleep(1.0)
    for chunk in FEEDS.get(mode, [b"\n"]):
        try:
            os.write(fd, chunk)
        except OSError:
            break
        time.sleep(0.7)
    out = b""
    while True:
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
    _, status = os.waitpid(pid, 0)
    text = out.decode("utf-8", "replace").replace("\r\n", "\n")
    with open(outfile, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"wrote {outfile} rc={os.waitstatus_to_exitcode(status)} bytes={len(text)}")
