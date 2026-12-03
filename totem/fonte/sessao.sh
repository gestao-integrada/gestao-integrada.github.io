#!/bin/bash
# Sessão do quiosque (usuário "quiosque", Xorg): tela cheia só com a página do totem.
# Sem barra, sem atalhos, sem troca de terminal. Para sair: segurar 10 s em qualquer lugar da tela + senha.
exec >>"$HOME/sessao-quiosque.log" 2>&1
echo "== $(date) sessão iniciada"
. /etc/totem/sessao.conf            # URL, ROTACAO, PORTA (o agente mantém este arquivo)

xset s off; xset s noblank; xset -dpms   # tela nunca apaga
# acesso remoto (totem-vnc): diz em qual tela está o quiosque
printf 'TELA_DISPLAY=%s\nTELA_XAUTH=%s\n' "$DISPLAY" "${XAUTHORITY:-$HOME/.Xauthority}" > /run/user/$(id -u)/totem-tela 2>/dev/null
# tela: usa a saída principal (painel interno eDP/LVDS/DSI se existir) e espelha as outras.
# Sem isso o Xorg junta duas saídas lado a lado e a página fica deslocada/cortada.
xrandr --query > /tmp/xrandr-$USER.txt 2>&1
CONECTADAS=$(awk '/ connected/{print $1}' /tmp/xrandr-$USER.txt)
SAIDA=$(echo "$CONECTADAS" | grep -E '^(eDP|LVDS|DSI)' | head -1)
[ -n "$SAIDA" ] || SAIDA=$(echo "$CONECTADAS" | head -1)
echo "saídas: $(echo $CONECTADAS)  usando: $SAIDA"
xrandr --output "$SAIDA" --auto --primary --pos 0x0 --rotate "${ROTACAO:-normal}"
for o in $CONECTADAS; do [ "$o" != "$SAIDA" ] && xrandr --output "$o" --auto --same-as "$SAIDA"; done
sleep 1
# toque da tela acompanha a saída e a rotação
for id in $(xinput list | grep -iE 'touch|ilitek|egalax|eeti|goodix|elan|wacom|ft5|silead|hid' | grep -i pointer | grep -o 'id=[0-9]*' | cut -d= -f2); do
  xinput map-to-output "$id" "$SAIDA" 2>/dev/null || true
done
# tamanho real da saída escolhida (ex.: 1920x1080+0+0)
GEO=$(xrandr --query | grep "^$SAIDA connected" | grep -oE '[0-9]+x[0-9]+\+[0-9]+\+[0-9]+' | head -1)
W=${GEO%%x*}; R=${GEO#*x}; H=${R%%+*}
[ -n "$W" ] || read -r W H < <(xdpyinfo | awk '/dimensions:/{split($2,a,"x"); print a[1], a[2]}')
echo "tela: ${W}x${H}"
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
