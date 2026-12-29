/**
 * TELEMETRIA TELTONIKA → GOOGLE DRIVE (complemento do robô do quadro de Demandas)
 *
 * Fica NO MESMO projeto do Apps Script do robô de Demandas (usa a CHAVE e a função rpc_ de lá),
 * igual ao arquivo-amostras:
 *   1. script.google.com → projeto do robô de Demandas → + → Script → nome: telemetria-drive → cole este arquivo.
 *   2. Salve, escolha a função instalarTelemetria e clique em Executar.
 *
 * O que faz (a cada 10 minutos): pega no Supabase cada HORA completa de registros do rastreador que ainda
 * não foi para o Drive, monta um CSV (1 linha por registro, coluna io = todos os dados em JSON),
 * compacta (.csv.gz) e salva na pasta "Telemetria Teltonika". Só depois de salvo marca a hora como arquivada;
 * a limpeza do banco (de hora em hora) só apaga registros já marcados.
 * Registros que chegarem atrasados para uma hora já arquivada viram um arquivo "-parte2", "-parte3"...
 */

function arquivarTelemetria() {
  const inicio = Date.now();
  const p = rpc_('tlt_arq_pendentes', { p_chave: CHAVE });
  if (!p || !p.horas || !p.horas.length) return;
  const pasta = pastaArquivo_(p.pasta || 'Telemetria Teltonika');
  for (const h of p.horas) {
    if (Date.now() - inicio > 4 * 60 * 1000) break;
    const linhas = [];
    let depoisId = 0, cab = null;
    while (true) {
      const r = rpc_('tlt_arq_pagina', { p_chave: CHAVE, p_hora: h.hora, p_desde: h.desde, p_corte: p.corte,
                                         p_depois_id: depoisId, p_limite: 3000 });
      const lote = (r && r.linhas) || [];
      if (!lote.length) break;
      if (!cab) cab = Object.keys(lote[0]);
      lote.forEach(o => linhas.push(cab.map(k => csv_(o[k])).join(',')));
      depoisId = r.ultimo_id;
      if (lote.length < 3000) break;
      if (Date.now() - inicio > 5 * 60 * 1000) throw new Error('Tempo esgotado na hora ' + h.hora + '; tenta de novo na próxima rodada.');
    }
    if (!linhas.length) continue;
    const texto = cab.join(',') + '\n' + linhas.join('\n') + '\n';
    const nome = 'telemetria-' + Utilities.formatDate(new Date(h.hora), 'America/Belem', "yyyy-MM-dd-HH'h'") +
                 (h.parte > 1 ? '-parte' + h.parte : '') + '.csv';
    const gz = Utilities.gzip(Utilities.newBlob(texto, 'text/csv', nome), nome + '.gz');
    apagarIguais_(pasta, nome + '.gz');
    const arq = pasta.createFile(gz);
    rpc_('tlt_arq_marcar', { p_chave: CHAVE, p_hora: h.hora, p_parte: h.parte, p_corte: p.corte, p_linhas: linhas.length,
                             p_bytes: arq.getSize(), p_arquivo_id: arq.getId(), p_link: arq.getUrl() });
    console.log('Telemetria ' + nome + ': ' + linhas.length + ' registros, ' + Math.round(arq.getSize() / 1024) + ' KB');
  }
}

/** Embarques com mais de 60 dias: 1 arquivo por dia na pasta "Monitor Frota - embarques"; o banco só apaga
 *  o dia depois que o arquivo salvo tem a mesma quantidade de linhas. */
function arquivarEmbarques() {
  const inicio = Date.now();
  const p = rpc_('emb_arq_pendentes', { p_chave: CHAVE });
  if (!p || !p.dias || !p.dias.length) return;
  const pasta = pastaArquivo_(p.pasta || 'Monitor Frota - embarques');
  for (const dia of p.dias) {
    if (Date.now() - inicio > 4 * 60 * 1000) break;
    const linhas = [];
    let depois = '', cab = null;
    while (true) {
      const r = rpc_('emb_arq_pagina', { p_chave: CHAVE, p_dia: dia, p_depois: depois, p_limite: 3000 });
      const lote = (r && r.linhas) || [];
      if (!lote.length) break;
      if (!cab) cab = Object.keys(lote[0]);
      lote.forEach(o => linhas.push(cab.map(k => csv_(o[k])).join(',')));
      depois = r.ultimo;
      if (lote.length < 3000) break;
    }
    if (!linhas.length) continue;
    const nome = 'embarques-' + dia + '.csv';
    const gz = Utilities.gzip(Utilities.newBlob(cab.join(',') + '\n' + linhas.join('\n') + '\n', 'text/csv', nome), nome + '.gz');
    apagarIguais_(pasta, nome + '.gz');
    const arq = pasta.createFile(gz);
    rpc_('emb_arq_marcar', { p_chave: CHAVE, p_dia: dia, p_linhas: linhas.length, p_bytes: arq.getSize(),
                             p_arquivo_id: arq.getId(), p_link: arq.getUrl() });
    console.log('Embarques ' + dia + ': ' + linhas.length + ' linhas');
  }
}

/** Execute UMA vez: cria o disparo a cada 10 minutos e já arquiva o que der. */
function instalarTelemetria() {
  ScriptApp.getProjectTriggers()
    .filter(t => ['arquivarTelemetria', 'arquivarEmbarques'].includes(t.getHandlerFunction()))
    .forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('arquivarTelemetria').timeBased().everyMinutes(10).create();
  ScriptApp.newTrigger('arquivarEmbarques').timeBased().everyHours(6).create();
  arquivarTelemetria();
  arquivarEmbarques();
  console.log('Arquivo da telemetria instalado.');
}
