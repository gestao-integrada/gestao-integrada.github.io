-- =====================================================================================================
-- EVENTOS DO TOTEM na Central de eventos (gestao-integrada.github.io/eventos/)
-- 3 tipos novos em "Quem recebe o quê" (e-mail e/ou WhatsApp, por pessoa):
--   totem_papel   : papel acabando (pelo "Avisar quando faltarem N etiquetas" da página do totem), impressora parada/sem papel,
--                   etiqueta que não saiu 2 vezes
--   totem_saude   : proteção automática do totem (pausa por temperatura alta, limpeza por memória/CPU alta)
--   totem_conexao : totem sem contato há mais de 10 min; voucher provisório recusado ou com número diferente na TFleet
-- Usa o mesmo mecanismo dos avisos "de fora" (roteador, fora de rota, aberturas): 1 aviso por item e pessoa, link para a página dos totens.
-- Rodar inteiro no Supabase → SQL Editor → Run, DEPOIS de eventos.sql, eventos-fase2.sql e totem.sql. Pode rodar de novo.
-- =====================================================================================================

alter table public.ev_config add column if not exists link_totem text not null default 'https://gestao-integrada.github.io/totem/';

insert into public.ev_tipos (codigo, nome, descricao, origem, ativo, pede_justificativa, exige_evidencia, prazo_horas, envio, hora_envio, motivos, opcoes, ordem) values
  ('totem_papel', 'Totem: papel e impressora', 'Rolo de papel do totem acabando (limite definido na página do totem), impressora parada ou sem papel, etiqueta que não saiu 2 vezes.',
   'externo', true, false, false, 24, 'na_hora', 8, '{}', '{}'::jsonb, 60),
  ('totem_saude', 'Totem: temperatura, memória e CPU', 'O totem se protege sozinho: entra em pausa se esquentar demais e limpa/reinicia o navegador se a memória ou a CPU ficarem presas no alto. Avisa cada vez que isso acontece.',
   'externo', true, false, false, 24, 'na_hora', 8, '{}', '{}'::jsonb, 61),
  ('totem_conexao', 'Totem: sem contato e vouchers provisórios', 'Totem sem contato com a Central há mais de 10 min (desligado, travado ou sem internet) e voucher provisório recusado ou com número diferente na TFleet.',
   'externo', true, false, false, 24, 'na_hora', 8, '{}', '{}'::jsonb, 62)
on conflict (codigo) do nothing;

create or replace function public._ev_externos_itens() returns table (tipo text, item text, empresa text, linha text, link text, ts timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare cfg ev_config; desde timestamptz;
begin
  select * into cfg from ev_config where id = 1;
  desde := now() - make_interval(hours => greatest(cfg.horas_externos, 1));
  if to_regclass('public.roteador_tratativas') is not null and to_regclass('public.events') is not null then
    return query execute $q$
      select 'roteador'::text, t.event_id::text,
             public._ev_emp_frota(coalesce(to_jsonb(t)->>'carro', nullif(e.device_name, ''), e.device_id)),
             to_char(e.ts at time zone 'America/Belem', 'DD/MM HH24:MI') || ' · carro ' ||
               coalesce(to_jsonb(t)->>'carro', nullif(e.device_name, ''), e.device_id) || ' usou o roteador' ||
               coalesce(' (' || round(nullif(e.detail->>'mb_usados', '')::numeric, 1) || ' MB)', '') ||
               coalesce(' · possível motorista: ' || nullif(to_jsonb(t)->>'motorista_sugerido', ''), ''),
             $1 || '?t=' || t.token, t.criado_em
      from roteador_tratativas t join events e on e.id = t.event_id
      where t.criado_em >= $2 and t.tratado_em is null $q$ using cfg.link_roteador, desde;
  end if;
  if to_regclass('public.consultas') is not null then
    return query execute $q$
      select 'fora_rota'::text, c.id::text, null::text,
             coalesce(c.nome, c.matricula, 'Passageiro') || ' usou ' || coalesce(c.linha_usada, '?') ||
               ' (cadastro: ' || coalesce(c.linha_cadastro, 'sem linha') || ') em ' || coalesce(c.dias, 0) || ' dia(s)' ||
               coalesce(' · gestor: ' || nullif(c.enviado_para, ''), ''),
             $1 || '?t=' || c.token, c.criado_em
      from consultas c
      where c.criado_em >= $2 and c.respondido_em is null $q$ using cfg.link_resposta, desde;
  end if;
  if to_regclass('public.abt_casos') is not null then
    return query execute $q$
      select 'abertura'::text, a.viagem_id || '|' || a.regra,
             coalesce(public._ev_emp((select to_jsonb(v)->>'empresa' from viagens v where v.id = a.viagem_id)), public._ev_emp_frota(a.frota)),
             to_char(a.data_local, 'DD/MM') || ' ' || coalesce(to_char(a.hora, 'HH24:MI'), '') || ' · carro ' || coalesce(a.frota, '?') ||
               ' · ' || coalesce(a.linha, '') || ' ' || coalesce(a.tipo, '') || ' · ' || coalesce(a.problema, a.regra),
             $1, a.detectado_em
      from abt_casos a
      where a.detectado_em >= $2 and a.situacao = 'aberto' $q$ using cfg.link_aberturas, desde;
  end if;
  if to_regclass('public.totens') is not null then
    -- avisos que o próprio totem registrou (proteção automática, voucher provisório recusado/divergente, impressora falhou)
    return query
      select case when ev.tipo = 'protecao' then 'totem_saude'
                  when ev.tipo = 'impressora' then 'totem_papel'
                  else 'totem_conexao' end,
             'ev' || ev.id, null::text,
             to_char(ev.ts at time zone 'America/Belem', 'DD/MM HH24:MI') || ' · ' || coalesce(t.nome, t.id) || ' · ' || coalesce(ev.detalhe, ev.tipo),
             cfg.link_totem, ev.ts
      from totem_eventos ev join totens t on t.id = ev.totem_id
      where ev.ts >= desde
        and (ev.tipo in ('protecao', 'voucher_offline_recusado', 'voucher_offline_divergente')
             or (ev.tipo = 'impressora' and ev.detalhe like 'FALHA%'));
    -- papel acabando (1 aviso por rolo)
    return query
      select 'totem_papel'::text, t.id || '|papel|' || coalesce(t.cfg->>'papel_trocado_em', '0'), null::text,
             coalesce(t.nome, t.id) || ' · papel acabando: faltam ' || r.resta || ' etiquetas (aviso com ' ||
               coalesce((t.cfg->>'papel_alerta')::int, 50) || '). Troque o rolo e aperte "Troquei o rolo agora".',
             cfg.link_totem, now()
      from totens t
      cross join lateral (select greatest(0, (t.cfg->>'etiquetas_por_rolo')::int
                 - (coalesce((t.ultimo->'impressora'->>'impressoes_total')::int, 0) - coalesce((t.cfg->>'papel_base')::int, 0))) as resta) r
      where (t.cfg->>'etiquetas_por_rolo') ~ '^[0-9]+$' and r.resta <= coalesce((t.cfg->>'papel_alerta')::int, 50)
        and t.visto_em > now() - interval '1 day';
    -- impressora parada / sem papel informado pelo CUPS (1 aviso por dia e situação)
    return query
      select 'totem_papel'::text, t.id || '|imp|' || f.est || '|' || _ev_hoje(), null::text,
             coalesce(t.nome, t.id) || ' · impressora com problema: ' || f.est, cfg.link_totem, now()
      from totens t
      cross join lateral (select coalesce(x->>'estado', '') || coalesce(' ' || nullif(nullif(x->>'alertas', ''), 'none'), '') as est
                          from jsonb_array_elements(coalesce(t.ultimo->'impressora'->'filas', '[]')) x
                          where x->>'nome' = t.ultimo->'impressora'->>'padrao') f
      where t.visto_em > now() - interval '10 minutes'
        and (f.est like 'parada%' or f.est ~ 'media-empty|media-needed|offline|door-open|cover-open');
    -- totem sem contato com a Central (desligado, travado ou sem rede) há mais de 10 min (1 aviso por queda)
    return query
      select 'totem_conexao'::text, t.id || '|off|' || t.visto_em, null::text,
             coalesce(t.nome, t.id) || ' · SEM CONTATO desde ' || to_char(t.visto_em at time zone 'America/Belem', 'DD/MM HH24:MI') ||
               ' (desligado, travado ou sem internet)', cfg.link_totem, t.visto_em
      from totens t
      where t.visto_em < now() - interval '10 minutes' and t.visto_em > now() - interval '3 days';
  end if;
end $$;
revoke execute on function public._ev_externos_itens() from public, anon, authenticated;

create or replace function public._ev_montar_externos(p_forcar boolean default false) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare t ev_tipos; i record; c text; dest text; n int := 0; eid bigint; tk text; cfg ev_config;
  hoje date := _ev_hoje(); hora int := extract(hour from now() at time zone 'America/Belem');
  itens jsonb; qtd int; lista text; lk text; pag text;
begin
  select * into cfg from ev_config where id = 1;
  create temp table if not exists _ev_x (tipo text, item text, empresa text, linha text, link text, ts timestamptz) on commit drop;
  truncate _ev_x;
  insert into _ev_x select * from _ev_externos_itens();
  for t in select * from ev_tipos where origem = 'externo' and ativo loop
    if not p_forcar and t.envio = 'diario' and (hora < t.hora_envio or t.ultimo_envio = hoje) then continue; end if;
    pag := case when t.codigo = 'roteador' then cfg.link_roteador when t.codigo = 'fora_rota' then cfg.link_resposta
                when t.codigo like 'totem%' then cfg.link_totem else cfg.link_aberturas end;
    for i in select p.*, s.email as q_email, s.whatsapp as q_whats, s.empresas
               from ev_inscricoes s join ev_pessoas p on p.id = s.pessoa_id
              where s.tipo = t.codigo and p.ativo and (s.email or s.whatsapp) loop
      foreach c in array array['email', 'whatsapp'] loop
        if c = 'email' and not (i.q_email and coalesce(trim(i.email), '') like '%@%') then continue; end if;
        if c = 'whatsapp' and not (i.q_whats and _ev_fone(i.whatsapp) is not null) then continue; end if;
        dest := case when c = 'email' then lower(trim(i.email)) else _ev_fone(i.whatsapp) end;
        select jsonb_agg(jsonb_build_object('item', x.item, 'linha', x.linha, 'link', x.link) order by x.ts), count(*)
          into itens, qtd
          from _ev_x x
         where x.tipo = t.codigo
           and (cardinality(i.empresas) = 0 or x.empresa = any (i.empresas))
           and not exists (select 1 from ev_externo_enviados z where z.tipo = x.tipo and z.item = x.item and z.pessoa_id = i.id and z.canal = c);
        if coalesce(qtd, 0) = 0 then continue; end if;
        select string_agg('• ' || (e->>'linha') ||
                 case when t.codigo <> 'abertura' and t.codigo not like 'totem%' then chr(10) || '  ' || (e->>'link') else '' end, chr(10))
          into lista from (select e from jsonb_array_elements(itens) e limit 15) z;
        if qtd > 15 then lista := lista || chr(10) || '… e mais ' || (qtd - 15) || '.'; end if;
        lk := case when qtd = 1 then itens->0->>'link' else pag end;
        tk := 'tfe_' || encode(gen_random_bytes(18), 'hex');
        insert into ev_envios (tipo, pessoa_id, nome, canal, destino, token, assunto, texto, expira_em, link)
        values (t.codigo, i.id, i.nome, c, dest, tk,
                case when t.codigo like 'totem%' then t.nome || ': ' || qtd || ' aviso(s)' else t.nome || ': ' || qtd || ' novo(s)' end,
                'Olá, ' || split_part(i.nome, ' ', 1) || '.' || chr(10) || chr(10) ||
                case when t.codigo like 'totem%' then qtd || ' aviso(s) de ' || lower(t.nome) || ':' else qtd || ' registro(s) de ' || lower(t.nome) || ' sem tratativa:' end || chr(10) || chr(10) || lista ||
                case t.codigo when 'roteador' then chr(10) || chr(10) || 'Registre a tratativa pelo link de cada uso.'
                              when 'fora_rota' then chr(10) || chr(10) || 'O gestor da pessoa responde pelo link (esta é uma cópia).'
                              when 'totem_papel' then chr(10) || chr(10) || 'Detalhes no painel dos totens.'
                              when 'totem_saude' then chr(10) || chr(10) || 'O totem se protege sozinho; acompanhe no painel dos totens.'
                              when 'totem_conexao' then chr(10) || chr(10) || 'Detalhes no painel dos totens.'
                              else chr(10) || chr(10) || 'Os casos estão no painel Aberturas erradas.' end,
                now() + make_interval(days => cfg.dias_link), lk)
        returning id into eid;
        insert into ev_externo_enviados (tipo, item, pessoa_id, canal, envio_id)
        select t.codigo, e->>'item', i.id, c, eid from jsonb_array_elements(itens) e
        on conflict do nothing;
        n := n + 1;
      end loop;
    end loop;
    if t.envio = 'diario' then update ev_tipos set ultimo_envio = hoje where codigo = t.codigo; end if;
  end loop;
  return n;
end $$;
revoke execute on function public._ev_montar_externos(boolean) from public, anon, authenticated;

create or replace function public.ev_emails_pendentes(p_chave text) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from sol_config where id = 1 and chave_robo = p_chave) then raise exception 'Chave do robô inválida.'; end if;
  return json_build_object('link', (select link from ev_config where id = 1),
    'envios', coalesce((select json_agg(json_build_object('id', v.id, 'para', v.destino, 'assunto', v.assunto, 'texto', v.texto,
                 'link', coalesce(v.link, (select link from ev_config where id = 1) || '?t=' || v.token),
                 'botao', case v.tipo when 'roteador' then 'Registrar a tratativa' when 'fora_rota' then 'Ver a consulta'
                                      when 'abertura' then 'Abrir Aberturas erradas'
                                      when 'totem_papel' then 'Abrir o painel dos totens' when 'totem_saude' then 'Abrir o painel dos totens'
                                      when 'totem_conexao' then 'Abrir o painel dos totens' else 'Justificar e anexar evidência' end) order by v.id)
      from (select * from ev_envios where canal = 'email' and enviado_em is null and tentativas < 5 and expira_em > now()
            order by id limit 20) v), '[]'::json));
end $$;

grant execute on function public.ev_emails_pendentes(text) to anon, authenticated;
