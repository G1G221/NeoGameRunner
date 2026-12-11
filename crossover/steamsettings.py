#!/usr/bin/env python3
"""Steam's own settings file. Only while that Steam is closed; the first original is kept next to it as *.neogame-bak.
steamsettings.py overlay <localconfig.vdf>                     in-game overlay off (it makes the mouse lag under Wine)
steamsettings.py options <localconfig.vdf> <appid> <options>   the game's Launch Options, unless you wrote your own"""
import os, re, shutil, sys

what, path = sys.argv[1:3]
try:
    old = open(path, encoding="utf8").read()
except OSError:
    sys.exit()
new = old
if what == "overlay":
    new = re.sub(r'("EnableGameOverlay"\s+)"1"', r'\1"0"', old)
    if '"EnableGameOverlay"' not in new:
        new = re.sub(r'(\n\t"system"\n\t\{\n)', r'\1' + '\t\t"EnableGameOverlay"\t\t"0"\n', new, count=1)
else:
    app, options = sys.argv[3:5]
    m = re.search(r'\n(\t{5})"%s"\n\t{5}\{\n(.*?)\n\t{5}\}' % app, old, re.S)
    if not m:
        sys.exit()
    body = m[2]
    line = re.search(r'(\t{6}"LaunchOptions"\s+)"([^"]*)"', body)
    if line and line[2] and not line[2].startswith("-windowed -noborder -w "):
        sys.exit()
    entry = '\t\t\t\t\t\t"LaunchOptions"\t\t"%s"' % options
    body = body[:line.start()] + entry + body[line.end():] if line else entry + "\n" + body
    new = old[:m.start(2)] + body + old[m.end(2):]
if new != old:
    bak = path + ".neogame-bak"
    if not os.path.exists(bak):
        shutil.copy2(path, bak)
    with open(path, "w", encoding="utf8") as f:
        f.write(new)
