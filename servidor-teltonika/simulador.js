// Simula um FMC150: conecta, manda IMEI e 2 pacotes de exemplo da wiki Teltonika (Codec 8 e 8E). Uso: node simulador.js [host] [porta]
const net = require('net');
const host = process.argv[2] || '127.0.0.1', porta = +(process.argv[3] || 5027);
const imei = '356307042441013';
const pac = [
  '000000000000003608010000016B40D8EA30010000000000000000000000000000000105021503010101425E0F01F10000601A014E0000000000000000010000C7CF',
  '000000000000004A8E010000016B412CEE000100000000000000000000000000000000010005000100010100010011001D00010010015E2C880002000B000000003544C87A000E000000001DD7E06A00000100002994'];
const s = net.connect(porta, host, () => { const b = Buffer.alloc(2); b.writeUInt16BE(imei.length); s.write(Buffer.concat([b, Buffer.from(imei)])); });
let etapa = 0;
s.on('data', d => {
  console.log('servidor respondeu', d.toString('hex'));
  if (etapa < pac.length) s.write(Buffer.from(pac[etapa++], 'hex')); else s.end();
});
s.on('close', () => console.log('fim'));
// UDP:  node simulador.js host porta udp
if (process.argv[4] === 'udp') {
  const dg = require('dgram').createSocket('udp4');
  const im = Buffer.from(imei), corpo = Buffer.from(pac[0], 'hex').subarray(8, -4);
  const h = Buffer.alloc(8); h.writeUInt16BE(6 + im.length + corpo.length, 0); h.writeUInt16BE(0xCAFE, 2); h[4] = 1; h[5] = 7; h.writeUInt16BE(im.length, 6);
  dg.on('message', m => { console.log('UDP resposta', m.toString('hex')); dg.close(); });
  dg.send(Buffer.concat([h, im, corpo]), porta, host);
}
