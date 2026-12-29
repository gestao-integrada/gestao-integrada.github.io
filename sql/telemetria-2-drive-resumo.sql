-- =====================================================================================================
-- TELEMETRIA TELTONIKA · parte 2: segundo a segundo sem encher o banco free
--   * tlt_records (cada registro do equipamento) fica só as últimas horas (tlt_config.horas_registros, padrão 6)
--   * a cada hora o robô do Google Drive (sql/telemetria-drive.gs, no mesmo Apps Script do robô de Demandas)
--     salva a hora completa em .csv.gz na pasta "Telemetria Teltonika"; só depois disso o banco apaga
--   * tlt_minutos = resumo por minuto (velocidade, RPM, combustível, km, condução) por 30 dias → painel executivo
-- Pode rodar de novo sem problema. Rodar DEPOIS de sql/telemetria.sql e sql/arquivo-amostras.sql (usa _arq_chave).
-- =====================================================================================================

alter table public.tlt_config add column if not exists horas_registros int not null default 6;
alter table public.tlt_config add column if not exists horas_brutos int not null default 2;
alter table public.tlt_config add column if not exists teto_horas int not null default 48;   -- passou disso apaga mesmo sem Drive (protege o banco da frota)
alter table public.tlt_config add column if not exists dias_resumo int not null default 30;
alter table public.tlt_config add column if not exists pasta_drive text not null default 'Telemetria Teltonika';

-- número de dentro do io (só quando veio número; hex "0x…" vira null)
create or replace function public._tlt_n(p_io jsonb, p_k text) returns numeric
language sql immutable as $$
  select case when jsonb_typeof(p_io -> p_k) = 'number' then (p_io ->> p_k)::numeric end
$$;

-- ---------- resumo por minuto ----------
create table if not exists public.tlt_minutos (
  imei text not null,
  minuto timestamptz not null,
  n int,                       -- registros no minuto
  seg_lig numeric,             -- segundos com ignição ligada (cada registro vale o tempo até o próximo, no máx. 15 s)
  seg_mov numeric,             -- ligado e andando (>= 3 km/h)
  seg_lenta numeric,           -- ligado e parado (marcha lenta)
  seg_rpm_eco numeric,         -- andando com RPM entre 1000 e 2200 (faixa econômica do diesel)
  seg_rpm_alto numeric,        -- RPM acima de 3000
  seg_v80 numeric, seg_v100 numeric,
  vel_max int, vel_med numeric,           -- vel_med = média só andando
  rpm_med numeric, rpm_max int,
  carga_med numeric, temp_max int,
  comb_l numeric, comb_pct numeric,       -- nível do tanque (OEM 390 em litros, OBD 48 em %)
  odo_oem int, odo_gps bigint,            -- hodômetro do painel (km) e odômetro do rastreador (m), máximo do minuto
  tensao_min numeric,
  acel_brusca int, freio_brusco int,      -- calculado pela variação da velocidade (registros até 3 s de distância)
  eventos int,
  lat double precision, lon double precision, ign int,
  primary key (imei, minuto)
);
alter table public.tlt_minutos enable row level security;
revoke all on public.tlt_minutos from anon, authenticated;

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
      _tlt_n(io,'66') / 1000.0 tensao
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
    insert into tlt_minutos as m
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
      (array_agg(ign order by ts desc) filter (where ign is not null))[1]::int
    from r2 group by imei, date_trunc('minute', ts)
    on conflict (imei, minuto) do update set n = excluded.n, seg_lig = excluded.seg_lig, seg_mov = excluded.seg_mov,
      seg_lenta = excluded.seg_lenta, seg_rpm_eco = excluded.seg_rpm_eco, seg_rpm_alto = excluded.seg_rpm_alto,
      seg_v80 = excluded.seg_v80, seg_v100 = excluded.seg_v100, vel_max = excluded.vel_max, vel_med = excluded.vel_med,
      rpm_med = excluded.rpm_med, rpm_max = excluded.rpm_max, carga_med = excluded.carga_med, temp_max = excluded.temp_max,
      comb_l = excluded.comb_l, comb_pct = excluded.comb_pct, odo_oem = excluded.odo_oem, odo_gps = excluded.odo_gps,
      tensao_min = excluded.tensao_min, acel_brusca = excluded.acel_brusca, freio_brusco = excluded.freio_brusco,
      eventos = excluded.eventos, lat = excluded.lat, lon = excluded.lon, ign = excluded.ign
    returning 1)
  select count(*) into n from up;
  return n;
end $$;
revoke execute on function public.tlt_resumir(timestamptz) from public, anon, authenticated;

-- ---------- arquivo no Drive (1 arquivo por hora; "parte" 2, 3… = registros que chegaram atrasados depois do 1º) ----------
create table if not exists public.tlt_arq (
  hora timestamptz not null,
  parte int not null,
  corte timestamptz not null,     -- entram no arquivo os registros recebidos até aqui
  linhas int, bytes bigint, arquivo_id text, link text,
  arquivado_em timestamptz not null default now(),
  primary key (hora, parte)
);
alter table public.tlt_arq enable row level security;
revoke all on public.tlt_arq from anon, authenticated;

create or replace function public.tlt_arq_pendentes(p_chave text) returns json
language plpgsql security definer set search_path = public as $$
declare agora timestamptz := now();
begin
  perform _arq_chave(p_chave);
  return json_build_object('pasta', (select pasta_drive from tlt_config where id = 1), 'corte', agora,
    'horas', coalesce((select json_agg(json_build_object('hora', h.hora, 'parte', h.parte, 'desde', h.desde) order by h.hora) from (
      select x.hora, coalesce(a.partes, 0) + 1 as parte, coalesce(a.corte, '-infinity') as desde
      from (select distinct date_trunc('hour', ts) hora from tlt_records) x
      left join (select hora, count(*) partes, max(corte) corte from tlt_arq group by hora) a using (hora)
      where x.hora + interval '1 hour 5 minutes' < agora
        and exists (select 1 from tlt_records r where r.ts >= x.hora and r.ts < x.hora + interval '1 hour'
                    and r.recebido_em > coalesce(a.corte, '-infinity') and r.recebido_em <= agora)
      order by x.hora limit 24) h), '[]'::json));
end $$;

create or replace function public.tlt_arq_pagina(p_chave text, p_hora timestamptz, p_desde timestamptz, p_corte timestamptz,
  p_depois_id bigint default 0, p_limite int default 3000) returns json
language plpgsql security definer set search_path = public as $$
begin
  perform _arq_chave(p_chave);
  return (select json_build_object('linhas', coalesce(json_agg(to_jsonb(s) order by s.id), '[]'::json), 'ultimo_id', max(s.id))
    from (select id, imei, ts, recebido_em, evento, prio, lat, lon, alt, angulo, sats, vel, io from tlt_records
          where ts >= p_hora and ts < p_hora + interval '1 hour'
            and recebido_em > p_desde and recebido_em <= p_corte and id > coalesce(p_depois_id, 0)
          order by id limit least(greatest(p_limite, 100), 6000)) s);
end $$;

create or replace function public.tlt_arq_marcar(p_chave text, p_hora timestamptz, p_parte int, p_corte timestamptz,
  p_linhas int, p_bytes bigint, p_arquivo_id text, p_link text) returns text
language plpgsql security definer set search_path = public as $$
begin
  perform _arq_chave(p_chave);
  if coalesce(p_linhas, 0) < 1 or coalesce(p_arquivo_id, '') = '' then raise exception 'Arquivo vazio, não marquei.'; end if;
  insert into tlt_arq (hora, parte, corte, linhas, bytes, arquivo_id, link) values (p_hora, p_parte, p_corte, p_linhas, p_bytes, p_arquivo_id, p_link)
  on conflict (hora, parte) do update set corte = excluded.corte, linhas = excluded.linhas, bytes = excluded.bytes,
    arquivo_id = excluded.arquivo_id, link = excluded.link, arquivado_em = now();
  return 'ok';
end $$;

-- ---------- limpeza (de hora em hora) ----------
create or replace function public.tlt_limpar() returns void
language plpgsql security definer set search_path = public as $$
declare c tlt_config; apertado boolean;
begin
  select * into c from tlt_config where id = 1;
  perform tlt_resumir(now() - interval '3 hours');          -- garante o resumo antes de apagar
  apertado := pg_database_size(current_database()) > 490 * 1024 * 1024;
  -- só o que já está no Drive
  delete from tlt_records r where r.ts < now() - make_interval(hours => case when apertado then 1 else c.horas_registros end)
    and exists (select 1 from tlt_arq a where a.hora = date_trunc('hour', r.ts) and a.corte >= r.recebido_em);
  -- teto: robô parado não pode derrubar o banco da frota
  delete from tlt_records where ts < now() - make_interval(hours => case when apertado then 12 else c.teto_horas end);
  delete from tlt_raw where recebido_em < now() - make_interval(hours => case when apertado then 0 else c.horas_brutos end);
  delete from tlt_minutos where minuto < now() - make_interval(days => c.dias_resumo);
end $$;
revoke execute on function public.tlt_limpar() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname in ('tlt_limpar', 'tlt_resumir');
select cron.schedule('tlt_limpar', '7 * * * *', 'select public.tlt_limpar()');
select cron.schedule('tlt_resumir', '*/2 * * * *', $c$select public.tlt_resumir(now() - interval '20 minutes')$c$);

-- ---------- leitura da página (login do BI) ----------
create or replace function public.tlt_resumo(p_token text, p_imei text, p_de timestamptz, p_ate timestamptz) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  if p_ate - p_de > interval '32 days' then raise exception 'Escolha no máximo 31 dias.'; end if;
  return coalesce((select json_agg(to_jsonb(m) - 'imei' order by m.minuto) from tlt_minutos m
    where m.imei = p_imei and m.minuto >= p_de and m.minuto < p_ate), '[]'::json);
end $$;

create or replace function public.tlt_arquivos(p_token text, p_de timestamptz, p_ate timestamptz) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return json_build_object('pasta', (select pasta_drive from tlt_config where id = 1),
    'arquivos', coalesce((select json_agg(json_build_object('hora', hora, 'parte', parte, 'linhas', linhas, 'bytes', bytes,
        'link', link, 'em', arquivado_em) order by hora desc, parte) from tlt_arq where hora >= p_de and hora < p_ate), '[]'::json));
end $$;

grant execute on function public.tlt_arq_pendentes(text), public.tlt_arq_pagina(text, timestamptz, timestamptz, timestamptz, bigint, int),
  public.tlt_arq_marcar(text, timestamptz, int, timestamptz, int, bigint, text, text),
  public.tlt_resumo(text, text, timestamptz, timestamptz), public.tlt_arquivos(text, timestamptz, timestamptz) to anon;

select public.tlt_resumir(now() - interval '7 days');
notify pgrst, 'reload schema';
select 'Telemetria parte 2 pronta' as status, (select count(*) from public.tlt_minutos) as minutos_resumidos,
  pg_size_pretty(pg_database_size(current_database())) as banco;

-- =====================================================================================================
-- ESPAÇO DO BANCO FREE (29/12): totem 3 dias + embarques com mais de 60 dias vão para o Drive (mesmo robô)
-- =====================================================================================================
select cron.unschedule(jobid) from cron.job where jobname = 'totem-3-dias';
select cron.schedule('totem-3-dias', '35 * * * *', $c$delete from public.totem_amostras where ts < now() - interval '3 days'$c$);

create table if not exists public.emb_arq (
  dia date primary key, linhas int, bytes bigint, arquivo_id text, link text, arquivado_em timestamptz not null default now()
);
alter table public.emb_arq enable row level security;
revoke all on public.emb_arq from anon, authenticated;

create or replace function public.emb_arq_pendentes(p_chave text) returns json
language plpgsql security definer set search_path = public as $$
begin
  perform _arq_chave(p_chave);
  return json_build_object('pasta', 'Monitor Frota - embarques',
    'dias', coalesce((select json_agg(d order by d) from (
      select distinct data_local d from embarques
      where data_local < (now() at time zone 'America/Belem')::date - 60
        and data_local not in (select dia from emb_arq) order by 1 limit 20) x), '[]'::json));
end $$;

create or replace function public.emb_arq_pagina(p_chave text, p_dia date, p_depois text default '', p_limite int default 3000) returns json
language plpgsql security definer set search_path = public as $$
begin
  perform _arq_chave(p_chave);
  return (select json_build_object('linhas', coalesce(json_agg(to_jsonb(e) order by e.id), '[]'::json), 'ultimo', max(e.id))
    from (select * from embarques where data_local = p_dia and id > coalesce(p_depois, '') order by id
          limit least(greatest(p_limite, 100), 6000)) e);
end $$;

create or replace function public.emb_arq_marcar(p_chave text, p_dia date, p_linhas int, p_bytes bigint, p_arquivo_id text, p_link text) returns text
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform _arq_chave(p_chave);
  select count(*) into n from embarques where data_local = p_dia;
  if coalesce(p_linhas, 0) < 1 or coalesce(p_arquivo_id, '') = '' then raise exception 'Arquivo vazio, não marquei.'; end if;
  if p_linhas < n then raise exception 'Arquivo com % linhas, banco tem %; não apaguei.', p_linhas, n; end if;
  insert into emb_arq (dia, linhas, bytes, arquivo_id, link) values (p_dia, p_linhas, p_bytes, p_arquivo_id, p_link)
  on conflict (dia) do update set linhas = excluded.linhas, bytes = excluded.bytes, arquivo_id = excluded.arquivo_id,
    link = excluded.link, arquivado_em = now();
  delete from embarques where data_local = p_dia;   -- só depois do arquivo salvo e conferido (mesma quantidade)
  return 'ok';
end $$;
grant execute on function public.emb_arq_pendentes(text), public.emb_arq_pagina(text, date, text, int),
  public.emb_arq_marcar(text, date, int, bigint, text, text) to anon;
notify pgrst, 'reload schema';
