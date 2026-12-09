-- Escritório, parte 2 (09/12): resposta aparece no agente até você apertar "OK, confirmei".
-- Idempotente. Rodar depois de sql/agentes-pedidos.sql.
alter table public.agentes_pedidos add column if not exists visto_em timestamptz;
alter table public.agentes_pedidos add column if not exists quem text references public.agentes(id);
-- pedidos antigos já respondidos contam como vistos
update public.agentes_pedidos set visto_em = coalesce(visto_em, now()) where status in ('feito','erro','cancelado') and visto_em is null and id <= 13;

drop function if exists public.pedidos_listar(text);
create or replace function public.pedidos_listar(p_pin text)
returns table (id bigint, criado_em timestamptz, para text, texto text, status text, resposta text, atualizado_em timestamptz, quem text, visto_em timestamptz)
language plpgsql volatile security definer set search_path = public as $$
begin
  if not escritorio_pin_ok(p_pin) then return; end if;
  return query select p.id,p.criado_em,p.para,p.texto,p.status,p.resposta,p.atualizado_em,p.quem,p.visto_em
    from agentes_pedidos p order by p.criado_em desc limit 30;
end $$;
revoke execute on function public.pedidos_listar(text) from public;
grant execute on function public.pedidos_listar(text) to anon, authenticated;

-- você aperta "OK, confirmei" na tela
create or replace function public.pedido_visto(p_pin text, p_id bigint) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not escritorio_pin_ok(p_pin) then return false; end if;
  update agentes_pedidos set visto_em = now() where id = p_id and visto_em is null;
  return true;
end $$;
revoke execute on function public.pedido_visto(text,bigint) from public;
grant execute on function public.pedido_visto(text,bigint) to anon, authenticated;

-- Chefe (robô) marca andamento/resultado; p_quem = agente que executou (o balão aparece nele)
drop function if exists public.pedido_status(bigint,text,text);
create or replace function public.pedido_status(p_id bigint, p_status text, p_resposta text default null, p_quem text default null) returns void
language sql security definer set search_path = public as $$
  update agentes_pedidos set status = p_status, resposta = coalesce(p_resposta, resposta),
    quem = coalesce(p_quem, quem), atualizado_em = now() where id = p_id;
$$;
revoke execute on function public.pedido_status(bigint,text,text,text) from public, anon, authenticated;
-- Escritório dos agentes: "achados" reais de todo o sistema (só contagens, sem dados pessoais).
-- Retorna [{agente, nivel: voce|sozinho|ok, texto}]. Lido pela página /escritorio/ a cada 2 min.
create or replace function public.escritorio_achados()
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare
  r jsonb:='[]'; agora timestamptz:=now(); h int:=extract(hour from now() at time zone 'America/Belem');
  dsem int:=extract(isodow from now() at time zone 'America/Belem'); util bool; dia bool;
  t timestamptz; n int; m int;
begin
  util:= dsem<=5 and h between 7 and 17; dia:= h between 6 and 21;
  -- Monitor (celulares)
  select max(received_at) into t from samples;
  if t is null or agora-t>interval '20 min' then r:=r||jsonb_build_object('agente','operacao','nivel','voce','texto','Monitor parou de receber dados dos celulares há '||coalesce(round(extract(epoch from agora-t)/60)::text||' min','muito tempo')||'.');
  else r:=r||jsonb_build_object('agente','operacao','nivel','ok','texto','Monitor recebendo dados (último às '||to_char(t at time zone 'America/Belem','HH24:MI')||').'); end if;
  -- API TFleet (coleta do BI)
  select max(processado_em) into t from bi_coleta_log where status=200;
  select count(*) into n from bi_coleta_log where disparado_em>agora-interval '2 h' and (status is null or status<>200) and processado_em is not null;
  if dia and (t is null or agora-t>interval '45 min') then r:=r||jsonb_build_object('agente','bi','nivel','voce','texto','Coleta da API TFleet parada: última com sucesso às '||coalesce(to_char(t at time zone 'America/Belem','DD/MM HH24:MI'),'—')||'.');
  elsif n>0 then r:=r||jsonb_build_object('agente','bi','nivel','sozinho','texto',n||' coleta(s) da API TFleet falharam nas últimas 2 h; o robô tenta de novo sozinho.');
  else r:=r||jsonb_build_object('agente','bi','nivel','ok','texto','API TFleet ok (última coleta às '||to_char(t at time zone 'America/Belem','HH24:MI')||').'); end if;
  -- Forms dos motoristas
  select max(recebido_em) into t from bi_forms;
  if util and (t is null or agora-t>interval '1 day') then r:=r||jsonb_build_object('agente','bi','nivel','voce','texto','Forms dos motoristas sem respostas novas desde '||coalesce(to_char(t at time zone 'America/Belem','DD/MM HH24:MI'),'—')||'.'); end if;
  -- WhatsApp (Evolution + n8n)
  select max(recebido_em) into t from whatsapp_msgs;
  if util and (t is null or agora-t>interval '4 h') then r:=r||jsonb_build_object('agente','operacao','nivel','voce','texto','Grupo do WhatsApp sem mensagem nova há '||coalesce(round(extract(epoch from agora-t)/3600)::text||' h','muito tempo')||': ver se a Evolution/n8n está no ar.'); end if;
  -- Totem
  select max(ts) into t from totem_amostras;
  if t is not null and util and agora-t>interval '30 min' then r:=r||jsonb_build_object('agente','operacao','nivel','voce','texto','Totem sem sinal desde '||to_char(t at time zone 'America/Belem','DD/MM HH24:MI')||'.'); end if;
  -- Vistorias
  select count(*) into n from vistorias where received_at>=date_trunc('day',agora at time zone 'America/Belem') at time zone 'America/Belem';
  if dsem<=5 and h>=12 and n=0 then r:=r||jsonb_build_object('agente','operacao','nivel','voce','texto','Nenhuma vistoria (CHECK BDV) registrada hoje.');
  elsif n>0 then r:=r||jsonb_build_object('agente','operacao','nivel','ok','texto',n||' vistoria(s) hoje.'); end if;
  -- Ocorrências
  select count(*) into n from ocorrencias where status in ('aberta','em_andamento') and criado_em<agora-interval '3 days';
  select count(*) into m from ocorrencias where status in ('aberta','em_andamento');
  if n>0 then r:=r||jsonb_build_object('agente','operacao','nivel','voce','texto',n||' de '||m||' ocorrências abertas estão paradas há mais de 3 dias.'); end if;
  select count(*) into n from ocorrencias where greatest(aviso_enviado_em,pergunta_em,procedimento_em)>agora-interval '2 days' and coalesce(aviso_erro,pergunta_erro,procedimento_erro) is not null;
  if n>0 then r:=r||jsonb_build_object('agente','dev','nivel','voce','texto',n||' aviso(s) de ocorrência deram erro ao enviar nos últimos 2 dias.'); end if;
  -- Demandas a fornecedores
  select count(*) into n from sol_cartoes where prazo<(agora at time zone 'America/Belem')::date and coalesce(status,'') not in ('Entregue','Cancelado');
  if n>0 then r:=r||jsonb_build_object('agente','redator','nivel','voce','texto',n||' demanda(s) a fornecedores com prazo vencido no quadro de Demandas.'); end if;
  select count(*) into n from sol_cartoes where status='Sem resposta';
  if n>0 then r:=r||jsonb_build_object('agente','redator','nivel','sozinho','texto',n||' demanda(s) sem resposta do fornecedor: o robô reenvia a cobrança.'); end if;
  -- Eventos com prazo vencido: retirado a pedido do Mizael (09/12), não precisa controlar aqui.
  -- Aberturas erradas
  select count(*) into n from abt_casos where situacao='aberto' and data_local>=(agora at time zone 'America/Belem')::date-7;
  select count(*) into m from abt_casos where situacao='aberto';
  if m>0 then r:=r||jsonb_build_object('agente','bi','nivel',case when n>0 then 'voce' else 'sozinho' end,'texto',m||' abertura(s) de viagem errada sem tratar ('||n||' nos últimos 7 dias).'); end if;
  -- Arquivo de amostras (Drive)
  select max(ts) into t from arq_log;
  if t is null or agora-t>interval '30 h' then r:=r||jsonb_build_object('agente','dev','nivel','voce','texto','Arquivamento diário das amostras não roda desde '||coalesce(to_char(t at time zone 'America/Belem','DD/MM HH24:MI'),'—')||'.'); end if;
  -- Pedidos do Escritório
  select count(*) into n from agentes_pedidos where status='novo' and criado_em<agora-interval '70 min';
  if n>0 then r:=r||jsonb_build_object('agente','chefe','nivel','voce','texto',n||' pedido(s) seu(s) esperando há mais de 1 h: me chame no chat do projeto.'); end if;
  return r;
end $$;
revoke all on function public.escritorio_achados() from public;
grant execute on function public.escritorio_achados() to anon, authenticated;
