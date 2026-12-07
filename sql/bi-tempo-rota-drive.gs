/**
 * BI · TEMPO DE ROTA — traz de volta do Drive o GPS completo dos dias antigos (só 04:00–09:30, 1 ponto a cada 10 s)
 *
 * Cole no MESMO projeto do Apps Script do robô de Demandas (usa CHAVE e rpc_ de lá):
 *   1. script.google.com → projeto do robô de Demandas → Arquivos + → Script → nome: tempo-rota-drive → cole este arquivo.
 *   2. Salve (Ctrl+S), escolha a função importarTempoRota e clique em Executar.
 * Faz 1 dia por vez e se reagenda a cada 5 min até terminar (cerca de 20 dias ≈ 1h40). Depois se desliga sozinho.
 */
function importarTempoRota() {
  const inicio = Date.now(), props = PropertiesService.getScriptProperties();
  const feitos = JSON.parse(props.getProperty('TR_FEITOS') || '[]');
  const dias = (rpc_('bi_tr_dias_drive', { p_chave: CHAVE }) || []).filter(d => feitos.indexOf(d) < 0);
  if (!dias.length) { pararTempoRota_(); console.log('Tempo de rota: todos os dias importados.'); return; }
  agendarTempoRota_();
  const pasta = DriveApp.getFoldersByName('Monitor Frota - amostras');
  if (!pasta.hasNext()) throw new Error('Pasta "Monitor Frota - amostras" não encontrada no Drive.');
  const P = pasta.next();
  for (const dia of dias) {
    if (Date.now() - inicio > 3 * 60 * 1000) break;
    const it = P.getFilesByName('amostras-' + dia + '.csv.gz');
    if (!it.hasNext()) { feitos.push(dia); console.log(dia + ': sem arquivo no Drive'); continue; }
    const txt = Utilities.ungzip(it.next().getBlob().setContentType('application/x-gzip')).getDataAsString();
    const lin = txt.split('\n'), cab = parseLinha_(lin[0]);
    const iD = cab.indexOf('device_id'), iN = cab.indexOf('device_name'), iT = cab.indexOf('ts'), iA = cab.indexOf('lat'), iO = cab.indexOf('lon');
    // 04:00–09:30 em Belém (UTC-3) = 07:00–12:30 UTC
    const a = Date.parse(dia + 'T07:00:00Z'), b = Date.parse(dia + 'T12:30:00Z'), ult = {}, out = [];
    for (let k = 1; k < lin.length; k++) {
      if (!lin[k]) continue;
      const c = parseLinha_(lin[k]); const t = Date.parse(c[iT]);
      if (!(t >= a && t < b) || !c[iA] || !c[iO] || (+c[iA] === 0 && +c[iO] === 0)) continue;
      const s10 = Math.floor(t / 10000);
      if (ult[c[iD]] === s10) continue;           // 1 ponto a cada 10 s por celular
      ult[c[iD]] = s10;
      out.push([c[iD], c[iN], c[iT], +c[iA], +c[iO]]);
    }
    for (let k = 0; k < out.length; k += 4000) rpc_('bi_tr_receber', { p_chave: CHAVE, p_dia: dia, p_linhas: out.slice(k, k + 4000) });
    const r = rpc_('bi_tr_fechar', { p_chave: CHAVE, p_dia: dia });
    feitos.push(dia); props.setProperty('TR_FEITOS', JSON.stringify(feitos));
    console.log(dia + ': ' + out.length + ' pontos, ' + (r && r.trajetos) + ' trajetos');
  }
  props.setProperty('TR_FEITOS', JSON.stringify(feitos));
}
function parseLinha_(s) {
  const r = []; let cur = '', q = false;
  for (let i = 0; i < s.length; i++) { const ch = s[i];
    if (q) { if (ch === '"') { if (s[i + 1] === '"') { cur += '"'; i++ } else q = false } else cur += ch }
    else if (ch === '"') q = true; else if (ch === ',') { r.push(cur); cur = '' } else cur += ch }
  r.push(cur.replace(/\r$/, '')); return r;
}
function agendarTempoRota_() {
  if (!ScriptApp.getProjectTriggers().some(t => t.getHandlerFunction() === 'importarTempoRota'))
    ScriptApp.newTrigger('importarTempoRota').timeBased().everyMinutes(5).create();
}
function pararTempoRota_() {
  ScriptApp.getProjectTriggers().filter(t => t.getHandlerFunction() === 'importarTempoRota').forEach(t => ScriptApp.deleteTrigger(t));
}
