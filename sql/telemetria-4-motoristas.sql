-- Telemetria: motorista confirmado por período (APLICADO 30/12/2026 como migration telemetria_4_motoristas)
create table if not exists tlt_motorista_periodo(
  id bigserial primary key, imei text not null, de timestamptz not null, ate timestamptz not null,
  motorista int not null check (motorista between 1 and 50), criado_em timestamptz default now());
create index if not exists tlt_motper_i on tlt_motorista_periodo(imei, de);
alter table tlt_motorista_periodo enable row level security;
create or replace function tlt_motoristas_ler(p_token text, p_imei text) returns json language plpgsql security definer set search_path to 'public' as $$
declare q jsonb := public._bi_exige(p_token);
begin return coalesce((select json_agg(json_build_object('de',de,'ate',ate,'motorista',motorista) order by de) from tlt_motorista_periodo where imei=p_imei),'[]'::json); end $$;
create or replace function tlt_motorista_marcar(p_token text, p_imei text, p_de timestamptz, p_ate timestamptz, p_motorista int) returns json language plpgsql security definer set search_path to 'public' as $$
declare q jsonb := public._bi_exige(p_token, true);
begin
  delete from tlt_motorista_periodo where imei=p_imei and de < p_ate and ate > p_de;
  if p_motorista is not null then insert into tlt_motorista_periodo(imei,de,ate,motorista) values (p_imei,p_de,p_ate,p_motorista); end if;
  return json_build_object('ok',true); end $$;
revoke all on function tlt_motoristas_ler(text,text), tlt_motorista_marcar(text,text,timestamptz,timestamptz,int) from public;
grant execute on function tlt_motoristas_ler(text,text), tlt_motorista_marcar(text,text,timestamptz,timestamptz,int) to anon, authenticated;
