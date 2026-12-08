-- =====================================================================================================
-- BI · Tempo de rota na cidade (07/12/2026)
-- Roteirização cujo nome contém "TEMPO DE ROTA" (Cercas dos turnos → + Nova roteirização): a cerca de MENOR
-- ordem é a saída (garagem) e a de MAIOR ordem é a chegada (saída de Paragominas).
-- Tempo = da SAÍDA da cerca 1 até a ENTRADA na cerca 2 (GPS do Monitor, bi_cerca_eventos).
-- Aparece no painel Horários (coluna "Tempo de rota na cidade" + 2º mapa no detalhe); a aba Roteirização ignora.
-- VOLTA (08/12): caminho inverso, da SAÍDA da cerca 2 até a ENTRADA na cerca 1, rotas de "rotas_volta".
-- Seguro rodar de novo.
-- =====================================================================================================

create or replace function public.bi_tempo_rota(p_token text, p_de date, p_ate date) returns json
language plpgsql security definer set search_path = public set jit = off as $$
declare q jsonb := public._bi_exige(p_token); res json; h0 date := least(p_de, p_ate - 60);  -- histórico de 60 dias para a média
begin
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 92 then raise exception 'Período inválido.'; end if;
  with vv as materialized (select * from _bi_viagens(h0, p_ate)),
  pts as (
    select c.id, c.nome, c.cor, c.pontos, trim(h->>'roteiro') as roteiro, coalesce(nullif(h->>'ordem', '')::int, 1) as ordem,
           nullif(trim(h->>'ida'), '') as ida,
           array(select upper(trim(x)) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_ida') = 'array' then h->'rotas_ida' else '[]' end) x) as rotas,
           array(select upper(trim(x)) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_volta') = 'array' then h->'rotas_volta' else '[]' end) x) as rotas_v
    from bi_cercas c cross join jsonb_array_elements(coalesce(c.horarios, '[]'::jsonb)) h
    where c.ativo and c.finalidade = 'roteiro' and upper(coalesce(h->>'roteiro', '')) like '%TEMPO DE ROTA%'),
  rt as (
    select r.roteiro, a.id as a_id, b.id as b_id, a.nome as a_nome, b.nome as b_nome, a.cor as a_cor, b.cor as b_cor,
           a.pontos as a_pts, b.pontos as b_pts, a.ida as a_ida, b.ida as b_ida,
           array(select distinct unnest(x.rotas) from pts x where x.roteiro = r.roteiro) as rotas,
           array(select distinct unnest(x.rotas_v) from pts x where x.roteiro = r.roteiro) as rotas_v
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
  -- VOLTA: caminho inverso = última saída da cerca 2 (mina) até a 1ª entrada na cerca 1 (garagem), até 3 h
  pasv as (
    select distinct on (rt.roteiro, e.frota, s.ini) rt.roteiro, e.frota, s.ini, e.ts as fim,
           (coalesce(e.gap_min, 0) > 3 or coalesce(s.gap, 0) > 3) as est
    from rt join bi_cerca_eventos e on e.cerca_id = rt.a_id and e.tipo = 'entrada'
      and e.dia between h0 - 1 and p_ate + 1
    cross join lateral (select a.ts as ini, a.gap_min as gap from bi_cerca_eventos a
                        where a.cerca_id = rt.b_id and a.tipo = 'saida' and a.frota = e.frota
                          and a.ts < e.ts and a.ts > e.ts - interval '3 hours'
                        order by a.ts desc limit 1) s
    where s.ini is not null
    order by rt.roteiro, e.frota, s.ini, e.ts),
  -- liga à viagem de IDA da TFleet do mesmo carro e dia, das rotas escolhidas (a passagem mais perto da hora da viagem)
  vg as (
    select distinct on (v.id) rt.roteiro, v.data_local as data, v.frota, v.linha, 'IDA'::text as tipo, p.ini, p.fim, p.est
    from vv v
    join rt on cardinality(rt.rotas) = 0 or upper(trim(v.linha)) = any (rt.rotas)
    join pas p on p.roteiro = rt.roteiro and p.frota = public.normaliza_tag(v.frota)
      and (p.ini at time zone 'America/Belem')::date = v.data_local
    where upper(trim(v.tipo)) = 'IDA'
    order by v.id, abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini)))
  ),
  vgv as (
    select distinct on (v.id) rt.roteiro, v.data_local as data, v.frota, v.linha, 'VOLTA'::text as tipo, p.ini, p.fim, p.est
    from vv v
    join rt on cardinality(rt.rotas_v) = 0 or upper(trim(v.linha)) = any (rt.rotas_v)
    join pasv p on p.roteiro = rt.roteiro and p.frota = public.normaliza_tag(v.frota)
      and (p.ini at time zone 'America/Belem')::date = v.data_local
      and abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini))) <= 3 * 3600
    where upper(trim(v.tipo)) = 'VOLTA'
    order by v.id, abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini)))
  ),
  todas as (select * from vg union all select * from vgv)
  select json_build_object(
    'roteiros', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'rotas', rotas,
                   'a', json_build_object('id', a_id, 'nome', a_nome, 'cor', a_cor, 'pontos', a_pts, 'ida', a_ida),
                   'b', json_build_object('id', b_id, 'nome', b_nome, 'cor', b_cor, 'pontos', b_pts, 'ida', b_ida))), '[]'::json) from rt),
    'viagens', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'data', data, 'frota', frota, 'linha', linha, 'tipo', tipo,
                   'ini', ini, 'fim', fim, 'est', est, 'min', round(extract(epoch from fim - ini) / 60.0)::int)), '[]'::json) from todas where data between p_de and p_ate),
    -- média de cada rota nos últimos 60 dias (ignora tempos absurdos: menos de 5 min ou mais de 150 min)
    -- chave: "linha" para IDA e "linha|VOLTA" para VOLTA
    'medias', (select coalesce(json_object_agg(k, json_build_object('media', media, 'n', n, 'de', de)), '{}'::json) from (
                   select case when tipo = 'VOLTA' then linha || '|VOLTA' else linha end as k, round(avg(m))::int as media, count(*) as n, min(data) as de
                   from (select linha, tipo, data, extract(epoch from fim - ini) / 60.0 as m from todas) z
                   where m between 5 and 150 group by 1) mm)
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
