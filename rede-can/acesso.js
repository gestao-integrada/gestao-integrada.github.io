// Login da Central para esta página: a mesma senha e a mesma sessão do BI, do DDS e da Telemetria.
// O conteúdo só aparece depois que a sessão é conferida no banco.
{
const SB_URL="https://orhuxmsrdnugpogvtnbg.supabase.co",SB_KEY="sb_publishable_Hu4Ns0jDTesWzDmVseAl_Q_ubCJa5wL",K_SESS="tf_bi";
const ler=k=>{try{return JSON.parse(localStorage.getItem(k)||"null")}catch(e){return null}};
const gravar=(k,v)=>{try{localStorage.setItem(k,JSON.stringify(v))}catch(e){}};
async function rpc(fn,corpo){
  const r=await fetch(SB_URL+"/rest/v1/rpc/"+fn,{method:"POST",headers:{apikey:SB_KEY,Authorization:"Bearer "+SB_KEY,"Content-Type":"application/json"},body:JSON.stringify(corpo),signal:AbortSignal.timeout(10000)});
  const j=await r.json().catch(()=>null);
  if(!r.ok)throw new Error((j&&j.message)||"Erro "+r.status);
  return j;
}
const login=document.getElementById("login"),conteudo=document.getElementById("conteudo"),msg=document.getElementById("loginMsg"),senha=document.getElementById("loginSenha");
const abrir=()=>{login.hidden=true;conteudo.hidden=false};
document.getElementById("loginForm").addEventListener("submit",async e=>{
  e.preventDefault();msg.textContent="Entrando…";
  try{
    const r=await rpc("bi_entrar",{p_senha:senha.value});
    if(!r||r.erro){msg.textContent=(r&&r.erro)||"O banco não respondeu. Tente de novo.";return}
    gravar(K_SESS,{token:r.token,nome:r.nome});abrir();
  }catch(erro){msg.textContent="Não consegui entrar: "+erro.message}
});
(async()=>{
  for(const s of [K_SESS,"tf_sessao","tf_solicitacoes"].map(ler)){
    if(!s||!s.token)continue;
    try{const q=await rpc("bi_sessao",{p_token:s.token});if(q&&!q.erro)return abrir()}catch(e){}
  }
  login.hidden=false;senha.focus();
})();
}
