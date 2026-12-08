-- =====================================================================================================
-- BI · Tempo de rota: trajeto completo guardado (07/12/2026)
-- O GPS completo fica só ~5 dias no Supabase; depois vira "GPS enxuto" (1 ponto a cada 5 min) e o mapa da rota
-- fica cortando as quadras. Aqui, ao calcular as cercas de um dia com GPS completo, guardamos só o trecho de cada
-- viagem entre a cerca 1 (saída da garagem) e a cerca 2 (saída da cidade), 1 ponto a cada 10 s.
-- Tamanho: ~40 viagens/dia × ~300 pontos ≈ 0,3–0,6 MB/dia (jsonb comprimido). Fica 120 dias.
-- Também agenda o cálculo das cercas do dia anterior às 04:00 (Belém), para não depender de alguém abrir o painel.
-- =====================================================================================================
create table if not exists public.bi_tr_trilha (
  frota   text not null,
  ini     timestamptz not null,
  fim     timestamptz not null,
  dia     date not null,
  pontos  jsonb not null,          -- [[lat, lon, epoch], ...]
  primary key (frota, ini)
);
alter table public.bi_tr_trilha enable row level security;
revoke all on public.bi_tr_trilha from anon, authenticated;

create or replace function public._bi_tr_guardar(p_dia date, p_cercas bigint[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  if to_regclass('pg_temp._bi_s') is null then return 0; end if;
  with pts as (
    select c.id, trim(h->>'roteiro') as roteiro, coalesce(nullif(h->>'ordem', '')::int, 1) as ordem
    from bi_cercas c cross join jsonb_array_elements(coalesce(c.horarios, '[]'::jsonb)) h
    where c.ativo and c.finalidade = 'roteiro' and upper(coalesce(h->>'roteiro', '')) like '%TEMPO DE ROTA%'),
  rt as (
    select r.roteiro,
           (select id from pts where roteiro = r.roteiro order by ordem, id limit 1) as a_id,
           (select id from pts where roteiro = r.roteiro order by ordem desc, id desc limit 1) as b_id
    from (select distinct roteiro from pts) r),
  pas as (
    select distinct on (e.frota, s.ini) e.frota, s.ini, e.ts as fim
    from rt join bi_cerca_eventos e on e.cerca_id = rt.b_id and e.tipo = 'entrada' and e.dia = p_dia
    cross join lateral (select max(a.ts) as ini from bi_cerca_eventos a
                        where a.cerca_id = rt.a_id and a.tipo = 'saida' and a.frota = e.frota
                          and a.ts < e.ts and a.ts > e.ts - interval '3 hours') s
    where rt.a_id <> rt.b_id and rt.b_id = any (p_cercas) and s.ini is not null
    order by e.frota, s.ini, e.ts),
  -- VOLTA (08/12): saída da cerca 2 → entrada na cerca 1
  pasv as (
    select distinct on (e.frota, s.ini) e.frota, s.ini, e.ts as fim
    from rt join bi_cerca_eventos e on e.cerca_id = rt.a_id and e.tipo = 'entrada' and e.dia = p_dia
    cross join lateral (select max(a.ts) as ini from bi_cerca_eventos a
                        where a.cerca_id = rt.b_id and a.tipo = 'saida' and a.frota = e.frota
                          and a.ts < e.ts and a.ts > e.ts - interval '3 hours') s
    where rt.a_id <> rt.b_id and rt.a_id = any (p_cercas) and s.ini is not null
    order by e.frota, s.ini, e.ts),
  pt as (
    select distinct on (p.frota, p.ini, floor(extract(epoch from s.ts) / 10)) p.frota, p.ini, p.fim, s.ts, s.lat, s.lon
    from (select * from pas union select * from pasv) p join _bi_s s on s.frota = p.frota and s.ts between p.ini - interval '2 minutes' and p.fim + interval '2 minutes'
    order by p.frota, p.ini, floor(extract(epoch from s.ts) / 10), s.ts)
  insert into bi_tr_trilha (frota, ini, fim, dia, pontos)
  select frota, ini, min(fim), p_dia,
         jsonb_agg(jsonb_build_array(round(lat::numeric, 6), round(lon::numeric, 6), floor(extract(epoch from ts))::bigint) order by ts)
  from pt group by frota, ini
  having count(*) >= 3
  on conflict (frota, ini) do update set fim = excluded.fim, dia = excluded.dia, pontos = excluded.pontos;
  get diagnostics n = row_count;
  delete from bi_tr_trilha where dia < current_date - 120;
  return n;
end $$;
revoke all on function public._bi_tr_guardar(date, bigint[]) from public, anon, authenticated;

-- mapa da rota: usa o trajeto guardado quando existir; senão o GPS que houver
create or replace function public.bi_trilha_rota(p_token text, p_frota text, p_de timestamptz, p_ate timestamptz, p_cercas bigint[])
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token); f text := public.normaliza_tag(p_frota); g jsonb;
begin
  if p_ate - p_de > interval '6 hours' then raise exception 'Janela grande demais (máximo 6 horas).'; end if;
  select pontos into g from bi_tr_trilha where frota = f and ini between p_de and p_ate order by ini limit 1;
  return json_build_object(
    'guardado', g is not null,
    'pontos', case when g is not null then
                (select coalesce(json_agg(json_build_object('ts', to_timestamp((x->>2)::bigint), 'lat', (x->>0)::float8, 'lon', (x->>1)::float8)), '[]'::json)
                 from jsonb_array_elements(g) x)
              else
               (select coalesce(json_agg(json_build_object('ts', ts, 'lat', lat, 'lon', lon) order by ts), '[]'::json)
                from (select ts, lat, lon,
                             public._bi_pulo(lag(lat) over v, lag(lon) over v, lag(ts) over v, lat, lon, ts,
                                             lead(lat) over v, lead(lon) over v, lead(ts) over v) as pulo
                      from public._bi_gps_frota(f, p_de, p_ate)
                      window v as (order by ts)) x
                where not x.pulo) end,
    'cercas', (select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'cor', cor, 'pontos', pontos)), '[]'::json)
               from bi_cercas where id = any (p_cercas)));
end $$;
grant execute on function public.bi_trilha_rota(text, text, timestamptz, timestamptz, bigint[]) to anon, authenticated;

-- todo dia 04:00 (Belém = 07:00 UTC) calcula as cercas de ontem com o GPS completo (e guarda os trajetos)
select cron.unschedule('bi-cercas-ontem') where exists (select 1 from cron.job where jobname = 'bi-cercas-ontem');
select cron.schedule('bi-cercas-ontem', '0 7 * * *',
  $c$set statement_timeout = '10min'; select public._bi_processar_dia(public._bi_hoje() - 1, array(select id from public.bi_cercas where ativo));$c$);
notify pgrst, 'reload schema';
