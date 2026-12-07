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
  pt as (
    select distinct on (p.frota, p.ini, floor(extract(epoch from s.ts) / 10)) p.frota, p.ini, p.fim, s.ts, s.lat, s.lon
    from pas p join _bi_s s on s.frota = p.frota and s.ts between p.ini - interval '2 minutes' and p.fim + interval '2 minutes'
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

create or replace function public._bi_processar_dia(p_dia date, p_cercas bigint[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int; ini timestamptz := (p_dia::timestamp at time zone 'America/Belem'); denso boolean := true;
begin
  delete from bi_cerca_eventos where dia = p_dia and cerca_id = any (p_cercas);
  -- origem do GPS: samples (leitura completa, últimos 7 dias); se o dia já saiu de samples (arquivo-amostras.sql),
  -- usa samples_gps (GPS enxuto: andando todo ponto, parado 1 a cada 5 min → entrada/saída menos precisa)
  create temp table if not exists _bi_raw (device_id text, frota text, ts timestamptz, lat float8, lon float8) on commit drop;
  truncate _bi_raw;
  insert into _bi_raw
    select device_id, null, ts, lat, lon from samples
    where ts >= ini - interval '1 hour' and ts < ini + interval '1 day'
      and lat is not null and lon is not null and not (lat = 0 and lon = 0);
  if not exists (select 1 from _bi_raw where ts >= ini) and to_regclass('public.samples_gps') is not null then
    denso := false;
    truncate _bi_raw;
    insert into _bi_raw
      select device_id, frota, ts, lat, lon from samples_gps
      where ts >= ini - interval '1 hour' and ts < ini + interval '1 day' and not (lat = 0 and lon = 0);
  else
    -- frota (número do ônibus) uma vez por celular
    update _bi_raw r set frota = d.frota
      from (select device_id, public.normaliza_tag(max(device_name)) as frota from samples
            where ts >= ini - interval '1 hour' and ts < ini + interval '1 day' and device_name is not null
            group by device_id) d
     where d.device_id = r.device_id;
  end if;
  create temp table if not exists _bi_s (device_id text, frota text, ts timestamptz, lat float8, lon float8,
                                         ts0 timestamptz, lat0 float8, lon0 float8) on commit drop;
  truncate _bi_s;
  insert into _bi_s
    select device_id, frota, ts, lat, lon, lag(ts) over w, lag(lat) over w, lag(lon) over w
    from (select * from (
            select device_id, frota, ts, lat, lon,
                   public._bi_pulo(lag(lat) over v, lag(lon) over v, lag(ts) over v, lat, lon, ts,
                                   lead(lat) over v, lead(lon) over v, lead(ts) over v) as pulo
            from _bi_raw
            window v as (partition by device_id order by ts)) a
          where not a.pulo) b
    window w as (partition by device_id order by ts);
  delete from _bi_s where ts < ini;
  -- caixa da cerca alargada pela margem (metros → graus)
  with mg as (select coalesce((select margem_m from bi_config where id = 1), 30)::float8 as m),
  c as (select id, poly, mg.m, finalidade,
               lat_min - mg.m / 110540.0 as lat_min, lat_max + mg.m / 110540.0 as lat_max,
               lon_min - mg.m / (111320.0 * cos(radians(lat_min))) as lon_min, lon_max + mg.m / (111320.0 * cos(radians(lat_min))) as lon_max
        from bi_cercas, mg where id = any (p_cercas) and poly is not null),
  p as (
    select c.id as cid, s.device_id, s.frota, s.ts, s.ts0, c.finalidade,
           (s.lat  between c.lat_min and c.lat_max and s.lon  between c.lon_min and c.lon_max
            and (public._bi_dentro(s.lat, s.lon, c.poly) or public._bi_dist_m(s.lat, s.lon, c.poly) <= c.m)) as dentro,
           (s.lat0 between c.lat_min and c.lat_max and s.lon0 between c.lon_min and c.lon_max
            and (public._bi_dentro(s.lat0, s.lon0, c.poly) or public._bi_dist_m(s.lat0, s.lon0, c.poly) <= c.m)) as antes
    from _bi_s s join c on s.frota is not null
      and ((s.lat  between c.lat_min and c.lat_max and s.lon  between c.lon_min and c.lon_max)
        or (s.lat0 between c.lat_min and c.lat_max and s.lon0 between c.lon_min and c.lon_max))
  )
  insert into bi_cerca_eventos (cerca_id, dia, frota, device_id, tipo, ts, gap_min)
  select cid, p_dia, frota, device_id, case when dentro then 'entrada' else 'saida' end,
         -- roteirização com GPS espaçado (dias antigos, 1 ponto a cada 5 min): hora = meio do intervalo (estimada)
         case when finalidade = 'roteiro' and ts - ts0 > interval '3 minutes' then ts0 + (ts - ts0) / 2 else ts end,
         round((extract(epoch from ts - ts0) / 60.0)::numeric, 1)
  from p where dentro is distinct from coalesce(antes, false)   -- 1ª posição do celular já dentro da cerca = entrada
  on conflict do nothing;
  get diagnostics n = row_count;
  -- cercas de roteirização: o ônibus passa rápido e o GPS pode "pular" a cerca (ex.: 06:42:10 antes e 06:42:55 depois).
  -- Se o trecho entre duas posições seguidas (até 3 min) atravessa a cerca, grava entrada/saída na hora interpolada.
  with mg as (select coalesce((select margem_m from bi_config where id = 1), 30)::float8 as m),
  c as (select id, poly, mg.m,
               lat_min - 250 / 110540.0 as lat_min, lat_max + 250 / 110540.0 as lat_max,
               lon_min - 250 / (111320.0 * cos(radians(lat_min))) as lon_min, lon_max + 250 / (111320.0 * cos(radians(lat_min))) as lon_max
        from bi_cercas, mg where id = any (p_cercas) and finalidade = 'roteiro' and poly is not null and cardinality(poly) >= 6),
  sg as (
    select c.id as cid, c.poly, case when s.ts - s.ts0 > interval '3 minutes' then greatest(c.m, 250) else c.m end as m, s.device_id, s.frota, s.ts, s.ts0, s.lat, s.lon, s.lat0, s.lon0, public._bi_m(s.lat0, s.lon0, s.lat, s.lon) as d
    from _bi_s s join c on s.frota is not null and s.ts0 is not null and s.ts - s.ts0 <= interval '12 minutes'
      and least(s.lat, s.lat0) <= c.lat_max and greatest(s.lat, s.lat0) >= c.lat_min
      and least(s.lon, s.lon0) <= c.lon_max and greatest(s.lon, s.lon0) >= c.lon_min
    where not (public._bi_dentro(s.lat, s.lon, c.poly) or public._bi_dist_m(s.lat, s.lon, c.poly) <= c.m)
      and not (public._bi_dentro(s.lat0, s.lon0, c.poly) or public._bi_dist_m(s.lat0, s.lon0, c.poly) <= c.m)
      -- cuidado: com margem de 250 m a ponta pode estar "perto"; nesse caso o evento normal já cobre
      ),
  hit as (
    select sg.cid, sg.device_id, sg.frota, sg.ts, sg.ts0, min(k)::float8 / nn.n as kmin, max(k)::float8 / nn.n as kmax
    from sg cross join lateral (select greatest(2, least(80, ceil(sg.d / 15.0)))::int as n) nn
    cross join lateral generate_series(1, nn.n - 1) k
    where public._bi_dentro(sg.lat0 + (sg.lat - sg.lat0) * k / nn.n, sg.lon0 + (sg.lon - sg.lon0) * k / nn.n, sg.poly)
       or public._bi_dist_m(sg.lat0 + (sg.lat - sg.lat0) * k / nn.n, sg.lon0 + (sg.lon - sg.lon0) * k / nn.n, sg.poly) <= sg.m
    group by sg.cid, sg.device_id, sg.frota, sg.ts, sg.ts0, nn.n)
  insert into bi_cerca_eventos (cerca_id, dia, frota, device_id, tipo, ts, gap_min)
  select cid, p_dia, frota, device_id, t.tipo, t.ts, round((extract(epoch from h.ts - h.ts0) / 60.0)::numeric, 1)
  from hit h cross join lateral (values ('entrada', h.ts0 + (h.ts - h.ts0) * h.kmin),
                                         ('saida', h.ts0 + (h.ts - h.ts0) * h.kmax + interval '1 second')) t(tipo, ts)
  where t.ts >= ini
  on conflict do nothing;
  -- tempo de rota: guarda o trajeto completo entre as 2 cercas enquanto o GPS ainda é o completo (bi-tempo-rota-trilha.sql)
  if denso and to_regprocedure('public._bi_tr_guardar(date, bigint[])') is not null then
    perform public._bi_tr_guardar(p_dia, p_cercas);
  end if;
  insert into bi_cerca_dias (cerca_id, dia, processado_em, frotas)
  select x, p_dia, now(), coalesce((select array_agg(distinct frota) from _bi_s where frota is not null), '{}')
  from unnest(p_cercas) x
  on conflict (cerca_id, dia) do update set processado_em = now(), frotas = excluded.frotas;
  return n;
end $$;
revoke execute on function public._bi_processar_dia(date, bigint[]) from public, anon, authenticated;

-- recalcula 01/12 a hoje (GPS completo) e guarda os trajetos
set statement_timeout = '10min';
select d::date as dia, public._bi_processar_dia(d::date, array[22::bigint, 23]) as eventos,
       (select count(*) from public.bi_tr_trilha t where t.dia = d::date) as trajetos
from generate_series('2026-12-01'::date, current_date, interval '1 day') d;
