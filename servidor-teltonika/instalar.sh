#!/bin/sh
# Instala o receptor Teltonika numa máquina Linux com Docker.
# Uso:  sudo sh instalar.sh SEGREDO          (máquina com IP público, ex. VM na nuvem)
#       sudo sh instalar.sh SEGREDO tunel    (sem IP público, ex. TV Box em casa: abre túnel grátis bore.pub)
set -e
[ -n "$1" ] || { echo "uso: sudo sh instalar.sh SEGREDO"; exit 1; }
command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh
mkdir -p /opt/receptor-teltonika && cd /opt/receptor-teltonika
RAW=https://raw.githubusercontent.com/gestao-integrada/gestao-integrada.github.io/main/servidor-teltonika
for f in receptor.js Dockerfile docker-compose.yml docker-compose.tunel.yml; do curl -fsSL "$RAW/$f" -o "$f"; done
printf 'INGEST_SECRET=%s\nPORTA=5027\nGUARDAR_BRUTO=1\n' "$1" > .env && chmod 600 .env
# firewall local (Oracle Ubuntu vem com iptables fechando tudo menos 22)
if command -v iptables >/dev/null && ! iptables -C INPUT -p tcp --dport 5027 -j ACCEPT 2>/dev/null; then
  iptables -I INPUT 6 -p tcp --dport 5027 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 5027 -j ACCEPT
  command -v netfilter-persistent >/dev/null && netfilter-persistent save || true
fi
if [ "$2" = "tunel" ]; then
  docker compose -f docker-compose.yml -f docker-compose.tunel.yml up -d --build
  echo "Esperando o túnel..."; sleep 8
  END=$(docker logs receptor-tunel 2>&1 | grep -o 'bore.pub:[0-9]*' | tail -1)
  echo ""; echo "=========================================="
  echo " No FMC150:  Domain = bore.pub   Port = ${END#bore.pub:}   Protocol = TCP"
  echo "=========================================="
  echo "Ver de novo depois:  sudo docker logs receptor-tunel | grep listening"
  exit 0
fi
docker compose up -d --build
echo "Pronto. Ver log:  sudo docker logs -f receptor-teltonika"
echo "IP público desta VM: $(curl -fsS https://api.ipify.org || echo '?')  (no FMC150: Domain = esse IP, Port = 5027, Protocol = TCP)"
