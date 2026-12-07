-- =====================================================================
-- ABERTURAS ERRADAS DE VIAGEM (página gestao-integrada.github.io/aberturas/)
-- Olha as viagens que a coleta da TFleet grava na tabela viagens e aponta
-- as que o motorista abriu errado no app de apontamento:
--   1 SENTIDO        ADM aberta como IDA à tarde (era VOLTA) ou VOLTA de manhã (era IDA);
--                    turno com horário de outro sentido.
--   2 ROTA ESPECIAL  rota que, em certo horário, tem outro nome (CT7 às 7h = CT7 INTERNO).
--   3 REPETIDA       mesmo carro abriu a mesma rota e sentido 2 vezes com 3 h ou mais entre elas
--                    (uma deveria ser o outro sentido). Reabrir logo depois (KM/horário errado) não conta;
--                    se a regra do sentido já explica (ida aberta de novo à tarde), só a da tarde aparece, como Sentido.
--   4 ROTA DUPLICADA mesma rota e sentido aberta por 2 carros no mesmo período:
--                    o carro que não costuma fazer essa rota provavelmente abriu a rota errada.
--   5 DUAS ROTAS     mesmo carro abriu 2 rotas diferentes no mesmo sentido em menos de 1 h.
--   6 DOIS CARROS    mesmo motorista aparece em 2 carros ao mesmo tempo (login de outro?).
-- Todo dia (hora em abt_config.hora_aviso) os casos novos dos dias anteriores vão para
-- UMA demanda da Caliman no quadro Demandas (e-mail com planilha anexa pelo robô do quadro).
-- Enquanto essa demanda não for marcada Entregue/Cancelado, os casos novos entram nela.
--
-- Rodar inteiro no Supabase → SQL Editor → New query → Run. Pode rodar de novo.
-- Depende de: lotacao.sql (tabela viagens) e solicitacoes.sql (quadro Demandas, mesma senha).
-- =====================================================================

-- ---------------------------------------------------------------- tabelas
create table if not exists public.abt_config (
  id                 int primary key default 1 check (id = 1),
  ativo              boolean not null default true,     -- desligado: só mostra no painel, não cria demanda
  fornecedor         text not null default 'CALIMAN',   -- fornecedor da demanda no quadro
  emails             text[] not null default '{}',      -- quem recebe o e-mail da demanda (Caliman)
  emails_cc          text[] not null default '{}',      -- cópia (você, supervisão)
  hora_aviso         int not null default 9,            -- hora de Belém em que manda os casos novos
  ida_tarde_apos     time not null default '11:00',     -- ADM: IDA depois disso = devia ser VOLTA
  volta_manha_antes  time not null default '10:00',     -- ADM: VOLTA antes disso = devia ser IDA
  sem_regra_sentido  text[] not null default '{APRENDIZ%,EXTRA%,IN HAUS%}',  -- linhas com horário próprio
  min_dois_carros    int not null default 30,           -- motorista em 2 carros com saídas a menos de X min
  min_duas_rotas     int not null default 60,           -- carro com 2 rotas no mesmo sentido em menos de X min
  ultimo_envio       date
);
insert into public.abt_config (id) values (1) on conflict (id) do nothing;

-- rotas que em certo horário têm outro nome (a 2ª abertura do CT7 às 7h é o CT7 INTERNO)
create table if not exists public.abt_especiais (
  id        bigserial primary key,
  linha     text not null,           -- parte do nome da linha como vem da TFleet (ex.: CT7)
  tipo      text,                    -- IDA / VOLTA / vazio = os dois
  das       time not null,
  ate       time not null,
  correta   text not null,           -- como deveria ter sido aberta
  ativo     boolean not null default true
);
insert into public.abt_especiais (linha, tipo, das, ate, correta)
select 'CT7', 'IDA', '06:30', '08:30', 'CT7 INTERNO'
where not exists (select 1 from public.abt_especiais);

-- casos já vistos (1 linha por viagem + regra): guarda se foi avisado, em qual demanda e a tratativa
create table if not exists public.abt_casos (
  viagem_id    text not null,
  regra        text not null,
  data_local   date not null,
  hora         time,
  frota        text,
  motorista    text,
  linha        text,
  tipo         text,
  tipolinha    text,
  ocupacao     int,
  gravidade    text,
  problema     text,
  sugestao     text,
  detectado_em timestamptz not null default now(),
  avisado_em   timestamptz,
  cartao_id    bigint,
  situacao     text not null default 'aberto' check (situacao in ('aberto','orientado','dds','geral','corrigido','falso')),
  obs          text,
  marcado_por  text,
  marcado_em   timestamptz,
  primary key (viagem_id, regra)
);
create index if not exists abt_casos_data on public.abt_casos (data_local desc);

-- evidências da tratativa (foto da conversa, print da TFleet corrigida, PDF...), por viagem
create table if not exists public.abt_evidencias (
  id          bigserial primary key,
  viagem_id   text not null,
  nome        text not null,
  tipo        text,
  tamanho     int not null,
  dados       bytea not null,
  enviado_por text,
  enviado_em  timestamptz not null default now()
);
create index if not exists abt_evidencias_viagem on public.abt_evidencias (viagem_id);
alter table public.abt_evidencias enable row level security;
revoke all on public.abt_evidencias from anon, authenticated;
alter table public.abt_casos drop constraint if exists abt_casos_situacao_check;
alter table public.abt_casos add constraint abt_casos_situacao_check check (situacao in ('aberto','orientado','dds','geral','corrigido','falso'));

alter table public.abt_config    enable row level security;   -- sem policy: só pelas funções
alter table public.abt_especiais enable row level security;
alter table public.abt_casos     enable row level security;
revoke all on public.abt_config, public.abt_especiais, public.abt_casos from anon, authenticated;

-- ---------------------------------------------------------------- auxiliares
create or replace function public._abt_hoje() returns date
language sql stable as $$ select (now() at time zone 'America/Belem')::date $$;

create or replace function public._abt_lin(p text) returns text
language sql immutable as $$ select regexp_replace(upper(trim(coalesce(p, ''))), '\s+', ' ', 'g') $$;

-- rotas escolhidas em "Rotas vigiadas" na página Visitas aos carros (mesma lista das idas que não subiram).
-- Devolve as linhas normalizadas; null = nenhuma escolhida (ou Visitas não instalada) → olha todas.
create or replace function public._abt_vigiadas() returns text[]
language plpgsql stable security definer set search_path = public as $$
declare r text[];
begin
  if to_regclass('public.vis_rotas_vigiadas') is null then return null; end if;
  execute 'select array_agg(distinct public._abt_lin(linha)) from public.vis_rotas_vigiadas' into r;
  return r;
end $$;

-- ---------------------------------------------------------------- detecção
-- Devolve 1 linha por viagem + regra no período. Usa 30 dias antes para aprender o costume
-- de cada motorista (rota mais feita) e o horário normal de cada rota de turno.
drop function if exists public.abt_detectar(date, date);
create or replace function public.abt_detectar(p_de date, p_ate date)
returns table (viagem_id text, regra text, gravidade text, data_local date, hora time, frota text, motorista text,
               linha text, tipo text, tipolinha text, ocupacao int, problema text, sugestao text)
-- plpgsql + plano feito com as datas reais (no 'language sql' o Postgres planejava sem saber o período e ficava lento)
language plpgsql stable security definer set search_path = public set plan_cache_mode = force_custom_plan as $$
#variable_conflict use_column
begin
return query
with cfg as (select c.*, public._abt_vigiadas() as vg from abt_config c where id = 1),   -- vg = rotas vigiadas (null = todas)
base as (
  select v.id, v.data_local, v.hora_saida as hora, v.saida_ts, v.chegada_ts, trim(v.frota) as frota,
         upper(trim(v.motorista)) as motorista, _abt_lin(v.linha) as linha, upper(trim(v.tipo)) as tipo,
         upper(trim(coalesce(v.tipolinha, ''))) as tipolinha, v.ocupacao,
         case when v.hora_saida < '11:00' then 'M' else 'T' end as per,
         -- próxima abertura do mesmo carro/sentido/grupo no dia (para "abriu sem ler e reabriu logo depois")
         lead(v.saida_ts) over (partition by v.data_local, trim(v.frota), upper(trim(v.tipo)), upper(trim(coalesce(v.tipolinha, '')))
                                order by v.saida_ts) as prox_ts
  from (select distinct on (coalesce(x.frota, x.placa), x.saida_ts) x.*      -- se a TFleet corrigiu o sentido/rota,
          from viagens x                                                      -- vale só a versão mais nova da viagem
         where x.data_local between p_de - 30 and p_ate
         order by coalesce(x.frota, x.placa), x.saida_ts, x.coletado_em desc) v
  where v.linha is not null and v.hora_saida is not null and v.tipo is not null
),
-- costume: quantas vezes cada motorista fez cada linha (mesmo grupo) nos 30 dias
cost as (
  select motorista, tipolinha, linha, count(*) as n,
         sum(count(*)) over (partition by motorista, tipolinha) as tot,
         row_number() over (partition by motorista, tipolinha order by count(*) desc, linha) as rk
  from base where motorista <> '' group by 1, 2, 3
),
-- horário normal (mediana em minutos) de cada linha + grupo + sentido
med as (
  select linha, tipolinha, tipo, count(*) as n,
         percentile_cont(0.5) within group (order by extract(epoch from hora) / 60) as m
  from base group by 1, 2, 3
),
v as (                       -- só o período pedido, com o sentido "corrigido" pelas regras de horário
  select b.*,
    case
      when b.tipolinha like 'ADM%' and not (b.linha like any (cfg.sem_regra_sentido)) then
        case when b.tipo = 'IDA' and b.hora >= cfg.ida_tarde_apos then 'VOLTA'
             when b.tipo = 'VOLTA' and b.hora < cfg.volta_manha_antes then 'IDA' end
      when b.tipolinha like 'TURNO%' then
        (select case when abs(extract(epoch from b.hora) / 60 - o.m) + 60 < abs(extract(epoch from b.hora) / 60 - s.m)
                      and abs(extract(epoch from b.hora) / 60 - s.m) > 150 then o.tipo end
           from med s join med o on o.linha = s.linha and o.tipolinha = s.tipolinha and o.tipo <> s.tipo and o.n >= 3
          where s.linha = b.linha and s.tipolinha = b.tipolinha and s.tipo = b.tipo and s.n >= 3 limit 1)
    end as tipo_certo,
    (cfg.vg is null or b.linha = any (cfg.vg)) as vig     -- só as rotas vigiadas viram caso (filtra cedo: deixa rápido)
  from base b cross join cfg
  where b.data_local between p_de and p_ate
    -- abriu SEM ler ninguém, fechou e abriu de novo logo depois (outra rota, ou a mesma com KM/horário certo):
    -- o motorista corrigiu, não é erro
    and not coalesce(coalesce(b.ocupacao, 0) = 0 and b.frota is not null and b.prox_ts > b.saida_ts
             and b.prox_ts - b.saida_ts < make_interval(mins => cfg.min_duas_rotas), false)
),
v2 as (select v.*, coalesce(v.tipo_certo, v.tipo) as tipo_ef,
              case when coalesce(v.tipo_certo, v.tipo) = 'IDA' and v.tipolinha like 'ADM%' then 'M'
                   when coalesce(v.tipo_certo, v.tipo) = 'VOLTA' and v.tipolinha like 'ADM%' then 'T'
                   else v.per end as per_ef
       from v),
hab as (select motorista, tipolinha, linha as habitual, n, tot from cost where rk = 1),
r1 as (
  select v.id, '1 SENTIDO' as regra, 'alta' as grav,
         v.tipo || ' aberta às ' || to_char(v.hora, 'HH24:MI') ||
           case when v.tipolinha like 'ADM%' then case when v.tipo = 'IDA' then ' (à tarde)' else ' (de manhã)' end
                else ' (horário de ' || v.tipo_certo || ' nesse turno)' end as problema,
         'Deveria ser ' || v.tipo_certo || '. Do jeito que está, a rota aparece como se tivesse ido 2 vezes.' as sugestao
  from v where v.tipo_certo is not null and v.vig
),
r2 as (
  select v.id, '2 ROTA ESPECIAL', 'alta',
         v.linha || ' ' || v.tipo || ' aberta às ' || to_char(v.hora, 'HH24:MI'),
         'Nesse horário deveria ser aberta como ' || e.correta || '.'
  from v join abt_especiais e on e.ativo and v.linha like '%' || _abt_lin(e.linha) || '%'
   and (e.tipo is null or upper(e.tipo) = v.tipo) and v.hora between e.das and e.ate
  where v.vig
),
r3 as (                      -- mesma rota + sentido no mesmo carro de novo, 3 h ou mais depois, sem outra regra que explique:
                             -- uma das duas deveria ser o outro sentido. Reaberta logo depois (KM/horário) não conta.
  select x.id, '3 REPETIDA', 'alta',
         'Abriu ' || x.linha || ' ' || x.tipo || ' às ' || to_char(x.ant, 'HH24:MI') || ' e de novo às ' || to_char(x.hora, 'HH24:MI'),
         'Uma das duas deveria ser ' || case when x.tipo = 'IDA' then 'VOLTA' else 'IDA' end || '. Conferir com o motorista qual era.'
  from (select v.*, lag(v.hora) over w as ant, lag(v.id) over w as ant_id, lag(v.saida_ts) over w as ant_ts
          from v window w as (partition by v.data_local, v.frota, v.linha, v.tipolinha, v.tipo order by v.saida_ts)) x
  where x.vig and x.ant_id is not null and x.saida_ts - x.ant_ts >= interval '3 hours'
    and not exists (select 1 from r1 where r1.id in (x.id, x.ant_id))
    and not exists (select 1 from r2 where r2.id in (x.id, x.ant_id))
),
grp as (                     -- mesma rota + sentido (corrigido) + período, carros diferentes
  select v2.*, (min(v2.frota) over pp <> max(v2.frota) over pp) as varios,
         coalesce(c.n::numeric / nullif(c.tot, 0), 0) as costume
  from v2 left join cost c on c.motorista = v2.motorista and c.tipolinha = v2.tipolinha and c.linha = v2.linha
  window pp as (partition by v2.data_local, v2.linha, v2.tipolinha, v2.tipo_ef, v2.per_ef)
),
dono as (
  select distinct on (data_local, linha, tipolinha, tipo_ef, per_ef) id as dono_id, frota as dono_frota, data_local, linha, tipolinha, tipo_ef, per_ef
  from grp where varios
  order by data_local, linha, tipolinha, tipo_ef, per_ef, costume desc, coalesce(ocupacao, 0) desc, hora
),
-- carros de cada rota/sentido/período (calculado 1 vez por grupo, não 1 vez por viagem)
lst as (
  select data_local, linha, tipolinha, tipo_ef, per_ef,
         array_agg(frota order by hora, frota) as fr,
         array_agg(frota || ' (' || coalesce(initcap(split_part(motorista, ' ', 1)), '?') || ' ' || to_char(hora, 'HH24:MI') || ')'
                   order by hora, frota) as rot
  from grp group by 1, 2, 3, 4, 5
),
-- o que cada carro/motorista abriu no dia, em ordem de horário (para achar o outro sentido)
dia as (
  select data_local, frota, motorista, tipolinha, array_agg(tipo_ef order by hora) as ts, array_agg(linha order by hora) as ls
  from v2 where frota is not null and motorista is not null group by 1, 2, 3, 4
),
r4 as (
  select g.id, '4 ROTA DUPLICADA', 'media',
         'A mesma rota (' || g.linha || ' ' || g.tipo_ef || ') também foi aberta pelo carro ' ||
           (select string_agg(u.r, ', ' order by u.i) from unnest(l.fr, l.rot) with ordinality u(f, r, i) where u.f <> g.frota),
         case when coalesce(op.linha, h.habitual) is not null and coalesce(op.linha, h.habitual) <> g.linha then
           'Provável rota errada: ' ||
           case when op.linha is not null and op.linha <> g.linha
                then 'na ' || op.tipo_ef || ' o mesmo carro e motorista abriram ' || op.linha
                else 'esse motorista costuma fazer ' || h.habitual end ||
           case when z.linha is null
                then ', que ficou SEM ' || g.tipo_ef || ' nesse dia.' else '.' end
         else 'Dois carros na mesma rota e sentido: conferir se um deles era outra rota (ou se foi carro extra).' end
  from grp g join dono d on d.data_local = g.data_local and d.linha = g.linha and d.tipolinha = g.tipolinha
                         and d.tipo_ef = g.tipo_ef and d.per_ef = g.per_ef and d.dono_id <> g.id
  join lst l on l.data_local = g.data_local and l.linha = g.linha and l.tipolinha = g.tipolinha and l.tipo_ef = g.tipo_ef and l.per_ef = g.per_ef
  left join hab h on h.motorista = g.motorista and h.tipolinha = g.tipolinha
  left join dia dd on dd.data_local = g.data_local and dd.frota = g.frota and dd.motorista = g.motorista and dd.tipolinha = g.tipolinha
  left join lateral (select u.l as linha, u.t as tipo_ef        -- o que o mesmo carro/motorista abriu no outro sentido do dia
                       from unnest(dd.ts, dd.ls) with ordinality u(t, l, i)
                      where u.t <> g.tipo_ef order by u.i limit 1) op on g.tipolinha like 'ADM%'
  left join lst z on z.data_local = g.data_local and z.linha = coalesce(op.linha, h.habitual)   -- a rota provável teve viagem nesse sentido?
                 and z.tipolinha = g.tipolinha and z.tipo_ef = g.tipo_ef and z.per_ef = g.per_ef
  where g.vig and g.frota <> d.dono_frota
),
r5 as (                      -- mesmo carro, 2 rotas diferentes no mesmo sentido, em menos de X min: a 1ª costuma ser a errada
  select a.id, '5 DUAS ROTAS', 'media',
         'Abriu ' || a.linha || ' ' || a.tipo || ' às ' || to_char(a.hora, 'HH24:MI') || ' e leu ' || a.ocupacao || ' passageiro(s); '
           || extract(minute from b.saida_ts - a.saida_ts)::int + 60 * extract(hour from b.saida_ts - a.saida_ts)::int
           || ' min depois fechou e abriu ' || b.linha || ' (' || to_char(b.hora, 'HH24:MI') || ')',
         case when h.habitual = a.linha
              then 'Conferir a 2ª abertura (' || b.linha || '): o motorista costuma fazer ' || a.linha || '.'
              else 'Abriu a rota errada primeiro e corrigiu, mas os ' || a.ocupacao || ' passageiro(s) lidos ficaram contados em ' || a.linha
                   || ' e não em ' || b.linha || '. Orientar o motorista a conferir a rota antes de começar a ler.' end
  from v a join v b on b.data_local = a.data_local and b.frota = a.frota and b.tipo = a.tipo and b.tipolinha = a.tipolinha
   and b.linha <> a.linha and b.saida_ts > a.saida_ts
   and b.saida_ts - a.saida_ts < make_interval(mins => (select min_duas_rotas from cfg))
   and coalesce(a.ocupacao, 0) > 0 and a.vig
  left join hab h on h.motorista = a.motorista and h.tipolinha = a.tipolinha
),
r6 as (                      -- mesmo motorista em 2 carros ao mesmo tempo
  select b.id, '6 DOIS CARROS', 'verificar',
         initcap(b.motorista) || ' já estava no carro ' || a.frota || ' (' || a.linha || ' ' || a.tipo || ' às ' || to_char(a.hora, 'HH24:MI') || ')',
         'O mesmo motorista não dirige 2 carros juntos: provável login de outro motorista neste carro.'
  from v a join v b on b.motorista = a.motorista and a.motorista <> '' and b.frota <> a.frota and b.saida_ts > a.saida_ts
   and case when a.chegada_ts is not null then b.saida_ts < a.chegada_ts
            else b.saida_ts - a.saida_ts < make_interval(mins => (select min_dois_carros from cfg)) end
  where b.vig
),
todas as (select * from r1 union all select * from r2 union all select * from r3
          union all select * from r4 union all select * from r5 union all select * from r6)
select t.id::text, t.regra::text, t.grav::text, v.data_local::date, v.hora::time, v.frota::text, v.motorista::text, v.linha::text,
       v.tipo::text, v.tipolinha::text, v.ocupacao::int, t.problema::text, t.sugestao::text
from todas t join v on v.id = t.id
where v.vig                                         -- só as rotas escolhidas em "Rotas vigiadas" (Visitas)
order by v.data_local desc, v.hora, t.regra;
end $$;
revoke execute on function public.abt_detectar(date, date) from public, anon, authenticated;

-- ---------------------------------------------------------------- registrar + avisar (roda sozinho de hora em hora)
-- 1) grava os casos novos dos últimos p_dias;
-- 2) depois da hora_aviso, 1 vez por dia: casos de dias ANTERIORES ainda não avisados →
--    demanda da Caliman no quadro (cria, ou soma na que está aberta) + e-mail com planilha.
create or replace function public.abt_rodar(p_dias int default 3, p_forcar boolean default false) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  cfg abt_config; hoje date := _abt_hoje(); novos int; n int; c sol_cartoes; eid bigint; aid bigint;
  lista text; csv text; per text; assunto text; corpo text; cid bigint; criou boolean := false; b bytea;
begin
  select * into cfg from abt_config where id = 1;
  insert into abt_casos (viagem_id, regra, data_local, hora, frota, motorista, linha, tipo, tipolinha, ocupacao,
                         gravidade, problema, sugestao)
  select d.viagem_id, d.regra, d.data_local, d.hora, d.frota, d.motorista, d.linha, d.tipo, d.tipolinha, d.ocupacao,
         d.gravidade, d.problema, d.sugestao
  from abt_detectar(hoje - greatest(p_dias, 0), hoje) d
  on conflict (viagem_id, regra) do update set problema = excluded.problema, sugestao = excluded.sugestao,
     ocupacao = excluded.ocupacao, motorista = excluded.motorista
  where abt_casos.avisado_em is null;
  get diagnostics novos = row_count;

  if not cfg.ativo or to_regclass('public.sol_cartoes') is null then return novos || ' caso(s) gravado(s); aviso desligado.'; end if;
  if not p_forcar and (cfg.ultimo_envio = hoje or extract(hour from now() at time zone 'America/Belem') < cfg.hora_aviso) then
    return novos || ' caso(s) gravado(s).';
  end if;

  select count(*), min(data_local)::text || ' a ' || max(data_local)::text into n, per
    from abt_casos where avisado_em is null and situacao = 'aberto' and data_local < hoje;
  update abt_config set ultimo_envio = hoje where id = 1;
  if n = 0 then return novos || ' caso(s) gravado(s); nada novo para avisar.'; end if;

  -- 1 linha por viagem (junta as regras da mesma viagem)
  with x as (
    select data_local, hora, frota, motorista, linha, tipo, ocupacao,
           string_agg(problema, ' · ' order by regra) as problema,
           (array_agg(sugestao order by regra))[1] as sugestao
    from abt_casos where avisado_em is null and situacao = 'aberto' and data_local < hoje
    group by viagem_id, data_local, hora, frota, motorista, linha, tipo, ocupacao)
  select string_agg('• ' || to_char(data_local, 'DD/MM') || ' ' || to_char(hora, 'HH24:MI') || ' · carro ' || frota || ' · ' ||
                    coalesce(initcap(motorista), '?') || chr(10) || '  ' || linha || ' ' || tipo ||
                    coalesce(' (' || ocupacao || ' pass.)', '') || chr(10) || '  ' || problema || chr(10) || '  → ' || sugestao,
                    chr(10) || chr(10) order by data_local, hora),
         count(*)
    into lista, n from x;
  per := (select to_char(min(data_local), 'DD/MM') || case when min(data_local) <> max(data_local) then ' a ' || to_char(max(data_local), 'DD/MM') else '' end
            from abt_casos where avisado_em is null and situacao = 'aberto' and data_local < hoje);

  csv := E'﻿' || 'Data;Hora;Carro;Motorista;Rota;Sentido;Grupo;Passageiros;Regra;Problema;O que fazer' || chr(13) || chr(10) ||
    (select string_agg(concat_ws(';', to_char(data_local, 'DD/MM/YYYY'), to_char(hora, 'HH24:MI'), frota, motorista, linha, tipo, tipolinha,
                       coalesce(ocupacao::text, ''), regra, replace(problema, ';', ','), replace(sugestao, ';', ',')), chr(13) || chr(10)
                       order by data_local, hora, regra)
       from abt_casos where avisado_em is null and situacao = 'aberto' and data_local < hoje);

  -- demanda aberta do robô para esse fornecedor? soma nela; senão cria
  select * into c from sol_cartoes where criado_por = 'Robô aberturas' and lower(fornecedor) = lower(cfg.fornecedor)
     and status not in ('Entregue', 'Cancelado') order by id desc limit 1;
  if c.id is null then
    insert into sol_cartoes (fornecedor, assunto, descricao, status, emails, criado_por, ultimo_contato)
    values (cfg.fornecedor, 'Viagens abertas erradas no app (motoristas)',
      'Viagens abertas no app de apontamento com sentido, rota ou horário errados. Isso conta passageiros na rota errada '
      || 'e faz a rota aparecer como se tivesse ido 2 vezes (ou não ter ido).' || chr(10) || chr(10)
      || 'Pedimos à Caliman: (1) orientar os motoristas da lista, (2) dizer como vai tratar e (3) até quando. '
      || 'Os casos novos entram nesta mesma demanda até ela ser marcada como Entregue.',
      'Enviado', _sol_emails_limpos(cfg.emails || cfg.emails_cc), 'Robô aberturas', hoje)
    returning * into c;
    insert into sol_historico (cartao_id, quem, tipo, texto) values (c.id, 'Robô aberturas', 'criou', 'Demanda criada automaticamente');
    criou := true;
  end if;
  insert into sol_historico (cartao_id, quem, tipo, texto, dados) values (c.id, 'Robô aberturas', 'comentario',
    n || ' viagem(ns) aberta(s) errada(s) em ' || per || ':' || chr(10) || chr(10) || lista,
    jsonb_build_object('casos', n, 'periodo', per));

  -- e-mail (o robô do quadro manda) com a planilha
  if cardinality(_sol_emails_limpos(cfg.emails || cfg.emails_cc)) > 0 then
    assunto := 'Viagens abertas erradas no app – ' || per || ' (' || n || ')';
    corpo := 'Bom dia,' || chr(10) || chr(10) ||
      'Encontramos ' || n || ' viagem(ns) aberta(s) errada(s) no app de apontamento em ' || per || '. ' ||
      'Elas contam passageiros na rota ou no sentido errado e deixam o BDV inconsistente.' || chr(10) || chr(10) ||
      lista || chr(10) || chr(10) ||
      'Pedimos, por favor:' || chr(10) ||
      '1. Orientar os motoristas citados (ida de manhã / volta à tarde no ADM; CT7 das 7h = CT7 INTERNO; abrir a rota que realmente vai fazer).' || chr(10) ||
      '2. Responder como vão tratar e até quando (prazo) — pode ser direto na demanda, pelo link abaixo.' || chr(10) ||
      '3. Se algum caso estiver certo (ex.: carro extra), avisar para tirarmos da lista.' || chr(10) || chr(10) ||
      'A planilha com todos os casos vai em anexo.';
    insert into sol_emails (cartao_id, para, cc, assunto, corpo, criado_por)
    values (c.id, _sol_emails_limpos(cfg.emails), _sol_emails_limpos(cfg.emails_cc), assunto, corpo, 'Robô aberturas')
    returning id into eid;
    b := convert_to(csv, 'UTF8');
    insert into sol_anexos (cartao_id, email_id, nome, tipo, tamanho, dados, enviado_por)
    values (c.id, eid, 'aberturas-erradas-' || replace(replace(per, '/', '-'), ' ', '_') || '.csv', 'text/csv', length(b), b, 'Robô aberturas')
    returning id into aid;
    insert into sol_email_anexos (email_id, anexo_id) values (eid, aid);
    insert into sol_historico (cartao_id, quem, tipo, texto) values (c.id, 'Robô aberturas', 'email', 'E-mail: ' || assunto);
  end if;
  update sol_cartoes set ultimo_contato = hoje, atualizado_em = now(),
    status = case when status = 'Sem resposta' then 'Enviado' else status end where id = c.id;

  -- WhatsApp para quem tem celular nos contatos da demanda (se a fila do quadro existir)
  begin
    perform _sol_whats_fila(c.id, _sol_whats_para(c),
      _sol_whats_msg(c, '🚌 *' || n || ' viagem(ns) aberta(s) errada(s)* em ' || per,
                     'A lista está na demanda. Pedimos orientar os motoristas e informar como e até quando vão tratar.'));
  exception when others then null;
  end;

  update abt_casos set avisado_em = now(), cartao_id = c.id
   where avisado_em is null and situacao = 'aberto' and data_local < hoje;
  return novos || ' caso(s) gravado(s); ' || n || ' viagem(ns) avisada(s) na demanda ' || c.id || case when criou then ' (nova)' else '' end || '.';
end $$;
revoke execute on function public.abt_rodar(int, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------- painel (mesma senha do quadro Demandas)
create or replace function public._abt_exige(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._sol_exige(p_token);
begin
  if q->>'tipo' <> 'interno' then raise exception 'Este painel é só da equipe.'; end if;
  return q;
end $$;
revoke execute on function public._abt_exige(text) from public, anon, authenticated;

-- dados do painel (usado pelo painel /aberturas/ e pela página Visitas aos carros)
-- p_caliman = true: esconde os casos marcados "estava certa" e os e-mails dos ajustes
create or replace function public._abt_dados(de date, ate date, p_caliman boolean default false) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if ate - de > 62 then raise exception 'Escolha um período de até 2 meses.'; end if;
  return jsonb_build_object(
    'de', de, 'ate', ate, 'hoje', _abt_hoje(),
    'casos', (select coalesce(jsonb_agg(jsonb_build_object(
        'viagem_id', d.viagem_id, 'regra', d.regra, 'gravidade', d.gravidade, 'data', d.data_local, 'hora', to_char(d.hora, 'HH24:MI'),
        'frota', d.frota, 'motorista', d.motorista, 'linha', d.linha, 'tipo', d.tipo, 'tipolinha', d.tipolinha,
        'ocupacao', d.ocupacao, 'problema', d.problema, 'sugestao', d.sugestao,
        'situacao', coalesce(c.situacao, 'aberto'), 'obs', c.obs, 'marcado_por', c.marcado_por, 'marcado_em', c.marcado_em,
        'evid', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'nome', e.nome, 'tipo', e.tipo, 'tamanho', e.tamanho,
                   'por', e.enviado_por, 'em', e.enviado_em) order by e.id), '[]'::jsonb) from abt_evidencias e where e.viagem_id = d.viagem_id),
        'avisado_em', c.avisado_em, 'cartao_id', c.cartao_id) order by d.data_local desc, d.hora desc), '[]'::jsonb)
      from abt_detectar(de, ate) d left join abt_casos c on c.viagem_id = d.viagem_id and c.regra = d.regra
      where not (p_caliman and coalesce(c.situacao, 'aberto') = 'falso')),
    'viagens', (select count(*) from viagens, (select _abt_vigiadas() as l) vg where data_local between de and ate
                  and (vg.l is null or _abt_lin(linha) = any (vg.l))),
    'rotas_vigiadas', coalesce(cardinality(_abt_vigiadas()), 0),
    'coleta', (select max(coletado_em) from viagens),
    'demanda', (select jsonb_build_object('id', s.id, 'status', s.status, 'prazo', s.prazo, 'responsavel', s.responsavel,
                  'link', _sol_link(s)) from sol_cartoes s where s.criado_por = 'Robô aberturas' order by s.id desc limit 1),
    'config', (select jsonb_build_object('ativo', ativo, 'fornecedor', fornecedor, 'hora_aviso', hora_aviso, 'ultimo_envio', ultimo_envio,
                  'especiais', (select coalesce(jsonb_agg(to_jsonb(e) order by e.id), '[]'::jsonb) from abt_especiais e))
                  || case when p_caliman then '{}'::jsonb else jsonb_build_object('emails', emails, 'emails_cc', emails_cc) end
               from abt_config where id = 1));
end $$;
revoke execute on function public._abt_dados(date, date, boolean) from public, anon, authenticated;

create or replace function public.abt_painel(p_token text, p_de date default null, p_ate date default null) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_exige(p_token);
begin
  return (jsonb_build_object('quem', q) || _abt_dados(coalesce(p_de, _abt_hoje() - 6), coalesce(p_ate, _abt_hoje())))::json;
end $$;

-- página Visitas aos carros: Caliman (celular/matrícula) e equipe (senha do Demandas) veem; só a equipe marca
create or replace function public.abt_visitas(p_token text, p_de date default null, p_ate date default null) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb;
begin
  if to_regprocedure('public._vis_exige(text,text)') is null then raise exception 'Página Visitas não instalada.'; end if;
  execute 'select public._vis_exige($1, null)' into q using p_token;
  return (jsonb_build_object('quem', q) || _abt_dados(coalesce(p_de, _abt_hoje() - 6), coalesce(p_ate, _abt_hoje()),
          q->>'tipo' <> 'equipe'))::json;
end $$;

-- marcar um caso: corrigido (a Caliman/TFleet ajustou) · falso (estava certo, ex. carro extra) · aberto (desfazer)
create or replace function public.abt_marcar(p_token text, p_viagem text, p_regra text, p_situacao text, p_obs text default null) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_exige(p_token); d record;
begin
  if p_situacao not in ('aberto', 'orientado', 'dds', 'geral', 'falso') then raise exception 'Situação inválida.'; end if;
  if not exists (select 1 from abt_casos where viagem_id = p_viagem and regra = p_regra) then
    select * into d from abt_detectar((select data_local from viagens where id = p_viagem), (select data_local from viagens where id = p_viagem)) x
     where x.viagem_id = p_viagem and x.regra = p_regra;
    if d.viagem_id is null then raise exception 'Caso não encontrado.'; end if;
    insert into abt_casos (viagem_id, regra, data_local, hora, frota, motorista, linha, tipo, tipolinha, ocupacao, gravidade, problema, sugestao)
    values (d.viagem_id, d.regra, d.data_local, d.hora, d.frota, d.motorista, d.linha, d.tipo, d.tipolinha, d.ocupacao, d.gravidade, d.problema, d.sugestao);
  end if;
  update abt_casos set situacao = p_situacao, obs = nullif(trim(coalesce(p_obs, '')), ''), marcado_por = q->>'nome', marcado_em = now()
   where viagem_id = p_viagem and regra = p_regra;
  return 'ok';
end $$;

-- quem está usando: Caliman (celular, token tfv_) ou equipe (senha do Demandas). Devolve q + eq + quem (nome para o histórico)
create or replace function public._abt_quem(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb; eq boolean;
begin
  if p_token like 'tfv_%' then
    execute 'select public._vis_exige($1, null)' into q using p_token;
    eq := q->>'tipo' = 'equipe';
  else
    q := _abt_exige(p_token); eq := true;
  end if;
  return q || jsonb_build_object('eq', eq, 'quem',
    (q->>'nome') || case when eq then '' else ' (' || coalesce(nullif(q->>'empresa', ''), 'Caliman') || ')' end);
end $$;
revoke execute on function public._abt_quem(text) from public, anon, authenticated;

-- tratativa de uma viagem (todas as regras dela), pela página Visitas aos carros ou pelo painel:
--   orientado = conversou com o motorista · corrigido = acertado na TFleet · falso = estava certa (só equipe) · aberto = desfazer
-- justificativa obrigatória (menos para reabrir) e, para orientado/corrigido, pelo menos 1 evidência (foto, print ou PDF).
-- p_evid = [{nome, tipo, base64}] (até 5 arquivos de 5 MB). Se a viagem já foi para a demanda, a tratativa entra como
-- comentário nela e as evidências vão como documentos do cartão.
drop function if exists public.abt_tratar(text, text, text, text);
create or replace function public.abt_tratar(p_token text, p_viagem text, p_situacao text, p_obs text, p_evid jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_quem(p_token); quem text := q->>'quem'; eq boolean := (q->>'eq')::boolean;
  d record; e jsonb; b bytea; n int := 0; nev int := 0; cid bigint; txt text; nomes text[] := '{}';
begin
  if p_situacao not in ('aberto', 'orientado', 'dds', 'geral', 'falso') then raise exception 'Escolha o que foi feito.'; end if;
  if p_situacao = 'falso' and not eq then raise exception 'Só a equipe marca que a viagem estava certa. Explique na justificativa.'; end if;
  if p_situacao <> 'aberto' and length(trim(coalesce(p_obs, ''))) < 5 then raise exception 'Escreva a justificativa (o que foi feito).'; end if;
  if jsonb_typeof(p_evid) = 'array' and jsonb_array_length(p_evid) > 5 then raise exception 'Mande no máximo 5 arquivos por vez.'; end if;
  if p_situacao in ('orientado', 'dds', 'geral') and coalesce(jsonb_array_length(case when jsonb_typeof(p_evid) = 'array' then p_evid end), 0) = 0
     and not exists (select 1 from abt_evidencias where viagem_id = p_viagem) then
    raise exception 'Anexe a evidência (foto da conversa, da orientação ou lista de presença do DDS).';
  end if;
  -- grava os casos da viagem que ainda não estão na tabela
  for d in select * from abt_detectar((select data_local from viagens where id = p_viagem), (select data_local from viagens where id = p_viagem)) x
            where x.viagem_id = p_viagem loop
    insert into abt_casos (viagem_id, regra, data_local, hora, frota, motorista, linha, tipo, tipolinha, ocupacao, gravidade, problema, sugestao)
    values (d.viagem_id, d.regra, d.data_local, d.hora, d.frota, d.motorista, d.linha, d.tipo, d.tipolinha, d.ocupacao, d.gravidade, d.problema, d.sugestao)
    on conflict do nothing;
  end loop;
  update abt_casos set situacao = p_situacao, obs = nullif(trim(coalesce(p_obs, '')), ''), marcado_por = quem, marcado_em = now()
   where viagem_id = p_viagem;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Viagem não encontrada.'; end if;
  select max(cartao_id), max(to_char(data_local, 'DD/MM') || ' ' || to_char(hora, 'HH24:MI') || ' · carro ' || frota || ' · ' || linha || ' ' || tipo)
    into cid, txt from abt_casos where viagem_id = p_viagem;
  -- evidências
  if jsonb_typeof(p_evid) = 'array' then
    for e in select * from jsonb_array_elements(p_evid) loop
      b := decode(coalesce(e->>'base64', ''), 'base64');
      if length(b) = 0 then continue; end if;
      if length(b) > 5 * 1024 * 1024 then raise exception 'O arquivo % passa de 5 MB.', coalesce(e->>'nome', ''); end if;
      insert into abt_evidencias (viagem_id, nome, tipo, tamanho, dados, enviado_por)
      values (p_viagem, coalesce(nullif(trim(e->>'nome'), ''), 'evidencia'), nullif(e->>'tipo', ''), length(b), b, quem);
      nev := nev + 1; nomes := nomes || coalesce(nullif(trim(e->>'nome'), ''), 'evidencia');
      -- também como documento do cartão da demanda (se o quadro tiver documentos)
      if cid is not null and exists (select 1 from information_schema.columns where table_schema = 'public'
                                       and table_name = 'sol_anexos' and column_name = 'cartao_id') then
        execute 'insert into sol_anexos (cartao_id, nome, tipo, tamanho, dados, enviado_por) values ($1, $2, $3, $4, $5, $6)'
          using cid, 'Viagem ' || replace(split_part(txt, ' · ', 1), '/', '-') || ' carro ' || split_part(split_part(txt, ' · carro ', 2), ' ', 1)
                     || ' - ' || coalesce(nullif(trim(e->>'nome'), ''), 'evidencia'), nullif(e->>'tipo', ''), length(b), b, quem;
      end if;
    end loop;
  end if;
  if cid is not null and to_regclass('public.sol_historico') is not null then
    insert into sol_historico (cartao_id, quem, tipo, texto) values (cid, quem, 'comentario',
      'Tratativa da viagem ' || txt || ': ' ||
      case p_situacao when 'orientado' then 'motorista orientado' when 'dds' then 'orientado no DDS' when 'geral' then 'orientação geral aos motoristas'
                      when 'falso' then 'estava certa' else 'reaberta' end ||
      coalesce(' — ' || nullif(trim(p_obs), ''), '') ||
      case when nev > 0 then ' (evidência: ' || array_to_string(nomes, ', ') || ')' else '' end);
  end if;
  return 'ok';
end $$;

-- baixar/ver uma evidência (Caliman e equipe)
create or replace function public.abt_evidencia(p_token text, p_id bigint) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_quem(p_token); r record;
begin
  select e.nome, e.tipo, encode(e.dados, 'base64') as b into r from abt_evidencias e where e.id = p_id
     and ((q->>'eq')::boolean or not exists (select 1 from abt_casos c where c.viagem_id = e.viagem_id and c.situacao = 'falso'));
  if r.nome is null then raise exception 'Evidência não encontrada.'; end if;
  return json_build_object('nome', r.nome, 'tipo', r.tipo, 'base64', replace(r.b, E'\n', ''));
end $$;

-- apagar uma evidência errada: só a equipe, ou quem mandou
create or replace function public.abt_evidencia_remover(p_token text, p_id bigint) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_quem(p_token);
begin
  delete from abt_evidencias where id = p_id and ((q->>'eq')::boolean or enviado_por = q->>'quem');
  if not found then raise exception 'Sem permissão para apagar essa evidência.'; end if;
  return 'ok';
end $$;

create or replace function public.abt_config_salvar(p_token text, p_dados jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_exige(p_token); e jsonb;
begin
  if not (q->>'edita')::boolean then raise exception 'Sem permissão para mudar os ajustes.'; end if;
  update abt_config set
    ativo      = coalesce((p_dados->>'ativo')::boolean, ativo),
    fornecedor = coalesce(nullif(trim(p_dados->>'fornecedor'), ''), fornecedor),
    emails     = case when p_dados ? 'emails' then _sol_emails_limpos(array(select jsonb_array_elements_text(p_dados->'emails'))) else emails end,
    emails_cc  = case when p_dados ? 'emails_cc' then _sol_emails_limpos(array(select jsonb_array_elements_text(p_dados->'emails_cc'))) else emails_cc end,
    hora_aviso = coalesce(least(greatest((p_dados->>'hora_aviso')::int, 0), 23), hora_aviso)
  where id = 1;
  if p_dados ? 'especiais' then
    delete from abt_especiais where true;
    for e in select * from jsonb_array_elements(p_dados->'especiais') loop
      if coalesce(trim(e->>'linha'), '') <> '' and coalesce(trim(e->>'correta'), '') <> '' then
        insert into abt_especiais (linha, tipo, das, ate, correta)
        values (trim(e->>'linha'), nullif(upper(trim(e->>'tipo')), ''), (e->>'das')::time, (e->>'ate')::time, trim(e->>'correta'));
      end if;
    end loop;
  end if;
  return 'ok';
end $$;

-- botão "Mandar agora para a Caliman" (não espera a hora do aviso)
create or replace function public.abt_enviar_agora(p_token text) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := _abt_exige(p_token);
begin
  if not (q->>'edita')::boolean then raise exception 'Sem permissão.'; end if;
  return abt_rodar(3, true);
end $$;

grant execute on function public.abt_painel(text, date, date), public.abt_visitas(text, date, date), public.abt_tratar(text, text, text, text, jsonb), public.abt_marcar(text, text, text, text, text),
  public.abt_config_salvar(text, jsonb), public.abt_enviar_agora(text),
  public.abt_evidencia(text, bigint), public.abt_evidencia_remover(text, bigint) to anon, authenticated;

-- ---------------------------------------------------------------- agendamento (pg_cron): de hora em hora, aos 20 min
create extension if not exists pg_cron;
select cron.unschedule(jobid) from cron.job where jobname = 'aberturas-erradas';
select cron.schedule('aberturas-erradas', '20 * * * *', 'select public.abt_rodar()');

select 'Aberturas erradas pronto' as status, (select count(*) from public.abt_especiais) as rotas_especiais;
