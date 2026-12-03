#!/bin/bash
# Volta para o modo quiosque (fecha a sessão normal e entra direto no totem).
rm -f /run/totem-saida
/opt/totem/autologin.sh on
systemctl restart gdm3
