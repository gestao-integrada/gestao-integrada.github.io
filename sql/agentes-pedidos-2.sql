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
