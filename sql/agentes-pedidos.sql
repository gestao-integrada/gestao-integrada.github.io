-- Pedidos feitos direto na tela do Escritório (caixa "Falar com o Chefe" e comandos dos agentes).
-- Idempotente. Escrita e leitura só por RPC com a senha própria do Escritório (hash com sal, 10 erros/hora bloqueiam).
create table if not exists public.agentes_pedidos (
  id bigserial primary key,
  criado_em timestamptz not null default now(),
  para text not null default 'chefe' references public.agentes(id),
  texto text not null check (length(texto) between 3 and 2000),
  status text not null default 'novo' check (status in ('novo','em_andamento','feito','erro','cancelado')),
  resposta text,
  atualizado_em timestamptz not null default now()
);
create index if not exists agentes_pedidos_status_idx on public.agentes_pedidos (status, criado_em);
alter table public.agentes_pedidos enable row level security;
revoke all on public.agentes_pedidos from anon, authenticated;

-- Senha PRÓPRIA do Escritório (8 dígitos), guardada só como hash com sal; sem senha padrão.
create table if not exists public.escritorio_segredo (id int primary key default 1 check (id = 1), salt text not null, hash text not null);
create table if not exists public.escritorio_falhas (em timestamptz not null default now());
alter table public.escritorio_segredo enable row level security;
alter table public.escritorio_falhas enable row level security;
revoke all on public.escritorio_segredo, public.escritorio_falhas from anon, authenticated;
-- (a senha é gravada à parte: insert into escritorio_segredo(salt,hash) values (...) on conflict (id) do update ...)

drop function if exists public.escritorio_pin_ok(text);
create or replace function public.escritorio_pin_ok(p_pin text) returns boolean
language plpgsql volatile security definer set search_path = public as $$
declare v record;
begin
  delete from escritorio_falhas where em < now() - interval '1 day';
  if (select count(*) from escritorio_falhas where em > now() - interval '1 hour') >= 10 then
    raise exception 'Muitas tentativas com senha errada. Espere 1 hora.'; end if;
  select salt, hash into v from escritorio_segredo where id = 1;
  if v.hash is null then raise exception 'Senha do Escritório não configurada'; end if;
  if encode(sha256(convert_to(v.salt || coalesce(p_pin,''),'UTF8')),'hex') = v.hash then return true; end if;
  insert into escritorio_falhas default values;
  return false;
end $$;
revoke execute on function public.escritorio_pin_ok(text) from public, anon, authenticated;

create or replace function public.escritorio_login(p_pin text) returns text
language plpgsql volatile security definer set search_path = public as $$
begin
  return case when escritorio_pin_ok(p_pin) then 'ok' else 'senha errada' end;
end $$;
revoke execute on function public.escritorio_login(text) from public;
grant execute on function public.escritorio_login(text) to anon, authenticated;

create or replace function public.pedido_novo(p_pin text, p_para text, p_texto text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not escritorio_pin_ok(p_pin) then return -1; end if; -- sem exception: a falha fica registrada
  if (select count(*) from agentes_pedidos where criado_em > now() - interval '1 hour') >= 30 then
    raise exception 'Muitos pedidos na última hora'; end if;
  insert into agentes_pedidos (para, texto) values (coalesce(nullif(p_para,''),'chefe'), trim(p_texto)) returning id into v_id;
  insert into agentes_eventos (agente_id, estado, texto) values ('chefe','esperando','Pedido novo #'||v_id||' para '||coalesce(nullif(p_para,''),'chefe'));
  return v_id;
end $$;
revoke execute on function public.pedido_novo(text,text,text) from public;
grant execute on function public.pedido_novo(text,text,text) to anon, authenticated;

drop function if exists public.pedidos_listar(text);
create or replace function public.pedidos_listar(p_pin text)
returns table (id bigint, criado_em timestamptz, para text, texto text, status text, resposta text, atualizado_em timestamptz)
language plpgsql volatile security definer set search_path = public as $$
begin
  if not escritorio_pin_ok(p_pin) then return; end if;
  return query select p.id,p.criado_em,p.para,p.texto,p.status,p.resposta,p.atualizado_em
    from agentes_pedidos p order by p.criado_em desc limit 30;
end $$;
revoke execute on function public.pedidos_listar(text) from public;
grant execute on function public.pedidos_listar(text) to anon, authenticated;

-- Usada pelo Chefe (robô agendado, via conector): marca andamento/resultado
create or replace function public.pedido_status(p_id bigint, p_status text, p_resposta text default null) returns void
language sql security definer set search_path = public as $$
  update agentes_pedidos set status = p_status, resposta = coalesce(p_resposta, resposta), atualizado_em = now() where id = p_id;
$$;
revoke execute on function public.pedido_status(bigint,text,text) from public, anon, authenticated;
