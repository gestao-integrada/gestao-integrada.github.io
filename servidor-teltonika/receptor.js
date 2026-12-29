// Receptor Teltonika (FMC150 e família FMB/FMC) — TCP Codec 8 e Codec 8 Extended → Supabase (RPC tlt_ingest)
// Sem dependências: Node 18+.  Uso:  node receptor.js   (configuração pelas variáveis abaixo ou arquivo .env)
//
// Protocolo (wiki Teltonika "Codec"):
//  1) equipamento conecta e manda [2 bytes tamanho][IMEI em ASCII]  → respondemos 0x01 (aceito)
//  2) manda pacotes AVL: [00 00 00 00][4 bytes tamanho][codec][N][registros…][N][CRC-16/IBM 4 bytes]
//     → respondemos [4 bytes = N] SÓ DEPOIS de gravar no banco. Se o banco falhar, não respondemos:
//       o equipamento guarda na memória dele e manda de novo (não perde dado).
'use strict';
const net = require('net');
const dgram = require('dgram');
const fs = require('fs');
const path = require('path');

// ---------- configuração ----------
(function lerEnv() {               // lê .env do lado do script, se existir (formato CHAVE=valor)
  const f = path.join(__dirname, '.env');
  if (!fs.existsSync(f)) return;
  for (const l of fs.readFileSync(f, 'utf8').split(/\r?\n/)) {
    const m = l.match(/^\s*([A-Z_]+)\s*=\s*(.*)\s*$/);
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
  }
})();
const PORTA = +(process.env.PORTA || 5027);
const SB_URL = process.env.SUPABASE_URL || 'https://orhuxmsrdnugpogvtnbg.supabase.co';
const SB_KEY = process.env.SUPABASE_KEY || 'sb_publishable_Hu4Ns0jDTesWzDmVseAl_Q_ubCJa5wL';
const SEGREDO = process.env.INGEST_SECRET || '';
const GUARDAR_BRUTO = process.env.GUARDAR_BRUTO !== '0';
const SEM_BANCO = process.env.SEM_BANCO === '1';   // teste local: só decodifica e mostra na tela
if (!SEGREDO && !SEM_BANCO) { console.error('Falta INGEST_SECRET no .env'); process.exit(1); }

const log = (...a) => console.log(new Date().toISOString(), ...a);

// ---------- CRC-16/IBM (poly 0xA001), usado pela Teltonika ----------
function crc16(buf) {
  let crc = 0;
  for (const b of buf) { crc ^= b; for (let i = 0; i < 8; i++) crc = (crc & 1) ? (crc >>> 1) ^ 0xA001 : crc >>> 1; }
  return crc & 0xFFFF;
}

// ---------- decodificação ----------
function lerValor(buf, o, tam) {
  if (tam === 1) return buf.readUInt8(o);
  if (tam === 2) return buf.readUInt16BE(o);
  if (tam === 4) return buf.readUInt32BE(o);
  return '0x' + buf.subarray(o, o + tam).toString('hex');      // 8 bytes e variáveis: texto hex (página converte)
}

function decodificarAVL(dados) {   // dados = do byte codec até o 2º N (sem CRC)
  const codec = dados[0];
  if (codec !== 0x08 && codec !== 0x8E) throw new Error('codec não suportado 0x' + codec.toString(16));
  const ext = codec === 0x8E;
  const n = dados[1];
  let o = 2;
  const regs = [];
  for (let i = 0; i < n; i++) {
    const r = {};
    r.ts = Number(dados.readBigUInt64BE(o)); o += 8;
    r.prio = dados[o]; o += 1;
    r.lon = dados.readInt32BE(o) / 1e7; o += 4;
    r.lat = dados.readInt32BE(o) / 1e7; o += 4;
    r.alt = dados.readInt16BE(o); o += 2;
    r.ang = dados.readUInt16BE(o); o += 2;
    r.sats = dados[o]; o += 1;
    r.vel = dados.readUInt16BE(o); o += 2;
    const L = ext ? 2 : 1;                                  // tamanho dos contadores/IDs
    const rd = () => { const v = L === 2 ? dados.readUInt16BE(o) : dados[o]; o += L; return v; };
    r.ev = rd();
    rd();                                                   // total de IOs (conferência)
    r.io = {};
    for (const tam of [1, 2, 4, 8]) {
      const q = rd();
      for (let k = 0; k < q; k++) { const id = rd(); r.io[id] = lerValor(dados, o, tam); o += tam; }
    }
    if (ext) {                                              // NX: IOs de tamanho variável (VIN, DTC, etc.)
      const q = dados.readUInt16BE(o); o += 2;
      for (let k = 0; k < q; k++) {
        const id = dados.readUInt16BE(o); o += 2;
        const tam = dados.readUInt16BE(o); o += 2;
        r.io[id] = (tam === 1 || tam === 2 || tam === 4) ? lerValor(dados, o, tam) : '0x' + dados.subarray(o, o + tam).toString('hex');
        o += tam;
      }
    }
    regs.push(r);
  }
  if (dados[o] !== n) throw new Error('quantidade final diferente (' + dados[o] + ' x ' + n + ')');
  return { codec: ext ? '8E' : '8', regs };
}

// ---------- banco ----------
async function gravar(imei, ip, codec, bruto, regs) {
  if (SEM_BANCO) { console.log(JSON.stringify(regs, null, 1)); return regs.length; }
  const r = await fetch(SB_URL + '/rest/v1/rpc/tlt_ingest', {
    method: 'POST',
    headers: { apikey: SB_KEY, Authorization: 'Bearer ' + SB_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_secret: SEGREDO, p_imei: imei, p_ip: ip, p_codec: codec,
                           p_raw: GUARDAR_BRUTO ? bruto : null, p_records: regs }),
    signal: AbortSignal.timeout(15000)
  });
  const t = await r.text();
  if (!r.ok) throw new Error('Supabase ' + r.status + ' ' + t.slice(0, 200));
  return +t;
}

// ---------- servidor TCP ----------
const servidor = net.createServer(sock => {
  const ip = (sock.remoteAddress || '').replace('::ffff:', '');
  let imei = null, buf = Buffer.alloc(0), ocupado = false;
  sock.setTimeout(10 * 60 * 1000);                          // sem nada por 10 min → fecha (equipamento reconecta)
  sock.on('timeout', () => sock.destroy());
  sock.on('error', e => log(imei || ip, 'erro socket', e.message));
  sock.on('close', () => log(imei || ip, 'desconectou'));

  sock.on('data', async chunk => {
    buf = Buffer.concat([buf, chunk]);
    if (buf.length > 1 << 20) { log(ip, 'buffer grande demais, fechando'); return sock.destroy(); }
    if (ocupado) return;
    ocupado = true;
    try {
      while (true) {
        if (!imei) {                                        // 1) IMEI
          if (buf.length < 2) break;
          const tam = buf.readUInt16BE(0);
          if (tam < 15 || tam > 17) { log(ip, 'início inválido', buf.subarray(0, 20).toString('hex')); return sock.destroy(); }
          if (buf.length < 2 + tam) break;
          imei = buf.subarray(2, 2 + tam).toString('ascii');
          buf = buf.subarray(2 + tam);
          if (!/^\d{15,17}$/.test(imei)) { log(ip, 'IMEI inválido'); return sock.destroy(); }
          sock.write(Buffer.from([0x01]));
          log(imei, 'conectou de', ip);
          continue;
        }
        if (buf.length < 8) break;                          // 2) pacote AVL
        if (buf.readUInt32BE(0) !== 0) { log(imei, 'preâmbulo inválido', buf.subarray(0, 16).toString('hex')); return sock.destroy(); }
        const tam = buf.readUInt32BE(4);
        if (tam > 512 * 1024) { log(imei, 'pacote gigante'); return sock.destroy(); }
        if (buf.length < 8 + tam + 4) break;
        const pacote = buf.subarray(0, 8 + tam + 4);
        const dados = buf.subarray(8, 8 + tam);
        const crc = buf.readUInt32BE(8 + tam);
        buf = buf.subarray(8 + tam + 4);
        if (crc16(dados) !== (crc & 0xFFFF)) { log(imei, 'CRC errado, ignorando (equipamento reenvia)'); continue; }
        let d;
        try { d = decodificarAVL(dados); }
        catch (e) { log(imei, 'não decodificou:', e.message, pacote.toString('hex').slice(0, 120)); sock.write(u32(dados[1] || 0)); continue; }
        try {
          const n = await gravar(imei, ip, d.codec, pacote.toString('hex'), d.regs);
          sock.write(u32(d.regs.length));                   // ACK = quantidade recebida
          log(imei, `codec ${d.codec}: ${d.regs.length} registro(s), ${n} novo(s)`);
        } catch (e) {
          log(imei, 'falhou gravar, sem ACK (vai reenviar):', e.message);
          return sock.destroy();
        }
      }
    } finally { ocupado = false; }
  });
});
function u32(n) { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b; }

servidor.listen(PORTA, () => log(`Receptor Teltonika escutando TCP ${PORTA}` + (SEM_BANCO ? ' (SEM_BANCO=1, só mostra)' : '')));

// ---------- servidor UDP (mesmo número de porta) ----------
// Pacote UDP Teltonika: [2 tam][2 id pacote][1 = 0x01][1 id AVL][2 tam IMEI][IMEI][codec…N] (sem CRC)
// Resposta: [00 05][2 id pacote][01][1 id AVL][1 qtde aceita]
const udp = dgram.createSocket('udp4');
udp.on('message', async (msg, rinfo) => {
  try {
    if (msg.length < 10) return;
    const idPac = msg.readUInt16BE(2), idAvl = msg[5], tImei = msg.readUInt16BE(6);
    const imei = msg.subarray(8, 8 + tImei).toString('ascii');
    if (!/^\d{15,17}$/.test(imei)) { log(rinfo.address, 'UDP IMEI inválido'); return; }
    const dados = msg.subarray(8 + tImei);
    const d = decodificarAVL(dados);
    const n = await gravar(imei, rinfo.address, d.codec, msg.toString('hex'), d.regs);
    const r = Buffer.alloc(7); r.writeUInt16BE(5, 0); r.writeUInt16BE(idPac, 2); r[4] = 1; r[5] = idAvl; r[6] = d.regs.length;
    udp.send(r, rinfo.port, rinfo.address);
    log(imei, `UDP codec ${d.codec}: ${d.regs.length} registro(s), ${n} novo(s)`);
  } catch (e) { log(rinfo.address, 'UDP falhou (sem ACK, equipamento reenvia):', e.message); }
});
udp.bind(PORTA, () => log(`Receptor Teltonika escutando UDP ${PORTA}`));
module.exports = { decodificarAVL, crc16 };
