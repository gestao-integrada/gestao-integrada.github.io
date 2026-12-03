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
cat > /opt/totem/agente.py <<'FIM_AGENTE_PY'
#!/usr/bin/env python3
# Agente do totem (Gestão Integrada).
# - Envia hardware (CPU, RAM, disco, temperatura, rede, uptime) e o log de páginas abertas ao Supabase.
# - Põe a "porta de saída" com senha na página do quiosque (segurar 10 s em qualquer lugar da tela, ou Ctrl+Shift+F12).
# - Recebe comandos da Central: recarregar, voltar ao quiosque, sair do quiosque, reiniciar.
# Roda como root (serviço totem-agente). Só usa a biblioteca padrão do Python + python3-websocket.
import hashlib, http.server, json, os, re, shlex, shutil, socket, subprocess, threading, time, urllib.request, urllib.parse

VERSAO = "1.14"
CFG_ARQ = os.environ.get("TOTEM_CFG", "/etc/totem/config.json")
SESSAO_ARQ = os.environ.get("TOTEM_SESSAO", "/etc/totem/sessao.conf")
CMD_ARQ = "/var/lib/totem/ultimo_comando"   # id do último comando executado (não repetir depois de reiniciar)
IMP_ARQ = "/var/lib/totem/impressoes.json"
VOUCHER_ARQ = "/var/lib/totem/vouchers.json"   # contagem local de vouchers (quando sem internet)
TESTE_VAN_ARQ = "/var/lib/totem/teste-van"     # existe = o próximo voucher sai como EXTRA (teste pela Central)
FILA_ARQ = os.environ.get("TOTEM_FILA", "/var/lib/totem/fila.json")
TRAVA_SAIDA = "/run/totem-saida"   # existe enquanto o quiosque está desligado de propósito

CFG = {}
LOCK = threading.Lock()
EVENTOS = []            # eventos ainda não enviados
URL_ATUAL = {"url": None, "titulo": None, "ts": None}
PIN_ERROS = []          # horários das senhas erradas
BLOQ = []               # horários dos bloqueios (evita loop)
CPU_ANT = None
LOGIN_DESDE = None      # desde quando está parado na tela de login


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def agora_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


def carregar_cfg():
    global CFG
    with open(CFG_ARQ) as f:
        CFG = json.load(f)
    CFG.setdefault("cdp_porta", 9222)
    CFG.setdefault("intervalo_s", 60)
    CFG.setdefault("volta_login_min", 10)
    CFG.setdefault("hosts_extra", [])
    CFG.setdefault("bloquear_outros", True)
    CFG.setdefault("usuario", "quiosque")
    CFG.setdefault("teclado", True)


def salvar_cfg():
    tmp = CFG_ARQ + ".tmp"
    with open(tmp, "w") as f:
        json.dump(CFG, f, indent=2, ensure_ascii=False)
    os.chmod(tmp, 0o600)
    os.replace(tmp, CFG_ARQ)
    # o que a sessão do quiosque precisa ler (sem a chave nem a senha)
    s = "URL=%s\nROTACAO=%s\nPORTA=%d\n" % (shlex.quote(CFG.get("url", "about:blank")),
                                               shlex.quote(CFG.get("rotacao", "normal")), int(CFG["cdp_porta"]))
    with open(SESSAO_ARQ + ".tmp", "w") as f:
        f.write(s)
    os.chmod(SESSAO_ARQ + ".tmp", 0o644)
    os.replace(SESSAO_ARQ + ".tmp", SESSAO_ARQ)


def evento(tipo, url=None, detalhe=None):
    e = {"ts": agora_iso(), "tipo": tipo}
    if url:
        e["url"] = str(url)[:1000]
    if detalhe:
        e["detalhe"] = str(detalhe)[:1000]
    with LOCK:
        EVENTOS.append(e)
        del EVENTOS[:-2000]   # sem internet por muito tempo: guarda só os 2000 últimos
    log("evento", tipo, url or "", detalhe or "")


def sh(cmd, timeout=10):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception:
        return ""


# ---------------------------------------------------------------- sessões (quiosque / normal / tela de login)
def modo_atual():
    """quiosque = usuário totem logado; normal = outra pessoa logada na tela; login = tela de login."""
    ids = [l.split()[0] for l in sh(["loginctl", "list-sessions", "--no-legend"]).splitlines() if l.strip()]
    tem_greeter = False
    for sid in ids:
        p = dict(x.split("=", 1) for x in sh(["loginctl", "show-session", sid, "-p", "Name", "-p", "Type",
                                               "-p", "Class", "-p", "State", "-p", "Remote"]).splitlines() if "=" in x)
        if p.get("Remote") == "yes" or p.get("Type") not in ("x11", "wayland"):
            continue
        if p.get("State") == "closing":
            continue
        if p.get("Class") == "greeter":
            tem_greeter = True
            continue
        if p.get("Name") == CFG.get("usuario", "quiosque"):
            return "quiosque"
        return "normal"
    return "login" if tem_greeter else "sem_tela"


def autologin(ligar):
    sh(["/opt/totem/autologin.sh", "on" if ligar else "off"])


def sair_quiosque(motivo):
    evento("saida_quiosque", detalhe=motivo)
    open(TRAVA_SAIDA, "w").close()
    autologin(False)
    time.sleep(1)
    # reinicia a tela de login para ela reler a configuração sem login automático.
    # Só derrubar a sessão às vezes fazia o GDM entrar de novo no quiosque sozinho.
    sh(["loginctl", "terminate-user", CFG.get("usuario", "quiosque")])
    time.sleep(2)
    sh(["systemctl", "restart", "gdm3"], timeout=60)


def voltar_quiosque(motivo):
    evento("volta_quiosque", detalhe=motivo)
    try:
        os.remove(TRAVA_SAIDA)
    except FileNotFoundError:
        pass
    autologin(True)
    sh(["systemctl", "restart", "gdm3"], timeout=60)


# ---------------------------------------------------------------- página do quiosque (Chrome DevTools Protocol, só local)
SOBREPOSICAO_JS = r"""
(function(){
if (window.__totemOK) return; window.__totemOK = true;
var host, raiz, aberto = false, digitos = "", fechaT, modo = "sair";
function montar(){
  if (host && host.isConnected) return;
  var pai = document.documentElement; if (!pai) return;
  host = document.createElement("div");
  host.setAttribute("style","all:initial;position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647");
  pai.appendChild(host);
  raiz = host.attachShadow({mode:"closed"});
  raiz.innerHTML = '<style>'
   + '.c{position:fixed;left:0;top:0;height:8px;width:0;background:#2563eb;pointer-events:none;transition:width .15s linear}'
   + '.f{position:fixed;inset:0;background:rgba(15,23,42,.72);display:none;align-items:center;justify-content:center;font:18px system-ui,sans-serif}'
   + '.b{background:#fff;border-radius:16px;padding:20px;width:300px;text-align:center;box-shadow:0 10px 40px rgba(0,0,0,.4)}'
   + '.t{font-weight:700;color:#0f172a;margin-bottom:6px}.m{color:#5b6678;font-size:14px;min-height:20px;margin:6px 0}'
   + '.d{font-size:30px;letter-spacing:8px;height:40px;color:#0f172a}'
   + '.g{display:grid;grid-template-columns:repeat(3,1fr);gap:8px;margin-top:8px}'
   + 'button{font:600 22px system-ui,sans-serif;padding:14px 0;border-radius:10px;border:1px solid #d6dbe4;background:#f4f6fb;color:#0f172a}'
   + 'button.ok{background:#2563eb;color:#fff;border-color:#2563eb}.x{margin-top:10px;width:100%;font-size:16px}'
   + '.v{position:fixed;right:8px;bottom:6px;font:600 14px system-ui,sans-serif;color:#334155;background:rgba(255,255,255,.75);padding:2px 8px;border-radius:8px;pointer-events:none}'
   + '@media print{.c,.v,.f{display:none!important}}'
   + '</style><div class="c"></div><div class="v">totem v__VERSAO__</div><div class="f"><div class="b"><div class="t">Sair do modo totem</div>'
   + '<div class="m">Digite a senha</div><div class="d"></div><div class="g"></div>'
   + '<button class="x">Cancelar</button></div></div>'
   + '<div class="f q"><div class="b"><div class="t qt"></div><div class="m qm"></div><div class="qb" style="display:flex;gap:10px;margin-top:12px"></div></div></div>';
  var g = raiz.querySelector(".g");
  ["1","2","3","4","5","6","7","8","9","⌫","0","OK"].forEach(function(k){
    var b = document.createElement("button"); b.textContent = k; if (k==="OK") b.className = "ok";
    b.addEventListener("click", function(ev){ ev.stopPropagation(); tecla(k); }); g.appendChild(b);
  });
  raiz.querySelector(".x").addEventListener("click", fechar);
  // segurar 10 s em QUALQUER lugar da tela abre a senha (barra azul no topo mostra o tempo depois de 2 s)
  var c = raiz.querySelector(".c"), segT = null, ini = 0, animT = null, x0 = 0, y0 = 0;
  function soltar(){ clearTimeout(segT); clearInterval(animT); segT = null; c.style.width = "0"; }
  // só conta segurando em área vazia: em campo, lista, botão ou link não conta (a lista aberta "engole" o soltar do dedo)
  var INTERATIVO = "input,select,textarea,button,a,label,option,summary,[contenteditable],[role=button],[role=option],[role=listbox],[onclick],.swal2-container";
  document.addEventListener("pointerdown", function(ev){
    if (aberto) return;
    if (ev.button > 0 || (ev.target && ev.target.closest && ev.target.closest(INTERATIVO))) { soltar(); return; }
    soltar(); ini = Date.now(); x0 = ev.clientX; y0 = ev.clientY;
    animT = setInterval(function(){
      var d = Date.now() - ini;
      c.style.width = d < 2000 ? "0" : Math.min(100, d / 100) + "%";
    }, 150);
    segT = setTimeout(function(){ soltar(); abrir(); }, 10000);
  }, true);
  document.addEventListener("pointermove", function(ev){
    if (segT && Math.abs(ev.clientX - x0) + Math.abs(ev.clientY - y0) > 40) soltar();
  }, true);
  ["pointerup","pointercancel","click","change","input","keydown","wheel","scroll"].forEach(function(n){ document.addEventListener(n, soltar, true); });
  window.addEventListener("blur", soltar); document.addEventListener("visibilitychange", soltar);
}
function el(s){ return raiz.querySelector(s); }
function mostrar(){ el(".d").textContent = digitos.replace(/./g, "●"); }
function msg(t){ el(".m").textContent = t; }
function abrir(m){ modo = m || "sair"; aberto = true; digitos = ""; mostrar(); msg("Digite a senha");
  el(".t").textContent = modo === "terminal" ? "Abrir terminal (técnico)" : "Sair do modo totem";
  el(".f").style.display = "flex"; tempo(); }
function fechar(){ aberto = false; digitos = ""; el(".f").style.display = "none"; clearTimeout(fechaT); }
// pergunta da impressão (o agente chama): título, texto e botões; a resposta volta pelo __totemImp
window.__totemPergunta = function(titulo, texto, botoes){
  montar(); var q = el(".q"); el(".qt").textContent = titulo || ""; el(".qm").textContent = texto || "";
  var qb = el(".qb"); qb.innerHTML = "";
  (botoes || []).forEach(function(b, i){
    var x = document.createElement("button"); x.textContent = b; x.style.flex = "1"; if (i === 0) x.className = "ok";
    x.addEventListener("click", function(ev){ ev.stopPropagation(); qb.innerHTML = ""; el(".qm").textContent = "…";
      try { window.__totemImp(JSON.stringify({r: b})); } catch(e) {} });
    qb.appendChild(x);
  });
  q.style.display = titulo ? "flex" : "none";
};
function tempo(){ clearTimeout(fechaT); fechaT = setTimeout(fechar, 30000); }
function tecla(k){
  tempo();
  if (k === "⌫") { digitos = digitos.slice(0,-1); }
  else if (k === "OK") {
    if (!digitos) return;
    msg("Verificando…");
    try { window.__totemSair(JSON.stringify({pin: digitos, modo: modo})); } catch(e) { msg("Agente do totem fora do ar"); }
    digitos = "";
  } else if (digitos.length < 12) { digitos += k; }
  mostrar();
}
window.__totemAbrir = function(m){ montar(); abrir(m); };
window.__totemResp = function(ok, texto){ if (!raiz) return; msg(texto || (ok ? (modo === "terminal" ? "Abrindo o terminal…" : "Saindo do modo totem…") : "Senha errada")); if (ok) setTimeout(fechar, modo === "terminal" ? 1500 : 4000); };
if (document.documentElement) montar();
document.addEventListener("DOMContentLoaded", montar);
setInterval(montar, 2000);
// teclado físico: bloqueia F1-F12 e atalhos de Ctrl/Alt (deixa copiar, colar, recortar, desfazer, selecionar tudo)
window.addEventListener("keydown", function(e){
  var k = (e.key || "").toLowerCase();
  if (e.ctrlKey && e.shiftKey && k === "f12" && window.__totemAbrir) { e.preventDefault(); e.stopImmediatePropagation(); window.__totemAbrir(); return; }
  // técnico: apertar M várias vezes seguidas (8 vezes em até 4 s) também abre o terminal (com a senha do totem)
  if (k === "m" && !e.ctrlKey && !e.altKey && window.__totemAbrir) {
    var t = Date.now(); window.__totemM = (window.__totemM || []).filter(function(x){ return t - x < 4000; }); window.__totemM.push(t);
    if (window.__totemM.length >= 8) { window.__totemM = []; e.preventDefault(); window.__totemAbrir("terminal"); return; }
  }
  if (e.ctrlKey && e.altKey && k === "t" && window.__totemAbrir) { e.preventDefault(); e.stopImmediatePropagation(); window.__totemAbrir("terminal"); return; }
  var edicao = (e.ctrlKey || e.metaKey) && !e.altKey && ["a","c","v","x","z","y"].indexOf(k) >= 0;
  if (/^f([1-9]|1[0-2])$/.test(k) || e.metaKey || (e.altKey && !edicao) || ((e.ctrlKey || e.metaKey) && !edicao) || k === "contextmenu") {
    e.preventDefault(); e.stopImmediatePropagation();
  }
}, true);
window.addEventListener("contextmenu", function(e){ e.preventDefault(); }, true);
// impressão: quando a página imprime (voucher), avisa o agente para perguntar se a etiqueta saiu
window.addEventListener("afterprint", function(){ try { window.__totemImp(JSON.stringify({evento: "impresso", url: location.href})); } catch(e) {} });
})();
"""


TECLADO_JS = r"""
(function(){
if (window.__totemTecladoOK) return; window.__totemTecladoOK = true;
var host, raiz, alvo = null, modo = "abc", maiusc = false, esconderT;
var TIPOS = /^(text|email|search|tel|number|password|url)$/i;
var NUM = /cpf|cnpj|tel|fone|cel|matr|cep|numero|codigo|cracha|rg\b/i;
function montar(){
  if (host && host.isConnected) return;
  if (!document.documentElement) return;
  host = document.createElement("div");
  host.setAttribute("style","all:initial;position:fixed;left:0;right:0;bottom:0;z-index:2147483646");
  document.documentElement.appendChild(host);
  raiz = host.attachShadow({mode:"closed"});
  raiz.innerHTML = '<style>'
   + '.k{display:none;background:#d7dbe3;padding:8px 6px 10px;box-shadow:0 -4px 16px rgba(0,0,0,.25);font:600 22px system-ui,sans-serif;user-select:none;-webkit-user-select:none}'
   + '.r{display:flex;gap:6px;justify-content:center;margin:6px 0}'
   + '.t{flex:1;max-width:96px;min-height:58px;border-radius:9px;background:#fff;color:#0f172a;display:flex;align-items:center;justify-content:center;box-shadow:0 1px 0 rgba(0,0,0,.25)}'
   + '.t.e{background:#aeb6c4}.t.w2{flex:2;max-width:200px}.t.w5{flex:5;max-width:none}.t.ok{background:#2563eb;color:#fff}.t.on{background:#2563eb;color:#fff}'
   + '.t:active{background:#93c5fd}.n .t{max-width:160px;min-height:66px;font-size:28px}'
   + '</style><div class="k"></div>';
  ["pointerdown","mousedown","touchstart"].forEach(function(ev){
    raiz.querySelector(".k").addEventListener(ev, function(e){ e.preventDefault(); }, {passive:false});
  });
  raiz.querySelector(".k").addEventListener("pointerdown", function(e){
    var t = e.composedPath()[0]; if (!t || !t.dataset || t.dataset.k === undefined) return; tecla(t.dataset.k);
  });
}
function linhas(){
  if (modo === "num") return [["1","2","3"],["4","5","6"],["7","8","9"],["ABC","0","⌫"],["Fechar ⌄"]];
  var l = [["1","2","3","4","5","6","7","8","9","0"],["q","w","e","r","t","y","u","i","o","p"],
           ["a","s","d","f","g","h","j","k","l","ç"],["⇧","z","x","c","v","b","n","m","⌫"],
           ["123","@","espaço",".","-","_",".com","Fechar ⌄"]];
  return l;
}
function desenhar(){
  var k = raiz.querySelector(".k");
  k.className = "k" + (modo === "num" ? " n" : "");
  k.innerHTML = linhas().map(function(r){
    return '<div class="r">' + r.map(function(c){
      var cls = "t", txt = c;
      if (c === "espaço") cls += " w5";
      else if (c === "Fechar ⌄" || c === ".com") cls += " e w2";
      else if (c === "⇧") cls += " e" + (maiusc ? " on" : "");
      else if (c === "⌫" || c === "123" || c === "ABC") cls += " e";
      if (c.length === 1 && maiusc && modo !== "num") txt = c.toUpperCase();
      return '<div class="' + cls + '" data-k="' + c + '">' + txt + '</div>';
    }).join("") + '</div>';
  }).join("");
}
function inserir(txt){
  if (!alvo) return;
  if (document.activeElement !== alvo) alvo.focus();
  if (!document.execCommand("insertText", false, txt)) {
    alvo.value += txt; alvo.dispatchEvent(new Event("input", {bubbles:true}));
  }
  alvo.dispatchEvent(new KeyboardEvent("keyup", {bubbles:true, key: txt}));
}
function tecla(c){
  if (c === "Fechar ⌄") { if (alvo) alvo.blur(); esconder(); return; }
  if (c === "⇧") { maiusc = !maiusc; desenhar(); return; }
  if (c === "123") { modo = "num"; desenhar(); return; }
  if (c === "ABC") { modo = "abc"; desenhar(); return; }
  if (c === "⌫") {
    if (alvo && document.activeElement !== alvo) alvo.focus();
    if (!document.execCommand("delete", false)) { alvo.value = alvo.value.slice(0,-1); alvo.dispatchEvent(new Event("input",{bubbles:true})); }
    alvo && alvo.dispatchEvent(new KeyboardEvent("keyup", {bubbles:true, key:"Backspace"}));
    return;
  }
  var t = c === "espaço" ? " " : c;
  if (maiusc && t.length === 1) { t = t.toUpperCase(); maiusc = false; desenhar(); }
  inserir(t);
}
function mostrar(el){
  montar(); clearTimeout(esconderT); alvo = el;
  var im = (el.getAttribute("inputmode") || "").toLowerCase();
  modo = (el.type === "number" || el.type === "tel" || im === "numeric" || im === "decimal" || im === "tel" ||
          NUM.test((el.name || "") + " " + (el.id || "") + " " + (el.placeholder || ""))) ? "num" : "abc";
  maiusc = false; desenhar();
  raiz.querySelector(".k").style.display = "block";
  document.documentElement.style.paddingBottom = raiz.querySelector(".k").offsetHeight + "px";
  setTimeout(function(){ try { el.scrollIntoView({block:"center", behavior:"smooth"}); } catch(e){} }, 50);
}
function esconder(){
  alvo = null; if (!raiz) return;
  raiz.querySelector(".k").style.display = "none";
  document.documentElement.style.paddingBottom = "";
}
function editavel(el){
  return el && ((el.tagName === "INPUT" && TIPOS.test(el.type || "text") && !el.readOnly && !el.disabled) ||
                (el.tagName === "TEXTAREA" && !el.readOnly && !el.disabled) || el.isContentEditable);
}
document.addEventListener("focusin", function(e){ if (editavel(e.target)) mostrar(e.target); }, true);
document.addEventListener("focusout", function(){
  clearTimeout(esconderT);
  esconderT = setTimeout(function(){ if (!editavel(document.activeElement)) esconder(); }, 250);
}, true);
if (document.documentElement) montar();
document.addEventListener("DOMContentLoaded", function(){ montar(); if (editavel(document.activeElement)) mostrar(document.activeElement); });
setInterval(montar, 2000);
})();
"""


REGRAS_JS = r"""
(function(){
if (window.__totemRegras) return; window.__totemRegras = true;
var P = (location.pathname || "").toLowerCase();
function hojeISO(){ var d = new Date(); d.setMinutes(d.getMinutes() - d.getTimezoneOffset()); return d.toISOString().slice(0,10); }
function avisar(titulo, texto){
  if (window.Swal && Swal.fire) { Swal.fire({icon:"warning", title:titulo, text:texto}); return; }
  alert(titulo + "\n\n" + texto);
}
// ---------------------------------------------------------------- tela de voucher: calendário grande + sem data passada
if (/\/totem\/voucher\/?$/.test(P)) {
  var DIAS = ["dom","seg","ter","qua","qui","sex","sáb"];
  var cal = null;
  function abrirCal(inp){
    if (!cal) {
      cal = document.createElement("div");
      cal.setAttribute("style","position:fixed;inset:0;z-index:2147483646;background:rgba(15,23,42,.75);display:flex;align-items:center;justify-content:center;font-family:system-ui,sans-serif");
      document.body.appendChild(cal);
      cal.addEventListener("click", function(e){ if (e.target === cal) cal.style.display = "none"; });
    }
    var h = '<div style="background:#fff;border-radius:18px;padding:22px;width:min(92vw,720px);box-shadow:0 10px 40px rgba(0,0,0,.4)">'
      + '<div style="font:700 28px system-ui;color:#0f172a;margin-bottom:14px;text-align:center">Escolha a data da viagem</div>'
      + '<div style="display:grid;grid-template-columns:repeat(3,1fr);gap:12px">';
    var base = new Date(); base.setHours(12,0,0,0);
    for (var i = 0; i < 9; i++) {
      var d = new Date(base.getTime() + i * 86400000);
      var iso = new Date(d.getTime() - d.getTimezoneOffset()*60000).toISOString().slice(0,10);
      var rot = i === 0 ? "HOJE" : i === 1 ? "AMANHÃ" : DIAS[d.getDay()].toUpperCase();
      var sel = inp.value === iso;
      h += '<button type="button" data-d="' + iso + '" style="padding:18px 6px;border-radius:14px;border:2px solid ' + (sel ? '#2563eb' : '#cbd5e1')
        + ';background:' + (sel ? '#2563eb' : '#f8fafc') + ';color:' + (sel ? '#fff' : '#0f172a') + ';font:700 22px system-ui">'
        + rot + '<br><span style="font-size:34px">' + iso.slice(8,10) + '/' + iso.slice(5,7) + '</span></button>';
    }
    h += '</div><button type="button" data-x="1" style="margin-top:16px;width:100%;padding:14px;border-radius:12px;border:1px solid #cbd5e1;background:#fff;font:600 20px system-ui">Cancelar</button></div>';
    cal.innerHTML = h; cal.style.display = "flex";
    Array.prototype.forEach.call(cal.querySelectorAll("button"), function(b){
      b.addEventListener("click", function(ev){
        ev.stopPropagation();
        if (b.getAttribute("data-d")) {
          inp.value = b.getAttribute("data-d");
          inp.dispatchEvent(new Event("input", {bubbles:true})); inp.dispatchEvent(new Event("change", {bubbles:true}));
        }
        cal.style.display = "none";
      });
    });
  }
  function prepararData(){
    var inp = document.getElementById("data");
    if (!inp || inp.__totem) return;
    inp.__totem = true;
    inp.min = hojeISO();
    if (!inp.value || inp.value < inp.min) inp.value = inp.min;
    inp.style.fontSize = "1.4em"; inp.style.minHeight = "56px"; inp.style.cursor = "pointer";
    ["mousedown","click","focus","keydown","touchstart"].forEach(function(n){
      inp.addEventListener(n, function(e){
        if (n === "keydown" && (e.key === "Tab")) return;
        e.preventDefault(); inp.blur(); abrirCal(inp);
      }, true);
    });
  }
  document.addEventListener("DOMContentLoaded", prepararData);
  setInterval(prepararData, 1000);
  // listas (empresa, rota, horário…): no toque abre uma lista grande com todas as opções
  var lst = null;
  function rotulo(sel){
    var l = sel.id && document.querySelector('label[for="' + sel.id + '"]');
    var t = (l && l.textContent || sel.getAttribute("aria-label") || sel.name || sel.id || "Escolha").trim();
    return t.replace(/[:*]+\s*$/, "");
  }
  function abrirLista(sel){
    var ops = Array.prototype.filter.call(sel.options, function(o){ return o.value !== "" && !o.disabled; });
    if (!ops.length) { avisar("Sem opções", "Escolha primeiro o campo anterior (ex.: a rota antes do horário)."); return; }
    if (!lst) {
      lst = document.createElement("div");
      lst.setAttribute("style","position:fixed;inset:0;z-index:2147483646;background:rgba(15,23,42,.75);display:flex;align-items:center;justify-content:center;font-family:system-ui,sans-serif");
      document.body.appendChild(lst);
      lst.addEventListener("click", function(e){ if (e.target === lst) lst.style.display = "none"; });
    }
    var col = ops.length > 8 ? 3 : ops.length > 4 ? 2 : 1;
    var h = '<div style="background:#fff;border-radius:18px;padding:20px;width:min(94vw,760px);max-height:88vh;display:flex;flex-direction:column;box-shadow:0 10px 40px rgba(0,0,0,.4)">'
      + '<div style="font:700 26px system-ui;color:#0f172a;margin-bottom:14px;text-align:center">' + rotulo(sel).replace(/</g,"&lt;") + '</div>'
      + '<div style="overflow:auto;display:grid;grid-template-columns:repeat(' + col + ',1fr);gap:10px">';
    ops.forEach(function(o, i){
      var marc = o.value === sel.value;
      h += '<button type="button" data-i="' + i + '" style="padding:16px 10px;border-radius:12px;border:2px solid ' + (marc ? '#2563eb' : '#cbd5e1')
        + ';background:' + (marc ? '#2563eb' : '#f8fafc') + ';color:' + (marc ? '#fff' : '#0f172a') + ';font:700 22px system-ui;text-align:center">'
        + o.text.replace(/</g,"&lt;") + '</button>';
    });
    h += '</div><button type="button" data-x="1" style="margin-top:14px;width:100%;padding:14px;border-radius:12px;border:1px solid #cbd5e1;background:#fff;font:600 20px system-ui">Cancelar</button></div>';
    lst.innerHTML = h; lst.style.display = "flex";
    Array.prototype.forEach.call(lst.querySelectorAll("button"), function(b){
      b.addEventListener("click", function(ev){
        ev.stopPropagation();
        var i = b.getAttribute("data-i");
        if (i !== null) {
          sel.value = ops[+i].value;
          sel.dispatchEvent(new Event("input", {bubbles:true})); sel.dispatchEvent(new Event("change", {bubbles:true}));
        }
        lst.style.display = "none";
      });
    });
  }
  function prepararListas(){
    Array.prototype.forEach.call(document.querySelectorAll("select"), function(sel){
      if (sel.__totem) return;
      sel.__totem = true;
      sel.style.fontSize = "1.3em"; sel.style.minHeight = "56px"; sel.style.cursor = "pointer";
      ["mousedown","touchstart","keydown"].forEach(function(n){
        sel.addEventListener(n, function(e){
          if (n === "keydown" && e.key === "Tab") return;
          e.preventDefault(); e.stopPropagation(); sel.blur(); abrirLista(sel);
        }, true);
      });
    });
  }
  document.addEventListener("DOMContentLoaded", prepararListas);
  setInterval(prepararListas, 1000);
  // o site abre o voucher numa janela nova e recarrega esta. Janela nova nasce sem as proteções do totem
  // (e às vezes imprime antes delas chegarem), então abrimos o voucher NESTA tela; o erro interrompe o recarregar do site.
  var abrirOrig = window.open;
  window.open = function(u){
    if (/imprimirvoucher/i.test(String(u || ""))) {
      location.assign(u);
      throw new Error("totem: voucher aberto na mesma tela");
    }
    return abrirOrig.apply(window, arguments);
  };
  // trava no envio: data vazia ou passada não gera voucher (roda antes do envio do site)
  document.addEventListener("submit", function(e){
    var inp = document.getElementById("data");
    if (!inp) return;
    if (!inp.value || inp.value < hojeISO()) {
      e.preventDefault(); e.stopImmediatePropagation();
      avisar("Data inválida", "Não é possível gerar voucher para data passada. Escolha hoje ou uma data futura.");
      abrirCal(inp);
    }
  }, true);
}
// ---------------------------------------------------------------- impressão do voucher: van lotada -> aviso de VOUCHER EXTRA
if (/\/totem\/imprimirvoucher\/?$/.test(P)) {
  var resp = null, esperando = [];
  window.__totemVoucherResp = function(r){ resp = r || {}; esperando.splice(0).forEach(function(f){ f(); }); };
  function marcarExtra(){
    if (!resp || !resp.extra || document.getElementById("totem-extra")) return;
    var alvo = document.querySelector(".receipt-header") || document.querySelector(".receipt") || document.body.firstChild;
    var div = document.createElement("div");
    div.id = "totem-extra";
    div.setAttribute("style","border:4px solid #000;margin:6px 0 8px;padding:6px 4px;text-align:center;color:#000;font-family:Arial,sans-serif");
    div.innerHTML = '<div style="font-size:30px;font-weight:900;letter-spacing:1px">VOUCHER EXTRA</div>'
      + '<div style="font-size:17px;font-weight:800;margin-top:4px">VÁLIDO SOMENTE PARA ÔNIBUS</div>'
      + '<div style="font-size:13px;font-weight:700;margin-top:4px">Van lotada (' + (resp.limite || 18) + ' passageiros). Este voucher NÃO vale para a van.</div>'
      + '<div style="font-size:13px;margin-top:2px">Passageiro nº ' + (resp.n || "") + ' neste horário</div>';
    if (alvo && alvo.parentNode) {
      if (alvo.classList && alvo.classList.contains("receipt-header")) alvo.parentNode.insertBefore(div, alvo.nextSibling);
      else alvo.parentNode.insertBefore(div, alvo);
    }
  }
  function avisarAgente(){
    try {
      var v = JSON.parse(localStorage.getItem("voucherData") || "null");
      if (v && window.__totemImp) window.__totemImp(JSON.stringify({evento: "voucher", v: {codigo: v.codigo, data: v.data, destino: v.destino, horario: v.horario, empresa: v.empresa, cpf: v.cpf, nome: v.nome}}));
      else resp = {};
    } catch(e) { resp = {}; }
  }
  avisarAgente();
  // o site chama window.print() 1 s depois de montar; seguramos até a resposta do agente (no máximo 4 s)
  var printOrig = window.print.bind(window);
  window.print = function(){
    if (resp) { marcarExtra(); return printOrig(); }
    var feito = false;
    function vai(){ if (feito) return; feito = true; marcarExtra(); printOrig(); }
    esperando.push(vai); setTimeout(vai, 4000);
  };
}
})();
"""


def pagina_usuario(url):
    """Aba que o usuário vê (site, página em branco, erro ou nova aba). Páginas internas do Chrome ficam de fora."""
    u = (url or "").lower()
    return (u.startswith("http://") or u.startswith("https://") or u in ("", "about:blank")
            or u.startswith("chrome-error:") or u.startswith("chrome://newtab") or u.startswith("chrome://new-tab-page")
            or u.startswith("file:") or u.startswith("view-source:"))


def host_permitido(url):
    try:
        u = urllib.parse.urlsplit(url)
    except Exception:
        return True
    if url in ("", "about:blank") or u.scheme in ("chrome-error", "data", "blob"):
        return True   # página em branco / erro de rede não são navegação do usuário
    if u.scheme not in ("http", "https"):
        return False  # file://, chrome://, view-source:, devtools:// (teclado físico) -> volta ao início
    h = (u.hostname or "").lower()
    if h == "127.0.0.1" and u.port == OFF_PORTA:
        return True   # tela de voucher provisório (sem internet) servida pelo agente
    base = (urllib.parse.urlsplit(CFG.get("url", "")).hostname or "").lower()
    lista = [base] + [x.strip().lower() for x in CFG.get("hosts_extra", []) if x.strip()]
    for p in lista:
        if p.startswith("*.") and (h == p[2:] or h.endswith(p[1:])):
            return True
        if h == p:
            return True
    return False


class Aba(threading.Thread):
    """Uma aba do Chrome do quiosque: injeta a porta de saída e registra as páginas."""

    def __init__(self, alvo, abas):
        super().__init__(daemon=True)
        self.alvo, self.abas, self.n, self.ws = alvo, abas, 0, None
        self.envio = threading.Lock()

    def cmd(self, metodo, params=None):
        with self.envio:
            self.n += 1
            self.ws.send(json.dumps({"id": self.n, "method": metodo, "params": params or {}}))

    def run(self):
        import websocket
        tid = self.alvo["id"]
        try:
            self.ws = websocket.create_connection(self.alvo["webSocketDebuggerUrl"], suppress_origin=True, timeout=10)
            self.ws.settimeout(None)
            self.cmd("Runtime.addBinding", {"name": "__totemSair"})
            self.cmd("Runtime.addBinding", {"name": "__totemImp"})
            self.cmd("Page.enable")
            self.cmd("Runtime.enable")
            js = SOBREPOSICAO_JS.replace("__VERSAO__", VERSAO) + (TECLADO_JS if CFG.get("teclado", True) else "") + (REGRAS_JS if CFG.get("regras_voucher", True) else "")
            self.cmd("Page.addScriptToEvaluateOnNewDocument", {"source": js})
            self.cmd("Runtime.evaluate", {"expression": js})
            self.cmd("Runtime.evaluate", {"expression": "location.href+'\\n'+document.title", "returnByValue": True})
            ult = None
            while True:
                m = json.loads(self.ws.recv())
                metodo, p = m.get("method"), m.get("params", {})
                if metodo == "Page.frameNavigated" and not p.get("frame", {}).get("parentId"):
                    url = p["frame"].get("url", "")
                    if CFG.get("bloquear_outros") and not host_permitido(url):
                        agora = time.time()
                        BLOQ[:] = [x for x in BLOQ if agora - x < 60] + [agora]
                        if len(BLOQ) <= 5:
                            evento("bloqueado", url, "fora do domínio do totem; voltou para o início")
                            self.cmd("Page.navigate", {"url": url_inicio()})
                        elif len(BLOQ) == 6:
                            evento("bloqueado", url, "muitos bloqueios em 1 min; parei de forçar (libere o site em Ajustes se for do totem)")
                elif metodo == "Page.loadEventFired":
                    self.cmd("Runtime.evaluate", {"expression": "location.href+'\\n'+document.title", "returnByValue": True})
                elif metodo == "Page.navigatedWithinDocument":
                    if p.get("url") and p["url"] != ult:
                        ult = p["url"]
                        URL_ATUAL.update(url=ult, ts=agora_iso())
                        evento("pagina", ult)
                elif metodo == "Runtime.bindingCalled" and p.get("name") == "__totemImp":
                    threading.Thread(target=IMPRESSAO.resposta, args=(p.get("payload", ""),), daemon=True).start()
                elif metodo == "Runtime.bindingCalled" and p.get("name") == "__totemSair":
                    threading.Thread(target=self.verificar_pin, args=(p.get("payload", ""),), daemon=True).start()
                elif "result" in m and isinstance(m["result"].get("result", {}).get("value"), str):
                    v = m["result"]["result"]["value"]
                    if "\n" in v:
                        url, titulo = v.split("\n", 1)
                        if url != ult and url.startswith("http"):
                            ult = url
                            URL_ATUAL.update(url=url, titulo=titulo, ts=agora_iso())
                            evento("pagina", url, titulo or None)
        except Exception as e:
            log("aba", tid, "fechou:", e)
        finally:
            self.abas.pop(tid, None)

    def responder(self, ok, texto=None):
        try:
            self.cmd("Runtime.evaluate", {"expression": "window.__totemResp&&window.__totemResp(%s,%s)" % (
                "true" if ok else "false", json.dumps(texto))})
        except Exception:
            pass

    def verificar_pin(self, payload):
        try:
            dados = json.loads(payload)
            pin, modo = str(dados.get("pin", "")), dados.get("modo") or "sair"
        except Exception:
            pin, modo = "", "sair"
        t = time.time()
        PIN_ERROS[:] = [x for x in PIN_ERROS if t - x < 300]
        if len(PIN_ERROS) >= 5:
            evento("pin_bloqueado", detalhe="5 senhas erradas em 5 min")
            return self.responder(False, "Muitas tentativas. Espere 5 minutos.")
        if hashlib.sha256(pin.encode()).hexdigest() == CFG.get("pin_sha256"):
            self.responder(True)
            if modo == "terminal":
                abrir_terminal()
                return
            time.sleep(1.5)
            sair_quiosque("senha digitada no totem")
        else:
            PIN_ERROS.append(t)
            evento("pin_errado")
            self.responder(False)

    def navegar(self, url):
        self.cmd("Page.navigate", {"url": url})

    def js(self, expr):
        try:
            self.cmd("Runtime.evaluate", {"expression": expr})
        except Exception:
            pass


def tela_quiosque():
    """(DISPLAY, XAUTHORITY) da sessão do quiosque, gravados pelo sessao.sh."""
    d = {}
    for l in ler("/run/user/%s/totem-tela" % uid_quiosque()).splitlines():
        if "=" in l:
            k, v = l.split("=", 1)
            d[k] = v.strip()
    return d.get("TELA_DISPLAY"), d.get("TELA_XAUTH")


def usuario_admin():
    import pwd
    if CFG.get("admin"):
        return CFG["admin"]
    for u in sorted(pwd.getpwall(), key=lambda x: x.pw_uid):
        if 1000 <= u.pw_uid < 60000 and u.pw_name != CFG.get("usuario", "quiosque") and not u.pw_shell.endswith(("nologin", "false")):
            return u.pw_name
    return "root"


def abrir_terminal():
    """Ctrl+Alt+T + senha do totem: abre um terminal por cima do quiosque que pede a senha do usuário técnico."""
    disp, xa = tela_quiosque()
    if not disp:
        return evento("terminal", detalhe="não achei a tela do quiosque")
    adm = usuario_admin()
    evento("terminal", detalhe="terminal aberto no totem (usuário %s)" % adm)
    cmd = ["runuser", "-u", CFG.get("usuario", "quiosque"), "--", "env", "DISPLAY=" + disp, "XAUTHORITY=" + (xa or ""),
           "xterm", "-fa", "Monospace", "-fs", "14", "-bg", "black", "-fg", "white", "-title", "Terminal do técnico",
           "-e", "bash", "-c", "echo 'Terminal do técnico. Digite a senha do usuário %s.'; echo 'Para voltar ao totem: exit'; su - %s"
           % (adm, shlex.quote(adm))]
    subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


class Impressao:
    """Depois de cada impressão pergunta na tela se a etiqueta saiu.
    Sim -> volta ao início (novo voucher). Não -> imprime de novo. Não outra vez -> avisa problema na bobina e alerta a Central."""

    def __init__(self):
        self.ultimo = None        # maior número de trabalho do CUPS já visto
        self.job = None           # trabalho que está sendo perguntado
        self.tentativa = 0
        self.ignorar = set()      # trabalhos do próprio agente (teste, reimpressão)
        self.prazo = None
        self.trava = threading.Lock()

    def aba(self):
        """A aba que está na frente: a janela do voucher (aberta pelo site) se existir, senão a do quiosque."""
        extras = sorted((t, i) for i, t in EXTRAS.items() if i in ABAS)
        if extras:
            return ABAS[extras[-1][1]]
        return ABAS.get(PRINCIPAL["id"]) or next(iter(ABAS.values()), None)

    def perguntar(self, titulo, texto, botoes, prazo=60):
        a = self.aba()
        if a:
            a.js("window.__totemPergunta&&window.__totemPergunta(%s,%s,%s)" % (json.dumps(titulo), json.dumps(texto), json.dumps(botoes)))
        self.prazo = time.time() + prazo if prazo else None

    def fechar(self, inicio=True):
        a = self.aba()
        if a:
            a.js("window.__totemPergunta&&window.__totemPergunta('')")
        if inicio:
            for i in list(EXTRAS):          # fecha a janela do voucher e volta para a tela inicial
                fechar_aba(i)
                EXTRAS.pop(i, None)
            p = ABAS.get(PRINCIPAL["id"])
            if p:
                p.navegar(url_inicio())
        self.job, self.tentativa, self.prazo = None, 0, None

    def trabalhos(self):
        r = sh_c(["lpstat", "-W", "all", "-o"])
        nums = []
        for l in r.splitlines():
            m = l.split()[0] if l.split() else ""
            if "-" in m and m.rsplit("-", 1)[1].isdigit():
                nums.append((int(m.rsplit("-", 1)[1]), m))
        return nums

    def novo_trabalho(self, nome):
        with self.trava:
            if self.job:
                return
            self.job, self.tentativa = nome, 1
            evento("impressao", detalhe="voucher enviado para a impressora (%s)" % nome)
            self.perguntar("Sua etiqueta saiu?", "Confira se o voucher foi impresso.", ["Sim, saiu", "Não saiu"])

    def resposta(self, payload):
        try:
            d = json.loads(payload)
        except Exception:
            d = {}
        if d.get("evento") == "voucher":      # tela de impressão do voucher abriu: conta passageiros do horário
            return self.voucher(d.get("v") or {})
        if d.get("evento") == "impresso":     # a página acabou de imprimir
            time.sleep(2)                       # dá tempo do CUPS registrar o trabalho
            t = self.trabalhos()
            if t:
                self.ultimo = max(max(t)[0], self.ultimo or 0)
            return self.novo_trabalho(max(t)[1] if t else "pagina")
        r = d.get("r", "")
        with self.trava:
            if not self.job:
                return self.fechar(False)
            if r.startswith("Sim"):
                evento("impressao_ok", detalhe="passageiro confirmou (tentativa %d)" % self.tentativa)
                return self.fechar(True)
            if r.startswith("Voltar") or r.startswith("OK"):
                return self.fechar(True)
            if self.tentativa == 1:
                self.tentativa = 2
                evento("impressao_falhou", detalhe="1ª tentativa não saiu; imprimindo de novo (%s)" % self.job)
                self.perguntar("Imprimindo de novo…", "Aguarde alguns segundos.", [], prazo=None)
                ok = sh_c(["bash", "-c", "lp -i %s -H restart 2>&1; echo rc=$?" % shlex.quote(self.job)]).strip().endswith("rc=0")
                if not ok:   # trabalho sem arquivo guardado: pede para a página imprimir de novo
                    a = self.aba()
                    if a:
                        a.js("setTimeout(function(){window.print()},300)")
                time.sleep(6)
                self.perguntar("E agora, saiu?", "Confira se o voucher foi impresso.", ["Sim, saiu", "Não saiu"])
            else:
                evento("impressora", detalhe="FALHA: passageiro informou que a etiqueta não saiu 2 vezes (%s). Verificar papel/bobina." % self.job)
                self.perguntar("Problema na impressora", "Não conseguimos imprimir. Pode ser falta de papel na bobina. "
                               "Procure o responsável pelo totem. Seu voucher já foi gerado.", ["OK"], prazo=20)

    def voucher(self, v):
        """Conta vouchers por data + destino + horário (Supabase, todos os totens; sem internet: conta local).
        Passou do limite da van -> a página imprime o aviso de VOUCHER EXTRA (só ônibus)."""
        off_guardar_pessoa(v.get("cpf"), v.get("nome"))
        if not str(v.get("codigo") or "").startswith("P"):
            off_ver_codigo(v.get("codigo"))   # nome do CPF fica só no totem (para o modo sem internet)
        limite = int(CFG.get("limite_van", 18) or 0)
        linhas = [x.strip().lower() for x in CFG.get("linhas_van", []) if x.strip()]
        chave = "|".join(str(v.get(k) or "") for k in ("data", "destino", "horario"))
        n = None
        try:
            r = rpc("totem_voucher", {"p_id": CFG["totem_id"], "p_chave": CFG["chave"], "p_codigo": str(v.get("codigo") or ""),
                                      "p_data": v.get("data"), "p_destino": v.get("destino"), "p_horario": v.get("horario"),
                                      "p_empresa": v.get("empresa")})
            n = int((r or {}).get("n") or 0) or None
        except Exception as e:
            log("voucher supabase:", e)
        if n is None:   # sem internet: contagem só deste totem
            try:
                cont = json.load(open(VOUCHER_ARQ))
            except Exception:
                cont = {}
            lista = cont.setdefault(chave, [])
            if v.get("codigo") not in lista:
                lista.append(v.get("codigo"))
            cont = {k: x for k, x in cont.items() if k.split("|")[0] >= time.strftime("%Y-%m-%d", time.localtime(time.time() - 86400 * 3))}
            json.dump(cont, open(VOUCHER_ARQ, "w"))
            n = len(lista)
        vale = not linhas or str(v.get("destino") or "").strip().lower() in linhas
        extra = bool(limite and vale and n > limite)
        if os.path.exists(TESTE_VAN_ARQ):   # teste pedido pela Central: só este voucher
            try:
                os.unlink(TESTE_VAN_ARQ)
            except Exception:
                pass
            extra = True
            evento("voucher", detalhe="TESTE: este voucher saiu como EXTRA (van lotada) a pedido da Central")
        evento("voucher", detalhe="%s %s %s: passageiro %d%s" % (v.get("data"), v.get("destino"), v.get("horario"), n,
                                                                    " (EXTRA, só ônibus)" if extra else ""))
        a = self.aba()
        if a:
            a.js("window.__totemVoucherResp&&window.__totemVoucherResp(%s)" % json.dumps({"n": n, "extra": extra, "limite": limite}))

    def laco(self):
        while True:
            try:
                t = self.trabalhos()
                if self.ultimo is None:
                    self.ultimo = max(t)[0] if t else 0
                elif t:
                    for n, nome in sorted(t):
                        if n > self.ultimo:
                            self.ultimo = n
                            if nome not in self.ignorar and modo_atual() == "quiosque":
                                self.novo_trabalho(nome)
                if self.prazo and time.time() > self.prazo:   # ninguém respondeu: volta ao início
                    with self.trava:
                        self.fechar(True)
            except Exception as e:
                log("impressão:", e)
            time.sleep(2)


IMPRESSAO = Impressao()


# ---------------------------------------------------------------- modo sem internet: voucher PROVISÓRIO
# Sem internet o site da TFleet não abre. O agente serve uma tela de voucher local (127.0.0.1) com as listas guardadas
# (empresas, gerências, rotas, horários) e os nomes dos CPFs já vistos; o voucher sai marcado PROVISÓRIO com código local
# e fica numa fila. Quando a internet volta, cada voucher é enviado à TFleet do mesmo jeito que o site envia (POST api/voucher).
OFF_PORTA = 8095
OFF_ARQ = "/var/lib/totem/offline.json"
OFF = {"online": True, "falhas": 0, "listas_em": 0}
OFF_TRAVA = threading.Lock()


def off_url():
    return "http://127.0.0.1:%d/Totem/voucher" % OFF_PORTA


def url_inicio():
    """Tela inicial: o site da TFleet, a tela de pausa (esfriando) ou a tela de voucher provisório (sem internet)."""
    if PROT["pausa"]:
        return "http://127.0.0.1:%d/pausa" % OFF_PORTA
    if not OFF["online"] and CFG.get("offline_voucher", True):
        return off_url()
    return CFG["url"]


def off_api():
    u = CFG.get("url", "")
    return urllib.parse.urljoin(u if u.endswith("/") else u + "/", "api/")


def off_ler():
    try:
        d = json.load(open(OFF_ARQ))
    except Exception:
        d = {}
    d.setdefault("listas", {})
    d.setdefault("pessoas", {})
    d.setdefault("fila", [])
    d.setdefault("seq", 0)
    return d


def off_gravar(d):
    tmp = OFF_ARQ + ".tmp"
    with open(tmp, "w") as f:
        json.dump(d, f)
    os.chmod(tmp, 0o600)
    os.replace(tmp, OFF_ARQ)


def off_get(caminho):
    req = urllib.request.Request(off_api() + caminho, headers={"User-Agent": "totem-agente"})
    with urllib.request.urlopen(req, timeout=8) as r:
        j = json.loads(r.read() or b"null")
    return (j or {}).get("data") or []


def off_atualizar_listas():
    """Guarda as listas do formulário de voucher (lidas da mesma API que o site usa)."""
    linhas = [x.get("linha") for x in off_get("linha4485/getAllLinhas") if x.get("linha")]
    listas = {"linhas": linhas, "horarios": {}}
    for l in linhas:
        listas["horarios"][l] = [x.get("horarioVan") for x in off_get("horarios/getAllHorarios?linha=" + urllib.parse.quote(l))
                                 if x.get("horarioVan")]
    for chave, cam, campo in (("empresas", "empresaHydro/getAllEmpresas", "empresa"),
                              ("gerencias", "voucher/getGerenciaExecutiva", "gerenciaExecutiva")):
        try:
            listas[chave] = [x.get(campo) for x in off_get(cam) if x.get(campo)]
        except Exception as e:
            log("offline lista", chave, e)
    listas["em"] = agora_iso()
    try:
        off_cache_recibo()
    except Exception as e:
        log("offline recibo:", e)
    with OFF_TRAVA:
        d = off_ler()
        antigas = d["listas"]
        for k in ("empresas", "gerencias"):
            if not listas.get(k) and antigas.get(k):
                listas[k] = antigas[k]
        d["listas"] = listas
        off_gravar(d)
    OFF["listas_em"] = time.time()


def off_guardar_pessoa(cpf, nome):
    cpf = "".join(c for c in str(cpf or "") if c.isdigit())
    nome = str(nome or "").strip()
    if len(cpf) != 11 or not nome:
        return
    with OFF_TRAVA:
        d = off_ler()
        if d["pessoas"].get(cpf) != nome:
            d["pessoas"][cpf] = nome[:120]
            off_gravar(d)


def off_ver_codigo(cod):
    """Guarda o maior código de voucher da TFleet já visto (o provisório segue a sequência a partir dele)."""
    cod = str(cod or "").strip()
    if not cod.isdigit():
        return
    with OFF_TRAVA:
        d = off_ler()
        if int(cod) > int(d.get("ultimo_codigo") or 0):
            d["ultimo_codigo"] = int(cod)
            off_gravar(d)


def off_novo_voucher(v):
    campos = ("cpf", "nome", "empresa", "gerencia", "email", "data", "destino", "horario")
    v = {k: str(v.get(k) or "").strip()[:150] for k in campos}
    dig = "".join(c for c in v["cpf"] if c.isdigit())
    if len(dig) != 11:
        return {"success": False, "mensagem": "CPF inválido."}
    for k, nome in (("nome", "o nome"), ("empresa", "a empresa"), ("data", "a data"), ("destino", "o destino"), ("horario", "o horário")):
        if not v[k]:
            return {"success": False, "mensagem": "Preencha %s." % nome}
    if v["data"] < time.strftime("%Y-%m-%d"):
        return {"success": False, "mensagem": "A data da viagem não pode ser no passado."}
    v["cpf"] = "%s.%s.%s-%s" % (dig[:3], dig[3:6], dig[6:9], dig[9:])   # mesma máscara do site
    with OFF_TRAVA:
        d = off_ler()
        d["seq"] += 1
        if d.get("ultimo_codigo"):   # segue a sequência da TFleet (último visto + 1); confere no envio
            d["ultimo_codigo"] = int(d["ultimo_codigo"]) + 1
            cod = str(d["ultimo_codigo"])
        else:                        # nenhum código visto ainda neste totem
            cod = "P%s%04d" % (str(CFG.get("totem_id", "0"))[-4:].upper(), d["seq"])
        d["fila"].append({"local": cod, "v": v, "estado": "pendente", "em": agora_iso()})
        d["fila"] = d["fila"][-1000:]
        d["pessoas"][dig] = v["nome"]
        off_gravar(d)
    evento("voucher_offline", detalhe="%s emitido SEM INTERNET (provisório): %s %s %s" % (cod, v["data"], v["destino"], v["horario"]))
    return {"success": True, "data": cod}


def off_enviar_fila():
    """Manda à TFleet os vouchers feitos sem internet (mesmo formato do formulário do site)."""
    with OFF_TRAVA:
        pend = [x for x in off_ler()["fila"] if x.get("estado") == "pendente"]
    for item in pend:
        corpo = urllib.parse.urlencode(item["v"]).encode()
        req = urllib.request.Request(off_api() + "voucher", data=corpo, method="POST",
                                     headers={"Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                                              "X-Requested-With": "XMLHttpRequest", "User-Agent": "totem-agente"})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                j = json.loads(r.read() or b"null") or {}
        except urllib.error.HTTPError as e:
            j = {"success": False, "mensagem": "HTTP %d" % e.code}
        except Exception as e:
            log("offline envio:", e)
            return   # caiu a rede de novo: tenta depois
        with OFF_TRAVA:
            d = off_ler()
            for x in d["fila"]:
                if x["local"] == item["local"]:
                    x["enviado_em"] = agora_iso()
                    if j.get("success"):
                        x["estado"], x["codigo"] = "enviado", str(j.get("data") or "")
                    else:
                        x["estado"], x["erro"] = "recusado", str(j.get("mensagem") or j)[:300]
            off_gravar(d)
        v = item["v"]
        if j.get("success"):
            off_ver_codigo(j.get("data"))
            if str(j.get("data") or "") != item["local"]:
                evento("voucher_offline_divergente", detalhe="ATENÇÃO: voucher impresso com %s, mas a TFleet registrou %s. O papel impresso NÃO vale; "
                       "o passageiro precisa do código %s (%s %s %s, %s)" % (item["local"], j.get("data"), j.get("data"),
                                                                              v["data"], v["destino"], v["horario"], v["nome"]))
            evento("voucher_offline_enviado", detalhe="%s enviado à TFleet -> código %s (%s %s %s)" % (
                item["local"], j.get("data"), v["data"], v["destino"], v["horario"]))
            try:   # entra na contagem da van de todos os totens com o código real
                rpc("totem_voucher", {"p_id": CFG["totem_id"], "p_chave": CFG["chave"], "p_codigo": str(j.get("data") or item["local"]),
                                      "p_data": v["data"], "p_destino": v["destino"], "p_horario": v["horario"], "p_empresa": v["empresa"]})
            except Exception:
                pass
        else:
            evento("voucher_offline_recusado", detalhe="%s RECUSADO pela TFleet: %s (%s %s %s)" % (
                item["local"], str(j.get("mensagem") or j)[:200], v["data"], v["destino"], v["horario"]))


def off_resumo():
    try:
        d = off_ler()
    except Exception:
        return None
    f = d["fila"]
    return {"online": OFF["online"], "pendentes": len([x for x in f if x.get("estado") == "pendente"]),
            "enviados": len([x for x in f if x.get("estado") == "enviado"]),
            "recusados": len([x for x in f if x.get("estado") == "recusado"]),
            "listas_em": d["listas"].get("em")}


def off_url_aba():
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/json/list" % CFG["cdp_porta"], timeout=3) as r:
            for a in json.load(r):
                if a.get("id") == PRINCIPAL["id"]:
                    return a.get("url", "")
    except Exception:
        pass
    return None


def laco_offline():
    """Vigia a internet (a própria API da TFleet) e troca entre o site e a tela de voucher provisório."""
    while True:
        try:
            ok = True
            try:
                off_get("linha4485/getAllLinhas")
            except Exception:
                ok = False
            if ok:
                OFF["falhas"] = 0
                if not OFF["online"]:
                    OFF["online"] = True
                    evento("internet_voltou")
                    u = off_url_aba() or ""
                    p = ABAS.get(PRINCIPAL["id"])
                    if p and (u.startswith("http://127.0.0.1:%d" % OFF_PORTA) or u.startswith("chrome-error")):
                        p.navegar(CFG["url"])
                if time.time() - OFF["listas_em"] > 1800:
                    off_atualizar_listas()
                off_enviar_fila()
            else:
                OFF["falhas"] += 1
                if OFF["online"] and OFF["falhas"] >= 2:
                    OFF["online"] = False
                    evento("sem_internet", detalhe="site da TFleet fora do ar ou sem rede: voucher provisório ligado")
                if not OFF["online"] and CFG.get("offline_voucher", True) and modo_atual() == "quiosque":
                    u = off_url_aba()
                    base = (urllib.parse.urlsplit(CFG.get("url", "")).hostname or "").lower()
                    if u is not None and not u.startswith("http://127.0.0.1:%d" % OFF_PORTA) and (
                            u.startswith("chrome-error") or u in ("", "about:blank")
                            or (urllib.parse.urlsplit(u).hostname or "").lower() == base):
                        p = ABAS.get(PRINCIPAL["id"])
                        if p:
                            p.navegar(off_url())
        except Exception as e:
            log("offline:", e)
        time.sleep(15)


OFF_DIR = "/var/lib/totem/offline-cache"


def off_cache_recibo():
    """Guarda a página de impressão do voucher da TFleet (e os scripts/estilos dela, como o gerador de QR)
    para o voucher provisório sair no mesmo modelo, com QR, mesmo sem internet."""
    import hashlib as _h
    base = urllib.parse.urljoin(CFG["url"] if CFG["url"].endswith("/") else CFG["url"] + "/", "imprimirVoucher")
    req = urllib.request.Request(base, headers={"User-Agent": "Mozilla/5.0 totem-agente"})
    with urllib.request.urlopen(req, timeout=15) as r:
        html = r.read(800000).decode("utf-8", "replace")
    if "voucherData" not in html:
        raise RuntimeError("página de impressão diferente do esperado")
    os.makedirs(OFF_DIR, exist_ok=True)

    def troca(m):
        url = m.group(2)
        if url.startswith("data:") or url.startswith("#"):
            return m.group(0)
        absu = urllib.parse.urljoin(base, url)
        ext = os.path.splitext(urllib.parse.urlsplit(absu).path)[1].lower()
        ext = ext if ext in (".js", ".css", ".png", ".svg", ".woff", ".woff2") else ".bin"
        nome = _h.sha1(absu.encode()).hexdigest()[:16] + ext
        try:
            rq = urllib.request.Request(absu, headers={"User-Agent": "Mozilla/5.0 totem-agente"})
            with urllib.request.urlopen(rq, timeout=15) as r2:
                dados = r2.read(3000000)
            with open(os.path.join(OFF_DIR, nome), "wb") as f:
                f.write(dados)
        except Exception as e:
            log("offline recurso", absu, e)
            return m.group(0)
        return m.group(1) + "/cache/" + nome + m.group(3)

    html = re.sub(r'(<script[^>]*\ssrc=["\'])([^"\']+)(["\'])', troca, html, flags=re.I)
    html = re.sub(r'(<link[^>]*\shref=["\'])([^"\']+)(["\'])', troca, html, flags=re.I)
    tmp = os.path.join(OFF_DIR, "recibo.html.tmp")
    with open(tmp, "w") as f:
        f.write(html)
    os.replace(tmp, os.path.join(OFF_DIR, "recibo.html"))


# aviso PROVISÓRIO posto na página de impressão guardada da TFleet (antes do print automático de 1 s)
OFF_AVISO_JS = r"""<script>document.addEventListener("DOMContentLoaded",function(){try{
var v=JSON.parse(localStorage.getItem("voucherData")||"{}");if(!v.provisorio)return;
var h=document.querySelector(".receipt-header")||document.querySelector(".receipt");if(!h)return;
var d=document.createElement("div");d.setAttribute("style","border:4px dashed #000;margin:8px 0;padding:6px;text-align:center;color:#000;font-family:Arial,sans-serif");
d.innerHTML='<div style="font-size:28px;font-weight:900">PROVISÓRIO</div><div style="font-size:13px;font-weight:700">Emitido sem internet. Será registrado no sistema quando a conexão voltar.</div>';
if(h.classList.contains("receipt-header"))h.parentNode.insertBefore(d,h.nextSibling);else h.insertBefore(d,h.firstChild);
var l=document.querySelector(".label-code");if(l)l.textContent="Código provisório";
}catch(e){}});</script>"""


def off_recibo():
    try:
        html = open(os.path.join(OFF_DIR, "recibo.html")).read()
    except Exception:
        return OFF_RECIBO_HTML
    i = html.lower().find("<head>")
    return html[:i + 6] + OFF_AVISO_JS + html[i + 6:] if i >= 0 else OFF_AVISO_JS + html


def off_qr_svg(texto):
    try:
        import qrcode, qrcode.image.svg
        img = qrcode.make(texto, image_factory=qrcode.image.svg.SvgPathImage, box_size=10, border=2)
        import io
        b = io.BytesIO()
        img.save(b)
        return b.getvalue()
    except Exception as e:
        log("qr:", e)
        return None


class OffHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def enviar(self, cod, corpo, tipo="application/json; charset=utf-8"):
        b = corpo if isinstance(corpo, bytes) else (corpo if isinstance(corpo, str) else json.dumps(corpo)).encode()
        self.send_response(cod)
        self.send_header("Content-Type", tipo)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        p = u.path.lower().rstrip("/")
        if p in ("", "/totem", "/totem/voucher"):
            return self.enviar(200, OFF_FORM_HTML, "text/html; charset=utf-8")
        if p == "/totem/imprimirvoucher":
            return self.enviar(200, off_recibo(), "text/html; charset=utf-8")
        if p.startswith("/cache/"):
            nome = os.path.basename(u.path)
            if not re.match(r"^[0-9a-f]{16}\.[a-z0-9]{2,5}$", nome):
                return self.enviar(404, {"erro": "não achei"})
            try:
                dados = open(os.path.join(OFF_DIR, nome), "rb").read()
            except Exception:
                return self.enviar(404, {"erro": "não achei"})
            tipos = {".js": "application/javascript", ".css": "text/css", ".png": "image/png", ".svg": "image/svg+xml",
                     ".woff": "font/woff", ".woff2": "font/woff2"}
            return self.enviar(200, dados, tipos.get(os.path.splitext(nome)[1], "application/octet-stream"))
        if p == "/api/qr":
            svg = off_qr_svg(urllib.parse.parse_qs(u.query).get("t", [""])[0][:60])
            return self.enviar(200, svg, "image/svg+xml") if svg else self.enviar(404, {"erro": "sem qr"})
        if p == "/pausa":
            return self.enviar(200, PAUSA_HTML, "text/html; charset=utf-8")
        if p == "/api/listas":
            return self.enviar(200, off_ler()["listas"])
        if p == "/api/pessoa":
            cpf = "".join(c for c in urllib.parse.parse_qs(u.query).get("cpf", [""])[0] if c.isdigit())
            return self.enviar(200, {"nome": off_ler()["pessoas"].get(cpf)})
        if p == "/api/status":
            return self.enviar(200, {"online": OFF["online"]})
        self.enviar(404, {"erro": "não achei"})

    def do_POST(self):
        if urllib.parse.urlsplit(self.path).path.lower() != "/api/voucher":
            return self.enviar(404, {"erro": "não achei"})
        try:
            n = min(int(self.headers.get("Content-Length") or 0), 20000)
            v = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return self.enviar(400, {"success": False, "mensagem": "Dados inválidos."})
        self.enviar(200, off_novo_voucher(v))


# ---------------------------------------------------------------- proteção automática (temperatura, memória, CPU)
PROT = {"pausa": False, "quente": 0, "ram": 0, "cpu": 0, "ult_limpeza": 0, "cpu_ant": None}
PAUSA_HTML = """<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Totem em pausa</title>
<meta http-equiv="refresh" content="60"><style>body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
background:#0f172a;color:#e2e8f0;font-family:system-ui,Arial,sans-serif;text-align:center}b{display:block;font-size:44px;margin-bottom:16px}
span{font-size:24px;line-height:1.4}</style></head><body><div><b>Totem em pausa</b>
<span>O equipamento está esfriando para não estragar.<br>Volta sozinho em alguns minutos.<br><br>Se precisar do voucher agora, procure o responsável.</span></div></body></html>"""


def prot_cpu():
    v = [int(x) for x in ler("/proc/stat").splitlines()[0].split()[1:]]
    ocioso, total = v[3] + v[4], sum(v)
    pct, ant = None, PROT["cpu_ant"]
    if ant and total > ant[1]:
        pct = round(100 * (1 - (ocioso - ant[0]) / (total - ant[1])), 1)
    PROT["cpu_ant"] = (ocioso, total)
    return pct


def prot_limpar(motivo):
    """Limpa o cache do navegador e da memória e reinicia o navegador do quiosque (ele abre de novo sozinho)."""
    PROT["ult_limpeza"] = time.time()
    p = ABAS.get(PRINCIPAL["id"])
    if p:
        try:
            p.cmd("Network.clearBrowserCache", {})
        except Exception:
            pass
    sh(["sync"])
    try:
        open("/proc/sys/vm/drop_caches", "w").write("1")
    except Exception:
        pass
    sh(["pkill", "-u", CFG.get("usuario", "quiosque"), "-f", "chrome"])
    evento("protecao", detalhe=motivo + ": limpou o cache e reiniciou o navegador do totem")


def laco_protecao():
    """A cada 1 min: temperatura alta -> tela de pausa até esfriar; memória ou CPU presas no alto -> limpa e reinicia o navegador."""
    time.sleep(90)
    prot_cpu()
    while True:
        time.sleep(60)
        try:
            if modo_atual() != "quiosque":
                continue
            t = temperatura()
            mem = {}
            for l in ler("/proc/meminfo").splitlines():
                k, v = l.split(":", 1)
                mem[k] = int(v.split()[0])
            ram = round(100 * (mem.get("MemTotal", 0) - mem.get("MemAvailable", 0)) / max(1, mem.get("MemTotal", 1)))
            cpu = prot_cpu()
            t_pausa, t_volta = float(CFG.get("temp_pausa", 85)), float(CFG.get("temp_volta", 70))
            PROT["quente"] = PROT["quente"] + 1 if (t is not None and t >= t_pausa) else 0
            p = ABAS.get(PRINCIPAL["id"])
            if not PROT["pausa"] and PROT["quente"] >= 2:
                PROT["pausa"] = True
                evento("protecao", detalhe="Temperatura alta (%.0f °C por 2 min): totem em PAUSA para esfriar" % t)
                if p:
                    p.navegar(url_inicio())
            elif PROT["pausa"]:
                if t is None or t <= t_volta:
                    PROT["pausa"] = False
                    evento("protecao", detalhe="Temperatura voltou ao normal (%s °C): totem liberado" % ("?" if t is None else "%.0f" % t))
                    if p:
                        p.navegar(url_inicio())
                else:
                    u = off_url_aba() or ""
                    if p and "/pausa" not in u:
                        p.navegar(url_inicio())
            PROT["ram"] = PROT["ram"] + 1 if ram >= int(CFG.get("ram_max", 90)) else 0
            PROT["cpu"] = PROT["cpu"] + 1 if (cpu is not None and cpu >= int(CFG.get("cpu_max", 95))) else 0
            if (PROT["ram"] >= 3 or PROT["cpu"] >= 5) and time.time() - PROT["ult_limpeza"] > 1800 and not IMPRESSAO.job:
                motivo = ("Memória alta (%d%% por 3 min)" % ram) if PROT["ram"] >= 3 else ("CPU alta (%.0f%% por 5 min)" % cpu)
                PROT["ram"] = PROT["cpu"] = 0
                prot_limpar(motivo)
        except Exception as e:
            log("proteção:", e)


def servidor_offline():
    try:
        s = http.server.ThreadingHTTPServer(("127.0.0.1", OFF_PORTA), OffHandler)
        s.serve_forever()
    except Exception as e:
        log("servidor offline:", e)


OFF_FORM_HTML = r"""<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Voucher provisório</title><style>
body{margin:0;background:#eef2f7;font-family:system-ui,Arial,sans-serif;color:#0f172a}
.top{background:#b45309;color:#fff;text-align:center;padding:18px 12px}.top b{display:block;font-size:30px}.top span{font-size:18px}
form{max-width:760px;margin:22px auto;background:#fff;border-radius:18px;padding:24px;box-shadow:0 6px 24px rgba(0,0,0,.08)}
label{display:block;font-weight:700;font-size:20px;margin:16px 0 6px}
input,select{width:100%;box-sizing:border-box;font-size:24px;padding:12px;border:2px solid #cbd5e1;border-radius:12px;background:#fff;min-height:58px}
input[readonly]{background:#f1f5f9}
button{width:100%;margin-top:24px;padding:20px;font:800 26px system-ui;border:0;border-radius:14px;background:#2563eb;color:#fff}
.nota{color:#475569;font-size:16px;margin-top:6px}.erro{color:#b91c1c;font-weight:700;font-size:20px;margin-top:14px;min-height:24px}
</style></head><body>
<div class="top"><b>SEM INTERNET</b><span>O voucher sai como PROVISÓRIO e é registrado no sistema quando a internet voltar.</span></div>
<form id="form" autocomplete="off">
<label for="cpf">CPF</label><input id="cpf" name="cpf" inputmode="numeric" maxlength="14" required>
<label for="nome">Nome</label><input id="nome" name="nome" required><div class="nota" id="nomeNota"></div>
<label for="empresa">Empresa</label><select id="empresa" name="empresa" required><option value="">Selecione</option></select>
<label for="gerencia">Gerência</label><select id="gerencia" name="gerencia"><option value="">Selecione</option></select>
<label for="email">E-mail (opcional)</label><input id="email" name="email" type="email">
<label for="data">Data da viagem</label><input id="data" name="data" type="date" required>
<label for="destino">Destino</label><select id="destino" name="destino" required><option value="">Selecione</option></select>
<label for="horario">Horário</label><select id="horario" name="horario" required><option value="">Selecione</option></select>
<div class="erro" id="erro"></div>
<button type="submit">GERAR VOUCHER PROVISÓRIO</button>
</form>
<script>
var L = {};
function $(i){ return document.getElementById(i); }
function opcoes(sel, lista){
  sel.innerHTML = '<option value="">Selecione</option>';
  (lista || []).forEach(function(t){ var o = document.createElement("option"); o.value = t; o.textContent = t; sel.appendChild(o); });
}
fetch("/api/listas").then(function(r){ return r.json(); }).then(function(d){
  L = d || {};
  opcoes($("empresa"), L.empresas); opcoes($("gerencia"), L.gerencias); opcoes($("destino"), L.linhas);
  if (!L.linhas || !L.linhas.length) $("erro").textContent = "O totem ainda não guardou as rotas. Aguarde a internet voltar.";
  if (!L.gerencias || !L.gerencias.length) $("gerencia").parentNode.removeChild($("gerencia")), document.querySelector('label[for=gerencia]').remove();
});
$("destino").addEventListener("change", function(){ opcoes($("horario"), (L.horarios || {})[$("destino").value]); });
$("cpf").addEventListener("input", function(){
  var d = this.value.replace(/\D/g, "").slice(0, 11), m = d;
  if (d.length > 9) m = d.slice(0,3)+"."+d.slice(3,6)+"."+d.slice(6,9)+"-"+d.slice(9);
  else if (d.length > 6) m = d.slice(0,3)+"."+d.slice(3,6)+"."+d.slice(6);
  else if (d.length > 3) m = d.slice(0,3)+"."+d.slice(3);
  if (m !== this.value) this.value = m;
  if (d.length === 11) fetch("/api/pessoa?cpf=" + d).then(function(r){ return r.json(); }).then(function(p){
    if (p && p.nome) { $("nome").value = p.nome; $("nomeNota").textContent = "Nome encontrado nos vouchers anteriores deste totem."; }
    else $("nomeNota").textContent = "CPF não visto antes neste totem: digite o nome completo.";
  });
});
$("form").addEventListener("submit", function(e){
  e.preventDefault();
  $("erro").textContent = "";
  var v = {}; ["cpf","nome","empresa","gerencia","email","data","destino","horario"].forEach(function(k){ v[k] = $(k) ? $(k).value : ""; });
  fetch("/api/voucher", {method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify(v)})
    .then(function(r){ return r.json(); }).then(function(r){
      if (!r.success) { $("erro").textContent = r.mensagem || "Não foi possível gerar o voucher."; return; }
      v.codigo = r.data; v.timestamp = new Date().toLocaleString("pt-BR"); v.provisorio = true;
      localStorage.setItem("voucherData", JSON.stringify(v));
      window.open("imprimirVoucher", "_blank");
    }).catch(function(){ $("erro").textContent = "Erro no totem. Tente de novo."; });
});
setInterval(function(){ fetch("/api/status").then(function(r){ return r.json(); }).then(function(s){
  if (s.online) document.querySelector(".top span").textContent = "A internet voltou. A tela normal abre em instantes.";
}).catch(function(){}); }, 5000);
</script></body></html>"""

OFF_RECIBO_HTML = r"""<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Voucher provisório</title><style>
@page{margin:0}body{margin:0;background:#fff;color:#000;font-family:Arial,sans-serif}
.receipt{width:300px;margin:0 auto;padding:8px 4px}.center{text-align:center}
.receipt-header h2{margin:0;font-size:22px}.receipt-header p{margin:2px 0 0;font-size:14px}
.prov{border:4px dashed #000;margin:8px 0;padding:6px;text-align:center}.prov b{display:block;font-size:28px;font-weight:900}
.prov span{font-size:13px;font-weight:700}
hr{border:0;border-top:2px solid #000;margin:8px 0}.lab{font-size:12px}.cod{font-size:30px;font-weight:900;letter-spacing:2px}
.highlight{border:2px solid #000;padding:6px;margin:8px 0;text-align:center}.dest{font-size:22px;font-weight:900}.hor{font-size:26px;font-weight:900}
.l{display:flex;justify-content:space-between;font-size:14px;margin:3px 0}.l b{text-align:right;max-width:190px}
.rod{font-size:11px;text-align:center;margin-top:8px}
</style></head><body><div class="receipt">
<div class="receipt-header center"><h2>SISTEMA TOTEM</h2><p>Voucher de Viagem</p></div>
<div class="prov"><b>PROVISÓRIO</b><span>Emitido sem internet. Será registrado no sistema quando a conexão voltar.</span></div>
<hr><div class="center"><div class="lab">Código provisório</div><div class="cod" id="cod">-</div><img id="qr" alt="" style="width:170px;height:170px;margin-top:4px"></div>
<div class="highlight"><div class="dest" id="dest">-</div><div class="hor" id="hor">-</div><div id="dat">-</div></div>
<div class="l"><span>Nome</span><b id="nome">-</b></div>
<div class="l"><span>CPF</span><b id="cpf">-</b></div>
<div class="l"><span>Empresa</span><b id="emp">-</b></div>
<div class="l"><span>Emissão</span><b id="ts">-</b></div>
<div class="rod">Apresente este comprovante no embarque.</div>
</div><script>
document.addEventListener("DOMContentLoaded", function(){
  var v = {}; try { v = JSON.parse(localStorage.getItem("voucherData") || "{}") || {}; } catch(e) {}
  function p(i, t){ document.getElementById(i).textContent = t || "-"; }
  var d = (v.data || "").split("-");
  p("cod", v.codigo); if (v.codigo) document.getElementById("qr").src = "/api/qr?t=" + encodeURIComponent(v.codigo); p("dest", v.destino); p("hor", v.horario); p("dat", d.length === 3 ? d[2] + "/" + d[1] + "/" + d[0] : v.data);
  p("nome", v.nome); p("cpf", (v.cpf || "").replace(/^(\d{3})\.\d{3}\.\d{3}/, "$1.***.***")); p("emp", v.empresa); p("ts", v.timestamp);
  setTimeout(function(){ window.print(); }, 1000);
});
</script></body></html>"""


def fechar_aba(i):
    try:
        urllib.request.urlopen("http://127.0.0.1:%d/json/close/%s" % (CFG["cdp_porta"], i), timeout=3).read()
    except Exception:
        pass


ABAS = {}
EXTRAS = {}              # id da aba extra -> quando apareceu
PRINCIPAL = {"id": None}  # aba do quiosque (onde aparecem as perguntas)


POLITICA = "/etc/opt/chrome/policies/managed/totem-quiosque.json"


def laco_navegador():
    base = "http://127.0.0.1:%d" % CFG["cdp_porta"]
    sem_cdp = 0
    while True:
        try:
            with urllib.request.urlopen(base + "/json/list", timeout=3) as r:
                alvos = json.load(r)
            sem_cdp = 0
            # só as abas do usuário: o Chrome também lista páginas internas (chrome://omnibox-popup.top-chrome,
            # chrome-untrusted://...) como "page"; mexer nelas fechava a janela do quiosque e ela ficava piscando.
            paginas = [a for a in alvos if a.get("type") == "page" and pagina_usuario(a.get("url", ""))]
            # atalho do teclado abriu outra aba (Ctrl+T/Ctrl+N): fecha as extras e deixa a primeira do quiosque
            agora = time.time()
            if len(paginas) > 1:
                ids = [p["id"] for p in paginas]
                manter = next((i for i in list(ABAS) if i in ids), None)
                if manter is None:   # nenhuma vigiada ainda: fica a que está no site do totem
                    manter = next((p["id"] for p in paginas if host_permitido(p.get("url", "")) and p.get("url", "").startswith("http")), ids[-1])
                PRINCIPAL["id"] = manter
                fica = []
                for a in paginas:
                    if a["id"] == manter:
                        fica.append(a); continue
                    visto = EXTRAS.setdefault(a["id"], agora)
                    # janela aberta pelo próprio site (voucher para imprimir): deixa viver até 2 min
                    if host_permitido(a.get("url", "")) and agora - visto < 120:
                        fica.append(a); continue
                    evento("aba_fechada", a.get("url"), "aba extra (fora do site ou aberta há mais de 2 min)")
                    EXTRAS.pop(a["id"], None)
                    try:
                        urllib.request.urlopen(base + "/json/close/" + a["id"], timeout=3).read()
                    except Exception:
                        pass
                paginas = fica
            elif paginas:
                PRINCIPAL["id"] = paginas[0]["id"]
            for a in paginas:
                if a["id"] not in ABAS and a.get("webSocketDebuggerUrl"):
                    ABAS[a["id"]] = Aba(a, ABAS)
                    ABAS[a["id"]].start()
        except Exception as e:
            if sem_cdp in (0, 30):
                log("navegador:", repr(e))
            # navegador do quiosque aberto mas sem a porta local (política travou a depuração): tira a trava de DevTools
            if modo_atual() == "quiosque":
                sem_cdp += 1
                if sem_cdp == 20 and os.path.exists(POLITICA):
                    try:
                        pol = json.load(open(POLITICA))
                        if pol.pop("DeveloperToolsAvailability", None) is not None:
                            json.dump(pol, open(POLITICA, "w"), indent=2)
                            evento("politica_ajustada", detalhe="sem porta local com DevTools bloqueado; liberado para o agente voltar")
                            sh(["pkill", "-u", CFG.get("usuario", "quiosque"), "-f", "chrome"])
                    except Exception as e:
                        log("politica:", e)
        time.sleep(2)


def navegador_ativo():
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/json/version" % CFG["cdp_porta"], timeout=2) as r:
            return json.load(r).get("Browser")
    except Exception:
        return None


# ---------------------------------------------------------------- hardware
def ler(arq, padrao=""):
    try:
        with open(arq) as f:
            return f.read().strip()
    except Exception:
        return padrao


def cpu_pct():
    global CPU_ANT
    v = [int(x) for x in ler("/proc/stat").splitlines()[0].split()[1:]]
    ocioso, total = v[3] + v[4], sum(v)
    pct = None
    if CPU_ANT:
        dt = total - CPU_ANT[1]
        pct = round(100 * (1 - (ocioso - CPU_ANT[0]) / dt), 1) if dt > 0 else None
    CPU_ANT = (ocioso, total)
    return pct


def temperatura():
    temps = []
    for z in sorted(os.listdir("/sys/class/thermal")) if os.path.isdir("/sys/class/thermal") else []:
        t = ler("/sys/class/thermal/%s/temp" % z)
        if t.lstrip("-").isdigit() and int(t) > 0:
            temps.append(int(t) / 1000)
    hw = "/sys/class/hwmon"
    for h in os.listdir(hw) if os.path.isdir(hw) else []:
        for f in os.listdir(os.path.join(hw, h)):
            if f.startswith("temp") and f.endswith("_input"):
                t = ler(os.path.join(hw, h, f))
                if t.isdigit() and int(t) > 0:
                    temps.append(int(t) / 1000)
    temps = [t for t in temps if 5 < t < 130]
    return round(max(temps), 1) if temps else None


def rede():
    r = {}
    for l in ler("/proc/net/route").splitlines()[1:]:
        c = l.split()
        if len(c) > 2 and c[1] == "00000000":
            r["interface"] = c[0]
            break
    i = r.get("interface")
    if i:
        r["tipo"] = "wifi" if os.path.isdir("/sys/class/net/%s/wireless" % i) else "cabo"
        r["ip"] = (sh(["ip", "-4", "-o", "addr", "show", "dev", i]).split("inet ")[1:] or [""])[0].split("/")[0] or None
        r["mac"] = ler("/sys/class/net/%s/address" % i) or None
        r["rx_mb"] = round(int(ler("/sys/class/net/%s/statistics/rx_bytes" % i, "0")) / 1e6, 1)
        r["tx_mb"] = round(int(ler("/sys/class/net/%s/statistics/tx_bytes" % i, "0")) / 1e6, 1)
        if r["tipo"] == "wifi":
            for l in sh(["nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL", "dev", "wifi", "list", "--rescan", "no"]).splitlines():
                if l.startswith("yes:") or l.startswith("sim:"):
                    p = l.rsplit(":", 1)
                    r["ssid"] = p[0].split(":", 1)[1]
                    r["sinal_pct"] = int(p[1]) if p[1].isdigit() else None
                    break
    else:
        r["tipo"] = "sem_rede"
    return r



# ---------------------------------------------------------------- impressora (CUPS)
IMP_ANT = {}


def sh_c(cmd):
    """Roda em inglês para o texto do CUPS não depender do idioma do Ubuntu."""
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10,
                              env=dict(os.environ, LC_ALL="C", LANG="C")).stdout
    except Exception:
        return ""


def contar_impressoes():
    """Soma os trabalhos do page_log do CUPS num contador que não zera quando o log gira."""
    try:
        st = json.load(open(IMP_ARQ))
    except Exception:
        st = {"jobs": 0, "paginas": 0, "vistos": [], "desde": agora_iso(), "por_dia": {}}
    vistos = set(st.get("vistos", []))
    for arq in ("/var/log/cups/page_log.1", "/var/log/cups/page_log"):
        for l in ler(arq).splitlines():
            c = l.split()
            # formato padrão: fila usuario job [data hora] total qtd ...
            if len(c) < 6 or "total" not in c:
                continue
            i = c.index("total")
            chave = c[0] + ":" + c[2]
            if chave in vistos:
                continue
            vistos.add(chave)
            n = int(c[i + 1]) if i + 1 < len(c) and c[i + 1].isdigit() else 1
            st["jobs"] += 1
            st["paginas"] += n
            dia = time.strftime("%Y-%m-%d")
            st["por_dia"][dia] = st["por_dia"].get(dia, 0) + 1
            st["ultimo"] = agora_iso()
    # trabalhos concluídos que o CUPS guarda no histórico (o page_log nem sempre tem a linha "total")
    for l in sh_c(["lpstat", "-W", "completed", "-o"]).splitlines():
        m = l.split()[0] if l.split() else ""
        if "-" not in m or not m.rsplit("-", 1)[1].isdigit():
            continue
        fila, num = m.rsplit("-", 1)
        chave = fila + ":" + num
        if chave in vistos:
            continue
        vistos.add(chave)
        if not st.get("hist_ok"):   # 1ª vez: o que já estava no histórico entra no total, mas não no "hoje"
            st["jobs"] += 1
            st["paginas"] += 1
            continue
        st["jobs"] += 1
        st["paginas"] += 1
        dia = time.strftime("%Y-%m-%d")
        st["por_dia"][dia] = st["por_dia"].get(dia, 0) + 1
        st["ultimo"] = agora_iso()
    st["hist_ok"] = True
    st["vistos"] = sorted(vistos, key=lambda k: int(k.rsplit(":", 1)[1]) if k.rsplit(":", 1)[-1].isdigit() else 0)[-2000:]
    st["por_dia"] = dict(sorted(st["por_dia"].items())[-40:])
    try:
        json.dump(st, open(IMP_ARQ, "w"))
    except Exception:
        pass
    return st


def impressora():
    if not shutil.which("lpstat"):
        return {"cups": False}
    r = {"cups": True}
    d = sh_c(["lpstat", "-d"])
    r["padrao"] = d.split(":", 1)[1].strip() if ":" in d and "no system default" not in d else None
    disp = {}
    for l in sh_c(["lpstat", "-v"]).splitlines():
        if l.startswith("device for ") and ":" in l:
            n, u = l[len("device for "):].split(":", 1)
            disp[n.strip()] = u.strip()
    filas = []
    for l in sh_c(["lpstat", "-p"]).splitlines():
        if not l.startswith("printer "):
            continue
        nome = l.split()[1]
        det = sh_c(["lpstat", "-l", "-p", nome])
        estado = "parada" if " disabled" in l else "imprimindo" if " now printing" in l else "pronta"
        alertas = ""
        for x in det.splitlines():
            x = x.strip()
            if x.startswith("Alerts:"):
                alertas = x[len("Alerts:"):].strip()
        filas.append({"nome": nome, "estado": estado, "alertas": alertas, "dispositivo": disp.get(nome),
                      "fila": len([j for j in sh_c(["lpstat", "-o", nome]).splitlines() if j.strip()])})
    r["filas"] = filas
    r["usb"] = [l.split(" ", 5)[-1] for l in sh(["lsusb"]).splitlines()
                if " 0dd4:" in l or "custom" in l.lower() or "printer" in l.lower() or "print" in l.lower()]
    st = contar_impressoes()
    r["diag"] = ler("/var/lib/totem/impressora-diag.txt")[:1500] or None
    r["impressoes_total"] = st["jobs"]
    r["paginas_total"] = st["paginas"]
    r["impressoes_hoje"] = st["por_dia"].get(time.strftime("%Y-%m-%d"), 0)
    r["ultima_impressao"] = st.get("ultimo")
    r["contando_desde"] = st.get("desde")
    # avisa mudanças (sem papel, offline, parada…)
    for f in filas:
        k = f["nome"]
        sit = (f["estado"], f["alertas"])
        if k in IMP_ANT and IMP_ANT[k] != sit:
            evento("impressora", detalhe="%s: %s%s" % (k, f["estado"], (" · " + f["alertas"]) if f["alertas"] else ""))
        IMP_ANT[k] = sit
    return r


def coletar():
    mem = {}
    for l in ler("/proc/meminfo").splitlines():
        k, v = l.split(":", 1)
        mem[k] = int(v.split()[0])
    d = shutil.disk_usage("/")
    so = dict(l.split("=", 1) for l in ler("/etc/os-release").splitlines() if "=" in l)
    rd = rede()
    return {
        "versao_agente": VERSAO,
        "hostname": socket.gethostname(),
        "so": so.get("PRETTY_NAME", "").strip('"'),
        "kernel": os.uname().release,
        "cpu_modelo": next((l.split(":", 1)[1].strip() for l in ler("/proc/cpuinfo").splitlines() if l.startswith("model name")), None),
        "cpu_pct": cpu_pct(),
        "carga_1min": round(os.getloadavg()[0], 2),
        "ram_total_mb": mem.get("MemTotal", 0) // 1024,
        "ram_usada_mb": (mem.get("MemTotal", 0) - mem.get("MemAvailable", 0)) // 1024,
        "disco_total_gb": round(d.total / 1e9, 1),
        "disco_usado_gb": round(d.used / 1e9, 1),
        "temp_c": temperatura(),
        "uptime_min": int(float(ler("/proc/uptime", "0 0").split()[0]) // 60),
        "rede": rd,
        "modo": modo_atual(),
        "navegador": navegador_ativo(),
        "url_atual": URL_ATUAL.get("url"),
        "titulo_atual": URL_ATUAL.get("titulo"),
        "url_inicial": CFG.get("url"),
        "tela": ler("/tmp/xrandr-%s.txt" % CFG.get("usuario", "quiosque"))[:800] or None,
        "sessao_log": "\n".join(ler("/home/%s/sessao-quiosque.log" % CFG.get("usuario", "quiosque")).splitlines()[-15:]) or None,
        "impressora": impressora(),
        "acesso": acesso_remoto(rd.get("ip")),
        "offline": off_resumo(),
    }


def acesso_remoto(ip):
    """Link do noVNC do totem (rede local). A senha só aparece na Central para quem tem permissão de editar."""
    ativo = subprocess.run(["systemctl", "is-active", "--quiet", "totem-novnc.service"]).returncode == 0
    r = {"ativo": ativo, "tela": os.path.exists("/run/user/%s/totem-tela" % uid_quiosque())}
    if ativo and ip:
        r["url"] = "http://%s:6080/vnc.html?autoconnect=1&resize=scale&reconnect=1" % ip
    if CFG.get("vnc_senha"):
        r["senha"] = CFG["vnc_senha"]
    r["internet"] = tunel_estado()
    return r


TUNEL = {"ate": 0}


def tunel_estado():
    """Túnel Cloudflare (acesso de qualquer rede): ligado?, link https e até quando."""
    if not shutil.which("cloudflared"):
        return {"instalado": False}
    ativo = subprocess.run(["systemctl", "is-active", "--quiet", "totem-tunel.service"]).returncode == 0
    r = {"instalado": True, "ativo": ativo}
    if ativo:
        log = subprocess.run(["journalctl", "-u", "totem-tunel.service", "-n", "200", "--no-pager", "-o", "cat"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode(errors="replace")
        achou = re.findall(r"https://[a-z0-9-]+\.trycloudflare\.com", log)
        if achou:
            r["url"] = achou[-1] + "/vnc.html?autoconnect=1&resize=scale&reconnect=1"
        if TUNEL["ate"]:
            r["ate"] = time.strftime("%H:%M", time.localtime(TUNEL["ate"]))
    return r


def tunel(ligar, motivo):
    if ligar:
        TUNEL["ate"] = time.time() + 2 * 3600
        sh(["systemctl", "restart", "totem-tunel.service"])
        evento("comando", detalhe="acesso pela internet LIGADO por 2 h (" + motivo + ")")
    else:
        TUNEL["ate"] = 0
        sh(["systemctl", "stop", "totem-tunel.service"])
        evento("comando", detalhe="acesso pela internet desligado (" + motivo + ")")


def laco_tunel():
    """Desliga o túnel quando passam as 2 h (ou se o agente reiniciou com ele ligado)."""
    while True:
        try:
            ativo = subprocess.run(["systemctl", "is-active", "--quiet", "totem-tunel.service"]).returncode == 0
            if ativo and (not TUNEL["ate"] or time.time() > TUNEL["ate"]):
                tunel(False, "passou o tempo")
        except Exception:
            pass
        time.sleep(60)


def uid_quiosque():
    try:
        import pwd
        return pwd.getpwnam(CFG.get("usuario", "quiosque")).pw_uid
    except Exception:
        return "x"


# ---------------------------------------------------------------- Supabase
def rpc(nome, corpo):
    req = urllib.request.Request(CFG["supabase_url"].rstrip("/") + "/rest/v1/rpc/" + nome,
                                 data=json.dumps(corpo).encode(), method="POST",
                                 headers={"apikey": CFG["supabase_key"], "Authorization": "Bearer " + CFG["supabase_key"],
                                          "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read() or b"null")


def aplicar_cfg(cfg):
    mudou = False
    for k in ("url", "teclado", "pin_sha256", "hosts_extra", "intervalo_s", "volta_login_min", "bloquear_outros"):
        if k in cfg and cfg[k] is not None and cfg[k] != "" and cfg[k] != CFG.get(k):
            CFG[k] = cfg[k]
            mudou = True
            if k == "teclado":   # o teclado é injetado ao abrir o navegador: reabre
                evento("teclado", detalhe="ligado" if cfg[k] else "desligado")
                sh(["pkill", "-u", CFG.get("usuario", "quiosque"), "-f", "chrome"])
            if k == "url":
                evento("url_inicial", cfg[k], "alterada pela Central")
                for a in list(ABAS.values()):
                    a.navegar(cfg[k])
    if mudou:
        salvar_cfg()


def executar(c):
    acao = c.get("acao")
    evento("comando", detalhe="%s (pedido por %s)" % (acao, c.get("por") or "Central"))
    if acao == "recarregar":
        for a in list(ABAS.values()):
            a.navegar(url_inicio())
    elif acao == "sair_quiosque":
        sair_quiosque("comando da Central")
    elif acao == "voltar_quiosque":
        threading.Timer(3, voltar_quiosque, args=("comando da Central",)).start()
    elif acao == "reiniciar":
        threading.Timer(3, lambda: sh(["systemctl", "reboot"])).start()
    elif acao == "atualizar":
        atualizar("comando da Central")
    elif acao == "teste_impressao":
        teste_impressao()
    elif acao == "remoto_ligar":
        tunel(True, "pedido por %s" % (c.get("por") or "Central"))
    elif acao == "remoto_desligar":
        tunel(False, "pedido por %s" % (c.get("por") or "Central"))
    elif acao == "teste_van":
        open(TESTE_VAN_ARQ, "w").write(time.strftime("%Y-%m-%d %H:%M:%S"))
        evento("comando", detalhe="próximo voucher vai sair como EXTRA (teste da van lotada)")


def teste_impressao():
    """Imprime uma etiqueta de teste na impressora padrão (régua de largura + data/hora)."""
    txt = ("TESTE DA IMPRESSORA DO TOTEM\n%s\n%s\n\n|<------- LARGURA ------->|\n"
           "123456789012345678901234567\n\nSe as bordas | aparecem\ninteiras, o papel esta ok.\n") % (
        CFG.get("nome") or socket.gethostname(), time.strftime("%d/%m/%Y %H:%M:%S"))
    r = subprocess.run(["lp", "-t", "Teste do totem"], input=txt.encode(), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=30)
    saida = r.stdout.decode(errors="replace").strip()
    for w in saida.split():
        if "-" in w and w.rsplit("-", 1)[1].isdigit():
            IMPRESSAO.ignorar.add(w)
    evento("impressora", detalhe="teste de impressão: " + saida[:200])


BASE_ATUALIZA = "https://gestao-integrada.github.io/totem/"


def atualizar(motivo):
    """Baixa o instalador publicado e roda fora deste serviço (ele reinicia o agente); depois reabre a tela."""
    url = CFG.get("atualizar_url", BASE_ATUALIZA + "instalar.sh")
    evento("atualizando", detalhe=motivo)
    cmd = ("curl -fsSL %s -o /var/lib/totem/instalar.sh && bash /var/lib/totem/instalar.sh "
           "> /var/lib/totem/atualizar.log 2>&1 && { [ -e /run/totem-saida ] || systemctl restart gdm3; }") % shlex.quote(url)
    sh(["systemd-run", "--unit", "totem-atualizar-%d" % int(time.time()), "--collect", "/bin/bash", "-c", cmd])


def laco_atualizacao():
    """Ao ligar e a cada 6 h: se a versão publicada for diferente desta, atualiza sozinho (no máximo 1 vez a cada 2 h)."""
    time.sleep(45)   # deixa a rede subir
    while True:
        try:
            with urllib.request.urlopen(BASE_ATUALIZA + "versao.txt?t=%d" % int(time.time()), timeout=20) as r:
                nova = r.read().decode().strip()
            ult = float(ler("/var/lib/totem/ultima_atualizacao", "0") or 0)
            if os.path.exists(TRAVA_SAIDA):
                pass   # técnico no modo normal: não atualiza agora (a atualização reabriria o quiosque)
            elif nova and nova != VERSAO and len(nova) < 20 and time.time() - ult > 600:
                with open("/var/lib/totem/ultima_atualizacao", "w") as f:
                    f.write(str(time.time()))
                atualizar("versão nova publicada: %s (esta é %s)" % (nova, VERSAO))
        except Exception as e:
            log("checar atualização:", e)
        time.sleep(600 if os.path.exists(TRAVA_SAIDA) else 3600)


def laco_envio():
    global LOGIN_DESDE
    cmd_feito = ler(CMD_ARQ) or None
    try:
        with open(FILA_ARQ) as f:
            EVENTOS[:0] = json.load(f)
    except Exception:
        pass
    while True:
        try:
            dados = coletar()
            # parado na tela de login (alguém saiu do quiosque e foi embora): volta sozinho
            if dados["modo"] in ("login", "sem_tela"):
                LOGIN_DESDE = LOGIN_DESDE or time.time()
                if CFG["volta_login_min"] and time.time() - LOGIN_DESDE > CFG["volta_login_min"] * 60:
                    LOGIN_DESDE = None
                    voltar_quiosque("%d min parado na tela de login" % CFG["volta_login_min"])
            else:
                LOGIN_DESDE = None
            with LOCK:
                lote = EVENTOS[:300]
            r = rpc("totem_enviar", {"p_id": CFG["totem_id"], "p_chave": CFG["chave"], "p_nome": CFG.get("nome"),
                                     "p_dados": dados, "p_eventos": lote, "p_cmd_feito": cmd_feito})
            with LOCK:
                del EVENTOS[:len(lote)]
            cmd_feito = None
            r = r or {}
            aplicar_cfg(r.get("cfg") or {})
            c = r.get("cmd")
            if c and c.get("id"):
                cmd_feito = c["id"]
                if c["id"] != ler(CMD_ARQ):
                    with open(CMD_ARQ, "w") as f:   # grava ANTES: reiniciar/atualizar não podem repetir em loop
                        f.write(c["id"])
                    try:   # avisa a Central que pegou o comando antes de executar
                        rpc("totem_enviar", {"p_id": CFG["totem_id"], "p_chave": CFG["chave"], "p_nome": CFG.get("nome"),
                                             "p_dados": dados, "p_eventos": [], "p_cmd_feito": c["id"]})
                    except Exception:
                        pass
                    executar(c)
        except Exception as e:
            log("envio falhou:", e)
        try:
            with LOCK:
                with open(FILA_ARQ, "w") as f:
                    json.dump(EVENTOS, f)
        except Exception:
            pass
        time.sleep(max(15, int(CFG.get("intervalo_s", 60))) if not cmd_feito else 5)


def main():
    carregar_cfg()
    salvar_cfg()
    os.makedirs(os.path.dirname(FILA_ARQ), exist_ok=True)
    evento("agente_iniciou", detalhe="versão %s" % VERSAO)
    threading.Thread(target=laco_navegador, daemon=True).start()
    threading.Thread(target=laco_tunel, daemon=True).start()
    if CFG.get("offline_voucher", True):
        threading.Thread(target=servidor_offline, daemon=True).start()
        threading.Thread(target=laco_offline, daemon=True).start()
    if CFG.get("protecao", True):
        threading.Thread(target=laco_protecao, daemon=True).start()
    if CFG.get("perguntar_impressao", True):
        threading.Thread(target=IMPRESSAO.laco, daemon=True).start()
    if CFG.get("auto_atualizar", True):
        threading.Thread(target=laco_atualizacao, daemon=True).start()
    laco_envio()


if __name__ == "__main__":
    main()
FIM_AGENTE_PY
cat > /opt/totem/sessao.sh <<'FIM_SESSAO_SH'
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
FIM_SESSAO_SH
cat > /opt/totem/autologin.sh <<'FIM_AUTOLOGIN_SH'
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
FIM_AUTOLOGIN_SH
cat > /opt/totem/voltar.sh <<'FIM_VOLTAR_SH'
#!/bin/bash
# Volta para o modo quiosque (fecha a sessão normal e entra direto no totem).
rm -f /run/totem-saida
/opt/totem/autologin.sh on
systemctl restart gdm3
FIM_VOLTAR_SH
cat > /opt/totem/escpos80.py <<'FIM_ESCPOS80_PY'
#!/usr/bin/python3
# Filtro CUPS do totem: PDF -> ESC/POS (impressora térmica de 80 mm, ICOD PT80KM / Custom / compatíveis).
# - Corta a sobra branca em volta do que o Chrome mandou (margens, folha maior que o papel)
#   e centraliza o conteúdo nos 72 mm úteis (576 pontos a 203 dpi). Nunca corta nada à direita.
# - Junta todas as páginas num papel só e corta uma vez no fim.
# Uso pelo CUPS: totem-escpos job user title copies options [arquivo]   (sem arquivo = lê do stdin)
# Teste manual:  python3 escpos80.py 1 u t 1 "" voucher.pdf > saida.bin
import os, re, subprocess, sys, tempfile

LARGURA = 576          # pontos úteis (72 mm a 203 dpi)
DPI_MAX = 203          # resolução real da cabeça térmica
LIMIAR = 150           # cinza < LIMIAR vira preto
FOLGA = 8              # pontos em branco mantidos em cima/embaixo de cada página


def log(nivel, msg):
    sys.stderr.write("%s: totem-escpos: %s\n" % (nivel, msg)); sys.stderr.flush()


def pgm(pdf, pagina, dpi, x=None, y=None, w=None, h=None):
    """Renderiza uma página em tons de cinza; devolve (largura, altura, bytes)."""
    cmd = ["pdftoppm", "-gray", "-r", "%.3f" % dpi, "-f", str(pagina), "-l", str(pagina), "-singlefile", "-aa", "yes"]
    if w:
        cmd += ["-x", str(x), "-y", str(y), "-W", str(w), "-H", str(h)]
    cmd += [pdf]
    out = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout
    m = re.match(rb"P5\s+(?:#.*\s+)*(\d+)\s+(\d+)\s+(\d+)\s", out)
    if not m:
        raise RuntimeError("pdftoppm não devolveu PGM")
    lw, lh = int(m.group(1)), int(m.group(2))
    return lw, lh, out[m.end():m.end() + lw * lh]


def caixa(w, h, px):
    """Retângulo com tinta (x0, y0, x1, y1) ou None se a página está em branco."""
    linhas = [i for i in range(h) if min(px[i * w:(i + 1) * w]) < LIMIAR]
    if not linhas:
        return None
    x0, x1 = w, 0
    for i in linhas:
        row = px[i * w:(i + 1) * w]
        e = next(j for j in range(w) if row[j] < LIMIAR)
        d = w - 1 - next(j for j in range(w) if row[w - 1 - j] < LIMIAR)
        x0, x1 = min(x0, e), max(x1, d)
    return x0, linhas[0], x1 + 1, linhas[-1] + 1


def paginas(pdf):
    try:
        info = subprocess.run(["pdfinfo", pdf], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode("latin-1")
        return int(re.search(r"^Pages:\s+(\d+)", info, re.M).group(1))
    except Exception:
        return 1


TAB = bytes(1 if v < LIMIAR else 0 for v in range(256))


def raster_pagina(pdf, n):
    """Devolve lista de linhas (bytes de 72 colunas) já centralizadas, ou [] se em branco."""
    R1 = 72.0
    w, h, px = pgm(pdf, n, R1)
    cx = caixa(w, h, px)
    if not cx:
        return []
    x0, y0, x1, y1 = cx
    larg_pol = (x1 - x0 + 2) / R1                       # largura do conteúdo em polegadas
    dpi = min(DPI_MAX, LARGURA / larg_pol)              # tamanho real se couber; senão encolhe até caber
    k = dpi / R1
    X, Y = max(0, int((x0 - 1) * k)), max(0, int((y0 - 1) * k))
    W = min(LARGURA, int((x1 - x0 + 2) * k) + 1)
    H = int((y1 - y0 + 2) * k) + 1
    w2, h2, px2 = pgm(pdf, n, dpi, X, Y, W, H)
    # aperta de novo na resolução final (a primeira passada é grosseira)
    cx2 = caixa(w2, h2, px2) or (0, 0, w2, h2)
    a, b, c, d = cx2
    largura = c - a
    esq = max(0, (LARGURA - largura) // 2)
    linhas = []
    for i in range(max(0, b - FOLGA), min(h2, d + FOLGA)):
        bits = px2[i * w2 + a:i * w2 + c].translate(TAB)
        row = bytearray(LARGURA // 8)
        for j, v in enumerate(bits):
            if v:
                p = esq + j
                if p < LARGURA:
                    row[p >> 3] |= 0x80 >> (p & 7)
        linhas.append(bytes(row))
    return linhas


def escpos(todas):
    out = bytearray(b"\x1b@")                           # ESC @ (reinicia)
    bl = LARGURA // 8
    for k in range(0, len(todas), 255):                 # blocos de até 255 linhas (GS v 0)
        bloco = todas[k:k + 255]
        n = len(bloco)
        out += b"\x1dv0\x00" + bytes([bl & 255, bl >> 8, n & 255, n >> 8]) + b"".join(bloco)
    out += b"\x1bd\x06"                                 # avança 6 linhas (texto passa da guilhotina)
    out += b"\x1dV\x00"                                 # GS V 0: corte (testado na ICOD PT80KM; GS V 66 não corta nela)
    return bytes(out)


def main():
    a = sys.argv
    if len(a) < 6:
        sys.stderr.write("uso: totem-escpos job user title copies options [arquivo]\n"); return 1
    copias = max(1, int(a[4]) if a[4].isdigit() else 1)
    tmp = None
    if len(a) > 6 and a[6]:
        pdf = a[6]
    else:
        fd, tmp = tempfile.mkstemp(suffix=".pdf"); os.close(fd)
        with open(tmp, "wb") as f:
            f.write(sys.stdin.buffer.read())
        pdf = tmp
    try:
        todas = []
        for n in range(1, paginas(pdf) + 1):
            todas += raster_pagina(pdf, n)
        if not todas:
            log("INFO", "trabalho em branco, nada impresso"); return 0
        dados = escpos(todas)
        for _ in range(copias):
            sys.stdout.buffer.write(dados)
        sys.stdout.flush()
        sys.stderr.write("PAGE: 1 %d\n" % copias)        # conta 1 etiqueta por cópia no page_log do CUPS
        log("INFO", "%d linhas (%.0f mm)" % (len(todas), len(todas) * 25.4 / DPI_MAX))
        return 0
    except Exception as e:
        log("ERROR", repr(e)); return 1
    finally:
        if tmp:
            os.unlink(tmp)


if __name__ == "__main__":
    sys.exit(main())
FIM_ESCPOS80_PY
cat > /opt/totem/vnc.sh <<'FIM_VNC_SH'
#!/bin/bash
# Acesso remoto à tela do quiosque: x11vnc (só local, 127.0.0.1:5900) + noVNC no navegador (porta 6080).
# A sessão do quiosque grava DISPLAY/XAUTHORITY em /run/user/<uid>/totem-tela; sem quiosque na tela, espera.
SENHA=/etc/totem/vnc.pass
while true; do
  ARQ=/run/user/$(id -u quiosque 2>/dev/null)/totem-tela
  TELA_DISPLAY=; TELA_XAUTH=
  if [ -r "$ARQ" ]; then
    # lê sem executar (o arquivo é do usuário quiosque) e só aceita formatos esperados
    TELA_DISPLAY=$(sed -n 's/^TELA_DISPLAY=//p' "$ARQ" | head -1 | grep -E '^:[0-9]+(\.[0-9]+)?$')
    TELA_XAUTH=$(sed -n 's/^TELA_XAUTH=//p' "$ARQ" | head -1 | grep -E '^/[A-Za-z0-9/._-]+$')
    if [ -n "$TELA_DISPLAY" ] && [ -r "$TELA_XAUTH" ]; then
      x11vnc -display "$TELA_DISPLAY" -auth "$TELA_XAUTH" -rfbauth "$SENHA" -rfbport 5900 -localhost \
             -forever -shared -noxdamage -quiet -o /var/log/totem-vnc.log
    fi
  fi
  sleep 5
done
FIM_VNC_SH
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
