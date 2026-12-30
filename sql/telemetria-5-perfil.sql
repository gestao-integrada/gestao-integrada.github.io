-- Telemetria 5: mais detalhes por minuto (perfil do motorista + explicação dos sensores OBD)
alter table public.tlt_minutos add column if not exists acel_p90 numeric, add column if not exists frei_p90 numeric,
  add column if not exists rpm_sobe_p90 numeric, add column if not exists carga_p90 numeric, add column if not exists vel_sd numeric,
  add column if not exists seg_carga_alta numeric, add column if not exists amb_temp numeric, add column if not exists adm_temp numeric,
  add column if not exists baro numeric, add column if not exists maf_med numeric;
create or replace function public.tlt_resumir(p_desde timestamptz default now() - interval '1 hour') returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with r0 as (
    select imei, ts, lat, lon, sats, evento,
      case when sats >= 4 or _tlt_n(io,'37') is null then vel else _tlt_n(io,'37') end as v,
      _tlt_n(io,'239') ign, _tlt_n(io,'36') rpm, _tlt_n(io,'31') carga,
      case when _tlt_n(io,'32') > 127 then _tlt_n(io,'32') - 256 else _tlt_n(io,'32') end as temp,
      _tlt_n(io,'390') * 0.1 comb_l, _tlt_n(io,'48') comb_pct, _tlt_n(io,'389') odo_oem, _tlt_n(io,'16') odo_gps,
      _tlt_n(io,'66') / 1000.0 tensao, _tlt_n(io,'40') * 0.01 maf,
      case when _tlt_n(io,'53') > 127 then _tlt_n(io,'53') - 256 else _tlt_n(io,'53') end as amb,
      case when _tlt_n(io,'39') > 127 then _tlt_n(io,'39') - 256 else _tlt_n(io,'39') end as adm, _tlt_n(io,'50') baro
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
    insert into tlt_minutos as m (imei, minuto, n, seg_lig, seg_mov, seg_lenta, seg_rpm_eco, seg_rpm_alto, seg_v80, seg_v100, vel_max, vel_med, rpm_med, rpm_max, carga_med, temp_max, comb_l, comb_pct, odo_oem, odo_gps, tensao_min, acel_brusca, freio_brusco, eventos, lat, lon, ign, ar_g, acel_p90, frei_p90, rpm_sobe_p90, carga_p90, vel_sd, seg_carga_alta, amb_temp, adm_temp, baro, maf_med)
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
      avg(maf) filter (where ign = 1 and maf is not null)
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
      baro = excluded.baro, maf_med = excluded.maf_med
    returning 1)
  select count(*) into n from up;
  return n;
end $$;
revoke execute on function public.tlt_resumir(timestamptz) from public, anon, authenticated;

select public.tlt_resumir(now() - interval '6 hours');
