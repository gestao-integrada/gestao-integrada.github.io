#!/usr/bin/env python3
# Junta os arquivos de fonte/ num único totem/instalar.sh (rodar: python3 totem/fonte/montar.py)
import os
d = os.path.dirname(os.path.abspath(__file__))
partes = []
for nome in ("agente.py", "sessao.sh", "autologin.sh", "voltar.sh", "escpos80.py", "vnc.sh"):
    txt = open(os.path.join(d, nome)).read()
    fim = "FIM_" + nome.replace(".", "_").upper()
    assert fim not in txt
    partes.append("cat > /opt/totem/%s <<'%s'\n%s%s" % (nome, fim, txt if txt.endswith("\n") else txt + "\n", fim))
base = open(os.path.join(d, "instalar.base.sh")).read()
saida = os.path.join(d, "..", "instalar.sh")
open(saida, "w").write(base.replace("@@ARQUIVOS@@", "\n".join(partes)))
os.chmod(saida, 0o755)
import re
v = re.search(r'^VERSAO = "([^"]+)"', open(os.path.join(d, "agente.py")).read(), re.M).group(1)
open(os.path.join(d, "..", "versao.txt"), "w").write(v + "\n")
print("gerado", os.path.normpath(saida), "versão", v)
