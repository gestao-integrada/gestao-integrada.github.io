#!/bin/bash
# =====================================================================================================
# TOTEM EM MODO QUIOSQUE — instalação única (Ubuntu 22.04 / 24.04 com GDM)
#
#   sudo bash instalar.sh ["https://link-do-totem"] [--nome "Totem 01"] [--rotacao normal|left|right|inverted]
#                                                   [--hosts "outro.site.com,*.dominio.com"]
#   sudo bash instalar.sh --remover                 (desfaz tudo e volta o computador ao normal)
#
# O que faz:
#  1. Cria o usuário "quiosque" (sem senha, sem sudo) que entra sozinho ao ligar.
#  2. Esse usuário abre só o Chrome em tela cheia no link do totem (sem barra, sem atalhos, sem trocar de tela),
#     com teclado na tela (letras e números) quando o passageiro toca num campo (CPF, nome, e-mail).
#  3. Para sair: segurar 10 s em qualquer lugar da tela -> teclado de senha -> volta para a tela de login
#     normal do Ubuntu (o técnico entra com o usuário dele). Ao reiniciar, volta sozinho ao quiosque.
#  4. Serviço totem-agente: manda hardware (CPU, RAM, disco, temperatura, rede, uptime) e o log das páginas
#     abertas para o Supabase do Monitor, e recebe comandos da Central (recarregar, reiniciar, voltar ao quiosque).
# Pode rodar de novo para atualizar: mantém a identidade do totem.
# =====================================================================================================
set -euo pipefail

SUPABASE_URL="https://orhuxmsrdnugpogvtnbg.supabase.co"
SUPABASE_KEY="sb_publishable_Hu4Ns0jDTesWzDmVseAl_Q_ubCJa5wL"   # chave pública (a mesma do Monitor)
PIN_PADRAO_SHA256="0eadf1d576bd3ec3f0e6d305a44136b198701bf1f369a001a848c4c561b3c0e6"   # 8015 (troque pela Central)
USUARIO=quiosque

ok()   { echo -e "\e[32m✔\e[0m $*"; }
info() { echo -e "\e[36m→\e[0m $*"; }
erro() { echo -e "\e[31m✖ $*\e[0m" >&2; exit 1; }

[ "$(id -u)" = 0 ] || erro "Rode com sudo:  sudo bash $0 \"https://link-do-totem\""

# ---------------------------------------------------------------- remover
if [ "${1:-}" = "--remover" ]; then
  info "Removendo o modo quiosque…"
  systemctl disable --now totem-agente.service totem-autologin.service totem-vnc.service totem-novnc.service totem-tunel.service 2>/dev/null || true
  rm -f /etc/systemd/system/totem-agente.service /etc/systemd/system/totem-autologin.service \
        /etc/systemd/system/totem-vnc.service /etc/systemd/system/totem-novnc.service /etc/systemd/system/totem-tunel.service
  systemctl daemon-reload
  [ -x /opt/totem/autologin.sh ] && /opt/totem/autologin.sh off
  rm -f /usr/share/xsessions/totem-quiosque.desktop /usr/share/applications/totem-voltar-quiosque.desktop \
        /etc/X11/xorg.conf.d/90-totem-quiosque.conf /var/lib/AccountsService/users/$USUARIO \
        /etc/opt/chrome/policies/managed/totem-quiosque.json /etc/chromium/policies/managed/totem-quiosque.json \
        /etc/chromium-browser/policies/managed/totem-quiosque.json
  systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target 2>/dev/null || true
  rm -rf /opt/totem
  ok "Pronto. O usuário '$USUARIO' e /etc/totem foram mantidos (apague com: sudo deluser --remove-home $USUARIO; sudo rm -rf /etc/totem)."
  ok "Reinicie o computador:  sudo reboot"
  exit 0
fi

# ---------------------------------------------------------------- parâmetros
URL=""; NOME=""; ROTACAO=""; HOSTS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --nome) NOME="$2"; shift 2;;
    --rotacao) ROTACAO="$2"; shift 2;;
    --hosts) HOSTS="$2"; shift 2;;
    http://*|https://*) URL="$1"; shift;;
    *) erro "Parâmetro não reconhecido: $1";;
  esac
done
CFG=/etc/totem/config.json
if [ -z "$URL" ] && [ -f "$CFG" ]; then URL=$(python3 -c "import json;print(json.load(open('$CFG'))['url'])"); fi
[ -n "$URL" ] || URL="https://sistemanorte.tfleet.com.br/Totem/"   # padrão: Totem de atendimento TFleet
[ -n "$NOME" ] || NOME=$(hostname | sed 's/-Default-string//')
case "${ROTACAO:-auto}" in auto|normal|left|right|inverted) ;; *) erro "--rotacao deve ser normal, left, right ou inverted";; esac
if [ -z "$ROTACAO" ]; then
  # usa a mesma rotação que já está configurada na tela do Ubuntu (Configurações > Telas)
  R=$(grep -ho '<rotation>[a-z_]*</rotation>' /home/*/.config/monitors.xml /var/lib/gdm3/.config/monitors.xml 2>/dev/null | head -1 | sed 's/<[^>]*>//g' || true)
  case "$R" in left|right) ROTACAO=$R;; upside_down) ROTACAO=inverted;; *) ROTACAO=normal;; esac
fi
info "Link do totem: $URL"
info "Nome: $NOME   Rotação da tela: $ROTACAO"

# ---------------------------------------------------------------- pacotes
info "Instalando pacotes (pode levar alguns minutos)…"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq python3 python3-websocket poppler-utils xterm x11-xserver-utils x11-utils xinput unclutter curl ca-certificates cups cups-client usbutils >/dev/null
apt-get install -y -qq matchbox-window-manager >/dev/null 2>&1 || info "matchbox não instalado (opcional, segue sem ele)"
apt-get install -y -qq python3-qrcode >/dev/null 2>&1 || info "python3-qrcode não instalado (voucher provisório sai sem QR)"
if ! command -v google-chrome-stable >/dev/null; then
  info "Baixando o Google Chrome…"
  T=$(mktemp -d)
  if curl -fsSL -o "$T/chrome.deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb; then
    apt-get install -y -qq "$T/chrome.deb" >/dev/null
  else
    info "Chrome não baixou; usando o Chromium (snap)"
    snap install chromium
  fi
  rm -rf "$T"
fi
ok "Pacotes ok"

# ---------------------------------------------------------------- usuário do quiosque
if ! id "$USUARIO" >/dev/null 2>&1; then
  adduser --disabled-password --gecos "Totem (quiosque)" "$USUARIO" >/dev/null
fi
passwd -l "$USUARIO" >/dev/null 2>&1 || true      # não entra pela tela de login, só pelo login automático
ok "Usuário '$USUARIO' pronto"

# ---------------------------------------------------------------- arquivos
mkdir -p /opt/totem /etc/totem /var/lib/totem
@@ARQUIVOS@@
chmod 755 /opt/totem/*.sh /opt/totem/agente.py

# configuração (mantém identidade e senha se já existir)
python3 - "$CFG" "$URL" "$NOME" "$ROTACAO" "$HOSTS" "$SUPABASE_URL" "$SUPABASE_KEY" "$PIN_PADRAO_SHA256" "$USUARIO" <<'PY'
import json, os, secrets, sys
arq, url, nome, rot, hosts, sburl, sbkey, pin, usuario = sys.argv[1:]
c = json.load(open(arq)) if os.path.exists(arq) else {}
mid = open("/etc/machine-id").read().strip()
c.setdefault("totem_id", "totem-" + mid[:10])
c.setdefault("chave", secrets.token_hex(16))
c.setdefault("pin_sha256", pin)
c.setdefault("vnc_senha", "".join(secrets.choice("abcdefghjkmnpqrstuvwxyz23456789") for _ in range(8)))  # acesso remoto (máx. 8 no VNC)
c.update(url=url, nome=nome, rotacao=rot, supabase_url=sburl, supabase_key=sbkey, usuario=usuario)
if hosts:
    c["hosts_extra"] = [h.strip() for h in hosts.split(",") if h.strip()]
json.dump(c, open(arq, "w"), indent=2, ensure_ascii=False)
os.chmod(arq, 0o600)
print("   ID do totem:", c["totem_id"])
PY
printf 'URL=%q\nROTACAO=%q\nPORTA=9222\n' "$URL" "$ROTACAO" > /etc/totem/sessao.conf
chmod 644 /etc/totem/sessao.conf

# sessão "Totem (quiosque)" no Xorg + login automático
cat > /usr/share/xsessions/totem-quiosque.desktop <<'EOT'
[Desktop Entry]
Name=Totem (quiosque)
Comment=Abre só a página do totem em tela cheia
Exec=/opt/totem/sessao.sh
Type=Application
EOT
mkdir -p /var/lib/AccountsService/users
cat > /var/lib/AccountsService/users/$USUARIO <<'EOT'
[User]
Session=totem-quiosque
XSession=totem-quiosque
SystemAccount=false
EOT
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/90-totem-quiosque.conf <<'EOT'
# Totem: impede Ctrl+Alt+F1..F12 (trocar de tela) e Ctrl+Alt+Backspace (matar a tela)
Section "ServerFlags"
  Option "DontVTSwitch" "true"
  Option "DontZap" "true"
EndSection
EOT

# atalho para o técnico voltar ao quiosque a partir do modo normal (pede a senha do Ubuntu)
cat > /usr/share/applications/totem-voltar-quiosque.desktop <<'EOT'
[Desktop Entry]
Name=Voltar ao modo quiosque
Comment=Fecha esta sessão e volta a tela do totem
Exec=pkexec /opt/totem/voltar.sh
Icon=view-fullscreen
Terminal=false
Type=Application
Categories=System;
EOT

# travas do Chrome para teclado físico (chrome:// bloqueado página por página: bloquear chrome://* inteiro
# também bloqueia a tela de impressão que o Chrome usa por dentro e o voucher não imprime) (DevTools NÃO é bloqueado por política: isso desliga a porta local que o agente usa;
# F12/Ctrl+Shift+I são bloqueados na página) (valem para o Chrome deste computador todo; no modo normal use o Firefox)
POL='{
  "RemoteDebuggingAllowed": true,
  "PrintHeaderFooter": false,
  "PrintPreviewUseSystemDefaultPrinter": true,
  "DefaultPrinterSelection": "{ \"kind\": \"local\", \"namePattern\": \"TOTEM_80MM\" }",
  "URLBlocklist": ["file://*", "view-source:*", "chrome-extension://*", "chrome://settings*", "chrome://flags*", "chrome://extensions*", "chrome://history*", "chrome://downloads*", "chrome://policy*", "chrome://inspect*", "chrome://net-internals*", "chrome://chrome-urls*", "chrome://about*", "chrome://version*", "chrome://management*", "chrome://password-manager*", "chrome://bookmarks*", "chrome://apps*", "chrome://components*", "chrome://crashes*", "chrome://gpu*", "chrome://sync-internals*", "chrome://system*", "chrome://devices*", "chrome://device-log*", "chrome://media-internals*", "chrome://webrtc-internals*", "chrome://serviceworker-internals*", "chrome://indexeddb-internals*", "chrome://quota-internals*", "chrome://signin-internals*", "chrome://site-engagement*", "chrome://translate-internals*", "chrome://tracing*", "chrome://user-actions*", "chrome://web-app-internals*", "chrome://accessibility*", "chrome://app-service-internals*", "chrome://attribution-internals*", "chrome://autofill-internals*", "chrome://dino*", "chrome://discards*", "chrome://download-internals*", "chrome://family-link-user-internals*", "chrome://histograms*", "chrome://interstitials*", "chrome://local-state*", "chrome://memory-internals*", "chrome://net-export*", "chrome://network-errors*", "chrome://omnibox*", "chrome://prefs-internals*", "chrome://process-internals*", "chrome://safe-browsing*", "chrome://sandbox*", "chrome://segmentation-internals*", "chrome://topics-internals*", "chrome://ukm*", "chrome://usb-internals*", "chrome://whats-new*", "chrome://new-tab-page*", "chrome://newtab*", "chrome://help*", "chrome://reset-password*", "chrome://restart*", "chrome://quit*", "chrome://kill*", "chrome://hang*", "chrome://crash*"],
  "URLAllowlist": ["chrome://print/*", "chrome-untrusted://print/*", "chrome://pdf-viewer/*", "chrome-extension://mhjfbmdgcfjbbpaeojofohoefgiehjai/*"],
  "IncognitoModeAvailability": 1,
  "BrowserGuestModeEnabled": false,
  "BrowserAddPersonEnabled": false,
  "AllowFileSelectionDialogs": false,
  "DownloadRestrictions": 3,
  "PasswordManagerEnabled": false,
  "AutofillAddressEnabled": false,
  "AutofillCreditCardEnabled": false,
  "BrowserSignin": 0,
  "SyncDisabled": true,
  "TranslateEnabled": false,
  "TaskManagerEnabled": false,
  "DefaultBrowserSettingEnabled": false,
  "MetricsReportingEnabled": false,
  "CommandLineFlagSecurityWarningsEnabled": false
}'
for d in /etc/opt/chrome/policies/managed /etc/chromium/policies/managed /etc/chromium-browser/policies/managed; do
  mkdir -p "$d"; echo "$POL" > "$d/totem-quiosque.json"; chmod 644 "$d/totem-quiosque.json"
done
ok "Travas do navegador (DevTools, arquivos, configurações, aba anônima) aplicadas"

# impressora: deixa a impressora USB da Custom como padrão (o Chrome do quiosque imprime direto nela)
info "Procurando a impressora…"
systemctl enable --now cups >/dev/null 2>&1 || true
sleep 2
{
  set +e
  echo "== lsusb"; lsusb
  echo "== lpinfo -v"; lpinfo -v 2>&1 | grep -v -E '^network (http|https|ipp|ipps|lpd|socket|beh)$'
  echo "== drivers Custom"; lpinfo -m 2>/dev/null | grep -i -E 'custom|vkp|kpm|plus|kube|tg2480' | head -30
  echo "== filas"; LC_ALL=C lpstat -p -d -v 2>&1
  true
} > /var/lib/totem/impressora-diag.txt 2>&1 || true
# fila TOTEM_80MM: driver próprio (PDF -> ESC/POS) que corta a sobra branca e centraliza nos 72 mm úteis do rolo de 80 mm
install -m 755 -o root -g root /opt/totem/escpos80.py /usr/lib/cups/filter/totem-escpos
mkdir -p /usr/share/ppd/totem
cat > /usr/share/ppd/totem/totem-80mm.ppd <<'EOT'
*PPD-Adobe: "4.3"
*FormatVersion: "4.3"
*FileVersion: "1.6"
*LanguageVersion: English
*LanguageEncoding: ISOLatin1
*PCFileName: "TOTEM80.PPD"
*Manufacturer: "Totem"
*Product: "(Termica 80mm)"
*ModelName: "Totem Termica 80mm ESC/POS"
*ShortNickName: "Totem Termica 80mm"
*NickName: "Totem Termica 80mm ESC/POS"
*PSVersion: "(3010.000) 0"
*LanguageLevel: "3"
*ColorDevice: False
*DefaultColorSpace: Gray
*FileSystem: False
*Throughput: "1"
*LandscapeOrientation: Plus90
*TTRasterizer: Type42
*cupsVersion: 2.4
*cupsManualCopies: False
*cupsFilter: "application/pdf 0 totem-escpos"
*OpenUI *PageSize/Tamanho: PickOne
*OrderDependency: 10 AnySetup *PageSize
*DefaultPageSize: X80MMY177MM
*PageSize X80MMY177MM/Etiqueta 80 x 177 mm: "<</PageSize[226.77 501.73]/ImagingBBox null>>setpagedevice"
*PageSize X80MMY297MM/Rolo 80 x 297 mm: "<</PageSize[226.77 841.89]/ImagingBBox null>>setpagedevice"
*CloseUI: *PageSize
*OpenUI *PageRegion: PickOne
*OrderDependency: 10 AnySetup *PageRegion
*DefaultPageRegion: X80MMY177MM
*PageRegion X80MMY177MM/Etiqueta 80 x 177 mm: "<</PageSize[226.77 501.73]/ImagingBBox null>>setpagedevice"
*PageRegion X80MMY297MM/Rolo 80 x 297 mm: "<</PageSize[226.77 841.89]/ImagingBBox null>>setpagedevice"
*CloseUI: *PageRegion
*DefaultImageableArea: X80MMY177MM
*ImageableArea X80MMY177MM/Etiqueta 80 x 177 mm: "0 0 226.77 501.73"
*ImageableArea X80MMY297MM/Rolo 80 x 297 mm: "0 0 226.77 841.89"
*DefaultPaperDimension: X80MMY177MM
*PaperDimension X80MMY177MM/Etiqueta 80 x 177 mm: "226.77 501.73"
*PaperDimension X80MMY297MM/Rolo 80 x 297 mm: "226.77 841.89"
*DefaultResolution: 203dpi
*DefaultFont: Courier
*Font Courier: Standard "(002.004S)" Standard ROM
EOT
# guarda o arquivo de cada impressão por 1 h (o totem reimprime quando o passageiro diz que não saiu)
cupsctl PreserveJobFiles=3600 >/dev/null 2>&1 || true
# usa a mesma porta USB da fila padrão atual (ICOD_PT80KM no totem01); senão a 1ª impressora USB térmica vista
URI_USB=$(LC_ALL=C lpstat -v 2>/dev/null | grep -i -E 'usb://(icod|custom)|pt80|vkp|kpm' | grep -v '^device for TOTEM_80MM:' | head -1 | sed -E 's/^device for [^:]+: //' || true)
[ -n "$URI_USB" ] || URI_USB=$(lpinfo -v 2>/dev/null | awk '$1=="direct" && tolower($2) ~ /^usb:\/\/(icod|custom)/ {print $2; exit}' || true)
[ -n "$URI_USB" ] || URI_USB=$(lpinfo -v 2>/dev/null | awk '$1=="direct" && $2 ~ /^usb:\/\// {print $2; exit}' || true)
if [ -n "$URI_USB" ]; then
  if lpadmin -p TOTEM_80MM -E -v "$URI_USB" -P /usr/share/ppd/totem/totem-80mm.ppd -D "Totem 80mm (etiqueta centralizada)" -o printer-error-policy=retry-job \
     && lpadmin -d TOTEM_80MM; then
    ok "Impressora TOTEM_80MM criada e definida como padrão ($URI_USB)"
  else
    info "Não consegui criar a fila TOTEM_80MM. Ver /var/lib/totem/impressora-diag.txt"
  fi
else
  info "Nenhuma impressora USB vista. Ver /var/lib/totem/impressora-diag.txt"
fi
echo "---- impressora (mande foto disto) ----"; tail -25 /var/lib/totem/impressora-diag.txt || true; echo "---------------------------------------"

# acesso remoto pela Central: x11vnc (só local) + noVNC na porta 6080 (abre no navegador, senha do totem)
info "Instalando o acesso remoto…"
if apt-get install -y -qq x11vnc novnc websockify >/dev/null 2>&1; then
  python3 -c "import json;print(json.load(open('$CFG'))['vnc_senha'])" | x11vnc -storepasswd - /etc/totem/vnc.pass >/dev/null 2>&1 \
    || x11vnc -storepasswd "$(python3 -c "import json;print(json.load(open('$CFG'))['vnc_senha'])")" /etc/totem/vnc.pass >/dev/null 2>&1
  chmod 600 /etc/totem/vnc.pass
  cat > /etc/systemd/system/totem-vnc.service <<'EOT'
[Unit]
Description=Totem: tela do quiosque para acesso remoto (x11vnc, só local)
After=display-manager.service
[Service]
ExecStart=/bin/bash /opt/totem/vnc.sh
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOT
  cat > /etc/systemd/system/totem-novnc.service <<'EOT'
[Unit]
Description=Totem: acesso remoto pelo navegador (noVNC, porta 6080)
After=totem-vnc.service
[Service]
ExecStart=/usr/bin/websockify --web /usr/share/novnc 6080 127.0.0.1:5900
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOT
  systemctl daemon-reload
  systemctl enable totem-vnc.service totem-novnc.service >/dev/null 2>&1
  systemctl restart totem-vnc.service totem-novnc.service
  ok "Acesso remoto: http://$(hostname -I | awk '{print $1}'):6080/vnc.html (senha na Central, só para quem edita)"
else
  info "Não consegui instalar x11vnc/novnc (sem internet?). O acesso remoto fica para a próxima atualização."
fi

# acesso remoto pela INTERNET (4G, rede Hydro): túnel Cloudflare só quando pedido pela Central (desliga sozinho em 2 h)
if ! command -v cloudflared >/dev/null 2>&1; then
  info "Instalando o túnel de acesso pela internet (cloudflared)…"
  ARQ_CF=amd64; [ "$(uname -m)" = "aarch64" ] && ARQ_CF=arm64
  if curl -fsSL -o /tmp/cloudflared.deb "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARQ_CF.deb" \
     && dpkg -i /tmp/cloudflared.deb >/dev/null 2>&1; then ok "cloudflared instalado"; else info "Não consegui instalar o cloudflared (sem internet?)."; fi
  rm -f /tmp/cloudflared.deb
fi
cat > /etc/systemd/system/totem-tunel.service <<'EOT'
[Unit]
Description=Totem: acesso remoto pela internet (túnel Cloudflare para o noVNC; ligado só pela Central)
After=network-online.target totem-novnc.service
[Service]
ExecStart=/usr/bin/cloudflared tunnel --no-autoupdate --url http://127.0.0.1:6080
Restart=on-failure
RestartSec=10
EOT
systemctl daemon-reload

# serviços
cat > /etc/systemd/system/totem-autologin.service <<'EOT'
[Unit]
Description=Totem: liga o login automático do quiosque ao ligar o computador
Before=display-manager.service
[Service]
Type=oneshot
ExecStart=/opt/totem/autologin.sh on
[Install]
WantedBy=graphical.target
EOT
cat > /etc/systemd/system/totem-agente.service <<'EOT'
[Unit]
Description=Totem: agente (hardware, log de páginas, saída com senha, comandos da Central)
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/python3 /opt/totem/agente.py
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOT
systemctl daemon-reload
systemctl enable totem-autologin.service totem-agente.service >/dev/null 2>&1
systemctl restart totem-agente.service
# se alguém saiu do quiosque com a senha (técnico usando o modo normal), não puxa de volta
[ -e /run/totem-saida ] || /opt/totem/autologin.sh on
# totem não dorme nem suspende
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true
ok "Serviços ligados"

echo
ok "INSTALADO. Reinicie para entrar no modo quiosque:  sudo reboot"
echo "   Sair do quiosque: segurar o dedo 10 s em qualquer lugar da tela (ou Ctrl+Shift+F12) -> senha."
echo "   No modo normal use o Firefox: o Chrome deste computador fica travado (sem DevTools/configurações)."
echo "   Voltar ao quiosque: reiniciar, ou no modo normal abrir o app 'Voltar ao modo quiosque'."
echo "   Desfazer tudo: sudo bash $0 --remover"
