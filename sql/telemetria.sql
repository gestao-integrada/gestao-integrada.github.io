-- =====================================================================================================
-- TELEMETRIA TELTONIKA (plataforma própria de teste, FMC150)  ·  página gestao-integrada.github.io/telemetria/
-- Fluxo: FMC150 --TCP Codec 8/8E--> receptor (servidor-teltonika/, Node) --RPC tlt_ingest--> estas tabelas
--        página /telemetria/ lê pelas RPC tlt_* com o mesmo login do BI/Central (_bi_exige).
-- Banco é o free (500 MB) e já está perto do limite: guarda 15 dias de registros e 2 dias de pacote bruto.
-- Pode rodar de novo sem problema. Rodar DEPOIS de sql/bi.sql (usa _bi_exige).
-- =====================================================================================================

create table if not exists public.tlt_config (
  id int primary key default 1 check (id = 1),
  ingest_secret_sha text,                -- sha256 (hex) do segredo que o receptor manda; trocar = UPDATE aqui + .env do receptor
  dias_registros int not null default 15,
  dias_brutos int not null default 2
);
insert into public.tlt_config (id) values (1) on conflict do nothing;

create table if not exists public.tlt_devices (
  imei text primary key,
  nome text,
  criado_em timestamptz not null default now(),
  ultimo_contato timestamptz,
  ultimo_ip text,
  total_registros bigint not null default 0
);

create table if not exists public.tlt_records (
  id bigserial primary key,
  imei text not null,
  ts timestamptz not null,               -- hora do GPS/registro no equipamento (UTC)
  recebido_em timestamptz not null default now(),
  prio smallint,                         -- 0 baixa, 1 alta, 2 pânico
  lat double precision, lon double precision,
  alt smallint, angulo smallint, sats smallint, vel smallint,  -- vel = km/h do GNSS
  evento int,                            -- AVL ID que gerou o registro (0 = periódico)
  io jsonb                               -- {"239":1,"66":12850,...}  1/2/4 bytes = número sem sinal; 8 bytes e variável = texto hex "0x…"
);
create index if not exists tlt_records_imei_ts on public.tlt_records (imei, ts desc);
create unique index if not exists tlt_records_unico on public.tlt_records (imei, ts, coalesce(evento,0));  -- reenvio do equipamento não duplica

create table if not exists public.tlt_raw (
  id bigserial primary key,
  imei text, recebido_em timestamptz not null default now(),
  codec text, n int, hex text            -- pacote bruto como chegou (p/ conferir decodificação)
);
create index if not exists tlt_raw_imei_ts on public.tlt_raw (imei, recebido_em desc);

alter table public.tlt_config  enable row level security;
alter table public.tlt_devices enable row level security;
alter table public.tlt_records enable row level security;
alter table public.tlt_raw     enable row level security;
-- sem policies: ninguém lê/escreve direto; só pelas funções abaixo
revoke all on public.tlt_config, public.tlt_devices, public.tlt_records, public.tlt_raw from anon, authenticated;

-- ---------- entrada (chamada pelo receptor) ----------
create or replace function public.tlt_ingest(p_secret text, p_imei text, p_ip text, p_codec text, p_raw text, p_records jsonb)
returns int language plpgsql security definer set search_path = public, extensions as $$
declare n int := 0; sha text;
begin
  select ingest_secret_sha into sha from tlt_config where id = 1;
  if sha is null or encode(digest(coalesce(p_secret,''), 'sha256'), 'hex') <> sha then raise exception 'segredo'; end if;
  if p_imei !~ '^[0-9]{15,17}$' then raise exception 'imei'; end if;

  insert into tlt_devices (imei, ultimo_contato, ultimo_ip) values (p_imei, now(), p_ip)
  on conflict (imei) do update set ultimo_contato = now(), ultimo_ip = excluded.ultimo_ip;

  if p_raw is not null then insert into tlt_raw (imei, codec, n, hex) values (p_imei, p_codec, jsonb_array_length(coalesce(p_records,'[]')), left(p_raw, 20000)); end if;

  insert into tlt_records (imei, ts, prio, lat, lon, alt, angulo, sats, vel, evento, io)
  select p_imei, to_timestamp((r->>'ts')::bigint / 1000.0), (r->>'prio')::smallint,
         nullif((r->>'lat')::float8, 0), nullif((r->>'lon')::float8, 0),
         (r->>'alt')::smallint, (r->>'ang')::smallint, (r->>'sats')::smallint, (r->>'vel')::smallint,
         (r->>'ev')::int, r->'io'
  from jsonb_array_elements(coalesce(p_records,'[]')) r
  on conflict do nothing;
  get diagnostics n = row_count;
  update tlt_devices set total_registros = total_registros + n where imei = p_imei;
  return n;
end $$;
revoke execute on function public.tlt_ingest(text,text,text,text,text,jsonb) from public;
grant execute on function public.tlt_ingest(text,text,text,text,text,jsonb) to anon;

-- ---------- leitura (página /telemetria/, login do BI) ----------
create or replace function public.tlt_dispositivos(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return coalesce((select json_agg(x order by x.ultimo_contato desc nulls last) from (
    select d.imei, d.nome, d.criado_em, d.ultimo_contato, d.ultimo_ip, d.total_registros,
           r.ts, r.lat, r.lon, r.vel, r.angulo, r.sats, r.io
    from tlt_devices d
    left join lateral (select * from tlt_records x where x.imei = d.imei order by x.ts desc limit 1) r on true) x), '[]'::json);
end $$;

-- último valor de CADA IO que o equipamento mandou nas últimas p_horas (os eventuais só vêm às vezes)
create or replace function public.tlt_ultimos_io(p_token text, p_imei text, p_horas int default 24) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return coalesce((select json_object_agg(k, json_build_object('v', v, 'ts', ts)) from (
    select distinct on (e.key) e.key k, e.value v, r.ts
    from tlt_records r cross join lateral jsonb_each(r.io) e
    where r.imei = p_imei and r.ts > now() - make_interval(hours => least(greatest(p_horas,1), 360))
    order by e.key, r.ts desc) t), '{}'::json);
end $$;

create or replace function public.tlt_historico(p_token text, p_imei text, p_de timestamptz, p_ate timestamptz) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  if p_ate - p_de > interval '8 days' then raise exception 'Escolha no máximo 7 dias.'; end if;
  return coalesce((select json_agg(x order by x.ts) from (
    select ts, recebido_em, prio, lat, lon, alt, angulo, sats, vel, evento, io
    from tlt_records where imei = p_imei and ts >= p_de and ts < p_ate
    order by ts limit 40000) x), '[]'::json);
end $$;

create or replace function public.tlt_brutos(p_token text, p_imei text, p_limite int default 30) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return coalesce((select json_agg(x) from (
    select recebido_em, codec, n, hex from tlt_raw where imei = p_imei
    order by recebido_em desc limit least(greatest(p_limite,1),200)) x), '[]'::json);
end $$;

create or replace function public.tlt_nomear(p_token text, p_imei text, p_nome text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true);
begin
  update tlt_devices set nome = nullif(trim(p_nome),'') where imei = p_imei;
  return json_build_object('ok', true);
end $$;

grant execute on function public.tlt_dispositivos(text), public.tlt_ultimos_io(text,text,int),
  public.tlt_historico(text,text,timestamptz,timestamptz), public.tlt_brutos(text,text,int),
  public.tlt_nomear(text,text,text) to anon;

-- ---------- limpeza diária (espaço do banco free) ----------
create or replace function public.tlt_limpar() returns void
language plpgsql security definer set search_path = public as $$
declare c tlt_config;
begin
  select * into c from tlt_config where id = 1;
  delete from tlt_records where ts < now() - make_interval(days => c.dias_registros);
  delete from tlt_raw where recebido_em < now() - make_interval(days => c.dias_brutos);
end $$;
revoke execute on function public.tlt_limpar() from public, anon, authenticated;
select cron.unschedule(jobid) from cron.job where jobname = 'tlt_limpar';
select cron.schedule('tlt_limpar', '20 6 * * *', 'select public.tlt_limpar()');
