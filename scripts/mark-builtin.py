#!/usr/bin/env python3
import sys,struct
p=sys.argv[-1]; f=open(p,'r+b'); h=f.read(0x400); e=struct.unpack_from('<I',h,0x3c)[0]
assert h[:2]==b'MZ' and e>=0x60, hex(e)
f.seek(0x40); f.write(b'Wine builtin DLL'.ljust(32,b'\0'))
