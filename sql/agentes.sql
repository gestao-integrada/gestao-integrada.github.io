-- Escritório dos agentes: status ao vivo de cada agente (página /escritorio/)
-- Idempotente. Leitura pública (anon), escrita só pela função agente_set (via conector, papel postgres).
create table if not exists public.agentes (
  id text primary key,
  nome text not null,
  papel text not null,
  ordem int not null default 0,
  estado text not null default 'parado' check (estado in ('parado','trabalhando','revisando','esperando','erro')),
  tarefa text,
  passo text,
  progresso int check (progresso between 0 and 100),
  atualizado_em timestamptz not null default now()
);
create table if not exists public.agentes_eventos (
  id bigserial primary key,
  agente_id text not null references public.agentes(id),
  estado text not null,
  texto text not null,
  criado_em timestamptz not null default now()
);
create index if not exists agentes_eventos_criado_idx on public.agentes_eventos (criado_em desc);

alter table public.agentes enable row level security;
alter table public.agentes_eventos enable row level security;
drop policy if exists agentes_ler on public.agentes;
create policy agentes_ler on public.agentes for select to anon, authenticated using (true);
drop policy if exists agentes_eventos_ler on public.agentes_eventos;
create policy agentes_eventos_ler on public.agentes_eventos for select to anon, authenticated using (true);
revoke insert, update, delete on public.agentes, public.agentes_eventos from anon, authenticated;

create or replace function public.agente_set(p_id text, p_estado text, p_tarefa text default null, p_passo text default null, p_progresso int default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  update agentes set estado = p_estado,
    tarefa = case when p_estado = 'parado' then null else coalesce(p_tarefa, tarefa) end,
    passo = case when p_estado = 'parado' then null else p_passo end,
    progresso = case when p_estado = 'parado' then null else p_progresso end,
    atualizado_em = now()
  where id = p_id;
  if not found then raise exception 'agente % não existe', p_id; end if;
  insert into agentes_eventos (agente_id, estado, texto)
  values (p_id, p_estado, coalesce(p_passo, p_tarefa, p_estado));
end $$;
revoke execute on function public.agente_set(text,text,text,text,int) from public, anon, authenticated;

insert into public.agentes (id, nome, papel, ordem) values
  ('chefe','Chefe','Divide e entrega',1),
  ('dev','Desenvolvedor','Código, páginas, APK',2),
  ('bi','Dados/BI','SQL, indicadores, DDS',3),
  ('operacao','Operação','Alertas, rotas, celulares',4),
  ('redator','Redator','E-mails e relatórios',5),
  ('analista','Analista','Revisa antes de publicar',6)
on conflict (id) do update set nome = excluded.nome, papel = excluded.papel, ordem = excluded.ordem;

-- Uso pelos agentes (exemplo):
-- select agente_set('bi','trabalhando','DDS de hoje','Somando ocupação por turno',40);
-- select agente_set('bi','parado');
