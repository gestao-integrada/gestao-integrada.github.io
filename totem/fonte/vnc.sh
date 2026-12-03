#!/bin/bash
# Acesso remoto à tela do quiosque: x11vnc (só local, 127.0.0.1:5900) + noVNC no navegador (porta 6080).
# A sessão do quiosque grava DISPLAY/XAUTHORITY em /run/user/<uid>/totem-tela; sem quiosque na tela, espera.
SENHA=/etc/totem/vnc.pass
while true; do
  ARQ=/run/user/$(id -u quiosque 2>/dev/null)/totem-tela
  TELA_DISPLAY=; TELA_XAUTH=
  if [ -r "$ARQ" ]; then
    # lê sem executar (o arquivo é do usuário quiosque) e só aceita formatos esperados
    TELA_DISPLAY=$(sed -n 's/^TELA_DISPLAY=//p' "$ARQ" | head -1 | grep -E '^:[0-9]+(\.[0-9]+)?$')
    TELA_XAUTH=$(sed -n 's/^TELA_XAUTH=//p' "$ARQ" | head -1 | grep -E '^/[A-Za-z0-9/._-]+$')
    if [ -n "$TELA_DISPLAY" ] && [ -r "$TELA_XAUTH" ]; then
      x11vnc -display "$TELA_DISPLAY" -auth "$TELA_XAUTH" -rfbauth "$SENHA" -rfbport 5900 -localhost \
             -forever -shared -noxdamage -quiet -o /var/log/totem-vnc.log
    fi
  fi
  sleep 5
done
