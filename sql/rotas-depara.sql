-- De-para de nomes de rota: todo o histórico do BI passa a mostrar o nome atual da TFleet.
-- Nada é apagado: o nome que veio da TFleet fica em linha_original / linhapassageiro_original.
-- Rota renomeada de novo no futuro = 1 linha nova em rotas_depara + select rotas_aplicar_depara();
create table if not exists public.rotas_depara (
  chave text primary key,          -- nome antigo normalizado (maiúsculo, espaços únicos)
  nome_antigo text not null,
  nome_atual text not null,
  obs text,
  criado_em timestamptz default now()
);
alter table public.rotas_depara enable row level security;

create or replace function public._rota_chave(t text) returns text language sql immutable as
$$ select upper(regexp_replace(trim(t), '\s+', ' ', 'g')) $$;

-- segue a corrente (A→B→C) até 6 saltos
create or replace function public.rota_atual(t text) returns text language plpgsql stable security definer set search_path = public as $$
declare r text := t; n text; i int := 0;
begin
  if t is null then return null; end if;
  loop
    n := null;
    select nome_atual into n from rotas_depara where chave = _rota_chave(r);
    exit when n is null or n = r or i >= 6;
    r := n; i := i + 1;
  end loop;
  return r;
end $$;

-- troca nomes de rota dentro de qualquer JSON (configs de cercas, grupos etc.)
create or replace function public._rota_json(j jsonb) returns jsonb language sql stable as $$
  select case jsonb_typeof(j)
    when 'string' then to_jsonb(public.rota_atual(j #>> '{}'))
    when 'array' then coalesce((select jsonb_agg(public._rota_json(e) order by o) from jsonb_array_elements(j) with ordinality x(e, o)), '[]'::jsonb)
    when 'object' then coalesce((select jsonb_object_agg(k, public._rota_json(v)) from jsonb_each(j) x(k, v)), '{}'::jsonb)
    else j end
$$;

alter table public.viagens add column if not exists linha_original text;
alter table public.viagens_hist add column if not exists linha_original text;
alter table public.embarques add column if not exists linha_original text;
alter table public.embarques add column if not exists linhapassageiro_original text;

-- dado novo da coleta já entra com o nome atual
create or replace function public._rota_depara_trg() returns trigger language plpgsql as $$
declare n text;
begin
  n := public.rota_atual(new.linha);
  if n is distinct from new.linha then new.linha_original := new.linha; new.linha := n; end if;
  if tg_table_name = 'embarques' then
    n := public.rota_atual(new.linhapassageiro);
    if n is distinct from new.linhapassageiro then new.linhapassageiro_original := new.linhapassageiro; new.linhapassageiro := n; end if;
  end if;
  return new;
end $$;
drop trigger if exists rota_depara on public.viagens;
create trigger rota_depara before insert or update of linha on public.viagens for each row execute function public._rota_depara_trg();
drop trigger if exists rota_depara on public.viagens_hist;
create trigger rota_depara before insert or update of linha on public.viagens_hist for each row execute function public._rota_depara_trg();
drop trigger if exists rota_depara on public.embarques;
create trigger rota_depara before insert or update of linha, linhapassageiro on public.embarques for each row execute function public._rota_depara_trg();

-- aplica o de-para em todo o histórico e nas configs. Rodar de novo depois de cada linha nova no de-para.
create or replace function public.rotas_aplicar_depara() returns jsonb language plpgsql security definer set search_path = public as $$
declare a int; b int; c int; d int; e int;
begin
  create temp table if not exists _dp (chave text primary key, atual text) on commit drop;
  truncate _dp; insert into _dp select chave, rota_atual(nome_antigo) from rotas_depara;
  update viagens x set linha_original = coalesce(x.linha_original, x.linha), linha = d.atual from _dp d where _rota_chave(x.linha) = d.chave and x.linha <> d.atual; get diagnostics a = row_count;
  update viagens_hist x set linha_original = coalesce(x.linha_original, x.linha), linha = d.atual from _dp d where _rota_chave(x.linha) = d.chave and x.linha <> d.atual; get diagnostics b = row_count;
  update embarques x set linha_original = coalesce(x.linha_original, x.linha), linha = d.atual from _dp d where _rota_chave(x.linha) = d.chave and x.linha <> d.atual; get diagnostics c = row_count;
  update embarques x set linhapassageiro_original = coalesce(x.linhapassageiro_original, x.linhapassageiro), linhapassageiro = d.atual from _dp d where _rota_chave(x.linhapassageiro) = d.chave and x.linhapassageiro <> d.atual; get diagnostics d = row_count;
  -- configs que citam rota pelo nome
  update bi_cercas set horarios = _rota_json(horarios) where horarios is not null and horarios <> _rota_json(horarios);
  update bi_config set grupos = _rota_json(grupos), viagens_ideal = _rota_json(viagens_ideal);
  update bi_forms_rotas x set linha = d.atual from _dp d where _rota_chave(x.linha) = d.chave and x.linha <> d.atual;
  update bi_forms x set v_linha = d.atual from _dp d where _rota_chave(x.v_linha) = d.chave and x.v_linha <> d.atual; get diagnostics e = row_count;
  update vis_rotas_vigiadas x set linha = d.atual from _dp d where _rota_chave(x.linha) = d.chave and x.linha <> d.atual
    and not exists (select 1 from vis_rotas_vigiadas y where y.linha = d.atual and y.tipo is not distinct from x.tipo and y.prev is not distinct from x.prev);
  return jsonb_build_object('viagens', a, 'viagens_hist', b, 'embarques_linha', c, 'embarques_cadastro', d, 'forms', e);
end $$;
revoke all on function public.rotas_aplicar_depara() from public, anon, authenticated;

-- carga inicial: lista oficial R01–R41 (quiosque_rotas = Excel corrigido = TFleet)
insert into rotas_depara (chave, nome_antigo, nome_atual, obs)
select _rota_chave(nome_antigo), nome_antigo, sigla || ' - (' || nome_antigo || ')', 'lista R (16/12/2026)' from quiosque_rotas
on conflict (chave) do update set nome_atual = excluded.nome_atual;
insert into rotas_depara (chave, nome_antigo, nome_atual, obs)
select _rota_chave(sigla), sigla, sigla || ' - (' || nome_antigo || ')', 'sigla sozinha (15-16/12/2026)' from quiosque_rotas
on conflict (chave) do update set nome_atual = excluded.nome_atual;
-- renomeações antigas das contratadas (uma acaba no dia em que a outra começa)
insert into rotas_depara (chave, nome_antigo, nome_atual, obs) values
 ('CT1', 'CT1', 'CT1 - D3M MICRO', 'renomeada 08/10/2026'),
 ('CT2', 'CT2', 'CT2 - EGIS PRAD/FALNA', 'renomeada 08/10/2026'),
 ('CT4', 'CT4', 'CT4 - RBS', 'renomeada 08/10/2026'),
 ('CT3 GRSA + SODEXO', 'CT3 GRSA + SODEXO', 'CT3 GRSA - SODEXO', 'renomeada 13/11/2026'),
 ('CT5 - H&F 01', 'CT5 - H&F 01', 'CT5 - HF 01', 'renomeada 09/11/2026'),
 ('CT6 - H&F 02', 'CT6 - H&F 02', 'CT6 - HF 02', 'renomeada 09/11/2026'),
 ('SODEXO INDUSTRIAL', 'SODEXO INDUSTRIAL', 'CT7 - SODEXO INDUSTRIAL', 'renomeada 09/10/2026')
on conflict (chave) do nothing;

-- grupos do BI que usavam "começa com" (^CT, ^SUPERUS) também pegam o nome novo "R25 - (CT1 ...)"
update bi_config set grupos = (
  select jsonb_agg(case
    when g->>'nome' = 'ADM' and coalesce(g->>'excluir','') !~ '\(CT' then jsonb_set(g, '{excluir}', to_jsonb(trim(both ', ' from coalesce(g->>'excluir','') || ', (CT'))))
    when g->>'nome' = 'CT (terceiras)' and coalesce(g->>'contem','') !~ '\(CT' then jsonb_set(g, '{contem}', to_jsonb(trim(both ', ' from coalesce(g->>'contem','') || ', (SUPERUS, (CT'))))
    else g end order by o)
  from jsonb_array_elements(grupos) with ordinality x(g, o))
where id = 1 and grupos is not null and jsonb_typeof(grupos) = 'array';

select public.rotas_aplicar_depara();
