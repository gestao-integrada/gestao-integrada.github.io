-- =====================================================================================================
-- TOTENS EM MODO QUIOSQUE  (página gestao-integrada.github.io/totem/ + agente instalado pelo totem/instalar.sh)
-- Mesmo Supabase do Monitor. Tabelas fechadas (RLS sem política): só se acessa pelas funções abaixo.
--  - totem_enviar  : o agente do totem manda hardware + eventos a cada 1 min e recebe config/comando (anon).
--  - totem_painel  : a página lê (login da Central/BI, mesmo _bi_exige do mapa).
--  - totem_acao    : comandos e ajustes pela página (precisa permissão de editar no BI).
-- Rodar DEPOIS de sql/bi.sql. Pode rodar de novo sem problema.
-- =====================================================================================================

create table if not exists public.totens (
  id          text primary key,                 -- totem-<machine-id>, gerado na instalação
  nome        text,
  chave       text not null,                    -- segredo do totem (gerado na instalação; trava o ID)
  criado_em   timestamptz not null default now(),
  visto_em    timestamptz,
  ultimo      jsonb,                            -- última leitura de hardware
  cfg         jsonb not null default '{}',      -- url, pin_sha256, hosts_extra, intervalo_s, volta_login_min
  cmd         jsonb,                            -- comando pendente {id, acao, por, em}
  cmd_ultimo  jsonb                             -- último comando executado
);
create table if not exists public.totem_amostras (
  id       bigserial primary key,
  totem_id text not null references public.totens(id) on delete cascade,
  ts       timestamptz not null default now(),
  dados    jsonb not null
);
create index if not exists totem_amostras_ts on public.totem_amostras (totem_id, ts desc);
create table if not exists public.totem_eventos (
  id       bigserial primary key,
  totem_id text not null references public.totens(id) on delete cascade,
  ts       timestamptz not null default now(),
  tipo     text not null,       -- pagina, bloqueado, pin_errado, saida_quiosque, volta_quiosque, comando, agente_iniciou, painel…
  url      text,
  detalhe  text
);
create index if not exists totem_eventos_ts on public.totem_eventos (totem_id, ts desc);

alter table public.totens enable row level security;
alter table public.totem_amostras enable row level security;
alter table public.totem_eventos enable row level security;
revoke all on public.totens, public.totem_amostras, public.totem_eventos from anon, authenticated;

-- ---------------------------------------------------------------- agente do totem -> Supabase
create or replace function public.totem_enviar(p_id text, p_chave text, p_nome text, p_dados jsonb,
                                               p_eventos jsonb default '[]', p_cmd_feito text default null)
returns json language plpgsql security definer set search_path = public as $$
declare t totens;
begin
  if coalesce(p_id, '') !~ '^[A-Za-z0-9_-]{3,60}$' or coalesce(length(p_chave), 0) < 16 then
    raise exception 'totem inválido';
  end if;
  select * into t from totens where id = p_id;
  if t.id is null then
    insert into totens (id, nome, chave) values (p_id, left(p_nome, 80), p_chave) returning * into t;
  elsif t.chave <> p_chave then
    raise exception 'chave do totem não confere';
  end if;

  update totens set visto_em = now(), ultimo = p_dados, nome = coalesce(nome, left(p_nome, 80))
  where id = p_id;
  insert into totem_amostras (totem_id, dados) values (p_id, p_dados #- '{acesso,senha}');

  insert into totem_eventos (totem_id, ts, tipo, url, detalhe)
  select p_id, coalesce((e->>'ts')::timestamptz, now()), left(e->>'tipo', 40), left(e->>'url', 1000), left(e->>'detalhe', 1000)
  from jsonb_array_elements(case when jsonb_typeof(p_eventos) = 'array' then p_eventos else '[]' end) with ordinality x(e, n)
  where n <= 500 and e->>'tipo' is not null;

  if p_cmd_feito is not null and t.cmd->>'id' = p_cmd_feito then
    update totens set cmd_ultimo = t.cmd || jsonb_build_object('feito_em', now()), cmd = null where id = p_id;
    t.cmd := null;
  end if;

  if random() < 0.01 then   -- limpeza de vez em quando: hardware 7 dias, eventos 90 dias
    delete from totem_amostras where ts < now() - interval '7 days';
    delete from totem_eventos where ts < now() - interval '90 days';
  end if;

  return json_build_object('cfg', t.cfg, 'cmd', t.cmd);
end $$;
grant execute on function public.totem_enviar(text, text, text, jsonb, jsonb, text) to anon;

-- ---------------------------------------------------------------- página: lista dos totens + log
create or replace function public.totem_painel(p_token text, p_totem text default null, p_horas int default 24)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token);
begin
  return json_build_object(
    'agora', now(),
    'edita', (q->>'edita')::boolean,
    'totens', (select coalesce(json_agg(json_build_object(
        'id', id, 'nome', nome, 'visto_em', visto_em,
        'ultimo', case when (q->>'edita')::boolean then ultimo else ultimo #- '{acesso,senha}' end,   -- senha do acesso remoto só p/ quem edita
        'cfg', cfg - 'pin_sha256', 'tem_senha_propria', cfg ? 'pin_sha256',
        'cmd', cmd, 'cmd_ultimo', cmd_ultimo) order by nome), '[]') from totens),
    'eventos', (select coalesce(json_agg(e order by e.ts desc), '[]') from (
        select ev.totem_id, ev.ts, ev.tipo, ev.url, ev.detalhe from totem_eventos ev
        where (p_totem is null or ev.totem_id = p_totem)
          and ev.ts > now() - make_interval(hours => least(greatest(coalesce(p_horas, 24), 1), 720))
        order by ev.ts desc limit 1000) e),
    'serie', (select coalesce(json_agg(s order by s.ts), '[]') from (
        select a.ts, a.dados->'cpu_pct' as cpu, a.dados->'temp_c' as temp,
               round(100.0 * (a.dados->>'ram_usada_mb')::numeric / nullif((a.dados->>'ram_total_mb')::numeric, 0)) as ram
        from totem_amostras a
        where p_totem is not null and a.totem_id = p_totem
          and a.ts > now() - make_interval(hours => least(greatest(coalesce(p_horas, 24), 1), 168))
        order by a.ts) s)
  );
end $$;
grant execute on function public.totem_painel(text, text, int) to anon;

-- ---------------------------------------------------------------- página: comandos e ajustes
-- p_acao: recarregar | voltar_quiosque | sair_quiosque | reiniciar | atualizar | teste_impressao | teste_van | remoto_ligar | remoto_desligar | papel | rolo | papel_alerta | cancelar | url | senha | nome | hosts | teclado
create or replace function public.totem_acao(p_token text, p_totem text, p_acao text, p_valor text default null)
returns json language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_exige(p_token, true); quem text := coalesce(q->>'nome', 'Central'); txt text;
begin
  if not exists (select 1 from totens where id = p_totem) then raise exception 'Totem não encontrado.'; end if;
  if p_acao in ('recarregar', 'voltar_quiosque', 'sair_quiosque', 'reiniciar', 'atualizar', 'teste_impressao', 'teste_van', 'remoto_ligar', 'remoto_desligar') then
    update totens set cmd = jsonb_build_object('id', md5(random()::text || clock_timestamp()::text),
                                               'acao', p_acao, 'por', quem, 'em', now())
    where id = p_totem;
    txt := 'pediu ' || p_acao;
  elsif p_acao = 'cancelar' then
    update totens set cmd = null where id = p_totem;
    txt := 'cancelou o comando pendente';
  elsif p_acao = 'url' then
    if coalesce(p_valor, '') !~ '^https?://[^ ]+$' then raise exception 'Link inválido (precisa começar com http:// ou https://).'; end if;
    update totens set cfg = cfg || jsonb_build_object('url', p_valor) where id = p_totem;
    txt := 'trocou o link para ' || p_valor;
  elsif p_acao = 'senha' then   -- a página manda o sha256 da senha nova, nunca a senha
    if coalesce(p_valor, '') !~ '^[0-9a-f]{64}$' then raise exception 'Senha inválida.'; end if;
    update totens set cfg = cfg || jsonb_build_object('pin_sha256', p_valor) where id = p_totem;
    txt := 'trocou a senha de saída';
  elsif p_acao = 'teclado' then   -- teclado na tela: on/off
    update totens set cfg = cfg || jsonb_build_object('teclado', p_valor = 'on') where id = p_totem;
    txt := 'teclado na tela ' || case when p_valor = 'on' then 'ligado' else 'desligado' end;
  elsif p_acao = 'papel' then   -- "troquei o papel": guarda o contador de impressões atual como ponto zero do rolo
    update totens set cfg = cfg || jsonb_build_object('papel_base', coalesce((ultimo->'impressora'->>'impressoes_total')::int, 0),
                                                      'papel_trocado_em', now())
    where id = p_totem;
    txt := 'registrou troca do rolo de papel';
  elsif p_acao = 'rolo' then    -- quantas etiquetas cabem num rolo (para estimar quando acaba)
    if coalesce(p_valor, '') !~ '^[0-9]{1,6}$' then raise exception 'Informe só o número de etiquetas por rolo.'; end if;
    update totens set cfg = cfg || jsonb_build_object('etiquetas_por_rolo', p_valor::int) where id = p_totem;
    txt := 'etiquetas por rolo: ' || p_valor;
  elsif p_acao = 'papel_alerta' then   -- avisar (Central de eventos) quando faltarem N etiquetas no rolo
    if coalesce(p_valor, '') !~ '^[0-9]{1,5}$' then raise exception 'Informe só o número de etiquetas.'; end if;
    update totens set cfg = cfg || jsonb_build_object('papel_alerta', p_valor::int) where id = p_totem;
    txt := 'aviso de papel com ' || p_valor || ' etiquetas';
  elsif p_acao = 'nome' then
    update totens set nome = left(nullif(trim(p_valor), ''), 80) where id = p_totem;
    txt := 'renomeou para ' || coalesce(p_valor, '');
  elsif p_acao = 'hosts' then
    update totens set cfg = cfg || jsonb_build_object('hosts_extra',
        coalesce((select jsonb_agg(trim(h)) from unnest(string_to_array(coalesce(p_valor, ''), ',')) h where trim(h) <> ''), '[]'))
    where id = p_totem;
    txt := 'sites liberados: ' || coalesce(p_valor, '');
  else
    raise exception 'Ação desconhecida: %', p_acao;
  end if;
  insert into totem_eventos (totem_id, tipo, detalhe) values (p_totem, 'painel', quem || ' ' || txt);
  return json_build_object('ok', true);
end $$;
grant execute on function public.totem_acao(text, text, text, text) to anon;

-- ---------------------------------------------------------------- vouchers impressos (contagem da van 24 h por data + destino + horário)
-- A van leva 18; do 19º em diante o totem imprime "VOUCHER EXTRA, válido só para ônibus". Conta todos os totens.
create table if not exists public.totem_vouchers (
  codigo    text primary key,          -- código do voucher da TFleet (reimpressão não conta de novo)
  totem_id  text references public.totens(id) on delete set null,
  data      date,
  destino   text,
  horario   text,
  empresa   text,
  ts        timestamptz not null default now()
);
create index if not exists totem_vouchers_viagem on public.totem_vouchers (data, destino, horario, ts);
alter table public.totem_vouchers enable row level security;
revoke all on public.totem_vouchers from anon, authenticated;

create or replace function public.totem_voucher(p_id text, p_chave text, p_codigo text, p_data text, p_destino text,
                                                p_horario text, p_empresa text default null)
returns json language plpgsql security definer set search_path = public as $$
declare n int; d date;
begin
  if not exists (select 1 from totens where id = p_id and chave = p_chave) then raise exception 'totem inválido'; end if;
  if coalesce(p_codigo, '') = '' then raise exception 'voucher sem código'; end if;
  begin d := p_data::date; exception when others then d := null; end;
  insert into totem_vouchers (codigo, totem_id, data, destino, horario, empresa)
  values (left(p_codigo, 60), p_id, d, left(p_destino, 120), left(p_horario, 40), left(p_empresa, 120))
  on conflict (codigo) do nothing;
  -- posição deste voucher na viagem (1º, 2º, … pela ordem de emissão)
  select count(*) into n from totem_vouchers v
  where v.data is not distinct from d and v.destino is not distinct from left(p_destino, 120)
    and v.horario is not distinct from left(p_horario, 40)
    and v.ts <= (select ts from totem_vouchers where codigo = left(p_codigo, 60));
  return json_build_object('n', n);
end $$;
grant execute on function public.totem_voucher(text, text, text, text, text, text, text) to anon;
