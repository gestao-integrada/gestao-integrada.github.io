-- 1) cálculo das cercas: dias com GPS espaçado (1 ponto a cada 5 min) também contam (hora estimada)
create or replace function public._bi_processar_dia(p_dia date, p_cercas bigint[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int; ini timestamptz := (p_dia::timestamp at time zone 'America/Belem');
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
  insert into bi_cerca_dias (cerca_id, dia, processado_em, frotas)
  select x, p_dia, now(), coalesce((select array_agg(distinct frota) from _bi_s where frota is not null), '{}')
  from unnest(p_cercas) x
  on conflict (cerca_id, dia) do update set processado_em = now(), frotas = excluded.frotas;
  return n;
end $$;
revoke execute on function public._bi_processar_dia(date, bigint[]) from public, anon, authenticated;

-- 2) tempo de rota com marca de estimado
-- =====================================================================================================
-- BI · Tempo de rota na cidade (07/12/2026)
-- Roteirização cujo nome contém "TEMPO DE ROTA" (Cercas dos turnos → + Nova roteirização): a cerca de MENOR
-- ordem é a saída (garagem) e a de MAIOR ordem é a chegada (saída de Paragominas).
-- Tempo = da SAÍDA da cerca 1 até a ENTRADA na cerca 2 (GPS do Monitor, bi_cerca_eventos).
-- Aparece no painel Horários (coluna "Tempo de rota na cidade" + 2º mapa no detalhe); a aba Roteirização ignora.
-- Seguro rodar de novo.
-- =====================================================================================================

create or replace function public.bi_tempo_rota(p_token text, p_de date, p_ate date) returns json
language plpgsql security definer set search_path = public set jit = off as $$
declare q jsonb := public._bi_exige(p_token); res json; h0 date := least(p_de, p_ate - 60);  -- histórico de 60 dias para a média
begin
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 92 then raise exception 'Período inválido.'; end if;
  with pts as (
    select c.id, c.nome, c.cor, c.pontos, trim(h->>'roteiro') as roteiro, coalesce(nullif(h->>'ordem', '')::int, 1) as ordem,
           nullif(trim(h->>'ida'), '') as ida,
           array(select upper(trim(x)) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_ida') = 'array' then h->'rotas_ida' else '[]' end) x) as rotas
    from bi_cercas c cross join jsonb_array_elements(coalesce(c.horarios, '[]'::jsonb)) h
    where c.ativo and c.finalidade = 'roteiro' and upper(coalesce(h->>'roteiro', '')) like '%TEMPO DE ROTA%'),
  rt as (
    select r.roteiro, a.id as a_id, b.id as b_id, a.nome as a_nome, b.nome as b_nome, a.cor as a_cor, b.cor as b_cor,
           a.pontos as a_pts, b.pontos as b_pts, a.ida as a_ida, b.ida as b_ida,
           array(select distinct unnest(x.rotas) from pts x where x.roteiro = r.roteiro) as rotas
    from (select distinct roteiro from pts) r
    cross join lateral (select * from pts where roteiro = r.roteiro order by ordem, id limit 1) a
    cross join lateral (select * from pts where roteiro = r.roteiro order by ordem desc, id desc limit 1) b
    where a.id <> b.id),
  -- cada entrada na cerca 2 + a última saída da cerca 1 até 3 h antes; fica a 1ª entrada depois de cada saída
  pas as (
    select distinct on (rt.roteiro, e.frota, s.ini) rt.roteiro, e.frota, s.ini, e.ts as fim,
           (coalesce(e.gap_min, 0) > 3 or coalesce(s.gap, 0) > 3) as est   -- GPS espaçado: hora estimada
    from rt join bi_cerca_eventos e on e.cerca_id = rt.b_id and e.tipo = 'entrada'
      and e.dia between h0 - 1 and p_ate + 1
    cross join lateral (select a.ts as ini, a.gap_min as gap from bi_cerca_eventos a
                        where a.cerca_id = rt.a_id and a.tipo = 'saida' and a.frota = e.frota
                          and a.ts < e.ts and a.ts > e.ts - interval '3 hours'
                        order by a.ts desc limit 1) s
    where s.ini is not null
    order by rt.roteiro, e.frota, s.ini, e.ts),
  -- liga à viagem de IDA da TFleet do mesmo carro e dia, das rotas escolhidas (a passagem mais perto da hora da viagem)
  vg as (
    select distinct on (v.id) rt.roteiro, v.data_local as data, v.frota, v.linha, p.ini, p.fim, p.est
    from _bi_viagens(h0, p_ate) v
    join rt on cardinality(rt.rotas) = 0 or upper(trim(v.linha)) = any (rt.rotas)
    join pas p on p.roteiro = rt.roteiro and p.frota = public.normaliza_tag(v.frota)
      and (p.ini at time zone 'America/Belem')::date = v.data_local
    where upper(trim(v.tipo)) = 'IDA'
    order by v.id, abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini)))
  )
  select json_build_object(
    'roteiros', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'rotas', rotas,
                   'a', json_build_object('id', a_id, 'nome', a_nome, 'cor', a_cor, 'pontos', a_pts, 'ida', a_ida),
                   'b', json_build_object('id', b_id, 'nome', b_nome, 'cor', b_cor, 'pontos', b_pts, 'ida', b_ida))), '[]'::json) from rt),
    'viagens', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'data', data, 'frota', frota, 'linha', linha,
                   'ini', ini, 'fim', fim, 'est', est, 'min', round(extract(epoch from fim - ini) / 60.0)::int)), '[]'::json) from vg where data between p_de and p_ate),
    -- média de cada rota nos últimos 60 dias (ignora tempos absurdos: menos de 5 min ou mais de 150 min)
    'medias', (select coalesce(json_object_agg(linha, json_build_object('media', media, 'n', n, 'de', de)), '{}'::json) from (
                   select linha, round(avg(m))::int as media, count(*) as n, min(data) as de
                   from (select linha, data, extract(epoch from fim - ini) / 60.0 as m from vg) z
                   where m between 5 and 150 group by linha) mm)
  ) into res;
  return res;
end $$;

-- trajeto do GPS entre as duas cercas (2º mapa do detalhe do Horários)
create or replace function public.bi_trilha_rota(p_token text, p_frota text, p_de timestamptz, p_ate timestamptz, p_cercas bigint[])
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token); f text := public.normaliza_tag(p_frota);
begin
  if p_ate - p_de > interval '6 hours' then raise exception 'Janela grande demais (máximo 6 horas).'; end if;
  return json_build_object(
    'pontos', (select coalesce(json_agg(json_build_object('ts', ts, 'lat', lat, 'lon', lon) order by ts), '[]'::json)
               from (select ts, lat, lon,
                            public._bi_pulo(lag(lat) over v, lag(lon) over v, lag(ts) over v, lat, lon, ts,
                                            lead(lat) over v, lead(lon) over v, lead(ts) over v) as pulo
                     from public._bi_gps_frota(f, p_de, p_ate)
                     window v as (order by ts)) x
               where not x.pulo),
    'cercas', (select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'cor', cor, 'pontos', pontos)), '[]'::json)
               from bi_cercas where id = any (p_cercas)));
end $$;

grant execute on function public.bi_tempo_rota(text, date, date), public.bi_trilha_rota(text, text, timestamptz, timestamptz, bigint[])
  to anon, authenticated;
notify pgrst, 'reload schema';

-- 3) recalcula as 2 cercas do TEMPO DE ROTA desde 10/11 (2 a 4 minutos)
set statement_timeout = '10min';
select d::date as dia, public._bi_processar_dia(d::date, array[22::bigint, 23]) as eventos
from generate_series('2026-11-10'::date, current_date, interval '1 day') d;
