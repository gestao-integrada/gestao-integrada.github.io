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
  systemctl disable --now totem-agente.service totem-autologin.service 2>/dev/null || true
  rm -f /etc/systemd/system/totem-agente.service /etc/systemd/system/totem-autologin.service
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
apt-get install -y -qq python3 python3-websocket x11-xserver-utils x11-utils xinput unclutter curl ca-certificates cups cups-client usbutils >/dev/null
apt-get install -y -qq matchbox-window-manager >/dev/null 2>&1 || info "matchbox não instalado (opcional, segue sem ele)"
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
import hashlib, json, os, shlex, shutil, socket, subprocess, threading, time, urllib.request, urllib.parse

VERSAO = "1.5.0"
CFG_ARQ = os.environ.get("TOTEM_CFG", "/etc/totem/config.json")
SESSAO_ARQ = os.environ.get("TOTEM_SESSAO", "/etc/totem/sessao.conf")
CMD_ARQ = "/var/lib/totem/ultimo_comando"   # id do último comando executado (não repetir depois de reiniciar)
IMP_ARQ = "/var/lib/totem/impressoes.json"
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
    sh(["loginctl", "terminate-user", CFG.get("usuario", "quiosque")])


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
var host, raiz, aberto = false, digitos = "", fechaT;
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
   + '</style><div class="c"></div><div class="f"><div class="b"><div class="t">Sair do modo totem</div>'
   + '<div class="m">Digite a senha</div><div class="d"></div><div class="g"></div>'
   + '<button class="x">Cancelar</button></div></div>';
  var g = raiz.querySelector(".g");
  ["1","2","3","4","5","6","7","8","9","⌫","0","OK"].forEach(function(k){
    var b = document.createElement("button"); b.textContent = k; if (k==="OK") b.className = "ok";
    b.addEventListener("click", function(ev){ ev.stopPropagation(); tecla(k); }); g.appendChild(b);
  });
  raiz.querySelector(".x").addEventListener("click", fechar);
  // segurar 10 s em QUALQUER lugar da tela abre a senha (barra azul no topo mostra o tempo depois de 2 s)
  var c = raiz.querySelector(".c"), segT = null, ini = 0, animT = null, x0 = 0, y0 = 0;
  function soltar(){ clearTimeout(segT); clearInterval(animT); segT = null; c.style.width = "0"; }
  document.addEventListener("pointerdown", function(ev){
    if (aberto) return;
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
  ["pointerup","pointercancel"].forEach(function(n){ document.addEventListener(n, soltar, true); });
}
function el(s){ return raiz.querySelector(s); }
function mostrar(){ el(".d").textContent = digitos.replace(/./g, "●"); }
function msg(t){ el(".m").textContent = t; }
function abrir(){ aberto = true; digitos = ""; mostrar(); msg("Digite a senha"); el(".f").style.display = "flex"; tempo(); }
function fechar(){ aberto = false; digitos = ""; el(".f").style.display = "none"; clearTimeout(fechaT); }
function tempo(){ clearTimeout(fechaT); fechaT = setTimeout(fechar, 30000); }
function tecla(k){
  tempo();
  if (k === "⌫") { digitos = digitos.slice(0,-1); }
  else if (k === "OK") {
    if (!digitos) return;
    msg("Verificando…");
    try { window.__totemSair(JSON.stringify({pin: digitos})); } catch(e) { msg("Agente do totem fora do ar"); }
    digitos = "";
  } else if (digitos.length < 12) { digitos += k; }
  mostrar();
}
window.__totemAbrir = function(){ montar(); abrir(); };
window.__totemResp = function(ok, texto){ if (!raiz) return; msg(texto || (ok ? "Saindo do modo totem…" : "Senha errada")); if (ok) setTimeout(fechar, 4000); };
if (document.documentElement) montar();
document.addEventListener("DOMContentLoaded", montar);
setInterval(montar, 2000);
// teclado físico: bloqueia F1-F12 e atalhos de Ctrl/Alt (deixa copiar, colar, recortar, desfazer, selecionar tudo)
window.addEventListener("keydown", function(e){
  var k = (e.key || "").toLowerCase();
  if (e.ctrlKey && e.shiftKey && k === "f12" && window.__totemAbrir) { e.preventDefault(); e.stopImmediatePropagation(); window.__totemAbrir(); return; }
  var edicao = (e.ctrlKey || e.metaKey) && !e.altKey && ["a","c","v","x","z","y"].indexOf(k) >= 0;
  if (/^f([1-9]|1[0-2])$/.test(k) || e.metaKey || (e.altKey && !edicao) || ((e.ctrlKey || e.metaKey) && !edicao) || k === "contextmenu") {
    e.preventDefault(); e.stopImmediatePropagation();
  }
}, true);
window.addEventListener("contextmenu", function(e){ e.preventDefault(); }, true);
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
            self.cmd("Page.enable")
            self.cmd("Runtime.enable")
            js = SOBREPOSICAO_JS + (TECLADO_JS if CFG.get("teclado", True) else "")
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
                            self.cmd("Page.navigate", {"url": CFG["url"]})
                        elif len(BLOQ) == 6:
                            evento("bloqueado", url, "muitos bloqueios em 1 min; parei de forçar (libere o site em Ajustes se for do totem)")
                elif metodo == "Page.loadEventFired":
                    self.cmd("Runtime.evaluate", {"expression": "location.href+'\\n'+document.title", "returnByValue": True})
                elif metodo == "Page.navigatedWithinDocument":
                    if p.get("url") and p["url"] != ult:
                        ult = p["url"]
                        URL_ATUAL.update(url=ult, ts=agora_iso())
                        evento("pagina", ult)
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
            pin = str(json.loads(payload).get("pin", ""))
        except Exception:
            pin = ""
        t = time.time()
        PIN_ERROS[:] = [x for x in PIN_ERROS if t - x < 300]
        if len(PIN_ERROS) >= 5:
            evento("pin_bloqueado", detalhe="5 senhas erradas em 5 min")
            return self.responder(False, "Muitas tentativas. Espere 5 minutos.")
        if hashlib.sha256(pin.encode()).hexdigest() == CFG.get("pin_sha256"):
            self.responder(True)
            time.sleep(1.5)
            sair_quiosque("senha digitada no totem")
        else:
            PIN_ERROS.append(t)
            evento("pin_errado")
            self.responder(False)

    def navegar(self, url):
        self.cmd("Page.navigate", {"url": url})


ABAS = {}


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
            if len(paginas) > 1:
                ids = [p["id"] for p in paginas]
                manter = next((i for i in list(ABAS) if i in ids), None)
                if manter is None:   # nenhuma vigiada ainda: fica a que está no site do totem
                    manter = next((p["id"] for p in paginas if host_permitido(p.get("url", "")) and p.get("url", "").startswith("http")), ids[-1])
                for a in paginas:
                    if a["id"] != manter:
                        evento("aba_fechada", a.get("url"), "aba extra aberta pelo teclado")
                        try:
                            urllib.request.urlopen(base + "/json/close/" + a["id"], timeout=3).read()
                        except Exception:
                            pass
                paginas = [p for p in paginas if p["id"] == manter]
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
    st["vistos"] = sorted(vistos)[-2000:]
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
        "rede": rede(),
        "modo": modo_atual(),
        "navegador": navegador_ativo(),
        "url_atual": URL_ATUAL.get("url"),
        "titulo_atual": URL_ATUAL.get("titulo"),
        "url_inicial": CFG.get("url"),
        "tela": ler("/tmp/xrandr-%s.txt" % CFG.get("usuario", "quiosque"))[:800] or None,
        "sessao_log": "\n".join(ler("/home/%s/sessao-quiosque.log" % CFG.get("usuario", "quiosque")).splitlines()[-15:]) or None,
        "impressora": impressora(),
    }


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
            a.navegar(CFG["url"])
    elif acao == "sair_quiosque":
        sair_quiosque("comando da Central")
    elif acao == "voltar_quiosque":
        threading.Timer(3, voltar_quiosque, args=("comando da Central",)).start()
    elif acao == "reiniciar":
        threading.Timer(3, lambda: sh(["systemctl", "reboot"])).start()
    elif acao == "atualizar":
        atualizar("comando da Central")


BASE_ATUALIZA = "https://gestao-integrada.github.io/totem/"


def atualizar(motivo):
    """Baixa o instalador publicado e roda fora deste serviço (ele reinicia o agente); depois reabre a tela."""
    url = CFG.get("atualizar_url", BASE_ATUALIZA + "instalar.sh")
    evento("atualizando", detalhe=motivo)
    cmd = ("curl -fsSL %s -o /var/lib/totem/instalar.sh && bash /var/lib/totem/instalar.sh "
           "> /var/lib/totem/atualizar.log 2>&1 && systemctl restart gdm3") % shlex.quote(url)
    sh(["systemd-run", "--unit", "totem-atualizar-%d" % int(time.time()), "--collect", "/bin/bash", "-c", cmd])


def laco_atualizacao():
    """Ao ligar e a cada 6 h: se a versão publicada for diferente desta, atualiza sozinho (no máximo 1 vez a cada 2 h)."""
    time.sleep(45)   # deixa a rede subir
    while True:
        try:
            with urllib.request.urlopen(BASE_ATUALIZA + "versao.txt?t=%d" % int(time.time()), timeout=20) as r:
                nova = r.read().decode().strip()
            ult = float(ler("/var/lib/totem/ultima_atualizacao", "0") or 0)
            if nova and nova != VERSAO and len(nova) < 20 and time.time() - ult > 7200:
                with open("/var/lib/totem/ultima_atualizacao", "w") as f:
                    f.write(str(time.time()))
                atualizar("versão nova publicada: %s (esta é %s)" % (nova, VERSAO))
        except Exception as e:
            log("checar atualização:", e)
        time.sleep(6 * 3600)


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

# travas do Chrome para teclado físico (DevTools NÃO é bloqueado por política: isso desliga a porta local que o agente usa;
# F12/Ctrl+Shift+I são bloqueados na página) (valem para o Chrome deste computador todo; no modo normal use o Firefox)
POL='{
  "RemoteDebuggingAllowed": true,
  "URLBlocklist": ["file://*", "chrome://*", "view-source:*", "chrome-extension://*"],
  "URLAllowlist": ["chrome://print/*"],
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
FILA_EXIST=$(LC_ALL=C lpstat -v 2>/dev/null | grep -i -E 'usb://custom|vkp|kpm' | head -1 | sed -E 's/^device for ([^:]+):.*/\1/' || true)
URI_USB=$(lpinfo -v 2>/dev/null | awk '$1=="direct" && tolower($2) ~ /^usb:\/\/custom/ {print $2; exit}' || true)
DRV=$(lpinfo -m 2>/dev/null | grep -i -E 'vkp80|custom' | head -1 | awk '{print $1}' || true)
if [ -n "$FILA_EXIST" ]; then
  lpoptions -d "$FILA_EXIST" >/dev/null && ok "Impressora já configurada: $FILA_EXIST (agora é a padrão)"
elif [ -n "$URI_USB" ] && [ -n "$DRV" ]; then
  lpadmin -p TOTEM -E -v "$URI_USB" -m "$DRV" && lpoptions -d TOTEM >/dev/null && ok "Impressora criada: TOTEM ($DRV)"
elif [ -n "$URI_USB" ]; then
  info "Impressora Custom vista no USB ($URI_USB), mas o driver da Custom não está instalado. Ver /var/lib/totem/impressora-diag.txt"
else
  info "Nenhuma impressora Custom vista no USB. Ver /var/lib/totem/impressora-diag.txt"
fi
echo "---- impressora (mande foto disto) ----"; tail -25 /var/lib/totem/impressora-diag.txt || true; echo "---------------------------------------"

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
/opt/totem/autologin.sh on
# totem não dorme nem suspende
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true
ok "Serviços ligados"

echo
ok "INSTALADO. Reinicie para entrar no modo quiosque:  sudo reboot"
echo "   Sair do quiosque: segurar o dedo 10 s em qualquer lugar da tela (ou Ctrl+Shift+F12) -> senha."
echo "   No modo normal use o Firefox: o Chrome deste computador fica travado (sem DevTools/configurações)."
echo "   Voltar ao quiosque: reiniciar, ou no modo normal abrir o app 'Voltar ao modo quiosque'."
echo "   Desfazer tudo: sudo bash $0 --remover"
