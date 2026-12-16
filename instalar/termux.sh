#!/data/data/com.termux/files/usr/bin/bash
# MONITOR FROTA - instalador rodando no CELULAR (Termux), sem computador.
# O celular com Termux liga o roteador; o celular do onibus conecta nele e liga a Depuracao sem fio.
PKG=com.frota.monitor
ADMIN="$PKG/.AdminReceiver"
APK_URL="https://raw.githubusercontent.com/gestao-integrada/gestao-integrada.github.io/claude/project-thread-upunnr/instalar/monitor-frota.apk?t=$RANDOM"
LJ_URL="https://raw.githubusercontent.com/zael20/painel-mes-tfleet-bdv/main/monitor-frota/app/latest.json?t=$RANDOM"
DIR="$HOME/monitor"; mkdir -p "$DIR/apps"; cd "$DIR" || exit 1
Y='\033[1;33m'; G='\033[1;32m'; R='\033[1;31m'; C='\033[1;36m'; N='\033[0m'

for p in adb:android-tools jq:jq curl:curl; do
  command -v "${p%%:*}" >/dev/null || { echo "Instalando ${p#*:}..."; pkg install -y "${p#*:}" >/dev/null 2>&1; }
done
export ADB_MDNS_OPENSCREEN=1
adb start-server >/dev/null 2>&1

echo "Baixando o Monitor mais recente..."
curl -sL "$APK_URL" -o monitor-frota.apk
echo "Baixando a lista de apps do GitHub..."
curl -sL "$LJ_URL" -o latest.json
jq -r '.apps[] | [.pkg, .versionCode, .name, .url, (.optional // false)] | @tsv' latest.json 2>/dev/null > apps.tsv
while IFS=$'\t' read -r pkg vc name url opt; do
  f="apps/$pkg-$vc.apk"; [ -s "$f" ] || { echo "  baixando $name"; curl -sL "$url" -o "$f"; }
done < apps.tsv

sh_() { adb -s "$1" shell "$2" </dev/null 2>&1 | tr -d '\r'; }
mdns() { adb mdns services 2>/dev/null | grep "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+' | sort -u; }

pair_new() {
  echo -e "\n${Y}No celular do onibus: Opcoes do desenvolvedor > Depuracao sem fio > Parear dispositivo com codigo de pareamento${N}"
  read -rp "Digite SO o codigo de 6 numeros: " code
  [ -z "$code" ] && return
  for i in $(seq 1 15); do
    for hp in $(mdns _adb-tls-pairing); do
      out=$(adb pair "$hp" "$code" 2>&1)
      if echo "$out" | grep -q Successfully; then echo -e "${G}PAREADO!${N}"; sleep 2; return; fi
    done
    sleep 2
  done
  echo -e "${R}Nao achei sozinho. Digite o IP:porta que aparece na janelinha do codigo:${N}"
  read -rp "IP:porta: " hp
  [ -n "$hp" ] && adb pair "$hp" "$code"
  read -rp "Agora o IP:porta do topo da tela Depuracao sem fio (Enter p/ pular): " cp
  [ -n "$cp" ] && adb connect "$cp"
}

connect_all() {
  for i in 1 2 3; do for hp in $(mdns _adb-tls-connect); do adb connect "$hp" >/dev/null 2>&1; done; sleep 1; done
  DEVS=(); declare -A seen
  for s in $(adb devices | awk 'NR>1 && $2=="device"{print $1}'); do
    sn=$(sh_ "$s" 'getprop ro.serialno'); [ -n "${seen[$sn]}" ] && continue; seen[$sn]=1; DEVS+=("$s")
  done
}

# roda um comando em segundo plano mostrando "carregando" girando; saida fica em $OUT
spin() {
  local label=$1; shift
  local tmp; tmp=$(mktemp)
  "$@" >"$tmp" 2>&1 </dev/null &
  local pid=$! i=0 fr='|/-\' t0=$SECONDS
  while kill -0 $pid 2>/dev/null; do
    local line="${fr:i++%4:1} $label ($((SECONDS-t0))s)"
    printf "\r\033[2K   ${Y}%s${N}" "${line:0:$(( ${COLUMNS:-$(tput cols 2>/dev/null || echo 40)} - 4 ))}"
    sleep 0.2
  done
  wait $pid; local rc=$?
  OUT=$(cat "$tmp"); rm -f "$tmp"
  printf "\r\033[2K"
  return $rc
}
ok()   { echo -e "   ${G}[OK]${N} $*"; }
warn() { echo -e "   ${Y}[!]${N} $*"; }
bad()  { echo -e "   ${R}[X]${N} $*"; }

is_owner() { sh_ "$1" 'dumpsys device_policy' | grep -A5 'Device Owner' | grep -q "$PKG"; }

setup() {
  s=$1
  model=$(sh_ "$s" 'getprop ro.product.model'); andv=$(sh_ "$s" 'getprop ro.build.version.release'); sdk=$(sh_ "$s" 'getprop ro.build.version.sdk')
  echo -e "\n${C}===== $model Android $andv =====${N}"
  echo -e "${C}1/4 Instalando Monitor e apps${N}"
  echo "   (se o celular do onibus mostrar um aviso, responda la)"
  if spin "instalando Monitor" timeout 180 adb -s "$s" install -r -g monitor-frota.apk && echo "$OUT" | grep -q Success; then r_inst=OK; ok "Monitor"; else r_inst=ERRO; bad "Monitor: $(echo $OUT | tail -c 150)"; fi
  r_apps=""
  while IFS=$'\t' read -r pkg vc name url opt; do
    if [ "$opt" = "true" ] && [ -n "$(sh_ "$s" "pm path $pkg")" ]; then r_apps+="$name ja tinha; "; ok "$name (ja instalado, mantido)"; continue; fi
    spin "instalando $name" timeout 180 adb -s "$s" install -r -g "apps/$pkg-$vc.apk"
    if echo "$OUT" | grep -q Success; then r_apps+="$name OK; "; ok "$name"
    elif echo "$OUT" | grep -q UPDATE_INCOMPATIBLE; then r_apps+="$name ja tinha; "; warn "$name: ja existe com outra assinatura (Play Store/TFleet), mantido"
    else r_apps+="$name ERRO; "; bad "$name: $(echo $OUT | tail -c 150)"; fi
  done < apps.tsv
  echo -e "${C}2/4 Permissoes${N}"
  perms="ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION"
  [ "$sdk" -ge 29 ] && perms+=" ACCESS_BACKGROUND_LOCATION"
  [ "$sdk" -ge 31 ] && perms+=" BLUETOOTH_CONNECT"
  [ "$sdk" -ge 33 ] && perms+=" POST_NOTIFICATIONS"
  fail=""; for p in $perms; do [ -n "$(sh_ "$s" "pm grant $PKG android.permission.$p")" ] && fail+="$p "; done
  for op in REQUEST_INSTALL_PACKAGES GET_USAGE_STATS RUN_ANY_IN_BACKGROUND RUN_IN_BACKGROUND; do sh_ "$s" "appops set $PKG $op allow" >/dev/null; done
  sh_ "$s" "dumpsys deviceidle whitelist +$PKG" >/dev/null
  r_perm=${fail:-OK}; [ -z "$fail" ] && ok "permissoes" || warn "permissoes que falharam: $fail"
  echo -e "${C}3/4 Contas${N}"
  r_acc="-"
  if ! is_owner "$s"; then
    for t in 1 2 3; do
      # conta escondida do Google Meet (nao aparece em Configuracoes > Contas): limpar os dados do Meet remove
      sh_ "$s" 'dumpsys account' | grep -q 'type=com.google.android.apps.tachyon' && { echo "   limpando conta escondida do Google Meet"; sh_ "$s" 'pm clear com.google.android.apps.tachyon' >/dev/null; sleep 2; }
      acc=$(sh_ "$s" 'dumpsys account' | grep -oE 'Account \{name=[^,]+, type=[^}]+\}' | sort -u)
      [ -z "$acc" ] && break
      echo -e "${Y}Contas no celular:\n$acc${N}"
      sh_ "$s" 'am start -a android.settings.SYNC_SETTINGS' >/dev/null
      read -rp "Abri a tela de Contas no celular do onibus. Remova cada conta e aperte Enter aqui " _ </dev/tty
    done
    r_acc=${acc:+ainda tem conta}; r_acc=${r_acc:-nenhuma}
  fi
  echo -e "${C}4/4 Vinculando (Device Owner)${N}"
  if is_owner "$s"; then r_do="OK"; else
    spin "vinculando" adb -s "$s" shell "dpm set-device-owner $ADMIN"; o=$(echo "$OUT" | tr -d '\r')
    if echo "$o" | grep -q Success; then r_do="OK"; else sh_ "$s" "dpm set-active-admin $ADMIN" >/dev/null; r_do="NAO: $(echo $o | head -c 120)"; fi
  fi
  ver=$(sh_ "$s" "dumpsys package $PKG" | grep -oE 'versionName=[^ ]+' | head -1 | cut -d= -f2)
  sh_ "$s" "monkey -p $PKG -c android.intent.category.LAUNCHER 1" >/dev/null
  [ "$r_do" = OK ] && ok "vinculado como Device Owner" || bad "Device Owner: $r_do"
  echo -e "\n${C}--- RESUMO $model ---${N}\nMonitor: $r_inst ($ver)\nApps: $r_apps\nPermissoes: $r_perm\nContas: $r_acc\nDevice Owner: $r_do"
  if [ "$r_inst" = OK ] && [ "$r_do" = OK ]; then
    echo -e "\n${G}  ==============================================${N}"
    echo -e "${G}   ✔  PRONTO! Monitor $ver instalado e vinculado${N}"
    echo -e "${G}  ==============================================${N}"
  else
    echo -e "\n${R}  ==============================================${N}"
    echo -e "${R}   ✖  Faltou algo: veja as linhas [X] acima${N}"
    echo -e "${R}  ==============================================${N}"
  fi
}

while true; do
  echo -e "\nProcurando celulares no Wi-Fi..."
  connect_all
  echo -e "\n${C}======= CELULARES ENCONTRADOS =======${N}"
  [ ${#DEVS[@]} -eq 0 ] && echo "  (nenhum ainda)"
  for i in "${!DEVS[@]}"; do
    s=${DEVS[$i]}
    v=$(sh_ "$s" "dumpsys package $PKG" | grep -oE 'versionName=[^ ]+' | head -1 | cut -d= -f2)
    o=""; is_owner "$s" && o=" | Device Owner"
    echo "  [$((i+1))] $(sh_ "$s" 'getprop ro.product.model') Android $(sh_ "$s" 'getprop ro.build.version.release')  ${s%%:*}  (${v:+Monitor $v}${v:-sem Monitor}$o)"
  done
  echo -e "\n  Numero (ex: 1) = preparar   T = todos   N = parear celular novo   Enter = procurar de novo   S = sair"
  read -rp "Escolha: " op; op=${op^^}
  case "$op" in
    S) break ;;
    N) pair_new ;;
    "") ;;
    T) for s in "${DEVS[@]}"; do setup "$s"; done ;;
    *) for n in ${op//,/ }; do s=${DEVS[$((n-1))]}; [ -n "$s" ] && setup "$s"; done ;;
  esac
done
