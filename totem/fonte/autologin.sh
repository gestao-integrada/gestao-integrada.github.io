#!/bin/bash
# Liga (on) ou desliga (off) o login automático do usuário "quiosque" na tela de login (GDM).
F=/etc/gdm3/custom.conf
V=false; [ "$1" = on ] && V=true
[ -f "$F" ] || printf '[daemon]\n' > "$F"
python3 - "$F" "$V" <<'PY'
import re, sys
f, v = sys.argv[1], sys.argv[2]
t = open(f).read()
if not re.search(r'^\[daemon\]', t, re.M):
    t = "[daemon]\n" + t
t = re.sub(r'^[ \t]*#?[ \t]*AutomaticLogin(Enable)?[ \t]*=.*\n', '', t, flags=re.M)
t = re.sub(r'^\[daemon\][ \t]*\n', '[daemon]\nAutomaticLoginEnable=%s\nAutomaticLogin=quiosque\n' % v, t, count=1, flags=re.M)
open(f, 'w').write(t)
PY
