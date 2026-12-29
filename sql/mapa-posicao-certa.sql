-- Mapa ao vivo: posição certa (29/12/2026)
-- 1) aparelho_frota: corrige o nº do ônibus de um celular sem mexer no APK
--    (o celular continua mandando o nome antigo; o banco troca na chegada).
-- 3) mapa_frota: viagem IDA que a TFleet não fechou conta como chegada quando o GPS entra
--    numa cerca de turno (não fica "atrasado" à toa).
-- 2) mapa_frota: a posição "agora" deixa de usar ponto de rede/antena (sem velocidade)
--    que caiu longe (>300 m) do último ponto GPS de verdade. Nesse caso mostra o
--    último ponto GPS e avisa a idade dele (pos_idade_min / pos_aprox).

create table if not exists public.aparelho_frota (
  device_id text primary key,
  frota     text not null,
  obs       text,
  criado_em timestamptz not null default now());
alter table public.aparelho_frota enable row level security;

create or replace function public._aparelho_frota_corrige() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare f text;
begin
  select a.frota into f from aparelho_frota a where a.device_id = new.device_id;
  if f is not null then new.device_name := f; end if;
  return new;
end $$;

drop trigger if exists trg_aparelho_frota on public.samples;
create trigger trg_aparelho_frota before insert on public.samples
  for each row execute function public._aparelho_frota_corrige();
drop trigger if exists trg_aparelho_frota on public.events;
create trigger trg_aparelho_frota before insert on public.events
  for each row execute function public._aparelho_frota_corrige();

-- Carro 88 (Samsung A01 SM-A015M, RFID SGBT_2021_11214) estava cadastrado como "16".
insert into public.aparelho_frota (device_id, frota, obs)
values ('80550e9d1af4225c', '88', 'estava como 16 no app; faz TERMINAL X CMD/R06 igual ao 88 na TFleet (29/12)')
on conflict (device_id) do update set frota = excluded.frota, obs = excluded.obs;

update public.samples set device_name = '88'
 where device_id = '80550e9d1af4225c' and ts >= '2026-12-28 03:00+00' and device_name is distinct from '88';
update public.events set device_name = '88'
 where device_id = '80550e9d1af4225c' and ts >= '2026-12-28 03:00+00' and device_name is distinct from '88';

CREATE OR REPLACE FUNCTION public.mapa_frota(p_token text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  q jsonb := public._bi_exige(p_token);
  c bi_config;
begin
  select * into c from bi_config where id = 1;
  return json_build_object(
    'agora', now(),
    'coleta', (select max(coletado_em) from viagens),
    'config', json_build_object('sem_sinal_min', c.mapa_sem_sinal_min, 'tol_atraso_min', c.mapa_tol_atraso_min,
                                'ideal', c.mapa_ideal, 'lugares', c.lugares),
    'onibus', (
      with recursive dev as (
        select min(device_id) as id from samples
        union all
        select (select min(device_id) from samples where device_id > dev.id) from dev where dev.id is not null),
      pos0 as (
        -- s = última amostra do celular (sinal); g = último ponto GPS de verdade (amostra normal COM velocidade)
        select public.normaliza_tag(s.device_name) as frota, s.device_name, s.ts,
               s.lat::float8 as s_lat, s.lon::float8 as s_lon, case when s.app_version is null then null else s.speed_kmh end as speed_kmh, s.battery_pct, s.plugged,
               g.ts as g_ts, g.lat::float8 as g_lat, g.lon::float8 as g_lon
        from dev cross join lateral (
          select * from samples x
          where x.device_id = dev.id and x.ts > now() - interval '24 hours'
            and x.lat is not null and x.lon is not null and not (x.lat = 0 and x.lon = 0)
          order by x.ts desc limit 1) s
        left join lateral (
          select x.ts, x.lat, x.lon from samples x
          where x.device_id = dev.id and x.ts > now() - interval '24 hours'
            and x.app_version is not null and x.speed_kmh is not null
            and x.lat is not null and x.lon is not null and not (x.lat = 0 and x.lon = 0)
          order by x.ts desc limit 1) g on true
        where dev.id is not null),
      pos as (
        -- usa a última amostra se ela é GPS ou está perto (<=300 m) do último GPS; senão é ponto de
        -- rede/antena (pula km) e o mapa fica no último GPS, avisando a idade dele.
        select frota, device_name, ts, speed_kmh, battery_pct, plugged,
               (g_ts is not null and s.ts > g_ts and public._bi_m(g_lat, g_lon, s_lat, s_lon) > 300) as aprox,
               case when g_ts is not null and s.ts > g_ts and public._bi_m(g_lat, g_lon, s_lat, s_lon) > 300 then g_lat else s_lat end as lat,
               case when g_ts is not null and s.ts > g_ts and public._bi_m(g_lat, g_lon, s_lat, s_lon) > 300 then g_lon else s_lon end as lon,
               case when g_ts is not null and s.ts > g_ts and public._bi_m(g_lat, g_lon, s_lat, s_lon) > 300 then g_ts else s.ts end as pos_ts
        from pos0 s),
      pos1 as (select distinct on (frota) * from pos where frota is not null order by frota, ts desc),
      via0 as (
        -- chegada pelo GPS: 1ª entrada numa cerca de turno depois da saída (quando a TFleet não fechou a viagem)
        select v.*, public.normaliza_tag(v.frota) as f,
               case when upper(v.tipo) <> 'VOLTA' and v.chegada_ts is null then
                 (select min(e.ts) from bi_cerca_eventos e join bi_cercas bc on bc.id = e.cerca_id
                   where e.frota = public.normaliza_tag(v.frota) and e.tipo = 'entrada' and bc.finalidade = 'turno'
                     and e.ts > v.saida_ts + interval '10 minutes') end as chegada_gps
        from viagens v
        where v.saida_ts > now() - interval '8 hours' and (v.chegada_ts is null or v.chegada_ts > now() - interval '20 minutes')
          and public.normaliza_tag(v.frota) is not null),
      via as (
        select distinct on (f) f as frota,
               id, placa, empresa, tipolinha, linha, tipo, motorista, saida_ts,
               coalesce(chegada_ts, chegada_gps) as chegada_ts, (chegada_ts is null and chegada_gps is not null) as chegada_por_gps,
               ocupacao, data_local, hora_saida,
               substring(case when upper(tipo) = 'VOLTA' then bruto->>'saidaprevista' else bruto->>'entradaprevista' end
                         from '(\d{1,2}:\d{2})') as prev
        from via0
        where chegada_gps is null or chegada_gps > now() - interval '20 minutes'
        order by f, (coalesce(chegada_ts, chegada_gps) is null) desc, saida_ts desc),
      via2 as (
        select via.*,
               case when prev is null then null
                    else ((data_local + (case when upper(tipo) <> 'VOLTA' and prev::time < hora_saida - interval '1 hour'
                                              then 1 else 0 end)) + prev::time) at time zone 'America/Belem' end as prev_ts
        from via),
      via3 as (
        select via2.*,
               case when prev_ts is null then null
                    when upper(tipo) = 'VOLTA' then round(extract(epoch from saida_ts - prev_ts) / 60)
                    when chegada_ts is null then round(extract(epoch from now() - prev_ts) / 60)
                    else round(extract(epoch from chegada_ts - prev_ts) / 60) end as atraso_min
        from via2),
      tudo as (
        select coalesce(p.frota, v.frota) as frota, p.device_name, p.ts, p.lat, p.lon, p.speed_kmh, p.battery_pct, p.plugged,
               round(extract(epoch from now() - p.ts) / 60) as idade_min,
               p.aprox, p.pos_ts, round(extract(epoch from now() - p.pos_ts) / 60) as pos_idade_min,
               v.id as viagem_id, v.placa, v.empresa, v.tipolinha, v.linha, v.tipo, v.motorista, v.saida_ts, v.chegada_ts,
               v.ocupacao, v.prev, v.prev_ts, v.atraso_min, v.chegada_por_gps
        from pos1 p full join via3 v on v.frota = p.frota)
      select coalesce(json_agg(json_build_object(
               'frota', frota, 'aparelho', device_name, 'ts', ts, 'lat', lat, 'lon', lon,
               'kmh', case when aprox then null else round(speed_kmh::numeric) end,
               'bateria', battery_pct, 'tomada', plugged, 'idade_min', idade_min,
               'pos_aprox', aprox, 'pos_ts', pos_ts, 'pos_idade_min', pos_idade_min,
               'viagem', viagem_id, 'placa', placa, 'empresa', empresa, 'turno', tipolinha, 'linha', linha, 'sentido', tipo,
               'motorista', motorista, 'saida', saida_ts, 'chegada', chegada_ts, 'ocupacao', ocupacao, 'previsto', prev,
               'atraso_min', atraso_min, 'chegada_por_gps', chegada_por_gps,
               'estado', case
                  when ts is not null and idade_min > c.mapa_sem_sinal_min then 'sem_sinal'
                  when viagem_id is null then 'sem_viagem'
                  when atraso_min > c.mapa_tol_atraso_min and (chegada_ts is null or upper(tipo) = 'VOLTA') then 'atrasado'
                  when ocupacao >= c.lugares then 'lotado'
                  when ocupacao > c.mapa_ideal then 'cheio'
                  else 'ok' end) order by frota), '[]'::json)
      from tudo),
    'cercas', (select coalesce(json_agg(json_build_object('nome', nome, 'cor', cor, 'finalidade', finalidade, 'pontos', pontos)
                                        order by nome), '[]'::json)
               from bi_cercas where ativo and jsonb_array_length(pontos) >= 3));
end $function$;
