-- =====================================================================================================
-- BI · Tempo de rota: trazer de volta do Drive o GPS completo dos dias antigos (07/12/2026)
-- O robô bi-tempo-rota-drive.gs abre amostras-AAAA-MM-DD.csv.gz, manda só 04:00–09:30 (1 ponto a cada 10 s)
-- para bi_tr_raw, recalcula as cercas do TEMPO DE ROTA do dia (guardando o trajeto em bi_tr_trilha) e apaga o bruto.
-- =====================================================================================================
create table if not exists public.bi_tr_raw (
  dia date not null, device_id text not null, device_name text, ts timestamptz not null, lat float8 not null, lon float8 not null);
create index if not exists bi_tr_raw_dia on public.bi_tr_raw (dia);
alter table public.bi_tr_raw enable row level security;
revoke all on public.bi_tr_raw from anon, authenticated;

create or replace function public.bi_tr_dias_drive(p_chave text) returns json
language plpgsql security definer set search_path = public as $$
begin
  perform public._arq_chave(p_chave);
  -- dias que só têm GPS enxuto e ainda não têm trajeto guardado (de 10/11 em diante)
  return (select coalesce(json_agg(d::date order by d desc), '[]'::json)
          from generate_series('2026-11-10'::date, public._bi_hoje() - 1, interval '1 day') d
          where not exists (select 1 from bi_tr_trilha t where t.dia = d::date)
            and not exists (select 1 from samples s where s.ts >= (d::date::timestamp at time zone 'America/Belem')
                            and s.ts < ((d::date + 1)::timestamp at time zone 'America/Belem') and s.lat is not null limit 1));
end $$;

create or replace function public.bi_tr_receber(p_chave text, p_dia date, p_linhas jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public._arq_chave(p_chave);
  insert into bi_tr_raw (dia, device_id, device_name, ts, lat, lon)
  select p_dia, x->>0, x->>1, (x->>2)::timestamptz, (x->>3)::float8, (x->>4)::float8 from jsonb_array_elements(p_linhas) x;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.bi_tr_fechar(p_chave text, p_dia date) returns json
language plpgsql security definer set search_path = public set statement_timeout = '5min' as $$
declare ev int; tr int;
begin
  perform public._arq_chave(p_chave);
  ev := public._bi_processar_dia(p_dia, array(select c.id from bi_cercas c where c.ativo and c.finalidade = 'roteiro'
           and exists (select 1 from jsonb_array_elements(c.horarios) h where upper(coalesce(h->>'roteiro', '')) like '%TEMPO DE ROTA%')));
  select count(*) into tr from bi_tr_trilha where dia = p_dia;
  delete from bi_tr_raw where dia = p_dia;
  return json_build_object('dia', p_dia, 'eventos', ev, 'trajetos', tr);
end $$;

revoke all on function public.bi_tr_dias_drive(text), public.bi_tr_receber(text, date, jsonb), public.bi_tr_fechar(text, date) from public;
grant execute on function public.bi_tr_dias_drive(text), public.bi_tr_receber(text, date, jsonb), public.bi_tr_fechar(text, date) to anon;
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
  -- GPS completo trazido de volta do arquivo do Drive (bi-tempo-rota-drive.gs), quando existir para o dia
  if not exists (select 1 from _bi_raw where ts >= ini) and to_regclass('public.bi_tr_raw') is not null
     and exists (select 1 from bi_tr_raw where dia = p_dia) then
    insert into _bi_raw select device_id, public.normaliza_tag(device_name), ts, lat, lon from bi_tr_raw where dia = p_dia;
  end if;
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
