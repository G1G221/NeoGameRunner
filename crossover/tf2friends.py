#!/usr/bin/env python3
"""tf2friends.py <.../Team Fortress 2/tf>: hides the friends list in TF2's main menu.
That panel asks Steam for data thousands of times a second under Wine and can take the menu down to 5 fps.
The menu file is read from your own copy of the game and the changed copy goes to tf/custom; no game file is changed."""
import os, re, struct, sys

tf = sys.argv[1]
vpk = os.path.join(tf, "tf2_misc_dir.vpk")
want = ("res", "resource/ui", "mainmenuoverride")


def read_vpk(path):
    d = open(path, "rb").read()
    magic, version, tree = struct.unpack_from("<III", d, 0)
    if magic != 0x55AA1234:
        sys.exit("not a VPK file: " + path)
    start = p = 28 if version == 2 else 12

    def text():
        nonlocal p
        e = d.index(b"\0", p)
        s = d[p:e].decode("latin-1")
        p = e + 1
        return s
    while ext := text():
        while folder := text():
            while name := text():
                _, pre, arc, off, size, _ = struct.unpack_from("<IHHIIH", d, p)
                head = d[p + 18:p + 18 + pre]
                p += 18 + pre
                if (ext, folder, name) == want:
                    if arc == 0x7FFF:
                        return head + d[start + tree + off:start + tree + off + size]
                    with open(path.replace("_dir.vpk", "_%03d.vpk" % arc), "rb") as f:
                        f.seek(off)
                        return head + f.read(size)


menu = read_vpk(vpk)
if not menu:
    sys.exit("TF2's menu file was not found; the game may have changed")
t = menu.decode("latin-1")
m = re.search(r'^\t"FriendsContainer"\s*\{', t, re.M)
if not m:
    sys.exit("the friends list was not found; the game may have changed")
depth, i = 1, m.end()
while depth:
    depth += {"{": 1, "}": -1}.get(t[i], 0)
    i += 1
out = os.path.join(tf, "custom/neogame_menu/resource/ui")
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, "mainmenuoverride.res"), "wb") as f:
    f.write((t[:m.start()] + t[i:].lstrip("\r\n")).encode("latin-1"))
print("the friends list is hidden in TF2's menu; undo: neogamerunner tf2-unfix")
