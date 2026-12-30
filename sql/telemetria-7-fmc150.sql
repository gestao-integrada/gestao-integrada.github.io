-- Telemetria 7: FMC150 (CAN) junto com FMC003 (OBD) + aparelho sempre visível com último dado
-- Códigos CAN do FMC150 (wiki Teltonika "FMC150 Data Sending Parameters ID"):
--   81 velocidade km/h · 82 acelerador % · 83/107 combustível consumido 0,1 l · 84 nível 0,1 l · 85 rpm
--   87 hodômetro m · 89 nível % · 114 torque % do máximo · 115 temp. motor 0,1 °C (signed)
-- O FMC003 continua usando os códigos OBD (36, 31, 32, 37, 48, 390, 389); o CAN só entra quando o OBD não vem.

alter table tlt_devices add column if not exists ultimo_io jsonb not null default '{}'::jsonb;
alter table tlt_minutos add column if not exists comb_usado_l numeric, add column if not exists acel_ped numeric;

update tlt_devices set modelo = 'FMC150', nome = coalesce(nome, 'Renegade') where imei = '868018073112081';

create or replace function public.tlt_resumir(p_desde timestamp with time zone default (now() - '01:00:00'::interval))
 returns integer language plpgsql security definer set search_path to 'public' as $function$
declare n int;
begin
  with r0 as (
    select imei, ts, lat, lon, sats, evento,
      case when sats >= 4 or coalesce(_tlt_n(io,'37'), _tlt_n(io,'81')) is null then vel else coalesce(_tlt_n(io,'37'), _tlt_n(io,'81')) end as v,
      _tlt_n(io,'239') ign, coalesce(_tlt_n(io,'36'), _tlt_n(io,'85')) rpm, coalesce(_tlt_n(io,'31'), _tlt_n(io,'114')) carga,
      coalesce(case when _tlt_n(io,'32') > 127 then _tlt_n(io,'32') - 256 else _tlt_n(io,'32') end,
               (case when _tlt_n(io,'115') > 32767 then _tlt_n(io,'115') - 65536 else _tlt_n(io,'115') end) * 0.1) as temp,
      coalesce(_tlt_n(io,'390'), _tlt_n(io,'84')) * 0.1 comb_l, coalesce(_tlt_n(io,'48'), _tlt_n(io,'89')) comb_pct,
      coalesce(_tlt_n(io,'389'), floor(_tlt_n(io,'87') / 1000)) odo_oem, _tlt_n(io,'16') odo_gps,
      _tlt_n(io,'66') / 1000.0 tensao, _tlt_n(io,'40') * 0.01 maf,
      case when _tlt_n(io,'53') > 127 then _tlt_n(io,'53') - 256 else _tlt_n(io,'53') end as amb,
      case when _tlt_n(io,'39') > 127 then _tlt_n(io,'39') - 256 else _tlt_n(io,'39') end as adm, _tlt_n(io,'50') baro,
      coalesce(_tlt_n(io,'83'), _tlt_n(io,'107')) * 0.1 usado, _tlt_n(io,'82') ped
    from tlt_records where ts >= date_trunc('minute', p_desde) and ts < date_trunc('minute', now())
  ), r1 as (
    select *,
      least(greatest(extract(epoch from lead(ts) over w - ts), 0), 15) as dt,
      extract(epoch from ts - lag(ts) over w) as dtp, lag(v) over w as pv
    from r0 window w as (partition by imei order by ts)
  ), r2 as (
    select *, coalesce(dt, 1) d,
      case when dtp between 0.5 and 3 and pv is not null then (v - pv) / dtp end as acel
    from r1
  ), up as (
    insert into tlt_minutos as m (imei, minuto, n, seg_lig, seg_mov, seg_lenta, seg_rpm_eco, seg_rpm_alto, seg_v80, seg_v100, vel_max, vel_med, rpm_med, rpm_max, carga_med, temp_max, comb_l, comb_pct, odo_oem, odo_gps, tensao_min, acel_brusca, freio_brusco, eventos, lat, lon, ign, ar_g, acel_p90, frei_p90, rpm_sobe_p90, carga_p90, vel_sd, seg_carga_alta, amb_temp, adm_temp, baro, maf_med, comb_usado_l, acel_ped)
    select imei, date_trunc('minute', ts), count(*),
      sum(d) filter (where ign = 1),
      sum(d) filter (where ign = 1 and v >= 3),
      sum(d) filter (where ign = 1 and v < 3),
      sum(d) filter (where ign = 1 and v >= 3 and rpm between 1000 and 2200),
      sum(d) filter (where rpm > 3000),
      sum(d) filter (where v > 80), sum(d) filter (where v > 100),
      max(v)::int, avg(v) filter (where v >= 3),
      avg(rpm) filter (where ign = 1 and rpm > 0), max(rpm)::int,
      avg(carga) filter (where ign = 1), max(temp)::int,
      avg(comb_l), avg(comb_pct), max(odo_oem)::int, max(odo_gps)::bigint,
      min(tensao),
      count(*) filter (where acel >= 10), count(*) filter (where acel <= -12),
      count(*) filter (where evento is not null and evento not in (0, 239, 240)),
      (array_agg(lat order by ts desc) filter (where lat is not null and sats >= 4))[1],
      (array_agg(lon order by ts desc) filter (where lat is not null and sats >= 4))[1],
      (array_agg(ign order by ts desc) filter (where ign is not null))[1]::int,
      sum(maf * d) filter (where ign = 1 and maf is not null),
      percentile_cont(0.9) within group (order by acel) filter (where acel > 0.3 and v >= 3),
      percentile_cont(0.9) within group (order by -acel) filter (where acel < -0.3 and v >= 3),
      percentile_cont(0.9) within group (order by rpm) filter (where acel > 0.5 and rpm > 0),
      percentile_cont(0.9) within group (order by carga) filter (where v >= 3 and carga is not null),
      stddev_samp(v) filter (where v >= 3),
      sum(d) filter (where ign = 1 and carga > 80),
      avg(amb) filter (where amb is not null), avg(adm) filter (where adm is not null), avg(baro) filter (where baro > 0),
      avg(maf) filter (where ign = 1 and maf is not null),
      max(usado) filter (where usado > 0), avg(ped) filter (where ign = 1 and ped is not null)
    from r2 group by imei, date_trunc('minute', ts)
    on conflict (imei, minuto) do update set n = excluded.n, seg_lig = excluded.seg_lig, seg_mov = excluded.seg_mov,
      seg_lenta = excluded.seg_lenta, seg_rpm_eco = excluded.seg_rpm_eco, seg_rpm_alto = excluded.seg_rpm_alto,
      seg_v80 = excluded.seg_v80, seg_v100 = excluded.seg_v100, vel_max = excluded.vel_max, vel_med = excluded.vel_med,
      rpm_med = excluded.rpm_med, rpm_max = excluded.rpm_max, carga_med = excluded.carga_med, temp_max = excluded.temp_max,
      comb_l = excluded.comb_l, comb_pct = excluded.comb_pct, odo_oem = excluded.odo_oem, odo_gps = excluded.odo_gps,
      tensao_min = excluded.tensao_min, acel_brusca = excluded.acel_brusca, freio_brusco = excluded.freio_brusco,
      eventos = excluded.eventos, lat = excluded.lat, lon = excluded.lon, ign = excluded.ign, ar_g = excluded.ar_g,
      acel_p90 = excluded.acel_p90, frei_p90 = excluded.frei_p90, rpm_sobe_p90 = excluded.rpm_sobe_p90, carga_p90 = excluded.carga_p90,
      vel_sd = excluded.vel_sd, seg_carga_alta = excluded.seg_carga_alta, amb_temp = excluded.amb_temp, adm_temp = excluded.adm_temp,
      baro = excluded.baro, maf_med = excluded.maf_med, comb_usado_l = excluded.comb_usado_l, acel_ped = excluded.acel_ped
    returning 1)
  select count(*) into n from up;

  -- guarda o último valor de cada código por aparelho (fica mesmo depois que o segundo a segundo é apagado)
  update tlt_devices d set ultimo_io = coalesce(d.ultimo_io, '{}'::jsonb) || u.j
  from (select imei, jsonb_object_agg(k, jsonb_build_object('v', v, 'ts', ts)) j from (
          select distinct on (r.imei, e.key) r.imei, e.key k, e.value v, r.ts
          from tlt_records r cross join lateral jsonb_each(r.io) e
          where r.ts >= date_trunc('minute', p_desde)
          order by r.imei, e.key, r.ts desc) t group by imei) u
  where d.imei = u.imei;
  return n;
end $function$;

-- últimos valores: segundo a segundo recente por cima da cópia guardada
create or replace function public.tlt_ultimos_io(p_token text, p_imei text, p_horas integer default 24)
 returns json language plpgsql security definer set search_path to 'public' as $function$
declare q jsonb := public._bi_exige(p_token);
begin
  return (coalesce((select ultimo_io from tlt_devices where imei = p_imei), '{}'::jsonb)
    || coalesce((select jsonb_object_agg(k, jsonb_build_object('v', v, 'ts', ts)) from (
      select distinct on (e.key) e.key k, e.value v, r.ts
      from tlt_records r cross join lateral jsonb_each(r.io) e
      where r.imei = p_imei and r.ts > now() - make_interval(hours => least(greatest(p_horas,1), 360))
      order by e.key, r.ts desc) t), '{}'::jsonb))::json;
end $function$;

-- lista de aparelhos: todos sempre aparecem; sem segundo a segundo recente, usa a última posição do resumo por minuto
create or replace function public.tlt_dispositivos(p_token text)
 returns json language plpgsql security definer set search_path to 'public' as $function$
declare q jsonb := public._bi_exige(p_token);
begin
  return coalesce((select json_agg(x order by x.ultimo_contato desc nulls last) from (
    select d.imei, d.nome, d.criado_em, d.ultimo_contato, d.ultimo_ip, d.total_registros,
           coalesce(d.modelo, case when r.io is null and d.ultimo_io = '{}'::jsonb then null
             when coalesce(r.io, '{}'::jsonb) ?| array['30','31','32','36','40','759'] or d.ultimo_io ?| array['30','31','32','36','40','759'] then 'FMC003'
             else 'FMC150' end) modelo, d.modelo is not null modelo_fixo,
           coalesce(r.ts, mm.minuto) ts, coalesce(r.lat, mm.lat) lat, coalesce(r.lon, mm.lon) lon, r.vel, r.angulo, r.sats,
           coalesce(r.io, (select jsonb_object_agg(k, v->'v') from jsonb_each(d.ultimo_io) e(k, v))) io,
           r.ts is null parado
    from tlt_devices d
    left join lateral (select * from tlt_records x where x.imei = d.imei order by x.ts desc limit 1) r on true
    left join lateral (select minuto, lat, lon from tlt_minutos y where y.imei = d.imei and y.lat is not null order by minuto desc limit 1) mm on r.ts is null) x), '[]'::json);
end $function$;

-- preenche a cópia guardada com o que ainda existe no segundo a segundo
select tlt_resumir(now() - interval '6 hours');
