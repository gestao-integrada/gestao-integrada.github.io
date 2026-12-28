-- Tempo de rota na cidade: as linhas foram renomeadas na TFleet em 16/12 ("PROMISSÃO A - ADM" virou "R01 - (PROMISSÃO A - ADM)")
-- e a lista de rotas da roteirização TEMPO DE ROTA (cercas 22/24) ainda tem o nome antigo, então nenhuma viagem casava.
-- Agora o nome é comparado sem o prefixo "Rnn - (...)" e sem espaços duplos, dos dois lados; a média de 60 dias junta nome antigo e novo.

create or replace function public._bi_rota_nome(p text) returns text
language sql immutable as $$
  select regexp_replace(
           regexp_replace(upper(trim(coalesce(p, ''))), '^R\d+\s*-\s*\((.*)\)$', '\1'),
         '\s+', ' ', 'g');
$$;

create or replace function public.bi_tempo_rota(p_token text, p_de date, p_ate date) returns json
language plpgsql security definer set search_path = public set jit = off as $function$
declare q jsonb := public._bi_exige(p_token); res json; h0 date := least(p_de, p_ate - 60);
begin
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 92 then raise exception 'Período inválido.'; end if;
  with vv as materialized (select *, public._bi_rota_nome(linha) as ln from _bi_viagens(h0, p_ate)),
  pts as (
    select c.id, c.nome, c.cor, c.pontos, trim(h->>'roteiro') as roteiro, coalesce(nullif(h->>'ordem', '')::int, 1) as ordem,
           nullif(trim(h->>'ida'), '') as ida,
           array(select public._bi_rota_nome(x) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_ida') = 'array' then h->'rotas_ida' else '[]' end) x) as rotas,
           array(select public._bi_rota_nome(x) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_volta') = 'array' then h->'rotas_volta' else '[]' end) x) as rotas_v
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
  pas as (
    select distinct on (rt.roteiro, e.frota, s.ini) rt.roteiro, e.frota, s.ini, e.ts as fim,
           (coalesce(e.gap_min, 0) > 3 or coalesce(s.gap, 0) > 3) as est
    from rt join bi_cerca_eventos e on e.cerca_id = rt.b_id and e.tipo = 'entrada'
      and e.dia between h0 - 1 and p_ate + 1
    cross join lateral (select a.ts as ini, a.gap_min as gap from bi_cerca_eventos a
                        where a.cerca_id = rt.a_id and a.tipo = 'saida' and a.frota = e.frota
                          and a.ts < e.ts and a.ts > e.ts - interval '3 hours'
                        order by a.ts desc limit 1) s
    where s.ini is not null
    order by rt.roteiro, e.frota, s.ini, e.ts),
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
  vg as (
    select distinct on (v.id) rt.roteiro, v.data_local as data, v.frota, v.linha, v.ln, 'IDA'::text as tipo, p.ini, p.fim, p.est
    from vv v
    join rt on cardinality(rt.rotas) = 0 or v.ln = any (rt.rotas)
    join pas p on p.roteiro = rt.roteiro and p.frota = public.normaliza_tag(v.frota)
      and (p.ini at time zone 'America/Belem')::date = v.data_local
    where upper(trim(v.tipo)) = 'IDA'
    order by v.id, abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini)))
  ),
  vgv as (
    select distinct on (v.id) rt.roteiro, v.data_local as data, v.frota, v.linha, v.ln, 'VOLTA'::text as tipo, p.ini, p.fim, p.est
    from vv v
    join rt on cardinality(rt.rotas_v) = 0 or v.ln = any (rt.rotas_v)
    join pasv p on p.roteiro = rt.roteiro and p.frota = public.normaliza_tag(v.frota)
      and (p.ini at time zone 'America/Belem')::date = v.data_local
      and abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini))) <= 3 * 3600
    where upper(trim(v.tipo)) = 'VOLTA'
    order by v.id, abs(extract(epoch from p.ini - coalesce(v.saida_ts, p.ini)))
  ),
  todas as (select * from vg union all select * from vgv),
  -- média por rota (nome sem o prefixo R), devolvida com a chave do nome que o painel usa (antigo e novo)
  mm as (select ln, tipo, round(avg(m))::int as media, count(*) as n, min(data) as de
         from (select ln, tipo, data, extract(epoch from fim - ini) / 60.0 as m from todas) z
         where m between 5 and 150 group by 1, 2),
  mk as (select distinct case when t.tipo = 'VOLTA' then t.linha || '|VOLTA' else t.linha end as k, mm.media, mm.n, mm.de
         from todas t join mm on mm.ln = t.ln and mm.tipo = t.tipo)
  select json_build_object(
    'roteiros', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'rotas', rotas,
                   'a', json_build_object('id', a_id, 'nome', a_nome, 'cor', a_cor, 'pontos', a_pts, 'ida', a_ida),
                   'b', json_build_object('id', b_id, 'nome', b_nome, 'cor', b_cor, 'pontos', b_pts, 'ida', b_ida))), '[]'::json) from rt),
    'viagens', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'data', data, 'frota', frota, 'linha', linha, 'tipo', tipo,
                   'ini', ini, 'fim', fim, 'est', est, 'min', round(extract(epoch from fim - ini) / 60.0)::int)), '[]'::json) from todas where data between p_de and p_ate),
    'medias', (select coalesce(json_object_agg(k, json_build_object('media', media, 'n', n, 'de', de)), '{}'::json) from mk)
  ) into res;
  return res;
end $function$;
