-- =====================================================================
-- BI DA FROTA (página gestao-integrada.github.io/bi/)
-- Os mesmos painéis do Power BI "Base automática T-FLEET", lendo o nosso Supabase:
--   Ocupação · Fora de rota · Horários de entrada e saída · Viagens por dia · Custo por pessoa · Não cadastrados
-- Diferenças de propósito em relação ao .pbix:
--   - nada de horário sorteado: sem hora = "sem dado";
--   - entrada/saída medida pelas CERCAS (polígonos) com o GPS do app Monitor (tabela samples, 1 posição/min);
--     sem Monitor no carro, usa a hora da TFleet (hrsla na IDA, abertura na VOLTA) e diz de onde veio;
--   - lugares por ônibus e valor por pessoa ficam em bi_config (editáveis), não fixos no código.
-- Quem entra: senha pessoal da Central (admin, ou marcado em "bi" ou "lotacao") ou a senha de gestores.
-- Quem edita (gerenciar painéis, cercas, ajustes): admin, "bi: editar" ou senha de gestores.
--
-- Rodar inteiro no Supabase → SQL Editor → New query → Run. Pode rodar de novo.
-- Depende de: lotacao.sql (viagens, embarques, lotacao_admin), central-acessos.sql, solicitacoes.sql
-- (sol_sessoes_gestor), schema.sql + atualizacao-rota.sql do Monitor (samples com lat/lon) e
-- whatsapp/ocorrencias.sql (normaliza_tag).
-- =====================================================================

-- ---------------------------------------------------------------- tabelas
create table if not exists public.bi_config (
  id            int primary key default 1 check (id = 1),
  lugares       int not null default 45,            -- lugares por ônibus (ocupação %)
  valor_pessoa  numeric(10,2) not null default 40.90, -- R$ por embarque (custo por pessoa)
  gap_min       int not null default 5,             -- buraco maior que isso entre 2 posições = horário incerto
  atualizado_em timestamptz not null default now(),
  atualizado_por text
);
insert into public.bi_config (id) values (1) on conflict (id) do nothing;
-- turnos acompanhados em "Viagens por dia" e a meta (ideal) de viagens por dia de cada um
alter table public.bi_config add column if not exists viagens_turnos text[] not null default '{ADM,TURNO 01 12X12,TURNO 02 12X12}';
alter table public.bi_config add column if not exists viagens_ideal jsonb not null default '{}'::jsonb;   -- {"ADM": 60, ...}
-- áreas onde um ponto de embarque é válido (fora delas = GPS errado: Parauapebas, Canaã, mar...)
alter table public.bi_config add column if not exists areas jsonb not null default
  '[{"nome":"Paragominas e mina","lat_min":-3.80,"lat_max":-2.55,"lon_min":-48.10,"lon_max":-46.90},
    {"nome":"Quatro Bocas e Tomé-Açu","lat_min":-2.90,"lat_max":-2.00,"lon_min":-48.80,"lon_max":-47.90}]'::jsonb;

-- grupos de rotas do painel Horários (cada regra de horário da cerca escolhe um grupo)
-- {nome, tipolinhas[], contem "CT, MINA", excluir "APRENDIZ"}; e palavras que NUNCA entram no Horários
alter table public.bi_config add column if not exists grupos jsonb not null default
  '[{"nome":"ADM","tipolinhas":["ADM"],"contem":"","excluir":"^CT"},
    {"nome":"Turno 12x12","tipolinhas":["TURNO 01 12X12","TURNO 02 12X12"],"contem":"","excluir":""},
    {"nome":"CT (terceiras)","tipolinhas":["ADM"],"contem":"^CT","excluir":""}]'::jsonb;
alter table public.bi_config add column if not exists horarios_excluir text not null default 'APRENDIZ, EXTRA';
-- margem da cerca: parar a até X metros da borda (do lado de fora) conta como dentro (GPS tem erro de ~10–30 m)
alter table public.bi_config add column if not exists margem_m int not null default 30;
-- Roteirização: carros que fazem a rota (viagem automática pelo GPS quando não abrem o BDV) e janela do horário (min)
alter table public.bi_config add column if not exists roteiro_carros text[] not null default '{100,27}';
alter table public.bi_config add column if not exists roteiro_janela_min int not null default 60;

-- nome da linha contém o termo; termo começando com ^ = "começa com" (ex.: ^CT pega CT1, CT2... e não PROTECT)
create or replace function public._bi_tem(p_linha text, p_termo text) returns boolean
language sql immutable as $$
  select case when left(p_termo, 1) = '^' then upper(trim(coalesce(p_linha, ''))) like upper(trim(substr(p_termo, 2))) || '%'
              else upper(coalesce(p_linha, '')) like '%' || upper(trim(p_termo)) || '%' end;
$$;

-- a viagem (turno da linha + nome da linha) entra no filtro f? f = {tipolinhas[], contem, excluir}
create or replace function public._bi_linha_ok(p_tl text, p_linha text, f jsonb, p_excl_global text) returns boolean
language sql immutable as $$
  with t as (select coalesce(f->'tipolinhas', '[]'::jsonb) as tl,
                    array(select upper(trim(x)) from unnest(string_to_array(coalesce(f->>'contem', ''), ',')) x where trim(x) <> '') as inc,
                    array(select upper(trim(x)) from unnest(string_to_array(coalesce(f->>'excluir', '') || ',' || coalesce(p_excl_global, ''), ',')) x where trim(x) <> '') as exc)
  select f is not null
     and case when jsonb_array_length(coalesce(f->'rotas', '[]'::jsonb)) > 0
          -- lista de rotas escolhidas (nome exato): horário por rota na cerca
          then exists (select 1 from jsonb_array_elements_text(f->'rotas') x where upper(trim(x)) = upper(trim(coalesce(p_linha, ''))))
          else (jsonb_array_length(t.tl) > 0 or cardinality(t.inc) > 0)
           and (jsonb_array_length(t.tl) = 0 or upper(trim(coalesce(p_tl, ''))) in (select upper(trim(x)) from jsonb_array_elements_text(t.tl) x))
           and (cardinality(t.inc) = 0 or exists (select 1 from unnest(t.inc) i where public._bi_tem(p_linha, i))) end
     and not exists (select 1 from unnest(t.exc) e where public._bi_tem(p_linha, e))
     -- rotas desmarcadas no grupo (Gerenciar → Rotas de cada turno), nome exato
     and not exists (select 1 from jsonb_array_elements_text(coalesce(f->'fora', '[]'::jsonb)) x where upper(trim(x)) = upper(trim(coalesce(p_linha, ''))))
  from t;
$$;

-- linhas (tipolinha|linha) do período que entram num grupo de Gerenciar: calcula uma vez por linha
-- em vez de testar embarque por embarque (era o que estourava o tempo com Turno = grupo em períodos longos)
create or replace function public._bi_grupo_chaves(fg jsonb, p_de date, p_ate date) returns text[]
language sql stable as $$
  select coalesce(array_agg(coalesce(u.tipolinha, '') || '|' || coalesce(u.linha, '')), '{}')
  from (select tipolinha, linha from public.embarques where data_local between p_de and p_ate
        union select tipolinha, linha from public.viagens where data_local between p_de - 1 and p_ate + 1
        union select tipolinha, linha from public.viagens_hist where data_local between p_de - 1 and p_ate + 1
        offset 0) u   -- offset 0: testa o grupo depois de juntar as linhas repetidas (senão o Postgres testa linha a linha)
  where public._bi_linha_ok(u.tipolinha, u.linha, fg, null);
$$;

-- posição de embarque aproveitável: dentro da região da operação (Pará e arredores). Fora disso é leitura errada (0,0 ou outro estado).
create or replace function public._bi_gps_ok(la float8, lo float8) returns boolean
language sql immutable as $$ select coalesce(la between -7 and 0 and lo between -52 and -45, false) $$;

-- categoria do passageiro fora de rota (null = embarque normal: REGULAR na própria linha)
create or replace function public._bi_cat_fora(p_tipo text, p_cad text, p_linha text) returns text
language sql immutable as $$
  select case when upper(trim(coalesce(p_tipo, ''))) in ('NAO CADASTRADO', 'NÃO CADASTRADO') then 'NÃO CADASTRADO'
              when upper(trim(coalesce(p_tipo, ''))) = 'ITINERANTE' then 'ITINERANTE'
              when upper(trim(coalesce(p_tipo, ''))) = 'INATIVO' then 'INATIVO'
              when upper(trim(coalesce(p_tipo, ''))) not in ('REGULAR', '') then upper(trim(p_tipo))
              when regexp_replace(coalesce(p_cad, ''), '\s*-\s*PASSAGEIRO\s*$', '', 'i') <> ''
               and upper(trim(regexp_replace(coalesce(p_cad, ''), '\s*-\s*PASSAGEIRO\s*$', '', 'i'))) <> upper(trim(coalesce(p_linha, ''))) then 'REGULAR EM OUTRA LINHA'
              when upper(trim(coalesce(p_tipo, ''))) = '' then 'SEM STATUS' end
$$;

-- traçado das rotas do mapa gerencial (rotas_tracado, coletado pela TV Box) para desenhar no mapa do BI
create or replace function public.bi_tracado(p_token text) returns json
language plpgsql stable security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token); r json;
begin
  if to_regclass('public.rotas_tracado') is null then return '[]'::json; end if;
  execute $q$select coalesce(json_agg(json_build_object('linha', linha, 'sentido', upper(sentido), 'turno', tipolinha, 'pontos', pontos,
                     'paradas', paradas, 'km', km) order by linha, sentido), '[]'::json) from public.rotas_tracado$q$ into r;
  return r;
end $$;
grant execute on function public.bi_tracado(text) to anon, authenticated;

-- distância em metros entre dois pontos (aproximação plana, boa para poucos km)
create or replace function public._bi_m(la1 float8, lo1 float8, la2 float8, lo2 float8) returns float8
language sql immutable as $$
  select sqrt(power((la2 - la1) * 110540, 2) + power((lo2 - lo1) * 111320 * cos(radians(la1)), 2));
$$;

-- "pulo" de GPS: o ponto vai para longe e o seguinte volta para perto do anterior (posição velha da rede
-- celular misturada com o GPS). Fica de fora do mapa e do cálculo de entrada/saída da cerca.
create or replace function public._bi_pulo(la0 float8, lo0 float8, t0 timestamptz, la float8, lo float8, t timestamptz,
                                           la2 float8, lo2 float8, t2 timestamptz) returns boolean
language sql immutable as $$
  select la0 is not null and la2 is not null
     and public._bi_m(la0, lo0, la, lo) > 300 and public._bi_m(la, lo, la2, lo2) > 300
     and public._bi_m(la0, lo0, la2, lo2) < 0.5 * least(public._bi_m(la0, lo0, la, lo), public._bi_m(la, lo, la2, lo2))
     and greatest(public._bi_m(la0, lo0, la, lo) / greatest(extract(epoch from t - t0), 1),
                  public._bi_m(la, lo, la2, lo2) / greatest(extract(epoch from t2 - t), 1)) * 3.6 > 120;
$$;

-- ponto dentro de alguma das áreas válidas
create or replace function public._bi_na_area(la float8, lo float8, areas jsonb) returns boolean
language sql immutable as $$
  select la is not null and lo is not null and exists (select 1 from jsonb_array_elements(coalesce(areas, '[]'::jsonb)) a
    where la between (a->>'lat_min')::float8 and (a->>'lat_max')::float8 and lo between (a->>'lon_min')::float8 and (a->>'lon_max')::float8);
$$;

-- painéis da página: situacao todos = todo mundo que entra vê; admin = só quem edita; excluido = some (restaurável)
create table if not exists public.bi_paineis (
  id            text primary key,
  titulo        text not null,
  descricao     text,
  ordem         int not null default 0,
  situacao      text not null default 'todos' check (situacao in ('todos', 'admin', 'excluido')),
  atualizado_em timestamptz not null default now(),
  atualizado_por text
);
insert into public.bi_paineis (id, titulo, descricao, ordem) values
  ('ocupacao',   'Ocupação',                     'Pessoas transportadas por linha e por dia, ocupação dos ônibus e status dos passageiros.', 1),
  ('horarios',   'Horários de entrada e saída',  'Chegada e saída de cada viagem nas cercas dos turnos, comparadas com o horário previsto e a tolerância.', 2),
  ('fora_rota',  'Fora de rota',                 'Passageiros que embarcaram numa linha diferente da linha de cadastro, e os não regulares.', 3),
  ('viagens',    'Viagens por dia',              'Quantas viagens foram abertas por dia em cada turno e a média do período.', 4),
  ('custo',      'Custo por pessoa',             'Embarques vezes o valor por pessoa, por gerência, turno e linha.', 5),
  ('nao_cad',    'Não cadastrados',              'Itinerantes e passageiros não cadastrados, com o crachá lido para consulta.', 6),
  ('roteiro',    'Roteirização',                 'Hora em que cada viagem passou em cada ponto (cerca) da rota: saída, meio do caminho, descida, chegada.', 7),
  ('mapa_rotas', 'Mapa das rotas',               'Rotas cadastradas na TFleet com os pontos oficiais e horários, e onde os passageiros embarcaram de verdade no período.', 8)
on conflict (id) do nothing;
-- painel novo começa visível só para quem edita (muda em Gerenciar → Painéis depois de conferir)
update public.bi_paineis set situacao = 'admin' where id = 'mapa_rotas' and situacao = 'todos' and atualizado_por is null;
-- Roteirização fica logo depois de Horários (só na 1ª vez; depois a ordem é a que estiver em Gerenciar)
update public.bi_paineis set ordem = ordem + 1
 where id <> 'roteiro' and ordem >= 3 and exists (select 1 from public.bi_paineis where id = 'roteiro' and ordem = 7);
update public.bi_paineis set ordem = 3 where id = 'roteiro' and ordem = 7;

-- cercas: polígono + regras de horário. horarios = [{rotulo, tipolinhas[], linha_contem, chegada "07:40",
--   cheg_antes, cheg_depois, saida "17:00", sai_antes, sai_depois, dias[1..7 seg..dom]}]
create table if not exists public.bi_cercas (
  id            bigserial primary key,
  nome          text not null,
  turno         text,
  cor           text not null default '#2563eb',
  pontos        jsonb not null default '[]'::jsonb,  -- [[lat, lon], ...]
  poly          float8[] not null default '{}',      -- lat1, lon1, lat2, lon2, ... (preenchido ao salvar)
  lat_min float8, lat_max float8, lon_min float8, lon_max float8,
  horarios      jsonb not null default '[]'::jsonb,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  atualizado_por text
);

-- entradas e saídas já calculadas (cache por cerca + dia de Belém)
-- para que serve a cerca: turno = entrada e saída do turno (usada no painel Horários);
-- terminal = chegada e saída do terminal; fim_rota = fim das rotas; outra. As outras finalidades já guardam
-- as entradas e saídas e entram em painéis próprios depois.
alter table public.bi_cercas add column if not exists finalidade text not null default 'turno';
alter table public.bi_cercas drop constraint if exists bi_cercas_finalidade_check;
alter table public.bi_cercas add constraint bi_cercas_finalidade_check check (finalidade in ('turno', 'terminal', 'fim_rota', 'outra', 'roteiro'));

create table if not exists public.bi_cerca_eventos (
  cerca_id  bigint not null references public.bi_cercas(id) on delete cascade,
  dia       date not null,
  frota     text not null,
  device_id text not null,
  tipo      text not null check (tipo in ('entrada', 'saida')),
  ts        timestamptz not null,
  gap_min   numeric,            -- minutos desde a posição anterior (incerteza do horário)
  primary key (cerca_id, device_id, tipo, ts)
);
create index if not exists bi_cerca_eventos_busca on public.bi_cerca_eventos (cerca_id, frota, tipo, ts);
create table if not exists public.bi_cerca_dias (
  cerca_id      bigint not null references public.bi_cercas(id) on delete cascade,
  dia           date not null,
  processado_em timestamptz not null default now(),
  frotas        text[] not null default '{}',   -- carros que mandaram posição nesse dia (tinham Monitor)
  primary key (cerca_id, dia)
);

alter table public.bi_config        enable row level security;
alter table public.bi_paineis       enable row level security;
alter table public.bi_cercas        enable row level security;
alter table public.bi_cerca_eventos enable row level security;
alter table public.bi_cerca_dias    enable row level security;
revoke all on public.bi_config, public.bi_paineis, public.bi_cercas, public.bi_cerca_eventos, public.bi_cerca_dias
  from anon, authenticated;

-- ---------------------------------------------------------------- utilidades
create or replace function public._bi_hoje() returns date
language sql stable as $$ select (now() at time zone 'America/Belem')::date $$;

-- ponto dentro do polígono (raio cruzando as arestas); p = lat1, lon1, lat2, lon2, ...
create or replace function public._bi_dentro(la float8, lo float8, p float8[]) returns boolean
language plpgsql immutable as $$
declare n int := coalesce(array_length(p, 1), 0) / 2; i int; j int; yi float8; xi float8; yj float8; xj float8; d boolean := false;
begin
  if n < 3 or la is null or lo is null then return false; end if;
  j := n;
  for i in 1..n loop
    yi := p[2*i-1]; xi := p[2*i]; yj := p[2*j-1]; xj := p[2*j];
    if ((yi > la) <> (yj > la)) and (lo < (xj - xi) * (la - yi) / (yj - yi) + xi) then d := not d; end if;
    j := i;
  end loop;
  return d;
end $$;

-- distância em metros de um ponto até a borda do polígono (aprox. plana, boa para cercas de até alguns km)
create or replace function public._bi_dist_m(la float8, lo float8, p float8[]) returns float8
language plpgsql immutable as $$
declare n int := coalesce(array_length(p, 1), 0) / 2; i int; j int; kx float8; ky float8 := 110540;
        ax float8; ay float8; bx float8; bwy float8; dx float8; dy float8; t float8; m float8 := 1e12; d float8;
begin
  if n < 2 or la is null or lo is null then return null; end if;
  kx := 111320 * cos(radians(la));
  j := n;
  for i in 1..n loop
    ax := (p[2*j] - lo) * kx; ay := (p[2*j-1] - la) * ky; bx := (p[2*i] - lo) * kx; bwy := (p[2*i-1] - la) * ky;
    dx := bx - ax; dy := bwy - ay;
    t := case when dx = 0 and dy = 0 then 0 else greatest(0, least(1, -(ax*dx + ay*dy) / (dx*dx + dy*dy))) end;
    d := sqrt((ax + t*dx)^2 + (ay + t*dy)^2);
    if d < m then m := d; end if;
    j := i;
  end loop;
  return m;
end $$;

-- viagens sem repetição (se a TFleet corrigiu a viagem, vale a versão mais nova), como em aberturas.sql
-- histórico antigo das viagens (vindo do arquivo do Power BI, 2024 até out/2026). Só o BI lê; a coleta não mexe.
-- Carregar: Table Editor → viagens_hist → Insert → Import data from CSV (arquivo viagens-historico.csv).
create table if not exists public.viagens_hist (like public.viagens including defaults);
do $$ begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.viagens_hist'::regclass and contype = 'p') then
    alter table public.viagens_hist add primary key (id);
  end if;
end $$;
create index if not exists viagens_hist_data on public.viagens_hist (data_local);
-- os painéis de embarques filtram por data: sem este índice o banco lia a tabela inteira (timeout na Ocupação)
create index if not exists embarques_data on public.embarques (data_local);
-- empresa do embarque guardada à parte (calculada pelo banco a cada coleta), para não abrir o JSON bruto em toda consulta
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'embarques' and column_name = 'empresa_bi') then
    alter table public.embarques add column empresa_bi text generated always as (bruto->>'empresa') stored;
  end if;
end $$;
create index if not exists viagens_data on public.viagens (data_local desc);
alter table public.viagens_hist enable row level security;
revoke all on public.viagens_hist from anon, authenticated;

-- viagens do período: as coletadas + o histórico; a mesma viagem (carro + hora de saída) aparece uma vez só,
-- valendo a coletada da API quando existir nas duas
create or replace function public._bi_viagens(p_de date, p_ate date)
returns setof public.viagens
language sql stable security definer set search_path = public as $$
  -- 1º escolhe qual viagem vale só pelas chaves (leve); depois busca o registro inteiro só das escolhidas.
  -- (antes ordenava o registro inteiro, com o JSON bruto da TFleet, e isso estourava o tempo da Ocupação/Horários)
  with k as (
    select 0 as pr, x.id, coalesce(x.frota, x.placa) as carro, x.saida_ts, x.coletado_em from viagens x where x.data_local between p_de and p_ate
    union all
    select 1, h.id, coalesce(h.frota, h.placa), h.saida_ts, h.coletado_em from viagens_hist h where h.data_local between p_de and p_ate),
  esc as (select distinct on (carro, saida_ts) pr, id from k order by carro, saida_ts, pr, coletado_em desc)
  select x.* from viagens x where x.data_local between p_de and p_ate and x.id in (select id from esc where pr = 0)
  union all
  -- registro inteiro (funciona com qualquer coluna a mais que a tabela viagens tenha)
  -- (lateral: assim a conversão roda 1 vez por linha, e não 1 vez por coluna)
  select r.*
  from viagens_hist h cross join lateral jsonb_populate_record(null::public.viagens, to_jsonb(h)) r where h.data_local between p_de and p_ate and h.id in (select id from esc where pr = 1);
$$;

-- empresa como no .pbix (junta as variações da Hydro)
create or replace function public._bi_empresa(e text) returns text
language sql immutable as $$
  select nullif(trim(replace(replace(replace(replace(upper(coalesce(e, '')),
    'MINERAÇÃO PARAGOMINAS', 'HYDRO'), 'HYDRO PARAGOMINAS', 'HYDRO'), ' E SERVICOS (HYDRO)', ''), ' - PARAGOMINAS', '')), '');
$$;

-- "07:40" → minutos do dia
create or replace function public._bi_min(t text) returns int
language sql immutable as $$
  select case when t ~ '^\d{1,2}:\d{2}' then split_part(t, ':', 1)::int * 60 + split_part(t, ':', 2)::int end;
$$;

-- ---------------------------------------------------------------- quem está usando
create or replace function public._bi_quem(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a central_acessos;
begin
  if p_token like 'tfs_%' then
    select * into a from public._central_pessoa(p_token);
    if a.id is not null and (public._central_pode(a, 'bi', 'ver') or public._central_pode(a, 'lotacao', 'ver')) then
      update central_sessoes set ultimo_uso = now() where token = p_token;
      return jsonb_build_object('nome', a.nome, 'acesso_id', a.id, 'admin', a.admin,
                                'edita', public._central_pode(a, 'bi', 'editar'));
    end if;
  elsif p_token like 'tfg_%' then
    if exists (select 1 from sol_sessoes_gestor where token = p_token and expira_em > now()) then
      return jsonb_build_object('nome', 'Senha de gestores', 'acesso_id', null, 'admin', true, 'edita', true);
    end if;
  end if;
  return null;
end $$;

create or replace function public._bi_exige(p_token text, p_editar boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_quem(p_token);
begin
  if q is null then raise exception 'sessao'; end if;
  if p_editar and not (q->>'edita')::boolean then raise exception 'Você pode ver o BI, mas não alterar.'; end if;
  return q;
end $$;
revoke execute on function public._bi_quem(text), public._bi_exige(text, boolean), public._bi_viagens(date, date)
  from public, anon, authenticated;

create or replace function public.bi_entrar(p_senha text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a central_acessos; tk text;
begin
  if (select count(*) from central_acessos_log where evento = 'senha_errada' and painel = 'bi'
      and ts > now() - interval '10 minutes') >= 30 then
    return json_build_object('erro', 'Muitas tentativas erradas. Espere 10 minutos.');
  end if;
  select * into a from central_acessos where senha_hash = public._central_hash(trim(p_senha)) and ativo;
  if a.id is not null then
    if not (public._central_pode(a, 'bi', 'ver') or public._central_pode(a, 'lotacao', 'ver')) then
      return json_build_object('erro', 'Sua senha não tem acesso ao BI. Peça para liberar o painel BI na Gestão de acessos.');
    end if;
    tk := 'tfs_' || encode(gen_random_bytes(24), 'hex');
    insert into central_sessoes (token, acesso_id, expira_em) values (tk, a.id, now() + interval '30 days');
    perform public._central_log(a.id, a.nome, 'entrou', 'bi', 'Entrou no BI');
    return (jsonb_build_object('token', tk) || public._bi_quem(tk))::json;
  end if;
  if exists (select 1 from lotacao_admin where id = 1 and senha_hash = crypt(trim(p_senha), senha_hash)) then
    tk := 'tfg_' || encode(gen_random_bytes(24), 'hex');
    insert into sol_sessoes_gestor (token, expira_em) values (tk, now() + interval '30 days');
    perform public._central_log(null, 'Senha de gestores', 'entrou', 'bi', 'Entrou no BI');
    return (jsonb_build_object('token', tk) || public._bi_quem(tk))::json;
  end if;
  perform public._central_log(null, null, 'senha_errada', 'bi', 'Senha errada no BI');
  return json_build_object('erro', 'Senha não encontrada.');
end $$;

create or replace function public.bi_sessao(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_quem(p_token);
begin
  if q is null then return json_build_object('erro', 'sessao'); end if;
  return q::json;
end $$;

create or replace function public.bi_sair(p_token text) returns text
language plpgsql security definer set search_path = public as $$
begin
  delete from sol_sessoes_gestor where token = p_token and p_token like 'tfg_%';
  return 'ok';   -- sessão da Central continua valendo na Central
end $$;

-- ---------------------------------------------------------------- painéis e ajustes
create or replace function public.bi_inicio(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token); ed boolean := (q->>'edita')::boolean;
begin
  return json_build_object(
    'quem', q,
    'paineis', (select coalesce(json_agg(json_build_object('id', id, 'titulo', titulo, 'descricao', descricao,
                   'ordem', ordem, 'situacao', situacao, 'atualizado_por', atualizado_por, 'atualizado_em', atualizado_em)
                 order by ordem, id), '[]'::json)
                from bi_paineis where situacao = 'todos' or (ed and situacao in ('admin', 'excluido'))),
    'config', (select json_build_object('lugares', lugares, 'valor_pessoa', valor_pessoa, 'gap_min', gap_min,
                'viagens_turnos', viagens_turnos, 'viagens_ideal', viagens_ideal, 'areas', areas,
                'grupos', grupos, 'horarios_excluir', horarios_excluir, 'margem_m', margem_m) from bi_config where id = 1),
    'coleta', (select max(coletado_em) from viagens),
    'primeiro_dia', least((select min(data_local) from viagens), (select min(data_local) from viagens_hist)),
    'hoje', _bi_hoje());
end $$;

create or replace function public.bi_painel_salvar(p_token text, p_id text, p_titulo text default null,
  p_ordem int default null, p_situacao text default null) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true); old bi_paineis;
begin
  select * into old from bi_paineis where id = p_id;
  if old.id is null then raise exception 'Painel não encontrado.'; end if;
  if p_situacao is not null and p_situacao not in ('todos', 'admin', 'excluido') then raise exception 'Situação inválida.'; end if;
  update bi_paineis set titulo = coalesce(nullif(trim(p_titulo), ''), titulo), ordem = coalesce(p_ordem, ordem),
         situacao = coalesce(p_situacao, situacao), atualizado_em = now(), atualizado_por = q->>'nome'
   where id = p_id;
  perform public._central_log((q->>'acesso_id')::bigint, q->>'nome', 'editou', 'bi',
    'Painel ' || old.titulo || ': ' || coalesce(old.situacao, '') || ' → ' || coalesce(p_situacao, old.situacao), 'bi_paineis', p_id,
    jsonb_build_object('situacao', jsonb_build_array(old.situacao, coalesce(p_situacao, old.situacao)),
                       'titulo', jsonb_build_array(old.titulo, coalesce(nullif(trim(p_titulo), ''), old.titulo))));
  return 'ok';
end $$;

create or replace function public.bi_config_salvar(p_token text, p_dados jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true); old bi_config;
begin
  select * into old from bi_config where id = 1;
  update bi_config set
    lugares      = greatest(1, coalesce((p_dados->>'lugares')::int, lugares)),
    valor_pessoa = greatest(0, coalesce((p_dados->>'valor_pessoa')::numeric, valor_pessoa)),
    gap_min      = greatest(1, coalesce((p_dados->>'gap_min')::int, gap_min)),
    margem_m     = least(300, greatest(0, coalesce((p_dados->>'margem_m')::int, margem_m))),
    viagens_turnos = coalesce((select array_agg(upper(trim(x))) from jsonb_array_elements_text(p_dados->'viagens_turnos') x where trim(x) <> ''), viagens_turnos),
    viagens_ideal  = coalesce(p_dados->'viagens_ideal', viagens_ideal),
    areas          = coalesce(case when jsonb_typeof(p_dados->'areas') = 'array' then p_dados->'areas' end, areas),
    grupos         = coalesce(case when jsonb_typeof(p_dados->'grupos') = 'array' then p_dados->'grupos' end, grupos),
    horarios_excluir = coalesce(p_dados->>'horarios_excluir', horarios_excluir),
    atualizado_em = now(), atualizado_por = q->>'nome'
  where id = 1;
  perform public._central_log((q->>'acesso_id')::bigint, q->>'nome', 'editou', 'bi', 'Ajustes do BI', 'bi_config', '1',
    jsonb_build_object('antes', to_jsonb(old) - 'atualizado_em', 'depois', p_dados));
  return 'ok';
end $$;

-- ---------------------------------------------------------------- cercas
create or replace function public.bi_cercas(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return (select coalesce(json_agg(json_build_object('id', id, 'nome', nome, 'turno', turno, 'finalidade', finalidade, 'cor', cor, 'pontos', pontos,
            'horarios', horarios, 'ativo', ativo, 'atualizado_por', atualizado_por, 'atualizado_em', atualizado_em) order by nome), '[]'::json)
          from bi_cercas);
end $$;

-- linhas e turnos (tipolinha) que apareceram nas viagens dos últimos 60 dias, para escolher na cerca
create or replace function public.bi_opcoes(p_token text) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return json_build_object(
    'tipolinhas', (select coalesce(json_agg(t order by t), '[]'::json) from (select distinct upper(trim(tipolinha)) as t
                   from viagens where data_local > _bi_hoje() - 60 and coalesce(trim(tipolinha), '') <> '') x),
    'linhas', (select coalesce(json_agg(l order by l), '[]'::json) from (select distinct trim(linha) as l
                   from viagens where data_local > _bi_hoje() - 60 and coalesce(trim(linha), '') <> '') x),
    'linhas_tl', (select coalesce(json_agg(json_build_object('l', l, 't', t) order by l), '[]'::json) from (select distinct trim(linha) as l, upper(trim(tipolinha)) as t
                   from viagens where data_local > _bi_hoje() - 60 and coalesce(trim(linha), '') <> '') x));
end $$;

create or replace function public.bi_cerca_salvar(p_token text, p_dados jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true); v_id bigint := nullif(p_dados->>'id', '')::bigint;
        pts jsonb := coalesce(p_dados->'pontos', '[]'::jsonb); arr float8[]; old bi_cercas;
        v_fin text := coalesce(nullif(p_dados->>'finalidade', ''), 'turno');
begin
  if v_fin not in ('turno', 'terminal', 'fim_rota', 'outra', 'roteiro') then raise exception 'Finalidade inválida.'; end if;
  if coalesce(trim(p_dados->>'nome'), '') = '' then raise exception 'Dê um nome para a cerca.'; end if;
  if jsonb_typeof(pts) <> 'array' or jsonb_array_length(pts) < 3 then raise exception 'Marque pelo menos 3 pontos no mapa.'; end if;
  select array_agg(x order by o, k) into arr from (
    select (e->>0)::float8 as x, o, 0 as k from jsonb_array_elements(pts) with ordinality as t(e, o)
    union all
    select (e->>1)::float8, o, 1 from jsonb_array_elements(pts) with ordinality as t(e, o)) s;
  if v_id is null then
    insert into bi_cercas (nome, turno, finalidade, cor, pontos, poly, horarios, ativo, atualizado_por)
    values (trim(p_dados->>'nome'), nullif(trim(p_dados->>'turno'), ''), v_fin, coalesce(nullif(p_dados->>'cor', ''), '#2563eb'), pts, arr,
            coalesce(p_dados->'horarios', '[]'::jsonb), coalesce((p_dados->>'ativo')::boolean, true), q->>'nome')
    returning id into v_id;
  else
    select * into old from bi_cercas where id = v_id;
    if old.id is null then raise exception 'Cerca não encontrada.'; end if;
    update bi_cercas set nome = trim(p_dados->>'nome'), turno = nullif(trim(p_dados->>'turno'), ''), finalidade = v_fin,
           cor = coalesce(nullif(p_dados->>'cor', ''), cor), pontos = pts, poly = arr,
           horarios = coalesce(p_dados->'horarios', '[]'::jsonb), ativo = coalesce((p_dados->>'ativo')::boolean, ativo),
           atualizado_em = now(), atualizado_por = q->>'nome'
     where id = v_id;
    if old.pontos is distinct from pts then delete from bi_cerca_dias where cerca_id = v_id; delete from bi_cerca_eventos where cerca_id = v_id; end if;
  end if;
  update bi_cercas set
    lat_min = (select min(p[i]) from (select poly as p from bi_cercas where id = v_id) z, generate_series(1, array_length(z.p, 1), 2) i),
    lat_max = (select max(p[i]) from (select poly as p from bi_cercas where id = v_id) z, generate_series(1, array_length(z.p, 1), 2) i),
    lon_min = (select min(p[i]) from (select poly as p from bi_cercas where id = v_id) z, generate_series(2, array_length(z.p, 1), 2) i),
    lon_max = (select max(p[i]) from (select poly as p from bi_cercas where id = v_id) z, generate_series(2, array_length(z.p, 1), 2) i)
  where id = v_id;
  perform public._central_log((q->>'acesso_id')::bigint, q->>'nome', 'editou', 'bi',
    case when old.id is null then 'Criou a cerca ' else 'Alterou a cerca ' end || trim(p_dados->>'nome'), 'bi_cercas', v_id::text,
    jsonb_build_object('antes', case when old.id is null then null else jsonb_build_object('nome', old.nome, 'horarios', old.horarios, 'ativo', old.ativo) end,
                       'depois', jsonb_build_object('nome', p_dados->>'nome', 'horarios', p_dados->'horarios', 'ativo', p_dados->'ativo')));
  return v_id;
end $$;

create or replace function public.bi_cerca_remover(p_token text, p_id bigint) returns text
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true); n text;
begin
  delete from bi_cercas where id = p_id returning nome into n;
  if n is null then raise exception 'Cerca não encontrada.'; end if;
  perform public._central_log((q->>'acesso_id')::bigint, q->>'nome', 'editou', 'bi', 'Removeu a cerca ' || n, 'bi_cercas', p_id::text);
  return 'ok';
end $$;

-- GPS "limpo" do Monitor (08/12/2026). O app manda 2 tipos de posição:
--  * ponto de ROTA (route_id preenchido): GPS do celular, a cada ~10 s andando;
--  * amostra de status (a cada 1 min): leva a "melhor posição" do celular, que muitas vezes é a da REDE (antena),
--    a centenas de metros/quilômetros → os "pulos" para o centro da cidade no mapa.
-- E o app às vezes regrava uma posição GPS velha (mesma lat/lon, até a 5ª casa, de 20–40 s antes, com velocidade menor) → o traço volta para trás (zigue-zague).
-- Aqui: amostra de status só vale quando não há ponto de rota a ±90 s (carro parado); posição repetida que não é a
-- imediatamente anterior (até 10 min) sai.
create or replace function public._bi_limpa_gps(p_de timestamptz, p_ate timestamptz, p_frota text default null)
returns table (device_id text, device_name text, ts timestamptz, lat float8, lon float8)
language sql stable security definer set search_path = public as $$
  with s as (
    select s.device_id, s.device_name, s.ts, s.lat::float8 as lat, s.lon::float8 as lon, (s.route_id is not null) as rt
    from samples s
    where s.ts >= p_de and s.ts < p_ate and s.lat is not null and s.lon is not null and not (s.lat = 0 and s.lon = 0)
      and (p_frota is null or public.normaliza_tag(s.device_name) = p_frota)),
  b as (
    select s.*, max(case when rt then s.ts end) over (partition by s.device_id order by s.ts) as rprev,
           min(case when rt then s.ts end) over (partition by s.device_id order by s.ts desc) as rnext
    from s),
  c as (
    select b.*, round(b.lat::numeric, 5) as la5, round(b.lon::numeric, 5) as lo5,
           lag(round(b.lat::numeric, 5)) over w as la0, lag(round(b.lon::numeric, 5)) over w as lo0,
           min(b.ts) over (partition by b.device_id, round(b.lat::numeric, 5), round(b.lon::numeric, 5)) as t1
    from b
    where b.rt or (coalesce(b.ts - b.rprev > interval '90 seconds', true) and coalesce(b.rnext - b.ts > interval '90 seconds', true))
    window w as (partition by b.device_id order by b.ts)),
  d as (
    select c.device_id, c.device_name, c.ts, c.lat, c.lon from c
    where c.ts = c.t1 or (c.la5 = c.la0 and c.lo5 = c.lo0) or c.ts - c.t1 > interval '10 minutes'),
  -- ponto isolado que vai >100 m para fora e o seguinte volta para perto do anterior (vai e volta em segundos)
  e as (
    select d.*, lag(d.lat) over w as la1, lag(d.lon) over w as lo1, lead(d.lat) over w as la2, lead(d.lon) over w as lo2
    from d window w as (partition by d.device_id order by d.ts))
  select e.device_id, e.device_name, e.ts, e.lat, e.lon from e
  where not (e.la1 is not null and e.la2 is not null
             and public._bi_m(e.la1, e.lo1, e.lat, e.lon) > 100 and public._bi_m(e.lat, e.lon, e.la2, e.lo2) > 100
             and public._bi_m(e.la1, e.lo1, e.la2, e.lo2) < 0.5 * least(public._bi_m(e.la1, e.lo1, e.lat, e.lon), public._bi_m(e.lat, e.lon, e.la2, e.lo2)));
$$;
revoke all on function public._bi_limpa_gps(timestamptz, timestamptz, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- entrada / saída pelas cercas
-- Processa TODAS as cercas pendentes de UM dia numa leitura só das posições do Monitor.
-- Cada posição é comparada com a anterior do mesmo celular; só os pares perto da cerca (bbox) são testados no polígono.
create or replace function public._bi_processar_dia(p_dia date, p_cercas bigint[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int; ini timestamptz := (p_dia::timestamp at time zone 'America/Belem'); denso boolean := true;
begin
  delete from bi_cerca_eventos where dia = p_dia and cerca_id = any (p_cercas);
  -- origem do GPS: samples (leitura completa, últimos 7 dias); se o dia já saiu de samples (arquivo-amostras.sql),
  -- usa samples_gps (GPS enxuto: andando todo ponto, parado 1 a cada 5 min → entrada/saída menos precisa)
  create temp table if not exists _bi_raw (device_id text, frota text, ts timestamptz, lat float8, lon float8) on commit drop;
  truncate _bi_raw;
  insert into _bi_raw
    select device_id, null, ts, lat, lon from public._bi_limpa_gps(ini - interval '1 hour', ini + interval '1 day');
  -- GPS completo trazido de volta do arquivo do Drive (bi-tempo-rota-drive.gs), quando existir para o dia
  if not exists (select 1 from _bi_raw where ts >= ini) and to_regclass('public.bi_tr_raw') is not null
     and exists (select 1 from bi_tr_raw where dia = p_dia) then
    insert into _bi_raw select device_id, public.normaliza_tag(device_name), ts, lat, lon from bi_tr_raw where dia = p_dia;
  end if;
  if not exists (select 1 from _bi_raw where ts >= ini) and to_regclass('public.samples_gps') is not null then
    denso := false;
    truncate _bi_raw;
    insert into _bi_raw
      select device_id, frota, ts, lat, lon from samples_gps
      where ts >= ini - interval '1 hour' and ts < ini + interval '1 day' and not (lat = 0 and lon = 0);
  else
    -- frota (número do ônibus) uma vez por celular
    update _bi_raw r set frota = d.frota
      from (select device_id, public.normaliza_tag(max(device_name)) as frota from samples
            where ts >= ini - interval '1 hour' and ts < ini + interval '1 day' and device_name is not null
            group by device_id) d
     where d.device_id = r.device_id;
  end if;
  create temp table if not exists _bi_s (device_id text, frota text, ts timestamptz, lat float8, lon float8,
                                         ts0 timestamptz, lat0 float8, lon0 float8) on commit drop;
  truncate _bi_s;
  insert into _bi_s
    select device_id, frota, ts, lat, lon, lag(ts) over w, lag(lat) over w, lag(lon) over w
    from (select * from (
            select device_id, frota, ts, lat, lon,
                   public._bi_pulo(lag(lat) over v, lag(lon) over v, lag(ts) over v, lat, lon, ts,
                                   lead(lat) over v, lead(lon) over v, lead(ts) over v) as pulo
            from _bi_raw
            window v as (partition by device_id order by ts)) a
          where not a.pulo) b
    window w as (partition by device_id order by ts);
  delete from _bi_s where ts < ini;
  -- caixa da cerca alargada pela margem (metros → graus)
  with mg as (select coalesce((select margem_m from bi_config where id = 1), 30)::float8 as m),
  c as (select id, poly, mg.m, finalidade,
               lat_min - mg.m / 110540.0 as lat_min, lat_max + mg.m / 110540.0 as lat_max,
               lon_min - mg.m / (111320.0 * cos(radians(lat_min))) as lon_min, lon_max + mg.m / (111320.0 * cos(radians(lat_min))) as lon_max
        from bi_cercas, mg where id = any (p_cercas) and poly is not null),
  p as (
    select c.id as cid, s.device_id, s.frota, s.ts, s.ts0, c.finalidade,
           (s.lat  between c.lat_min and c.lat_max and s.lon  between c.lon_min and c.lon_max
            and (public._bi_dentro(s.lat, s.lon, c.poly) or public._bi_dist_m(s.lat, s.lon, c.poly) <= c.m)) as dentro,
           (s.lat0 between c.lat_min and c.lat_max and s.lon0 between c.lon_min and c.lon_max
            and (public._bi_dentro(s.lat0, s.lon0, c.poly) or public._bi_dist_m(s.lat0, s.lon0, c.poly) <= c.m)) as antes
    from _bi_s s join c on s.frota is not null
      and ((s.lat  between c.lat_min and c.lat_max and s.lon  between c.lon_min and c.lon_max)
        or (s.lat0 between c.lat_min and c.lat_max and s.lon0 between c.lon_min and c.lon_max))
  )
  insert into bi_cerca_eventos (cerca_id, dia, frota, device_id, tipo, ts, gap_min)
  select cid, p_dia, frota, device_id, case when dentro then 'entrada' else 'saida' end,
         -- roteirização com GPS espaçado (dias antigos, 1 ponto a cada 5 min): hora = meio do intervalo (estimada)
         case when finalidade = 'roteiro' and ts - ts0 > interval '3 minutes' then ts0 + (ts - ts0) / 2 else ts end,
         round((extract(epoch from ts - ts0) / 60.0)::numeric, 1)
  from p where dentro is distinct from coalesce(antes, false)   -- 1ª posição do celular já dentro da cerca = entrada
  on conflict do nothing;
  get diagnostics n = row_count;
  -- cercas de roteirização: o ônibus passa rápido e o GPS pode "pular" a cerca (ex.: 06:42:10 antes e 06:42:55 depois).
  -- Se o trecho entre duas posições seguidas (até 3 min) atravessa a cerca, grava entrada/saída na hora interpolada.
  with mg as (select coalesce((select margem_m from bi_config where id = 1), 30)::float8 as m),
  c as (select id, poly, mg.m,
               lat_min - 250 / 110540.0 as lat_min, lat_max + 250 / 110540.0 as lat_max,
               lon_min - 250 / (111320.0 * cos(radians(lat_min))) as lon_min, lon_max + 250 / (111320.0 * cos(radians(lat_min))) as lon_max
        from bi_cercas, mg where id = any (p_cercas) and finalidade = 'roteiro' and poly is not null and cardinality(poly) >= 6),
  sg as (
    select c.id as cid, c.poly, case when s.ts - s.ts0 > interval '3 minutes' then greatest(c.m, 250) else c.m end as m, s.device_id, s.frota, s.ts, s.ts0, s.lat, s.lon, s.lat0, s.lon0, public._bi_m(s.lat0, s.lon0, s.lat, s.lon) as d
    from _bi_s s join c on s.frota is not null and s.ts0 is not null and s.ts - s.ts0 <= interval '12 minutes'
      and least(s.lat, s.lat0) <= c.lat_max and greatest(s.lat, s.lat0) >= c.lat_min
      and least(s.lon, s.lon0) <= c.lon_max and greatest(s.lon, s.lon0) >= c.lon_min
    where not (public._bi_dentro(s.lat, s.lon, c.poly) or public._bi_dist_m(s.lat, s.lon, c.poly) <= c.m)
      and not (public._bi_dentro(s.lat0, s.lon0, c.poly) or public._bi_dist_m(s.lat0, s.lon0, c.poly) <= c.m)
      -- cuidado: com margem de 250 m a ponta pode estar "perto"; nesse caso o evento normal já cobre
      ),
  hit as (
    select sg.cid, sg.device_id, sg.frota, sg.ts, sg.ts0, min(k)::float8 / nn.n as kmin, max(k)::float8 / nn.n as kmax
    from sg cross join lateral (select greatest(2, least(80, ceil(sg.d / 15.0)))::int as n) nn
    cross join lateral generate_series(1, nn.n - 1) k
    where public._bi_dentro(sg.lat0 + (sg.lat - sg.lat0) * k / nn.n, sg.lon0 + (sg.lon - sg.lon0) * k / nn.n, sg.poly)
       or public._bi_dist_m(sg.lat0 + (sg.lat - sg.lat0) * k / nn.n, sg.lon0 + (sg.lon - sg.lon0) * k / nn.n, sg.poly) <= sg.m
    group by sg.cid, sg.device_id, sg.frota, sg.ts, sg.ts0, nn.n)
  insert into bi_cerca_eventos (cerca_id, dia, frota, device_id, tipo, ts, gap_min)
  select cid, p_dia, frota, device_id, t.tipo, t.ts, round((extract(epoch from h.ts - h.ts0) / 60.0)::numeric, 1)
  from hit h cross join lateral (values ('entrada', h.ts0 + (h.ts - h.ts0) * h.kmin),
                                         ('saida', h.ts0 + (h.ts - h.ts0) * h.kmax + interval '1 second')) t(tipo, ts)
  where t.ts >= ini
  on conflict do nothing;
  -- tempo de rota: guarda o trajeto completo entre as 2 cercas enquanto o GPS ainda é o completo (bi-tempo-rota-trilha.sql)
  if denso and to_regprocedure('public._bi_tr_guardar(date, bigint[])') is not null then
    perform public._bi_tr_guardar(p_dia, p_cercas);
  end if;
  insert into bi_cerca_dias (cerca_id, dia, processado_em, frotas)
  select x, p_dia, now(), coalesce((select array_agg(distinct frota) from _bi_s where frota is not null), '{}')
  from unnest(p_cercas) x
  on conflict (cerca_id, dia) do update set processado_em = now(), frotas = excluded.frotas;
  return n;
end $$;
revoke execute on function public._bi_processar_dia(date, bigint[]) from public, anon, authenticated;

-- (compatível com a versão anterior) uma cerca num dia
create or replace function public._bi_processar(p_cerca bigint, p_dia date) returns int
language sql security definer set search_path = public as $$ select public._bi_processar_dia(p_dia, array[p_cerca]) $$;
revoke execute on function public._bi_processar(bigint, date) from public, anon, authenticated;

-- A página chama em laços: processa até p_max dias pendentes por chamada (cabe no tempo limite do Supabase)
-- e devolve quantos ainda faltam. Dia pendente = nunca processado ou processado antes de o dia acabar.
drop function if exists public.bi_processar(text, date, date, int);
create or replace function public.bi_processar(p_token text, p_de date, p_ate date, p_max int default 2) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token); r record; feitos int := 0; falta int;
begin
  if p_ate - p_de > 62 then raise exception 'Escolha um período de até 2 meses.'; end if;
  -- um DIA por vez, com todas as cercas pendentes daquele dia numa leitura só do GPS
  for r in
    select d::date as dia, array_agg(c.id order by c.id) as cercas
    from bi_cercas c cross join generate_series(p_de, least(p_ate, _bi_hoje()), interval '1 day') d
    left join bi_cerca_dias k on k.cerca_id = c.id and k.dia = d::date
    where c.ativo and (k.dia is null or k.processado_em < ((d::date + 1)::timestamp at time zone 'America/Belem') + interval '10 minutes'
                       and k.processado_em < now() - interval '5 minutes')
    group by d::date order by d::date desc
  loop
    exit when feitos >= greatest(1, least(p_max, 5));
    perform public._bi_processar_dia(r.dia, r.cercas);
    feitos := feitos + 1;
  end loop;
  select count(distinct d::date) into falta from bi_cercas c cross join generate_series(p_de, least(p_ate, _bi_hoje()), interval '1 day') d
    left join bi_cerca_dias k on k.cerca_id = c.id and k.dia = d::date
    where c.ativo and (k.dia is null or k.processado_em < ((d::date + 1)::timestamp at time zone 'America/Belem') + interval '10 minutes'
                       and k.processado_em < now() - interval '5 minutes');
  return json_build_object('feitos', feitos, 'falta', falta);
end $$;

-- Uma linha por viagem que cai numa regra de horário de alguma cerca.
-- IDA  → chegada: 1ª entrada na cerca entre 15 min antes da abertura e 30 min depois do fechamento.
-- VOLTA → saída: última saída da cerca entre 60 min antes e 90 min depois da abertura.
create or replace function public._bi_horarios(p_de date, p_ate date)
returns table (data date, cerca text, regra text, cor text, linha text, tipolinha text, tipo text, frota text, motorista text,
               ocupacao int, prevista text, tol_antes int, tol_depois int, monitor text, monitor_gap numeric, tfleet text,
               hora_real text, origem text, dif int, status text, tem_monitor boolean)
language sql stable security definer set search_path = public as $$
with v as (select * from _bi_viagens(p_de, p_ate) where linha is not null and tipo is not null),
cfg as (select grupos, horarios_excluir from bi_config where id = 1),
-- horário com "rotas" (horário diferente por rota): vira um horário por rota, com chegada/saída/tolerâncias/dias da rota,
-- mas com o mesmo nome (rótulo/grupo), para ser medido junto
reg as (
  select c.id as cid, c.nome, c.cor, r.o, x.k, (r.h0 - 'rotas') || coalesce(x.it, '{}'::jsonb) as h, (x.it is not null) as por_rota,
         case when x.it is not null then jsonb_build_object('rotas', jsonb_build_array(x.it->>'linha'))
              when coalesce(trim(r.h0->>'grupo'), '') <> ''
              -- fora = rotas desmarcadas no grupo (Gerenciar) + desmarcadas neste horário da cerca
              then (select g || jsonb_build_object('fora', coalesce(g->'fora', '[]'::jsonb) || coalesce(r.h0->'fora', '[]'::jsonb))
                    from cfg, jsonb_array_elements(cfg.grupos) g where upper(trim(g->>'nome')) = upper(trim(r.h0->>'grupo')) limit 1)
              else jsonb_build_object('tipolinhas', coalesce(r.h0->'tipolinhas', '[]'), 'contem', coalesce(r.h0->>'linha_contem', ''),
                                      'excluir', coalesce(r.h0->>'linha_exclui', ''), 'fora', coalesce(r.h0->'fora', '[]'::jsonb)) end as f
  from bi_cercas c
  cross join lateral jsonb_array_elements(c.horarios) with ordinality as r(h0, o)
  cross join lateral (select it, e.k from jsonb_array_elements(case when jsonb_typeof(r.h0->'rotas') = 'array' and jsonb_array_length(r.h0->'rotas') > 0
                                                               then r.h0->'rotas' else '[null]'::jsonb end) with ordinality e(it0, k),
                      lateral (select nullif(e.it0, 'null'::jsonb) as it) z
                      where z.it is null or coalesce(z.it->>'linha', '') <> '') x
  where c.ativo and c.finalidade = 'turno'
),
-- qual horário serve para cada linha: testado 1 vez por linha (e não 1 vez por viagem) — era o que deixava 30 dias lento
lm as (
  select l.tipolinha, l.linha, reg.cid, reg.o, reg.k
  from (select distinct tipolinha, linha from v) l cross join cfg join reg on public._bi_linha_ok(l.tipolinha, l.linha, reg.f, cfg.horarios_excluir)
),
alvo as (
  select v.*, reg.cid, reg.por_rota, reg.nome as cnome, reg.cor as ccor, coalesce(nullif(reg.h->>'rotulo', ''), nullif(reg.h->>'grupo', ''), reg.nome) as rnome,
         upper(trim(v.tipo)) as sent,
         case when upper(trim(v.tipo)) = 'IDA' then reg.h->>'chegada' else reg.h->>'saida' end as prev,
         case when upper(trim(v.tipo)) = 'IDA' then coalesce((reg.h->>'cheg_antes')::int, 10) else coalesce((reg.h->>'sai_antes')::int, 10) end as ta,
         case when upper(trim(v.tipo)) = 'IDA' then coalesce((reg.h->>'cheg_depois')::int, 10) else coalesce((reg.h->>'sai_depois')::int, 10) end as td
  from v join lm on lm.linha = v.linha and lm.tipolinha is not distinct from v.tipolinha
         join reg on reg.cid = lm.cid and reg.o = lm.o and reg.k = lm.k
    and (jsonb_array_length(coalesce(reg.h->'dias', '[]')) = 0
          or extract(isodow from v.data_local)::text in (select jsonb_array_elements_text(reg.h->'dias')))
  where upper(trim(v.tipo)) in ('IDA', 'VOLTA')
    and (case when upper(trim(v.tipo)) = 'IDA' then reg.h->>'chegada' else reg.h->>'saida' end) ~ '^\d{1,2}:\d{2}'
),
-- a mesma cerca pode ter vários horários (ex.: troca da manhã 06:15 e da tarde 17:05):
-- a rota que tem horário próprio (horário por rota) fica com ele; senão, cada viagem fica com o horário em que o GPS do Monitor mostra a passagem (entrada na IDA, saída na VOLTA,
-- até 3 h do previsto); sem GPS, o mais perto da hora em que a viagem foi aberta na TFleet.
-- (antes era só pela abertura: viagem aberta cedo/errada pegava o horário da manhã mesmo saindo 17:05)
alvo1 as (
  select distinct on (a.id, a.cid) a.*
  from alvo a
  left join lateral (
    select min(abs(extract(epoch from e.ts - ((a.data_local + a.prev::time) at time zone 'America/Belem')))) as seg
    from bi_cerca_eventos e
    where e.cerca_id = a.cid and e.frota = public.normaliza_tag(a.frota)
      and e.tipo = case when a.sent = 'IDA' then 'entrada' else 'saida' end
      and e.ts between ((a.data_local + a.prev::time) at time zone 'America/Belem') - interval '3 hours'
                   and ((a.data_local + a.prev::time) at time zone 'America/Belem') + interval '3 hours') g on true
  order by a.id, a.cid, a.por_rota desc, (g.seg is null), g.seg,
    abs(((coalesce(_bi_min(to_char(a.hora_saida, 'HH24:MI')), _bi_min(a.prev)) - _bi_min(a.prev) + 720 + 1440) % 1440) - 720)
),
com as (
  select a.*,
    (select public.normaliza_tag(a.frota) = any (k.frotas) from bi_cerca_dias k where k.cerca_id = a.cid and k.dia = a.data_local) as tem_mon
  from alvo1 a
),
-- hora real pela cerca: IDA = a ENTRADA mais perto da chegada prevista; VOLTA = a SAÍDA mais perto da saída prevista
-- (até 3 h antes ou depois, no dia da viagem). Não depende da hora em que o motorista abriu a viagem na TFleet,
-- e uma passagem rápida pela borda da cerca mais tarde não "rouba" a chegada.
ev as (
  select c.*, m.ts as ev_ts, m.gap_min as ev_gap,
    case when c.sent = 'IDA' then nullif(left(trim(c.bruto->>'hrsla'), 5), '')
         else to_char(c.hora_saida, 'HH24:MI') end as tf
  from com c
  left join lateral (
    select e.ts, e.gap_min from bi_cerca_eventos e
    where e.cerca_id = c.cid and e.frota = public.normaliza_tag(c.frota)
      and e.tipo = case when c.sent = 'IDA' then 'entrada' else 'saida' end
      and e.ts between ((c.data_local + c.prev::time) at time zone 'America/Belem') - interval '3 hours'
                   and ((c.data_local + c.prev::time) at time zone 'America/Belem') + interval '3 hours'
    order by abs(extract(epoch from e.ts - ((c.data_local + c.prev::time) at time zone 'America/Belem')))
    limit 1) m on true
),
-- Monitor e TFleet são redundantes: vale a hora (das duas) mais perto do previsto
fim0 as (
  select e.*, to_char(e.ev_ts at time zone 'America/Belem', 'HH24:MI') as mon,
         -- hora da TFleet só vale até 3 h do previsto (abertura 06:15 numa viagem das 17:05 não é a saída dela)
         case when e.tf ~ '^\d{1,2}:\d{2}' and e.tf not in ('00:00')
               and abs(((_bi_min(e.tf) - _bi_min(e.prev) + 720 + 1440) % 1440) - 720) <= 180 then e.tf end as tfv
  from ev e
),
fim as (
  select f0.*,
    case when f0.mon is null then f0.tfv when f0.tfv is null then f0.mon
         when abs(((_bi_min(f0.tfv) - _bi_min(f0.prev) + 720 + 1440) % 1440) - 720)
            < abs(((_bi_min(f0.mon) - _bi_min(f0.prev) + 720 + 1440) % 1440) - 720) then f0.tfv
         else f0.mon end as rl
  from fim0 f0
)
select f.data_local, f.cnome, f.rnome, f.ccor, f.linha, upper(trim(f.tipolinha)), f.sent, f.frota, f.motorista, f.ocupacao,
       f.prev, f.ta, f.td, f.mon, f.ev_gap, f.tf, f.rl,
       case when f.mon is not null and f.rl = f.mon then 'Monitor' when f.rl is not null then (case when f.sent = 'IDA' then 'TFleet (ponto)' else 'TFleet (abertura)' end) end,
       d.dif,
       case when f.rl is null then (case when coalesce(f.tem_mon, false) then 'sem passagem na cerca' else 'sem dado' end)
            when d.dif < -f.ta then 'adiantado' when d.dif > f.td then 'atrasado' else 'no horário' end,
       coalesce(f.tem_mon, false)
from fim f
left join lateral (select ((_bi_min(f.rl) - _bi_min(f.prev) + 720 + 1440) % 1440) - 720 as dif) d on f.rl is not null
order by f.data_local desc, f.cnome, f.linha, f.sent;
$$;
revoke execute on function public._bi_horarios(date, date) from public, anon, authenticated;

-- ---------------------------------------------------------------- dados de cada painel
-- p_filtros: {"linha": "...", "tipolinha": "...", "sentido": "IDA|VOLTA"}
create or replace function public.bi_dados(p_token text, p_painel text, p_de date, p_ate date, p_filtros jsonb default '{}'::jsonb)
returns json
-- jit off: a compilação JIT do Postgres somava ~1–2 s em consultas que levam 0,2 s
-- statement_timeout aqui vale só quando roda direto no SQL Editor; pelo site quem manda é o limite do papel anon (ver fim do arquivo)
language plpgsql security definer set search_path = public set jit = off set statement_timeout = '15s' as $$
declare q jsonb := public._bi_exige(p_token); ed boolean := (q->>'edita')::boolean; sit text;
        fl text := nullif(trim(p_filtros->>'linha'), ''); ft text := nullif(upper(trim(p_filtros->>'tipolinha')), ''); fg jsonb; lk text[];
        fs text := nullif(upper(trim(p_filtros->>'sentido')), ''); cfg bi_config; res json;
begin
  if p_de is null or p_ate is null or p_ate < p_de then raise exception 'Período inválido.'; end if;
  -- Viagens por dia aceita o histórico todo; os outros painéis, até 3 meses (embarques são muitos)
  if p_ate - p_de > 92 and p_painel <> 'viagens' then raise exception 'Escolha um período de até 3 meses (só Viagens por dia mostra o histórico todo).'; end if;
  select situacao into sit from bi_paineis where id = p_painel;
  if sit is null or sit = 'excluido' or (sit = 'admin' and not ed) then raise exception 'Painel indisponível.'; end if;
  select * into cfg from bi_config where id = 1;
  -- filtro Turno pode ser um grupo de Gerenciar (valor "G:nome")
  if ft like 'G:%' then
    select g into fg from jsonb_array_elements(coalesce(cfg.grupos, '[]'::jsonb)) g where upper(trim(g->>'nome')) = trim(substr(ft, 3)) limit 1;
    fg := coalesce(fg, '{"tipolinhas":["-sem grupo-"]}'::jsonb); ft := null;
    lk := public._bi_grupo_chaves(fg, p_de, p_ate);
  end if;

  if p_painel in ('ocupacao', 'fora_rota', 'custo', 'nao_cad', 'mapa_rotas') then
    -- cópia enxuta: o "bruto" (JSON grande da TFleet) não é copiado inteiro, só a empresa (era o que fazia a Ocupação estourar o tempo)
    create temp table if not exists _bi_e on commit drop as select * from embarques limit 0;
    truncate _bi_e;
    insert into _bi_e (id, data_local, hora, nome, matricula, tipopassageiro, placa, frota, tipolinha, turno, linha, sentido, lat, lon,
                       linhapassageiro, ga, gg, centrocusto, bruto)
    select e.id, e.data_local, e.hora, e.nome, e.matricula, e.tipopassageiro, e.placa, e.frota, e.tipolinha, e.turno, e.linha, e.sentido, e.lat, e.lon,
           e.linhapassageiro, e.ga, e.gg, e.centrocusto, jsonb_build_object('empresa', e.empresa_bi)
    from embarques e
     where e.data_local between p_de and p_ate
       and (fl is null or e.linha = fl) and (ft is null or upper(trim(e.tipolinha)) = ft) and (lk is null or coalesce(e.tipolinha, '') || '|' || coalesce(e.linha, '') = any(lk)) and (fs is null or upper(trim(e.sentido)) = fs);
  end if;

  if p_painel = 'ocupacao' then
    with vg as (select * from _bi_viagens(p_de, p_ate) v where (fl is null or v.linha = fl)
                  and (ft is null or upper(trim(v.tipolinha)) = ft) and (lk is null or coalesce(v.tipolinha, '') || '|' || coalesce(v.linha, '') = any(lk)) and (fs is null or upper(trim(v.tipo)) = fs))
    select json_build_object(
      'kpi', json_build_object(
         'embarques', (select count(*) from _bi_e),
         'pessoas', (select count(distinct coalesce(matricula, nome)) from _bi_e),
         'viagens', (select count(*) from vg),
         'media_ocup', (select round(avg(ocupacao)::numeric, 1) from vg where ocupacao > 0),
         'pct', (select round(100 * avg(ocupacao)::numeric / cfg.lugares, 1) from vg where ocupacao > 0),
         'lugares', cfg.lugares),
      'por_linha', (select coalesce(json_agg(x order by x.embarques desc), '[]'::json) from (
          select l.linha, l.embarques, l.pessoas, coalesce(w.viagens, 0) as viagens, w.media_ocup,
                 round(100 * w.media_ocup / cfg.lugares, 1) as pct
          from (select linha, count(*) as embarques, count(distinct coalesce(matricula, nome)) as pessoas from _bi_e group by linha) l
          left join (select linha, count(*) as viagens, round(avg(nullif(ocupacao, 0))::numeric, 1) as media_ocup from vg group by linha) w
            on w.linha = l.linha) x),
      'por_dia', (select coalesce(json_agg(x order by x.dia), '[]'::json) from (
          select data_local as dia, count(*) as embarques, count(distinct coalesce(matricula, nome)) as pessoas from _bi_e group by 1) x),
      -- ocupação média por dia (viagens com leitura de passageiros)
      'ocup_dia', (select coalesce(json_agg(x order by x.dia), '[]'::json) from (
          select data_local as dia, count(*) as viagens, round(avg(ocupacao)::numeric, 1) as media,
                 round(100 * avg(ocupacao)::numeric / cfg.lugares, 1) as pct,
                 count(*) filter (where ocupacao >= cfg.lugares) as lotadas
          from vg where ocupacao > 0 group by 1) x),
      'faixas', (select json_build_object('vazias', count(*) filter (where 100.0 * ocupacao / cfg.lugares < 50),
                                          'boas', count(*) filter (where 100.0 * ocupacao / cfg.lugares >= 50 and 100.0 * ocupacao / cfg.lugares < 89),
                                          'cheias', count(*) filter (where 100.0 * ocupacao / cfg.lugares >= 89 and ocupacao < cfg.lugares),
                                          'lotadas', count(*) filter (where ocupacao >= cfg.lugares))
                 from vg where ocupacao > 0),
      'por_status', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(upper(trim(tipopassageiro)), ''), 'SEM STATUS') as status, count(*) as n from _bi_e group by 1) x),
      'por_turno', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(upper(trim(tipolinha)), ''), '—') as turno, coalesce(_bi_empresa(bruto->>'empresa'), '—') as empresa, count(*) as n
          from _bi_e group by 1, 2) x),
      'status_linha', (select coalesce(json_agg(x), '[]'::json) from (
          select linha, coalesce(nullif(upper(trim(tipopassageiro)), ''), 'SEM STATUS') as status, count(*) as n from _bi_e group by 1, 2) x),
      -- onde embarcam: lugar arredondado a ~10 m → [lat, lon, embarques, pessoas, [até 3 linhas]]
      'mapa', (select coalesce(json_agg(json_build_array(la, lo, n, p, ls) order by n desc), '[]'::json) from (
          select round(lat::numeric, 4) as la, round(lon::numeric, 4) as lo, count(*) as n, count(distinct coalesce(matricula, nome)) as p,
                 (array_agg(distinct linha))[1:3] as ls
          from _bi_e where coalesce(public._bi_na_area(lat, lon, cfg.areas), false) group by 1, 2) x),
      'sem_gps', (select count(*) from _bi_e where not coalesce(public._bi_na_area(lat, lon, cfg.areas), false))
    ) into res;

  elsif p_painel = 'mapa_rotas' then
    declare rt json := '[]'::json;
    begin
      if to_regclass('public.rotas_tracado') is not null then
        execute $q$select coalesce(json_agg(json_build_object('linha', linha, 'sentido', upper(sentido), 'turno', tipolinha, 'pontos', pontos,
                                   'paradas', paradas, 'km', km, 'cadastrados', cadastrados, 'atualizado', atualizado_em) order by linha, sentido), '[]'::json)
                   from public.rotas_tracado
                  where ($1 is null or upper(trim(linha)) = upper(trim($1))) and ($2 is null or upper(trim(tipolinha)) = $2)
                    and ($3 is null or public._bi_linha_ok(tipolinha, linha, $3, null)) and ($4 is null or upper(sentido) = $4)$q$
          into rt using fl, ft, fg, fs;
      end if;
      select json_build_object(
        'rotas', rt,
        -- embarques por lugar (~10 m), linha e sentido → [linha, sentido, lat, lon, embarques, pessoas, dias, 1ª hora, última hora]
        'emb', (select coalesce(json_agg(json_build_array(linha, sentido, la, lo, n, p, d, h1, h2)), '[]'::json) from (
            select linha, upper(trim(sentido)) as sentido, round(lat::numeric, 4) as la, round(lon::numeric, 4) as lo, count(*) as n,
                   count(distinct coalesce(matricula, nome)) as p, count(distinct data_local) as d,
                   to_char(min(hora), 'HH24:MI') as h1, to_char(max(hora), 'HH24:MI') as h2
            from _bi_e where coalesce(public._bi_na_area(lat, lon, cfg.areas), false) group by 1, 2, 3, 4) x),
        'total', (select count(*) from _bi_e), 'sem_gps', (select count(*) from _bi_e where not coalesce(public._bi_na_area(lat, lon, cfg.areas), false))
      ) into res;
    end;

  elsif p_painel = 'fora_rota' then
    with b as (
      select e.*, regexp_replace(coalesce(e.linhapassageiro, ''), '\s*-\s*PASSAGEIRO\s*$', '', 'i') as cad from _bi_e e),
    f as (select *, public._bi_cat_fora(tipopassageiro, linhapassageiro, linha) as cat from b where public._bi_cat_fora(tipopassageiro, linhapassageiro, linha) is not null)
    select json_build_object(
      'kpi', json_build_object('embarques', (select count(*) from b), 'fora', (select count(*) from f),
             'pessoas', (select count(distinct coalesce(matricula, nome)) from f),
             'pessoas_total', (select count(distinct coalesce(matricula, nome)) from b)),
      'por_cat', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select cat, count(*) as n, count(distinct coalesce(matricula, nome)) as pessoas from f group by 1) x),
      'por_dia', (select coalesce(json_agg(x order by x.dia), '[]'::json) from (
          select b.data_local as dia, count(f.id) as fora, count(*) as embarques, round(100.0 * count(f.id) / count(*), 1) as pct
          from b left join f on f.id = b.id group by 1) x),
      'por_linha', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select linha, count(*) as n, count(distinct coalesce(matricula, nome)) as pessoas from f group by 1 order by 2 desc limit 40) x),
      'por_status', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(upper(trim(tipopassageiro)), ''), 'SEM STATUS') as status, count(*) as n from b group by 1) x),
      'por_gg', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(trim(gg), ''), 'SEM GG') as gg, coalesce(nullif(trim(ga), ''), '—') as ga, count(*) as n from f group by 1, 2) x),
      'lista', (select coalesce(json_agg(x order by x.vezes desc, x.nome), '[]'::json) from (
          select max(nome) as nome, max(matricula) as matricula, max(_bi_empresa(bruto->>'empresa')) as empresa,
                 max(upper(tipopassageiro)) as status, max(nullif(cad, '')) as linha_cadastro,
                 string_agg(distinct linha, ' · ') as linhas_usadas, count(*) as vezes, max(data_local) as ultimo
          from f group by coalesce(matricula, nome) limit 3000) x),
      'pontos', (select coalesce(json_agg(json_build_array(round(lat::numeric, 5), round(lon::numeric, 5), cat, linha)), '[]'::json)
                 from (select lat, lon, cat, linha from f where _bi_na_area(lat, lon, cfg.areas) limit 4000) p),
      'pontos_fora_area', (select count(*) from f where lat is not null and not _bi_na_area(lat, lon, cfg.areas))
    ) into res;

  elsif p_painel = 'custo' then
    select json_build_object(
      'valor_pessoa', cfg.valor_pessoa,
      'kpi', json_build_object('embarques', (select count(*) from _bi_e), 'total', (select count(*) * cfg.valor_pessoa from _bi_e)),
      'por_gg', (select coalesce(json_agg(x order by x.valor desc), '[]'::json) from (
          select coalesce(nullif(trim(gg), ''), 'SEM GG') as gg, count(*) as n, count(*) * cfg.valor_pessoa as valor from _bi_e group by 1) x),
      'por_empresa', (select coalesce(json_agg(x order by x.valor desc), '[]'::json) from (
          select coalesce(_bi_empresa(bruto->>'empresa'), '—') as empresa, count(*) as n, count(*) * cfg.valor_pessoa as valor from _bi_e group by 1) x),
      'por_turno', (select coalesce(json_agg(x order by x.valor desc), '[]'::json) from (
          select coalesce(nullif(upper(trim(tipolinha)), ''), '—') as turno, count(*) as n, count(*) * cfg.valor_pessoa as valor from _bi_e group by 1) x),
      'por_linha', (select coalesce(json_agg(x order by x.valor desc), '[]'::json) from (
          select linha, count(*) as n, count(*) * cfg.valor_pessoa as valor from _bi_e group by 1) x)
    ) into res;

  elsif p_painel = 'nao_cad' then
    with f as (select * from _bi_e where upper(coalesce(tipopassageiro, '')) in ('NAO CADASTRADO', 'NÃO CADASTRADO', 'ITINERANTE'))
    select json_build_object(
      'kpi', json_build_object('embarques', (select count(*) from f),
             'nao_cad', (select count(*) from f where upper(tipopassageiro) like 'N%'),
             'itinerantes', (select count(*) from f where upper(tipopassageiro) = 'ITINERANTE')),
      'por_linha', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (select linha, count(*) as n from f group by 1) x),
      'por_gg', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(trim(gg), ''), 'SEM GG') as gg, coalesce(nullif(trim(ga), ''), '—') as ga,
                 coalesce(nullif(trim(centrocusto), ''), '—') as cc, count(*) as n from f group by 1, 2, 3) x),
      'lista', (select coalesce(json_agg(x order by x.vezes desc), '[]'::json) from (
          select max(upper(tipopassageiro)) as status, max(nome) as nome, max(matricula) as matricula,
                 max(_bi_empresa(bruto->>'empresa')) as empresa, max(linhapassageiro) as linha_cadastro,
                 string_agg(distinct linha, ' · ') as linhas, max(coalesce(bruto->>'codigoid', bruto->>'rfid')) as cracha,
                 count(*) as vezes, max(data_local) as ultimo
          from f group by coalesce(nullif(matricula, ''), nullif(bruto->>'codigoid', ''), nome) limit 3000) x)
    ) into res;

  elsif p_painel = 'viagens' then
    with vg as (select * from _bi_viagens(p_de, p_ate) v where upper(trim(coalesce(v.tipolinha, ''))) = any (cfg.viagens_turnos)
                  and (fl is null or v.linha = fl)
                  and (ft is null or upper(trim(v.tipolinha)) = ft) and (lk is null or coalesce(v.tipolinha, '') || '|' || coalesce(v.linha, '') = any(lk)) and (fs is null or upper(trim(v.tipo)) = fs))
    select json_build_object(
      'kpi', json_build_object('viagens', (select count(*) from vg), 'dias', (select count(distinct data_local) from vg),
             'media_dia', (select round(count(*)::numeric / nullif(count(distinct data_local), 0), 1) from vg)),
      'por_dia', (select coalesce(json_agg(x order by x.dia, x.turno), '[]'::json) from (
          select data_local as dia, coalesce(nullif(upper(trim(tipolinha)), ''), '—') as turno, count(*) as n from vg group by 1, 2) x),
      'por_turno', (select coalesce(json_agg(x order by x.n desc), '[]'::json) from (
          select coalesce(nullif(upper(trim(tipolinha)), ''), '—') as turno, count(*) as n,
                 round(count(*)::numeric / nullif(count(distinct data_local), 0), 1) as media_dia from vg group by 1) x),
      'turnos', cfg.viagens_turnos, 'ideal', cfg.viagens_ideal
    ) into res;

  elsif p_painel = 'horarios' then
    if p_ate - p_de > 62 then raise exception 'Escolha um período de até 2 meses.'; end if;
    select json_build_object(
      'cercas', (select count(*) from bi_cercas where ativo and finalidade = 'turno'),
      'pendentes', (select count(*) from bi_cercas c cross join generate_series(p_de, least(p_ate, _bi_hoje()), interval '1 day') d
                    left join bi_cerca_dias k on k.cerca_id = c.id and k.dia = d::date where c.ativo and k.dia is null),
      'linhas', (select coalesce(json_agg(h), '[]'::json) from _bi_horarios(p_de, p_ate) h
                 where (fl is null or h.linha = fl) and (ft is null or h.tipolinha = ft) and (fg is null or public._bi_linha_ok(h.tipolinha, h.linha, fg, null)) and (fs is null or h.tipo = fs))
    ) into res;

  elsif p_painel = 'roteiro' then
    -- roteirização = conjunto de cercas (pontos) de uma rota. Cada cerca: horarios = [{roteiro, ordem, rota_ida, rota_volta,
    -- ida "06:30", volta "19:30", tol_antes, tol_depois}]. A viagem entra pela linha (rota_ida / rota_volta, ^ = começa com);
    -- hora real = entrada na cerca mais perto do horário previsto daquele sentido (até 3 h antes/depois).
    if p_ate - p_de > 31 then raise exception 'Escolha um período de até 1 mês.'; end if;
    with pts as (
      select c.id as cid, c.nome, c.cor,
             coalesce(nullif(trim(h->>'roteiro'), ''), trim(h->>'rota')) as roteiro,
             coalesce(nullif(h->>'ordem', '')::int, 1) as ordem,
             upper(coalesce(nullif(trim(h->>'rota_ida'), ''), trim(h->>'rota'), '')) as ri,
             upper(coalesce(trim(h->>'rota_volta'), '')) as rv,
             -- rotas escolhidas na lista (nome exato): várias linhas da TFleet contam como esta roteirização
             array(select upper(trim(x)) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_ida') = 'array' then h->'rotas_ida' else '[]' end) x) as rli,
             array(select upper(trim(x)) from jsonb_array_elements_text(case when jsonb_typeof(h->'rotas_volta') = 'array' then h->'rotas_volta' else '[]' end) x) as rlv,
             nullif(trim(h->>'ida'), '') as ida, nullif(trim(h->>'volta'), '') as volta,
             coalesce(nullif(h->>'tol_antes', '')::int, 10) as ta, coalesce(nullif(h->>'tol_depois', '')::int, 10) as td
      from bi_cercas c cross join jsonb_array_elements(coalesce(c.horarios, '[]'::jsonb)) h
      where c.ativo and c.finalidade = 'roteiro'),
    rts as (select distinct on (roteiro) roteiro, ri, rv, rli, rlv from pts
            where roteiro is not null and (ri <> '' or cardinality(rli) > 0 or cardinality(rlv) > 0) order by roteiro, ordem),
    vg0 as (
      select v.*, r.roteiro, r.rv, r.rlv,
             (r.ri <> '' and public._bi_tem(v.linha, r.ri)) or upper(trim(coalesce(v.linha, ''))) = any (r.rli) as m_ida,
             (r.rv <> '' and public._bi_tem(v.linha, r.rv)) or upper(trim(coalesce(v.linha, ''))) = any (r.rlv) as m_volta
      from _bi_viagens(p_de, p_ate) v cross join rts r),
    vg as (
      select vg0.*,
             case when m_ida and m_volta then upper(trim(tipo))          -- mesma linha nos dois sentidos: sentido da TFleet
                  when m_volta then 'VOLTA'
                  when rv <> '' or cardinality(rlv) > 0 then 'IDA' else upper(trim(tipo)) end as sent
      from vg0
      where (m_ida or m_volta) and (fl is null or vg0.linha = fl) and (ft is null or upper(trim(vg0.tipolinha)) = ft)
        and (lk is null or coalesce(vg0.tipolinha, '') || '|' || coalesce(vg0.linha, '') = any(lk))),
    vg2 as (select * from vg where fs is null or sent = fs),
    -- VIAGEM AUTOMÁTICA (GPS do Monitor) num dia em que o carro NÃO tem viagem da TFleet nas linhas da roteirização
    -- (ex.: motorista não abriu o BDV ou abriu com outro nome). Roteirizações "irmãs" = as que têm alguma linha em comum
    -- (ex.: INTERMUNICIPAL + PARADAS DE EMBARQUE, as duas da PGM X BELEM). Vale só se o carro bateu o horário
    -- (± bi_config.roteiro_janela_min) nas irmãs:
    --   carros da rota (bi_config.roteiro_carros, ex. 100 e 27): pelo menos 1 ponto em CADA irmã;
    --   qualquer outro carro: TODOS os pontos de todas as irmãs (viagem completa).
    sent2 as (select * from (values ('IDA'), ('VOLTA')) s(sent) where fs is null or s.sent = fs),
    irma as (
      select a.roteiro, b.roteiro as r2 from rts a join rts b
        on b.roteiro = a.roteiro
        or (a.rli && b.rli) or (a.rlv && b.rlv) or (a.ri <> '' and a.ri = b.ri) or (a.rv <> '' and a.rv = b.rv)),
    bate as (   -- pontos (com horário) que o carro passou dentro da janela, por dia/sentido/roteirização
      select (e.ts at time zone 'America/Belem')::date as dia, e.frota, s.sent, p.roteiro, count(distinct p.cid) as n
      from bi_cerca_eventos e
      join pts p on p.cid = e.cerca_id
      cross join sent2 s
      where e.tipo = 'entrada' and e.frota is not null
        and e.ts >= (p_de::timestamp at time zone 'America/Belem') and e.ts < ((p_ate + 1)::timestamp at time zone 'America/Belem')
        and (case when s.sent = 'VOLTA' then p.volta else p.ida end) ~ '^\d{1,2}:\d{2}$'
        and abs(extract(epoch from e.ts - ((((e.ts at time zone 'America/Belem')::date)
              + (case when s.sent = 'VOLTA' then p.volta else p.ida end)::time) at time zone 'America/Belem'))) / 60
            <= coalesce(cfg.roteiro_janela_min, 60)
      group by 1, 2, 3, 4),
    total as (select roteiro, s.sent, count(distinct cid) as n from pts cross join sent2 s
              where (case when s.sent = 'VOLTA' then volta else ida end) ~ '^\d{1,2}:\d{2}$' group by 1, 2),
    cand as (select distinct dia, frota, sent, roteiro from bate where fl is null and ft is null and fg is null and lk is null),
    auto as (
      select c.roteiro, c.sent, c.dia as data_local,
             case when c.sent = 'VOLTA' then coalesce(r.rlv[1], nullif(r.rv, ''), r.ri) else coalesce(r.rli[1], nullif(r.ri, ''), r.rv) end as linha,
             c.frota
      from cand c join rts r on r.roteiro = c.roteiro
      where (c.sent = 'IDA' or r.rv <> '' or cardinality(r.rlv) > 0)
        -- nenhuma viagem TFleet dele nas linhas dessa roteirização (nem nas irmãs) nesse dia
        and not exists (select 1 from vg0 x join irma i on i.r2 = x.roteiro
                        where i.roteiro = c.roteiro and (x.m_ida or x.m_volta) and x.data_local = c.dia
                          and public.normaliza_tag(x.frota) = c.frota)
        and not exists (   -- alguma irmã que não bateu
              select 1 from irma i
              left join bate b on b.roteiro = i.r2 and b.dia = c.dia and b.frota = c.frota and b.sent = c.sent
              left join total t on t.roteiro = i.r2 and t.sent = c.sent
              where i.roteiro = c.roteiro and t.n is not null
                and case when c.frota = any (coalesce(cfg.roteiro_carros, '{}')) then coalesce(b.n, 0) = 0
                         else coalesce(b.n, 0) < t.n end)),
    vg3 as (
      select roteiro, sent, data_local, linha, frota, motorista, saida_ts, chegada_ts from vg2
      union all
      select roteiro, sent, data_local, linha, frota, 'Registro automático (Monitor)', null::timestamptz, null::timestamptz from auto),
    pas as (
      select vg3.roteiro, vg3.sent, vg3.data_local, vg3.linha, vg3.frota, vg3.motorista, vg3.saida_ts, vg3.chegada_ts,
             p.ordem, p.nome, p.ta, p.td,
             case when vg3.sent = 'VOLTA' then p.volta else p.ida end as prev, ev.ts as ent, sai.ts as sai
      from vg3 join pts p on p.roteiro = vg3.roteiro
      left join lateral (
        select e.ts from bi_cerca_eventos e
        where e.cerca_id = p.cid and e.frota = public.normaliza_tag(vg3.frota) and e.tipo = 'entrada'
          and case when (case when vg3.sent = 'VOLTA' then p.volta else p.ida end) ~ '^\d{1,2}:\d{2}$'
                   then e.ts between ((vg3.data_local + (case when vg3.sent = 'VOLTA' then p.volta else p.ida end)::time) at time zone 'America/Belem') - interval '3 hours'
                                 and ((vg3.data_local + (case when vg3.sent = 'VOLTA' then p.volta else p.ida end)::time) at time zone 'America/Belem') + interval '3 hours'
                   else e.ts between vg3.saida_ts - interval '20 minutes' and coalesce(vg3.chegada_ts, vg3.saida_ts + interval '5 hours') + interval '20 minutes' end
        order by case when (case when vg3.sent = 'VOLTA' then p.volta else p.ida end) ~ '^\d{1,2}:\d{2}$'
                      then abs(extract(epoch from e.ts - ((vg3.data_local + (case when vg3.sent = 'VOLTA' then p.volta else p.ida end)::time) at time zone 'America/Belem')))
                      else extract(epoch from e.ts - vg3.saida_ts) end
        limit 1) ev on true
      left join lateral (select min(e.ts) as ts from bi_cerca_eventos e
                         where e.cerca_id = p.cid and e.frota = public.normaliza_tag(vg3.frota) and e.tipo = 'saida'
                           and e.ts > ev.ts and e.ts < ev.ts + interval '3 hours') sai on ev.ts is not null),
    fim as (
      select a.*, to_char(a.ent at time zone 'America/Belem', 'HH24:MI') as hr,
             case when a.ent is not null and a.prev ~ '^\d{1,2}:\d{2}$'
                  then ((_bi_min(to_char(a.ent at time zone 'America/Belem', 'HH24:MI')) - _bi_min(a.prev) + 720 + 1440) % 1440) - 720 end as dif
      from pas a)
    select json_build_object(
      'cercas', (select count(*) from bi_cercas where ativo and finalidade = 'roteiro'),
      'pontos', (select coalesce(json_agg(json_build_object('roteiro', roteiro, 'ordem', ordem, 'nome', nome, 'cor', cor, 'ida', ida, 'volta', volta,
                   'rota_ida', ri, 'rota_volta', rv, 'rotas_ida', rli, 'rotas_volta', rlv) order by roteiro, ordem, nome), '[]'::json) from pts where roteiro is not null),
      'linhas', (select coalesce(json_agg(x order by x.roteiro, x.sentido, x.data desc, x.saida desc), '[]'::json) from (
          select roteiro, sent as sentido, data_local as data, linha, frota, motorista,
                 to_char(saida_ts at time zone 'America/Belem', 'HH24:MI') as saida,
                 to_char(chegada_ts at time zone 'America/Belem', 'HH24:MI') as chegada,
                 json_agg(json_build_object('ordem', ordem, 'nome', nome, 'prev', prev, 'ent', hr,
                     'sai', to_char(sai at time zone 'America/Belem', 'HH24:MI'), 'dif', dif,
                     'status', case when hr is null then 'sem passagem' when dif is null then 'passou'
                                    when dif < -ta then 'adiantado' when dif > td then 'atrasado' else 'no horário' end) order by ordem) as p
          from fim group by roteiro, sent, data_local, linha, frota, motorista, saida_ts, chegada_ts
          having motorista is distinct from 'Registro automático (Monitor)' or count(hr) >= 1
          limit 3000) x)
    ) into res;

  else
    raise exception 'Painel desconhecido.';
  end if;
  return res;
end $$;

-- ---------------------------------------------------------------- detalhe (drill-down) de qualquer indicador
-- p_tipo: 'viagens' ou 'embarques'; p_campo/p_valor: linha, dia, turno, status, empresa, gg, sentido (filtra além dos filtros da tela)
create or replace function public.bi_detalhe(p_token text, p_tipo text, p_de date, p_ate date, p_filtros jsonb default '{}'::jsonb,
  p_campo text default null, p_valor text default null) returns json
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
        fl text := nullif(trim(p_filtros->>'linha'), ''); ft text := nullif(upper(trim(p_filtros->>'tipolinha')), ''); fg jsonb; lk text[];
        fs text := nullif(upper(trim(p_filtros->>'sentido')), ''); vv text := nullif(trim(p_valor), ''); cfg bi_config;
begin
  if p_ate - p_de > 92 then raise exception 'Escolha um período de até 3 meses.'; end if;
  select * into cfg from bi_config where id = 1;
  -- filtro Turno pode ser um grupo de Gerenciar (valor "G:nome")
  if ft like 'G:%' then
    select g into fg from jsonb_array_elements(coalesce(cfg.grupos, '[]'::jsonb)) g where upper(trim(g->>'nome')) = trim(substr(ft, 3)) limit 1;
    fg := coalesce(fg, '{"tipolinhas":["-sem grupo-"]}'::jsonb); ft := null;
    lk := public._bi_grupo_chaves(fg, p_de, p_ate);
  end if;
  if p_tipo = 'viagens' then
    return (select coalesce(json_agg(x order by x.data desc, x.hora desc), '[]'::json) from (
      select v.data_local as data, to_char(v.hora_saida, 'HH24:MI') as hora, to_char(v.chegada_ts at time zone 'America/Belem', 'HH24:MI') as chegada,
             upper(trim(v.tipolinha)) as turno, v.linha, upper(trim(v.tipo)) as sentido, v.frota as carro, v.motorista, v.ocupacao,
             nullif(left(trim(v.bruto->>'hrsla'), 5), '') as hora_ponto
      from _bi_viagens(p_de, p_ate) v
      where (fl is null or v.linha = fl) and (ft is null or upper(trim(v.tipolinha)) = ft) and (lk is null or coalesce(v.tipolinha, '') || '|' || coalesce(v.linha, '') = any(lk)) and (fs is null or upper(trim(v.tipo)) = fs)
        and (coalesce(p_filtros->>'so_turnos_viagens', '') <> 'sim' or upper(trim(coalesce(v.tipolinha, ''))) = any (cfg.viagens_turnos))
        and (vv is null or case p_campo when 'linha' then v.linha = vv when 'dia' then v.data_local = vv::date
               when 'turno' then upper(trim(coalesce(v.tipolinha, ''))) = upper(vv) when 'sentido' then upper(trim(v.tipo)) = upper(vv)
               when 'carro' then v.frota = vv
               when 'com_leitura' then v.ocupacao > 0
               when 'faixa' then v.ocupacao > 0 and (case when v.ocupacao >= cfg.lugares then 'lotadas' when 100.0 * v.ocupacao / cfg.lugares >= 89 then 'cheias'
                                                          when 100.0 * v.ocupacao / cfg.lugares >= 50 then 'boas' else 'vazias' end) = vv
               else true end)
      limit 3000) x);
  elsif p_tipo = 'embarques' then
    return (select coalesce(json_agg(x order by x.data desc, x.hora desc), '[]'::json) from (
      select e.data_local as data, to_char(e.hora, 'HH24:MI') as hora, e.nome, e.matricula, _bi_empresa(e.bruto->>'empresa') as empresa,
             upper(e.tipopassageiro) as status, e.linha, e.linhapassageiro as linha_cadastro, upper(e.sentido) as sentido,
             upper(trim(e.tipolinha)) as turno, e.frota as carro, e.gg, e.ga
      from embarques e
      where e.data_local between p_de and p_ate
        and (fl is null or e.linha = fl) and (ft is null or upper(trim(e.tipolinha)) = ft) and (lk is null or coalesce(e.tipolinha, '') || '|' || coalesce(e.linha, '') = any(lk)) and (fs is null or upper(trim(e.sentido)) = fs)
        and (vv is null or case p_campo when 'linha' then e.linha = vv when 'dia' then e.data_local = vv::date
               when 'turno' then upper(trim(coalesce(e.tipolinha, ''))) = upper(vv)
               when 'status' then coalesce(nullif(upper(trim(e.tipopassageiro)), ''), 'SEM STATUS') = upper(vv)
               when 'empresa' then coalesce(_bi_empresa(e.bruto->>'empresa'), '—') = vv
               when 'gg' then coalesce(nullif(trim(e.gg), ''), 'SEM GG') = vv
               when 'fora' then public._bi_cat_fora(e.tipopassageiro, e.linhapassageiro, e.linha) is not null
                            and (vv = 'todos' or public._bi_cat_fora(e.tipopassageiro, e.linhapassageiro, e.linha) = vv)
               when 'fora_dia' then e.data_local = vv::date and public._bi_cat_fora(e.tipopassageiro, e.linhapassageiro, e.linha) is not null
               when 'fora_linha' then e.linha = vv and public._bi_cat_fora(e.tipopassageiro, e.linhapassageiro, e.linha) is not null
               else true end)
      limit 3000) x);
  end if;
  raise exception 'Detalhe desconhecido.';
end $$;

-- GPS de um carro numa janela: samples; se não tiver nada (dia já arquivado), samples_gps (enxuto)
create or replace function public._bi_gps_frota(f text, p_de timestamptz, p_ate timestamptz)
returns table (ts timestamptz, lat float8, lon float8)
language plpgsql security definer set search_path = public as $$
begin
  return query select s.ts, s.lat, s.lon from public._bi_limpa_gps(p_de, p_ate, f) s;
  if not found and to_regclass('public.samples_gps') is not null then
    return query select g.ts, g.lat, g.lon from samples_gps g
      where g.frota = f and g.ts between p_de and p_ate and not (g.lat = 0 and g.lon = 0);
  end if;
end $$;
revoke all on function public._bi_gps_frota(text, timestamptz, timestamptz) from public, anon, authenticated;

-- trajeto do GPS (Monitor) de um carro numa janela de tempo + o desenho da cerca, para o mapa do detalhe do Horários
create or replace function public.bi_trilha(p_token text, p_frota text, p_de timestamptz, p_ate timestamptz, p_cerca text default null)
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
    'eventos', (select coalesce(json_agg(json_build_object('ts', e.ts, 'tipo', e.tipo, 'gap_min', e.gap_min) order by e.ts), '[]'::json)
               from bi_cerca_eventos e join bi_cercas c on c.id = e.cerca_id
               where e.frota = f and e.ts between p_de and p_ate and (p_cerca is null or c.nome = p_cerca)),
    'cerca', (select json_build_object('nome', nome, 'cor', cor, 'pontos', pontos) from bi_cercas where nome = p_cerca and ativo limit 1));
end $$;

-- ---------------------------------------------------------------- permissões das funções públicas
grant execute on function public.bi_entrar(text), public.bi_sessao(text), public.bi_sair(text), public.bi_inicio(text),
  public.bi_painel_salvar(text, text, text, int, text), public.bi_config_salvar(text, jsonb), public.bi_cercas(text),
  public.bi_opcoes(text), public.bi_cerca_salvar(text, jsonb), public.bi_cerca_remover(text, bigint),
  public.bi_processar(text, date, date, int), public.bi_dados(text, text, date, date, jsonb),
  public.bi_detalhe(text, text, date, date, jsonb, text, text),
  public.bi_trilha(text, text, timestamptz, timestamptz, text)
  to anon, authenticated;

-- se o PostgREST não enxergar as funções novas na hora:
notify pgrst, 'reload schema';

-- Limite de tempo das consultas do site (papel anon). O padrão do Supabase é 3 s, curto para 60–90 dias.
-- O SET dentro da função não muda o limite de uma chamada que já começou, por isso é ajustado no papel.
alter role anon set statement_timeout = '10s';
notify pgrst, 'reload config';
