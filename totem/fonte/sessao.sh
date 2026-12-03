#!/bin/bash
# Sessão do quiosque (usuário "quiosque", Xorg): tela cheia só com a página do totem.
# Sem barra, sem atalhos, sem troca de terminal. Para sair: segurar 10 s no canto superior esquerdo + senha.
exec >>"$HOME/sessao-quiosque.log" 2>&1
echo "== $(date) sessão iniciada"
. /etc/totem/sessao.conf            # URL, ROTACAO, PORTA (o agente mantém este arquivo)

xset s off; xset s noblank; xset -dpms   # tela nunca apaga
SAIDA=$(xrandr --query | awk '/ connected/{print $1; exit}')
if [ -n "$ROTACAO" ] && [ "$ROTACAO" != normal ] && [ -n "$SAIDA" ]; then
  xrandr --output "$SAIDA" --rotate "$ROTACAO"
fi
# toque da tela acompanha a rotação
for id in $(xinput list | grep -iE 'touch|ilitek|egalax|eeti|goodix|elan|wacom' | grep -i pointer | grep -o 'id=[0-9]*' | cut -d= -f2); do
  xinput map-to-output "$id" "$SAIDA" || true
done
read -r W H < <(xdpyinfo | awk '/dimensions:/{split($2,a,"x"); print a[1], a[2]}')
command -v unclutter >/dev/null && unclutter -idle 1 -root &
command -v matchbox-window-manager >/dev/null && matchbox-window-manager -use_titlebar no -use_cursor no &

NAV=$(command -v google-chrome-stable || command -v chromium || command -v chromium-browser || echo /snap/bin/chromium)
PERFIL="$HOME/totem-chrome"
mkdir -p "$PERFIL"
while true; do
  . /etc/totem/sessao.conf
  # evita o aviso "restaurar páginas" depois de queda de energia
  P="$PERFIL/Default/Preferences"
  [ -f "$P" ] && sed -i 's/"exited_cleanly":false/"exited_cleanly":true/; s/"exit_type":"[^"]*"/"exit_type":"Normal"/' "$P"
  rm -f "$PERFIL"/Singleton*
  "$NAV" --kiosk "$URL" \
    --user-data-dir="$PERFIL" \
    --remote-debugging-port="$PORTA" --remote-allow-origins="http://127.0.0.1:$PORTA" \
    --force-device-scale-factor="${ESCALA:-1}" --window-position=0,0 --window-size="${W:-1080},${H:-1920}" \
    --no-first-run --no-default-browser-check --noerrdialogs --disable-session-crashed-bubble \
    --disable-features=Translate,TranslateUI,MediaRouter --password-store=basic \
    --kiosk-printing --overscroll-history-navigation=0 --disable-pinch \
    --check-for-update-interval=31536000 --autoplay-policy=no-user-gesture-required
  echo "== $(date) navegador fechou (código $?), abrindo de novo"
  sleep 2
done
