# Plataforma própria Teltonika (teste com FMC150)

```
FMC150 ──TCP 5027 (Codec 8 Extended)──► receptor.js (VM com IP público) ──► Supabase (tlt_*) ──► gestao-integrada.github.io/telemetria/
```

- **receptor.js**: recebe o IMEI, decodifica Codec 8/8E, confere CRC, grava pelo RPC `tlt_ingest` e só então responde o ACK.
  Se o banco falhar, não responde: o FMC150 guarda na memória e reenvia (não perde dado). Reenvio não duplica (índice único imei+hora+evento).
- **Banco**: `sql/telemetria.sql` (já aplicado). Guarda 15 dias de registros e 2 dias de pacote bruto (banco free perto do limite).
- **Página**: `/telemetria/` com o mesmo login do BI. Abas: Visão geral, Mapa (satélite), Gerência, Gráficos, Todos os dados, Registros (CSV), Pacotes brutos.

## Instalar na VM (Ubuntu/Debian)
```
curl -fsSL https://raw.githubusercontent.com/gestao-integrada/gestao-integrada.github.io/main/servidor-teltonika/instalar.sh -o instalar.sh
sudo sh instalar.sh SEGREDO          # o segredo é entregue à parte (não fica no GitHub)
sudo docker logs -f receptor-teltonika
```
Na nuvem, liberar também a porta **TCP 5027** na regra de entrada (Oracle: VCN → Security List → Ingress).

## Configurar o FMC150 (Teltonika Configurator)
1. **GPRS**: APN do chip (ex.: `zap.vivo.com.br`, `timbrasil.br`, `java.claro.com.br`), usuário/senha do APN.
2. **Server Settings** (servidor 1): Domain = IP público da VM, Port = `5027`, Protocol = `TCP`.
3. **Data Acquisition**: período em movimento 30–60 s, parado 3600 s (padrão). Manter o tempo parado em até 1 h
   ou ajustar `GAP_DESLIGADO_MIN` na página.
4. **System → Data Protocol**: `Codec 8 Extended` (precisa para VIN e IDs acima de 255).
5. **CAN**: em *CAN Adapter / CAN* escolher o programa do veículo e ligar os IOs desejados (RPM, combustível, hodômetro, temp. motor…).
6. **Features**: ligar Green Driving e Over Speeding para os eventos de condução aparecerem na Gerência.

## Testar sem equipamento
```
SEM_BANCO=1 PORTA=5099 node receptor.js     # terminal 1
node simulador.js 127.0.0.1 5099           # terminal 2 (manda os pacotes de exemplo da wiki)
```
