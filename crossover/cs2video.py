#!/usr/bin/env python3
# cs2video.py <cs2_video.txt> <w> <h>: borderless window of that size in CS2's own settings file
import sys,re
p,w,h=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
try: s=open(p).read()
except OSError: sys.exit()
r=w/h
for k,v in dict(defaultres=w,defaultresheight=h,refreshrate_numerator=0,refreshrate_denominator=0,fullscreen=0,coop_fullscreen=0,nowindowborder=1,fullscreen_min_on_focus_loss=0,aspectratiomode=0 if r<1.5 else 2 if r<1.7 else 1).items():
    s=re.sub(r'("setting\.%s"\s+)"[^"]*"'%k,r'\g<1>"%s"'%v,s)
open(p,'w').write(s)
