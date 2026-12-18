-- Quadro de avisos na tela do quiosque (app Monitor) + lista de rotas com a sigla nova.
-- Idempotente: pode rodar de novo. Painel: gestao-integrada.github.io/avisos/
-- App lê por quiosque_quadro (anon) e grava o "Ciente" por quiosque_ciente (anon).
-- Painel: aba "Avisos do quiosque" dentro de Eventos (gestao-integrada.github.io/eventos/), mesma senha/permissão de Eventos.

create table if not exists public.quiosque_avisos (
  id            bigserial primary key,
  titulo        text not null,
  texto         text,
  importante    boolean not null default false,   -- faixa vermelha + fica no topo
  imagem_url    text,                              -- link https de imagem ou GIF (opcional)
  alvo          text[],                            -- nº dos ônibus; null = todos
  inicio        timestamptz not null default now(),
  fim           timestamptz,                       -- null = sem fim
  contagem_ate  timestamptz,                       -- mostra "faltam N dias" até essa data
  contagem_texto text,                             -- ex.: "para usar só a sigla"
  pedir_ciente  boolean not null default true,
  mostrar_rotas boolean not null default false,    -- liga a lista de rotas junto com o aviso
  ativo         boolean not null default true,
  criado_por    text,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.quiosque_rotas (
  sigla       text primary key,      -- R01
  nome_antigo text not null,         -- PROMISSÃO A - ADM
  grupo       text,                  -- Terminal Central ADM ...
  ordem       int not null default 0,
  ativo       boolean not null default true
);
alter table public.quiosque_rotas add column if not exists box text;   -- baia do terminal (ex.: 12)

create table if not exists public.quiosque_cfg (
  id              int primary key default 1 check (id = 1),
  nome_antigo_ate date,              -- até essa data a lista mostra "R12 - nome antigo"; depois só a sigla
  titulo_rotas    text not null default 'Rotas (nova sigla)'
);
insert into public.quiosque_cfg (id, nome_antigo_ate) values (1, date '2027-01-31') on conflict (id) do nothing;

create table if not exists public.quiosque_ciente (
  aviso_id  bigint not null references public.quiosque_avisos(id) on delete cascade,
  device_id text not null,
  onibus    text,
  em        timestamptz not null default now(),
  primary key (aviso_id, device_id)
);

alter table public.quiosque_avisos enable row level security;
alter table public.quiosque_rotas  enable row level security;
alter table public.quiosque_cfg    enable row level security;
alter table public.quiosque_ciente enable row level security;
revoke all on public.quiosque_avisos, public.quiosque_rotas, public.quiosque_cfg, public.quiosque_ciente from anon, authenticated;
revoke all on sequence public.quiosque_avisos_id_seq from anon, authenticated;

-- estilo do aviso (modelo pronto + ajustes): {modelo, fundo, borda, letra, destaque, tamanho P|M|G, animacao, posicao abaixo|acima, alinhar esquerda|centro}
alter table public.quiosque_avisos add column if not exists estilo jsonb not null default '{}';
-- o painel fica dentro de Eventos: tira o painel separado da Gestão de acessos (se existir)
delete from public.central_paineis where id = 'avisos';

-- ---------------------------------------------------------------- app: o que mostrar neste celular
create or replace function public.quiosque_quadro(p_device text, p_onibus text default null)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'agora', now(),
    'avisos', (select coalesce(json_agg(json_build_object(
        'id', a.id, 'titulo', a.titulo, 'texto', a.texto, 'importante', a.importante,
        'imagem_url', a.imagem_url, 'contagem_ate', a.contagem_ate, 'contagem_texto', a.contagem_texto,
        'pedir_ciente', a.pedir_ciente, 'mostrar_rotas', a.mostrar_rotas, 'estilo', a.estilo,
        'ciente', exists (select 1 from quiosque_ciente c where c.aviso_id = a.id and c.device_id = p_device))
        order by a.importante desc, a.inicio desc), '[]')
      from quiosque_avisos a
      where a.ativo and a.inicio <= now() and (a.fim is null or a.fim > now())
        and (a.alvo is null or cardinality(a.alvo) = 0 or ltrim(coalesce(p_onibus, ''), '0') = any (
             select ltrim(x, '0') from unnest(a.alvo) x))),
    'rotas', (select coalesce(json_agg(json_build_object('sigla', r.sigla, 'nome', r.nome_antigo, 'grupo', r.grupo, 'box', r.box)
        order by r.ordem, r.sigla), '[]') from quiosque_rotas r where r.ativo),
    'nome_antigo', (select nome_antigo_ate is null or current_date <= nome_antigo_ate from quiosque_cfg where id = 1),
    'titulo_rotas', (select titulo_rotas from quiosque_cfg where id = 1),
    'em_viagem', exists (select 1 from viagens v
        where coalesce(nullif(ltrim(p_onibus, '0'), ''), '-') = ltrim(normaliza_tag(v.frota), '0')
          and v.saida_ts > now() - interval '5 hours' and v.chegada_ts is null));
$$;
grant execute on function public.quiosque_quadro(text, text) to anon;

create or replace function public.quiosque_ciente(p_aviso bigint, p_device text, p_onibus text default null)
returns json language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_device, '') !~ '^[A-Za-z0-9_-]{4,64}$' then raise exception 'aparelho inválido'; end if;
  if not exists (select 1 from quiosque_avisos where id = p_aviso and ativo) then raise exception 'aviso não encontrado'; end if;
  insert into quiosque_ciente (aviso_id, device_id, onibus) values (p_aviso, p_device, left(p_onibus, 20))
  on conflict (aviso_id, device_id) do nothing;
  return json_build_object('ok', true);
end $$;
grant execute on function public.quiosque_ciente(bigint, text, text) to anon;

-- ---------------------------------------------------------------- painel
create or replace function public.quiosque_painel(p_token text)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._ev_exige(p_token);
begin
  return json_build_object(
    'edita', (q->>'edita')::boolean,
    'agora', now(),
    'cfg', (select row_to_json(c) from quiosque_cfg c where id = 1),
    'rotas', (select coalesce(json_agg(r order by r.ordem, r.sigla), '[]') from quiosque_rotas r),
    'onibus', (select coalesce(json_agg(json_build_object('device_id', s.device_id, 'onibus', s.device_name, 'visto', s.ts)
        order by nullif(regexp_replace(s.device_name, '\D', '', 'g'), '')::numeric nulls last, s.device_name), '[]')
      from v_last_sample s),
    'avisos', (select coalesce(json_agg(json_build_object(
        'id', a.id, 'titulo', a.titulo, 'texto', a.texto, 'importante', a.importante, 'imagem_url', a.imagem_url,
        'alvo', a.alvo, 'inicio', a.inicio, 'fim', a.fim, 'contagem_ate', a.contagem_ate, 'contagem_texto', a.contagem_texto,
        'pedir_ciente', a.pedir_ciente, 'mostrar_rotas', a.mostrar_rotas, 'ativo', a.ativo, 'estilo', a.estilo,
        'criado_por', a.criado_por, 'criado_em', a.criado_em,
        'cientes', (select coalesce(json_agg(json_build_object('device_id', c.device_id, 'onibus', c.onibus, 'em', c.em) order by c.em), '[]')
                    from quiosque_ciente c where c.aviso_id = a.id))
        order by a.ativo desc, a.criado_em desc), '[]') from quiosque_avisos a));
end $$;
grant execute on function public.quiosque_painel(text) to anon;

create or replace function public.quiosque_aviso_salvar(p_token text, p_aviso jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._ev_exige(p_token, true);
        v_id bigint := nullif(p_aviso->>'id', '')::bigint; v_alvo text[]; v_img text := nullif(trim(p_aviso->>'imagem_url'), '');
begin
  if coalesce(trim(p_aviso->>'titulo'), '') = '' then raise exception 'Informe o título do aviso.'; end if;
  if v_img is not null and v_img !~ '^https://[^ ]+$' then raise exception 'O link da imagem precisa começar com https://'; end if;
  select array_agg(distinct trim(x)) into v_alvo from jsonb_array_elements_text(coalesce(p_aviso->'alvo', '[]')) x where trim(x) <> '';
  if v_id is null then
    insert into quiosque_avisos (titulo, texto, importante, imagem_url, alvo, inicio, fim, contagem_ate, contagem_texto,
                                 pedir_ciente, mostrar_rotas, ativo, estilo, criado_por)
    values (left(trim(p_aviso->>'titulo'), 120), nullif(trim(p_aviso->>'texto'), ''), coalesce((p_aviso->>'importante')::boolean, false),
            v_img, v_alvo, coalesce(nullif(p_aviso->>'inicio', '')::timestamptz, now()), nullif(p_aviso->>'fim', '')::timestamptz,
            nullif(p_aviso->>'contagem_ate', '')::timestamptz, nullif(trim(p_aviso->>'contagem_texto'), ''),
            coalesce((p_aviso->>'pedir_ciente')::boolean, true), coalesce((p_aviso->>'mostrar_rotas')::boolean, false),
            coalesce((p_aviso->>'ativo')::boolean, true), coalesce(p_aviso->'estilo', '{}'), q->>'nome')
    returning id into v_id;
  else
    update quiosque_avisos set titulo = left(trim(p_aviso->>'titulo'), 120), texto = nullif(trim(p_aviso->>'texto'), ''),
      importante = coalesce((p_aviso->>'importante')::boolean, false), imagem_url = v_img, alvo = v_alvo,
      inicio = coalesce(nullif(p_aviso->>'inicio', '')::timestamptz, inicio), fim = nullif(p_aviso->>'fim', '')::timestamptz,
      contagem_ate = nullif(p_aviso->>'contagem_ate', '')::timestamptz, contagem_texto = nullif(trim(p_aviso->>'contagem_texto'), ''),
      pedir_ciente = coalesce((p_aviso->>'pedir_ciente')::boolean, true), mostrar_rotas = coalesce((p_aviso->>'mostrar_rotas')::boolean, false),
      ativo = coalesce((p_aviso->>'ativo')::boolean, true), estilo = coalesce(p_aviso->'estilo', estilo), atualizado_em = now()
    where id = v_id;
    if not found then raise exception 'Aviso não encontrado.'; end if;
  end if;
  return json_build_object('ok', true, 'id', v_id);
end $$;
grant execute on function public.quiosque_aviso_salvar(text, jsonb) to anon;

create or replace function public.quiosque_aviso_apagar(p_token text, p_id bigint)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._ev_exige(p_token, true);
begin
  delete from quiosque_avisos where id = p_id;
  return json_build_object('ok', true);
end $$;
grant execute on function public.quiosque_aviso_apagar(text, bigint) to anon;

-- p_rotas = lista completa [{sigla,nome_antigo,grupo,ordem,ativo}] (substitui a tabela); p_cfg = {nome_antigo_ate, titulo_rotas}
create or replace function public.quiosque_rotas_salvar(p_token text, p_rotas jsonb, p_cfg jsonb default null)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._ev_exige(p_token, true);
begin
  if p_rotas is not null then
    if exists (select 1 from jsonb_array_elements(p_rotas) r where coalesce(trim(r->>'sigla'), '') = '' or coalesce(trim(r->>'nome_antigo'), '') = '') then
      raise exception 'Toda rota precisa de sigla e nome antigo.';
    end if;
    delete from quiosque_rotas where sigla not in (select upper(trim(r->>'sigla')) from jsonb_array_elements(p_rotas) r);
    insert into quiosque_rotas (sigla, nome_antigo, grupo, box, ordem, ativo)
    select upper(trim(r->>'sigla')), trim(r->>'nome_antigo'), nullif(trim(r->>'grupo'), ''), nullif(trim(r->>'box'), ''),
           coalesce((r->>'ordem')::int, 0), coalesce((r->>'ativo')::boolean, true)
    from jsonb_array_elements(p_rotas) r
    on conflict (sigla) do update set nome_antigo = excluded.nome_antigo, grupo = excluded.grupo, box = excluded.box,
                                      ordem = excluded.ordem, ativo = excluded.ativo;
  end if;
  if p_cfg is not null then
    update quiosque_cfg set nome_antigo_ate = case when p_cfg ? 'nome_antigo_ate' then nullif(p_cfg->>'nome_antigo_ate', '')::date else nome_antigo_ate end,
                            titulo_rotas = coalesce(nullif(trim(p_cfg->>'titulo_rotas'), ''), titulo_rotas)
    where id = 1;
  end if;
  return json_build_object('ok', true);
end $$;
grant execute on function public.quiosque_rotas_salvar(text, jsonb, jsonb) to anon;

-- ---------------------------------------------------------------- carga inicial: R01–R41 (Excel corrigido do Mizael = nomes do TFleet)
insert into public.quiosque_rotas (sigla, nome_antigo, grupo, ordem) values
 ('R01','PROMISSÃO A - ADM','Terminal Central ADM',1),
 ('R02','FLAMBOYANT - ADM','Terminal Central ADM',2),
 ('R03','FLAMBOYANT B - ADM','Terminal Central ADM',3),
 ('R04','PROMISSÃO D - ADM','Terminal Central ADM',4),
 ('R05','JK - B - ADM','Terminal Central ADM',5),
 ('R06','CAMBOATÃ A - ADM','Terminal Central ADM',6),
 ('R07','OLGA - ADM','Terminal Central ADM',7),
 ('R08','URAIM - ADM','Terminal Central ADM',8),
 ('R09','JD BELA VISTA - ADM','Terminal Central ADM',9),
 ('R10','NAGIBÃO ADM','Terminal Central ADM',10),
 ('R11','JK - A - ADM','Terminal Central ADM',11),
 ('R12','PROMISSÃO B - ADM','Terminal Central ADM',12),
 ('R13','CAMBOATÃ B - ADM','Terminal Central ADM',13),
 ('R14','OLGA B - ADM','Terminal Central ADM',14),
 ('R15','JADERLÂNDIA - ADM','Terminal do Refeitório ADM',15),
 ('R16','OLGA C - ADM','Terminal do Refeitório ADM',16),
 ('R17','JD ATLÂNTICO B - ADM','Terminal do Refeitório ADM',17),
 ('R18','PROMISSÃO C - ADM','Terminal do Refeitório ADM',18),
 ('R19','JD ATLÂNTICO A - ADM','Terminal do Refeitório ADM',19),
 ('R20','CAMBOATÃ C - ADM','Terminal do Refeitório ADM',20),
 ('R21','APRENDIZ MINA 01','Terminal Central ADM',21),
 ('R22','APRENDIZ MINA 02','Terminal Central ADM',22),
 ('R23','SUPERUS 01','Terminal Central ADM',23),
 ('R24','SUPERUS 02','Terminal Central ADM',24),
 ('R25','CT1 - D3M MICRO','Terminal Central ADM',25),
 ('R26','CT2 - EGIS PRAD/FALNA','Terminal Central ADM',26),
 ('R27','CT3 GRSA - SODEXO','Terminal do Refeitório ADM',27),
 ('R28','CT4 - RBS','Terminal Central ADM',28),
 ('R29','CT5 - HF 01','Terminal Central ADM',29),
 ('R30','CT6 - HF 02','Terminal Central ADM',30),
 ('R31','CT7 - SODEXO INDUSTRIAL','Terminal Central ADM',31),
 ('R32','CT8 - ÔMEGA','Terminal Central ADM',32),
 ('R33','PROMISSÃO A - TURNO','Terminal Central TURNO',33),
 ('R34','JADERLÂNDIA - TURNO','Terminal Central TURNO',34),
 ('R35','JD ATLÂNTICO A - TURNO','Terminal Central TURNO',35),
 ('R36','JK - TURNO','Terminal Central TURNO',36),
 ('R37','CAMBOATÃ - MINA - TURNO','Terminal Central TURNO',37),
 ('R38','JD ATLÂNTICO MINA - TURNO','Terminal Prédio Gemin (mina)',38),
 ('R39','PROMISSÃO MINA - TURNO','Terminal Prédio Gemin (mina)',39),
 ('R40','JK MINA - TURNO','Terminal Prédio Gemin (mina)',40),
 ('R41','CAMBOATÃ - TURNO','Terminal Prédio Gemin (mina)',41)
on conflict (sigla) do nothing;

-- primeiro aviso (só cria se ainda não existir um igual)
insert into public.quiosque_avisos (titulo, texto, importante, contagem_ate, contagem_texto, pedir_ciente, mostrar_rotas, criado_por)
select 'Rotas com nome novo: use a sigla R',
       'As rotas agora têm sigla (ex.: R12). No app de apontamento aparece "R12 - (nome antigo)" até o fim de janeiro. Depois fica só a sigla. Confira sua rota na lista abaixo e decore a sigla.',
       true, timestamptz '2027-02-01 00:00-03', 'para ficar só a sigla', true, true, 'Central'
where not exists (select 1 from public.quiosque_avisos where titulo = 'Rotas com nome novo: use a sigla R');

-- baias (BOX) do Excel de rotas; R20 'A definir' e R38–R41 (Gemin, 'X') ficam sem box
update public.quiosque_rotas r set box = v.b from (values ('R01','1'),('R02','2'),('R03','3'),('R04','4'),('R05','5'),('R06','6'),('R07','7'),('R08','8'),('R09','9'),('R10','10'),('R11','11'),('R12','12'),('R13','13'),('R14','14'),('R15','1'),('R16','2'),('R17','3'),('R18','4'),('R19','5'),('R21','5'),('R22','6'),('R23','8'),('R24','9'),('R25','12'),('R26','10'),('R27','2'),('R28','11'),('R29','6'),('R30','7'),('R31','5'),('R32','12'),('R33','4'),('R34','2'),('R35','6'),('R36','5'),('R37','3')) v(s, b)
where r.sigla = v.s and r.box is null;

-- grupos por turno (pedido 16/12): ADM R01–R20, TURNO R33–R41, CONTRATADAS R21–R32 (aprendiz, Superus, CTs). Só mexe na carga antiga por terminal.
update public.quiosque_rotas set
  grupo = case when sigla between 'R01' and 'R20' then 'ADM' when sigla between 'R33' and 'R41' then 'TURNO' else 'CONTRATADAS' end,
  ordem = case when sigla between 'R01' and 'R20' then 100 when sigla between 'R33' and 'R41' then 200 else 300 end + substr(sigla, 2)::int
where grupo like 'Terminal%';

-- 18/12 (Monitor 0.9.1): quiosque_quadro devolve também 'em_viagem' (viagem aberta no apontamento: saída nas últimas 5 h sem chegada),
-- usado para manter a tela ligada em rota; quiosque_tela(token, cfg) lê/grava brilho por horário e tela ligada no device_config '*'.
-- (funções aplicadas no Supabase pelas migrations quiosque_quadro_em_viagem e quiosque_tela_cfg)
create or replace function public.quiosque_tela(p_token text, p_cfg jsonb default null)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._ev_exige(p_token, p_cfg is not null); c jsonb;
begin
  if p_cfg is not null then
    if jsonb_typeof(p_cfg->'brilho') is distinct from 'array' then raise exception 'Faixas de brilho inválidas.'; end if;
    update device_config set config = coalesce(config, '{}') || jsonb_build_object(
        'brilho_on', coalesce((p_cfg->>'brilho_on')::boolean, true),
        'brilho', p_cfg->'brilho',
        'tela_ligada_on', coalesce((p_cfg->>'tela_ligada_on')::boolean, true),
        'tela_ligada_min', greatest(1, least(120, coalesce((p_cfg->>'tela_ligada_min')::int, 10))))
    where device_id = '*';
  end if;
  select config into c from device_config where device_id = '*';
  return json_build_object('brilho_on', coalesce((c->>'brilho_on')::boolean, true),
    'brilho', coalesce(c->'brilho', '[{"de":"06:00","ate":"17:00","pct":90},{"de":"17:00","ate":"19:00","pct":60},{"de":"19:00","ate":"06:00","pct":30}]'),
    'tela_ligada_on', coalesce((c->>'tela_ligada_on')::boolean, true),
    'tela_ligada_min', coalesce((c->>'tela_ligada_min')::int, 10));
end $$;
grant execute on function public.quiosque_tela(text, jsonb) to anon;
