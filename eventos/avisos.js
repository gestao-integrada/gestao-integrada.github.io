/* Aba "Avisos do quiosque" do painel Eventos: avisos na tela dos celulares dos ônibus (app Monitor),
   estilo por modelos prontos, relatório de Ciente e lista de rotas (sigla R + box).
   Usa TOKEN, rpc, esc, $ e o #painel do eventos/index.html. */
(function(){
const MODELOS={
  importante:{nome:"Importante (vermelho)",fundo:"#5a1418",borda:"#ef4444",letra:"#ffffff",destaque:"#ffd60a",selo:"IMPORTANTE",animacao:"pulsar"},
  atencao:{nome:"Atenção (amarelo)",fundo:"#facc15",borda:"#111111",letra:"#111111",destaque:"#b91c1c",selo:"ATENÇÃO",animacao:"nenhuma"},
  informativo:{nome:"Informativo (azul)",fundo:"#1c344c",borda:"",letra:"#ffffff",destaque:"#7dd3fc",selo:"",animacao:"nenhuma"},
  sucesso:{nome:"Boa notícia (verde)",fundo:"#14532d",borda:"#22c55e",letra:"#ffffff",destaque:"#bbf7d0",selo:"",animacao:"nenhuma"},
  claro:{nome:"Claro (fundo branco)",fundo:"#f8fafc",borda:"#cbd5e1",letra:"#0f172a",destaque:"#2563eb",selo:"",animacao:"nenhuma"}
};
const ANIM={nenhuma:"Sem animação",pulsar:"Pulsar (cresce e volta)",piscar:"Piscar a borda",balancar:"Balançar",letreiro:"Título correndo (letreiro)"};
const TAM={P:"Pequeno",M:"Médio",G:"Grande"};
const POS={abaixo:"Embaixo dos apps",acima:"Em cima dos apps"};
let A=null, SUB="avisos";
const toLocal=s=>{if(!s)return"";const d=new Date(new Date(s).getTime()-3*3600e3);return d.toISOString().slice(0,16)};
const fromLocal=v=>v?v+":00-03:00":"";
const dh=s=>s?new Date(s).toLocaleString("pt-BR",{day:"2-digit",month:"2-digit",year:"2-digit",hour:"2-digit",minute:"2-digit",timeZone:"America/Belem"}):"—";
function estiloCompleto(a){const e=Object.assign({},a.estilo||{});const m=MODELOS[e.modelo]||MODELOS[a.importante?"importante":"informativo"];
  return Object.assign({modelo:a.importante?"importante":"informativo",tamanho:"M",posicao:"abaixo",alinhar:"esquerda"},m,e)}

if(!document.getElementById("avq-css")){const st=document.createElement("style");st.id="avq-css";st.textContent=`
.avq-sub{display:flex;gap:6px;margin-bottom:10px}.avq-sub button{border:1px solid var(--line);background:#fff;border-radius:999px;padding:4px 12px;font-weight:600;font-size:13px}
.avq-sub button.on{background:var(--brand);color:#fff;border-color:var(--brand)}
.avq .box{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px 14px;margin-bottom:12px}
.avq h2{font-size:15px;margin:0 0 8px}.avq .nota{font-size:12.5px;color:var(--mut)}
.avq .av{border-left:5px solid var(--brand)}.avq .av.off{opacity:.6}
.avq .top{display:flex;gap:8px;align-items:flex-start;flex-wrap:wrap}.avq .top h3{margin:0;font-size:15px;flex:1;text-transform:none;letter-spacing:0;color:var(--ink)}
.avq .tag{display:inline-block;border-radius:999px;padding:0 8px;font-size:11px;font-weight:700;color:#fff;background:var(--gry)}
.avq .bar{height:10px;background:#e5e7eb;border-radius:99px;overflow:hidden;margin:6px 0}.avq .bar i{display:block;height:100%;background:var(--grn)}
.avq .chips{display:flex;flex-wrap:wrap;gap:4px;margin-top:6px}.avq .chp{font-size:12px;border:1px solid var(--line);border-radius:999px;padding:1px 8px}
.avq .chp.ok{background:#dcfce7;border-color:#86efac}.avq .chp.no{background:#fee2e2;border-color:#fca5a5}
.avq form.f{display:grid;grid-template-columns:160px 1fr;gap:8px 10px;align-items:center}
.avq form.f>label{color:var(--mut);font-size:13px}
.avq input[type=time],.avq input[type=text],.avq input[type=datetime-local],.avq input[type=date],.avq input[type=number],.avq textarea,.avq select{border:1px solid var(--line);border-radius:8px;padding:6px 9px;width:100%;font:inherit;font-size:14px}
.avq textarea{min-height:70px}.avq .ck{color:var(--ink)!important;font-size:13.5px}
.avq .linha{display:flex;gap:8px;flex-wrap:wrap;align-items:center}.avq .linha>*{flex:1;min-width:120px}
.avq .cores{display:flex;gap:10px;flex-wrap:wrap}.avq .cores label{font-size:12px;color:var(--mut);display:flex;flex-direction:column;align-items:center}
.avq .cores input[type=color]{width:44px;height:30px;border:1px solid var(--line);border-radius:6px;padding:0;background:none}
.avq .mods{display:flex;gap:6px;flex-wrap:wrap}.avq .mods button{border:2px solid transparent;border-radius:8px;padding:6px 10px;font-weight:700;font-size:12.5px}
.avq .mods button.on{outline:3px solid var(--brand);outline-offset:1px}
.avq .onib{display:flex;flex-wrap:wrap;gap:4px;max-height:150px;overflow:auto;border:1px solid var(--line);border-radius:8px;padding:6px}
.avq .onib label{font-size:12.5px;border:1px solid var(--line);border-radius:6px;padding:1px 6px}
.avq .lado{display:flex;gap:16px;flex-wrap:wrap}.avq .lado>*:first-child{flex:1;min-width:320px}
.avq .tel{background:#102030;color:#fff;border-radius:22px;padding:14px 12px;width:300px;font-family:Roboto,system-ui,sans-serif;position:sticky;top:10px}
.avq .tel .ap{display:flex;gap:6px;justify-content:space-around;font-size:10px;color:#cbd5e1;margin:6px 0}.avq .tel .ap i{display:block;width:34px;height:34px;border-radius:9px;margin:0 auto 2px}
.avq .cv{border-radius:12px;padding:10px 12px;margin:6px 0}.avq .cv h4{margin:0;overflow:hidden}.avq .an-letreiro h4{white-space:nowrap}.avq .cv p{margin:4px 0 0;white-space:pre-wrap}
.avq .cv .ct{font-weight:700;margin-top:6px}.avq .cv .bt{background:#16a34a;color:#fff;border-radius:8px;text-align:center;font-weight:700;padding:8px;margin-top:8px}
.avq .cv img{max-width:100%;max-height:130px;display:block;margin:6px auto 0}
.avq .an-pulsar{animation:avqP 1.6s ease-in-out infinite}@keyframes avqP{50%{transform:scale(1.03)}}
.avq .an-piscar{animation:avqB 1s steps(1) infinite}@keyframes avqB{50%{border-color:transparent!important}}
.avq .an-balancar{animation:avqS 2.4s ease-in-out infinite}@keyframes avqS{0%,60%,100%{transform:rotate(0)}70%{transform:rotate(-1.2deg)}80%{transform:rotate(1.2deg)}90%{transform:rotate(-.6deg)}}
.avq .an-letreiro h4 span{display:inline-block;padding-left:100%;animation:avqM 7s linear infinite}@keyframes avqM{to{transform:translateX(-100%)}}
.avq table.rt{border-collapse:collapse;width:100%;font-size:13px}.avq table.rt th,.avq table.rt td{text-align:left;padding:4px 6px;border-bottom:1px solid var(--line)}
.avq table.rt th{font-size:11.5px;color:var(--mut);text-transform:uppercase;background:var(--card2)}
@media (max-width:640px){.avq form.f{grid-template-columns:1fr}}`;document.head.appendChild(st)}

async function carregarAvisos(){
  $("painel").innerHTML='<div class="vazio">Carregando…</div>';
  try{A=await rpc("quiosque_painel",{p_token:TOKEN})}catch(e){$("painel").innerHTML='<div class="vazio">Erro: '+esc(e.message)+'</div>';return}
  desenharAvisos();
}
window.telaAvisosQuiosque=function(){if(!A)carregarAvisos();else desenharAvisos()};
function desenharAvisos(){
  $("painel").innerHTML=`<div class="avq"><div class="avq-sub"><button data-s="avisos" class="${SUB==="avisos"?"on":""}">Avisos</button><button data-s="rotas" class="${SUB==="rotas"?"on":""}">Lista de rotas</button><button data-s="tela" class="${SUB==="tela"?"on":""}">Brilho e tela</button><button id="avqRec" style="margin-left:auto">Atualizar</button></div><div id="avqC"></div></div>`;
  document.querySelectorAll(".avq-sub [data-s]").forEach(b=>b.onclick=()=>{SUB=b.dataset.s;desenharAvisos()});
  $("avqRec").onclick=carregarAvisos;
  SUB==="rotas"?telaRotas():SUB==="tela"?telaTela():telaLista();
}
function onibusDoAviso(a){
  const rec=A.onibus.filter(o=>o.visto&&Date.now()-new Date(o.visto)<7*864e5);
  if(a.alvo&&a.alvo.length){const set=new Set(a.alvo.map(x=>String(x).replace(/^0+/,"")));return A.onibus.filter(o=>set.has(String(o.onibus||"").replace(/^0+/,"")))}
  return rec;
}
const noAr=a=>{const n=Date.now();return a.ativo&&new Date(a.inicio)<=n&&(!a.fim||new Date(a.fim)>n)};
function telaLista(){
  const ed=A.edita;
  let h=`<div class="box" style="display:flex;gap:8px;align-items:center;flex-wrap:wrap"><span class="nota" style="flex:1">O celular busca os avisos ao abrir a tela inicial e a cada 5 minutos. Aparecem no máximo 2 avisos ao mesmo tempo (os marcados como prioridade primeiro).</span>${ed?'<button class="btn" id="avqNovo" style="background:var(--brand);color:#fff;border-color:var(--brand)">+ Novo aviso</button>':""}</div><div id="avqEd" class="box hidden"></div>`;
  if(!A.avisos.length)h+='<div class="box nota">Nenhum aviso ainda.</div>';
  h+=A.avisos.map(a=>{
    const al=onibusDoAviso(a),ids=new Set(a.cientes.map(c=>c.device_id)),ok=al.filter(o=>ids.has(o.device_id)),fa=al.filter(o=>!ids.has(o.device_id));
    const pct=al.length?Math.round(100*ok.length/al.length):0,e=estiloCompleto(a);
    const st=!a.ativo?"Desligado":noAr(a)?"No ar":new Date(a.inicio)>Date.now()?"Agendado":"Encerrado";
    return `<div class="box av ${noAr(a)?"":"off"}" style="border-left-color:${esc(e.borda||e.fundo)}"><div class="top"><h3>${esc(a.titulo)}</h3>
      <span class="tag" style="background:${noAr(a)?"var(--grn)":"var(--gry)"}">${st}</span>
      <span class="tag" style="background:${esc(e.fundo)};color:${esc(e.letra)}">${esc((MODELOS[e.modelo]||{}).nome||"Personalizado")}</span>
      ${a.mostrar_rotas?'<span class="tag" style="background:#7c3aed">Com lista de rotas</span>':""}
      ${ed?`<button class="btn sm" data-ed="${a.id}">Editar</button><button class="btn sm" data-cp="${a.id}">Duplicar</button>`:""}</div>
      <div class="nota">Para: ${a.alvo&&a.alvo.length?"ônibus "+a.alvo.map(esc).join(", "):"todos os ônibus"} · de ${dh(a.inicio)} ${a.fim?"até "+dh(a.fim):"sem data de fim"} · ${esc(ANIM[e.animacao]||"")} · ${esc(POS[e.posicao]||"")} · criado por ${esc(a.criado_por||"—")}</div>
      ${a.pedir_ciente?`<div style="margin-top:6px"><b>${ok.length} de ${al.length}</b> ônibus deram ciente (${pct}%) <button class="btn sm" data-csv="${a.id}">Baixar CSV</button>
        <div class="bar"><i style="width:${pct}%"></i></div><details><summary class="nota">Ver quem deu ciente e quem falta</summary>
        <div class="chips">${ok.map(o=>`<span class="chp ok" title="${esc(dh(a.cientes.find(c=>c.device_id===o.device_id).em))}">✓ ${esc(o.onibus)}</span>`).join("")}${fa.map(o=>`<span class="chp no">${esc(o.onibus)}</span>`).join("")}</div>
        <div class="nota" style="margin-top:4px">Conta os ônibus que mandaram dado nos últimos 7 dias${a.alvo&&a.alvo.length?" (só os escolhidos)":""}. Passe o mouse no verde para ver a hora.</div></details></div>`:'<div class="nota">Sem botão Ciente.</div>'}</div>`}).join("");
  $("avqC").innerHTML=h;
  if(ed)$("avqNovo").onclick=()=>editar(null);
  document.querySelectorAll("[data-ed]").forEach(b=>b.onclick=()=>editar(+b.dataset.ed));
  document.querySelectorAll("[data-cp]").forEach(b=>b.onclick=()=>editar(+b.dataset.cp,true));
  document.querySelectorAll("[data-csv]").forEach(b=>b.onclick=()=>csv(+b.dataset.csv));
}
function csv(id){
  const a=A.avisos.find(x=>x.id===id),ids=new Map(a.cientes.map(c=>[c.device_id,c]));
  const l=[["onibus","ciente","quando"]].concat(onibusDoAviso(a).map(o=>{const c=ids.get(o.device_id);return[o.onibus,c?"sim":"não",c?dh(c.em):""]}));
  const blob=new Blob(["﻿"+l.map(r=>r.map(v=>`"${String(v??"").replace(/"/g,'""')}"`).join(";")).join("\n")],{type:"text/csv"});
  const u=document.createElement("a");u.href=URL.createObjectURL(blob);u.download=`ciente-aviso-${id}.csv`;u.click();
}
function previa(d){
  const e=d.estilo,z={P:.85,M:1,G:1.25}[e.tamanho]||1,dias=d.contagem_ate?Math.ceil((new Date(d.contagem_ate)-Date.now())/864e5):null;
  const selo=e.selo?esc(e.selo)+" · ":"";
  const card=`<div class="cv an-${esc(e.animacao)}" style="background:${esc(e.fundo)};color:${esc(e.letra)};${e.borda?"border:2px solid "+esc(e.borda):""};text-align:${e.alinhar==="centro"?"center":"left"}">
    <h4 style="font-size:${15*z}px"><span>${e.selo?"⚠ ":""}${selo}${esc(d.titulo||"Título do aviso")}</span></h4>${d.texto?`<p style="font-size:${13*z}px">${esc(d.texto)}</p>`:""}
    ${dias!=null&&dias>=0?`<div class="ct" style="color:${esc(e.destaque)};font-size:${14*z}px">${dias===0?"É hoje":"Faltam "+dias+(dias===1?" dia":" dias")} ${esc(d.contagem_texto||"")}</div>`:""}
    ${/^https:\/\//.test(d.imagem_url||"")?`<img src="${esc(d.imagem_url)}" alt="">`:""}${d.pedir_ciente?'<div class="bt">CIENTE</div>':""}</div>`;
  const apps='<div class="ap"><span><i style="background:#e11d48"></i>Apontamento</span><span><i style="background:#0ea5e9"></i>Tracking</span><span><i style="background:#22c55e"></i>POOL</span></div>';
  const rotas=d.mostrar_rotas?`<div style="color:#aabed2;font-size:11px;margin-top:6px">${esc(A.cfg.titulo_rotas)} · toque e role para conferir</div><div style="background:#0a1622;border-radius:10px;padding:4px 8px">${A.rotas.filter(r=>r.ativo).slice(0,3).map(r=>`<div style="display:flex;align-items:center;gap:6px"><b style="color:#ffd60a;font-size:22px;min-width:52px">${esc(r.sigla)}</b>${r.box?`<span style="background:#1e406e;font-size:10px;font-weight:700;border-radius:5px;padding:1px 5px">BOX ${esc(r.box)}</span>`:""}<span style="font-size:11px;color:#c8d4e1">${esc(r.nome_antigo)}</span></div>`).join("")}<div style="color:#64748b;font-size:11px">…</div></div>`:"";
  return `<div style="font-size:16px">Celular da frota</div><div style="font-size:11px;color:#aabed2">Ônibus 44 · Monitor</div>${e.posicao==="acima"?card+apps:apps+card}${rotas}`;
}
function editar(id,copia){
  const base=id?A.avisos.find(x=>x.id===id):{titulo:"",texto:"",importante:false,imagem_url:"",alvo:[],inicio:new Date().toISOString(),fim:null,contagem_ate:null,contagem_texto:"",pedir_ciente:true,mostrar_rotas:false,ativo:true,estilo:{modelo:"informativo"}};
  const a=JSON.parse(JSON.stringify(base));if(copia){a.titulo+=" (cópia)";a.inicio=new Date().toISOString()}
  let E=estiloCompleto(a);const alvo=new Set((a.alvo||[]).map(String));
  const box=$("avqEd");box.classList.remove("hidden");
  box.innerHTML=`<h2>${id&&!copia?"Editar aviso":"Novo aviso"}</h2><div class="lado"><form class="f" id="avqF" onsubmit="return false">
    <label>Título *</label><input type="text" id="aTit" maxlength="120" value="${esc(a.titulo)}">
    <label>Texto</label><textarea id="aTxt">${esc(a.texto||"")}</textarea>
    <label>Modelo pronto</label><div class="mods">${Object.entries(MODELOS).map(([k,m])=>`<button type="button" data-m="${k}" style="background:${m.fundo};color:${m.letra};border-color:${m.borda||m.fundo}">${esc(m.nome)}</button>`).join("")}</div>
    <label>Cores</label><div class="cores"><label>Fundo<input type="color" id="eFundo"></label><label>Letra<input type="color" id="eLetra"></label><label>Destaque<input type="color" id="eDest"></label><label>Borda<input type="color" id="eBorda"></label><label style="justify-content:flex-end"><span class="ck"><input type="checkbox" id="eSemBorda"> sem borda</span></label></div>
    <label>Selo antes do título</label><input type="text" id="eSelo" maxlength="20" placeholder="ex.: IMPORTANTE, ATENÇÃO (vazio = sem selo)">
    <label>Letra / animação</label><div class="linha"><select id="eTam">${Object.entries(TAM).map(([k,v])=>`<option value="${k}">${v}</option>`).join("")}</select><select id="eAnim">${Object.entries(ANIM).map(([k,v])=>`<option value="${k}">${v}</option>`).join("")}</select></div>
    <label>Onde fica</label><div class="linha"><select id="ePos">${Object.entries(POS).map(([k,v])=>`<option value="${k}">${v}</option>`).join("")}</select><select id="eAl"><option value="esquerda">Texto à esquerda</option><option value="centro">Texto centralizado</option></select></div>
    <label>Imagem ou GIF (link https)</label><input type="text" id="aImg" placeholder="https://… (opcional)" value="${esc(a.imagem_url||"")}">
    <label>Contagem regressiva até</label><div class="linha"><input type="datetime-local" id="aCt" value="${toLocal(a.contagem_ate)}"><input type="text" id="aCtTxt" placeholder="texto depois de 'Faltam N dias'" value="${esc(a.contagem_texto||"")}"></div>
    <label>Aparece de / até</label><div class="linha"><input type="datetime-local" id="aIni" value="${toLocal(a.inicio)}"><input type="datetime-local" id="aFim" value="${toLocal(a.fim)}" title="vazio = sem fim"></div>
    <label>Opções</label><div><label class="ck"><input type="checkbox" id="aImp" ${a.importante?"checked":""}> Prioridade (aparece primeiro)</label><br>
      <label class="ck"><input type="checkbox" id="aCi" ${a.pedir_ciente?"checked":""}> Botão "Ciente" (relatório de quem confirmou)</label><br>
      <label class="ck"><input type="checkbox" id="aRot" ${a.mostrar_rotas?"checked":""}> Mostrar lista de rotas embaixo</label><br>
      <label class="ck"><input type="checkbox" id="aAt" ${a.ativo?"checked":""}> Ligado</label></div>
    <label>Para quais ônibus</label><div><label class="ck"><input type="checkbox" id="aTodos" ${alvo.size?"":"checked"}> Todos</label>
      <div class="onib" id="aOnib" style="${alvo.size?"":"display:none"}">${A.onibus.map(o=>`<label class="ck"><input type="checkbox" value="${esc(o.onibus)}" ${alvo.has(String(o.onibus))?"checked":""}> ${esc(o.onibus)}</label>`).join("")}</div></div>
    <span></span><div style="display:flex;gap:6px;flex-wrap:wrap"><button class="btn" id="aSalvar" style="background:var(--brand);color:#fff;border-color:var(--brand)">Salvar</button><button class="btn" id="aCanc">Cancelar</button>${id&&!copia?'<button class="btn" id="aDel" style="margin-left:auto;color:var(--red)">Apagar aviso</button>':""}<span id="aMsg" class="msg" style="margin:0"></span></div>
  </form><div><div class="nota" style="margin-bottom:4px">Prévia no celular</div><div class="tel" id="aPrev"></div></div></div>`;
  const pinta=()=>{$("eFundo").value=E.fundo;$("eLetra").value=E.letra;$("eDest").value=E.destaque;$("eBorda").value=E.borda||"#000000";$("eSemBorda").checked=!E.borda;
    $("eSelo").value=E.selo||"";$("eTam").value=E.tamanho;$("eAnim").value=E.animacao;$("ePos").value=E.posicao;$("eAl").value=E.alinhar;
    document.querySelectorAll("#avqF [data-m]").forEach(b=>b.classList.toggle("on",b.dataset.m===E.modelo))};
  const le=()=>{E=Object.assign(E,{fundo:$("eFundo").value,letra:$("eLetra").value,destaque:$("eDest").value,borda:$("eSemBorda").checked?"":$("eBorda").value,
    selo:$("eSelo").value.trim(),tamanho:$("eTam").value,animacao:$("eAnim").value,posicao:$("ePos").value,alinhar:$("eAl").value});
    return{titulo:$("aTit").value,texto:$("aTxt").value,imagem_url:$("aImg").value.trim(),contagem_ate:fromLocal($("aCt").value),contagem_texto:$("aCtTxt").value,
      pedir_ciente:$("aCi").checked,mostrar_rotas:$("aRot").checked,estilo:E}};
  const prev=()=>{$("aPrev").innerHTML=previa(le())};
  document.querySelectorAll("#avqF [data-m]").forEach(b=>b.onclick=()=>{const m=MODELOS[b.dataset.m];E=Object.assign({},E,m,{modelo:b.dataset.m});delete E.nome;pinta();prev()});
  $("avqF").oninput=e=>{if(e.target.closest(".cores")||["eSelo","eTam","eAnim"].includes(e.target.id))E.modelo="personalizado";prev();pinta()};
  $("aTodos").onchange=e=>{$("aOnib").style.display=e.target.checked?"none":""};
  $("aCanc").onclick=()=>box.classList.add("hidden");
  $("aSalvar").onclick=async()=>{
    const sel=$("aTodos").checked?[]:[...document.querySelectorAll("#aOnib input:checked")].map(i=>i.value);
    if(!$("aTodos").checked&&!sel.length){msg("aMsg","Escolha pelo menos um ônibus ou marque Todos.","err");return}
    const d=le(),est=Object.assign({},E);delete est.nome;
    const body=Object.assign(d,{id:copia?"":(id||""),importante:$("aImp").checked,inicio:fromLocal($("aIni").value),fim:fromLocal($("aFim").value),ativo:$("aAt").checked,alvo:sel,estilo:est});
    msg("aMsg","Salvando…");
    try{await rpc("quiosque_aviso_salvar",{p_token:TOKEN,p_aviso:body});box.classList.add("hidden");carregarAvisos()}catch(e){msg("aMsg",e.message,"err")}};
  if(id&&!copia)$("aDel").onclick=async()=>{if(!confirm("Apagar este aviso e o relatório de ciente dele?"))return;
    try{await rpc("quiosque_aviso_apagar",{p_token:TOKEN,p_id:id});box.classList.add("hidden");carregarAvisos()}catch(e){msg("aMsg",e.message,"err")}};
  pinta();prev();box.scrollIntoView({behavior:"smooth"});
}
async function telaTela(){
  $("avqC").innerHTML='<div class="box nota">Carregando…</div>';
  let T;try{T=await rpc("quiosque_tela",{p_token:TOKEN})}catch(e){$("avqC").innerHTML='<div class="box">Erro: '+esc(e.message)+'</div>';return}
  const ed=A.edita;
  const faixa=f=>`<tr><td><input type="time" value="${esc(f.de)}" data-k="de"></td><td><input type="time" value="${esc(f.ate)}" data-k="ate"></td><td><input type="number" min="5" max="100" value="${+f.pct}" data-k="pct"> %</td><td><button class="btn sm" style="color:var(--red)" onclick="this.closest('tr').remove()">✕</button></td></tr>`;
  $("avqC").innerHTML=`<div class="box"><h2>Brilho por horário</h2>
    <p class="nota">O celular ajusta o brilho sozinho conforme a hora (o motorista não mexe). Vale para os celulares Device Owner com Android 9 ou mais; nos Android 7 só na tela do quiosque. Precisa do Monitor 0.9.1.</p>
    <label class="ck"><input type="checkbox" id="tBOn" ${T.brilho_on?"checked":""}> Controlar o brilho pela central</label>
    <table class="rt" style="max-width:520px;margin-top:8px"><thead><tr><th>De</th><th>Até</th><th>Brilho</th><th></th></tr></thead><tbody id="tFx">${T.brilho.map(faixa).join("")}</tbody></table>
    ${ed?'<button class="btn sm" id="tAdd" style="margin-top:6px">+ Faixa</button>':""}</div>
    <div class="box"><h2>Tela ligada em rota</h2>
    <p class="nota">Enquanto o ônibus está em rota a tela não apaga. Em rota = viagem aberta no app de apontamento OU o carro andou nos últimos minutos. Fora disso a tela volta a apagar sozinha.</p>
    <label class="ck"><input type="checkbox" id="tLOn" ${T.tela_ligada_on?"checked":""}> Manter a tela ligada em rota</label>
    <div class="linha" style="max-width:520px;margin-top:6px"><span class="nota">Continua ligada depois que o carro para por</span><input type="number" id="tMin" min="1" max="120" value="${+T.tela_ligada_min}" style="max-width:90px"><span class="nota">minutos</span></div></div>
    ${ed?'<div class="box"><button class="btn" id="tSalvar" style="background:var(--brand);color:#fff;border-color:var(--brand)">Salvar</button> <span id="tMsg" class="msg"></span></div>':""}`;
  if(!ed)return;
  $("tAdd").onclick=()=>$("tFx").insertAdjacentHTML("beforeend",faixa({de:"00:00",ate:"00:00",pct:50}));
  $("tSalvar").onclick=async()=>{
    const fx=[...$("tFx").rows].map(tr=>{const o={};tr.querySelectorAll("[data-k]").forEach(i=>o[i.dataset.k]=i.dataset.k==="pct"?+i.value:i.value);return o}).filter(f=>f.de&&f.ate);
    msg("tMsg","Salvando…");
    try{await rpc("quiosque_tela",{p_token:TOKEN,p_cfg:{brilho_on:$("tBOn").checked,brilho:fx,tela_ligada_on:$("tLOn").checked,tela_ligada_min:+$("tMin").value}});msg("tMsg","Salvo. Os celulares pegam em até 30 min (ou na hora com o comando Recarregar configuração).")}
    catch(e){msg("tMsg",e.message,"err")}};
}
const linhaRota=r=>`<tr><td><input type="text" value="${esc(r.sigla)}" data-k="sigla"></td><td><input type="text" value="${esc(r.box||"")}" data-k="box" placeholder="—"></td><td><input type="text" value="${esc(r.nome_antigo)}" data-k="nome_antigo"></td><td><input type="text" value="${esc(r.grupo||"")}" data-k="grupo"></td><td><input type="number" value="${r.ordem??0}" data-k="ordem"></td><td><input type="checkbox" ${r.ativo!==false?"checked":""} data-k="ativo"></td><td><button class="btn sm" style="color:var(--red)" onclick="this.closest('tr').remove()">✕</button></td></tr>`;
function telaRotas(){
  const ed=A.edita;
  $("avqC").innerHTML=`<div class="box"><h2>Lista de rotas que passa no celular</h2>
    <p class="nota">Aparece embaixo dos avisos com "Mostrar lista de rotas". No celular: sigla grande, BOX (baia do terminal) e o nome antigo. Rola sozinha; quando o motorista toca, para até a tela inicial abrir de novo.<br>
    <b>Grupo</b> = título da seção (ADM, TURNO, CONTRATADAS). <b>Ordem</b> = posição na lista (não é o box). Box pode repetir e pode ser texto (ex.: área específica). Vazio = sem box.</p>
    <form class="f" onsubmit="return false"><label>Título da lista</label><input type="text" id="cTit" value="${esc(A.cfg.titulo_rotas||"")}">
    <label>Mostrar nome antigo até</label><div class="linha"><input type="date" id="cAte" value="${esc(A.cfg.nome_antigo_ate||"")}" style="max-width:180px"><span class="nota">Vazio = sempre mostra. Depois dessa data o celular mostra só a sigla.</span></div></form></div>
    <div class="box"><div style="display:flex;gap:6px;margin-bottom:8px;flex-wrap:wrap">${ed?'<button class="btn" id="rAdd">+ Rota</button><button class="btn" id="rSalvar" style="background:var(--brand);color:#fff;border-color:var(--brand)">Salvar lista</button>':""}<span id="rMsg" class="msg" style="margin:0"></span></div>
    <table class="rt"><thead><tr><th style="width:80px">Sigla</th><th style="width:90px">Box</th><th>Nome antigo</th><th style="width:150px">Grupo</th><th style="width:80px">Ordem</th><th style="width:50px">Ativa</th><th style="width:40px"></th></tr></thead><tbody id="rBody">${A.rotas.map(linhaRota).join("")}</tbody></table></div>`;
  if(!ed)return;
  $("rAdd").onclick=()=>{const n=$("rBody").rows.length+1;$("rBody").insertAdjacentHTML("beforeend",linhaRota({sigla:"R"+String(n).padStart(2,"0"),box:"",nome_antigo:"",grupo:"",ordem:900+n,ativo:true}))};
  $("rSalvar").onclick=async()=>{
    const rotas=[...$("rBody").rows].map(tr=>{const o={};tr.querySelectorAll("[data-k]").forEach(i=>o[i.dataset.k]=i.type==="checkbox"?i.checked:i.type==="number"?+i.value:i.value.trim());return o});
    msg("rMsg","Salvando…");
    try{await rpc("quiosque_rotas_salvar",{p_token:TOKEN,p_rotas:rotas,p_cfg:{titulo_rotas:$("cTit").value,nome_antigo_ate:$("cAte").value}});A=null;await carregarAvisos();SUB="rotas";desenharAvisos();msg("rMsg","Salvo.")}
    catch(e){msg("rMsg",e.message,"err")}};
}
})();
