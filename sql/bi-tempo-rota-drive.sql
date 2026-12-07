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
