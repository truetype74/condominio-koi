#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Aggiorna Condominio Koi in un LXC "condominio" esistente.
# Si lancia sull'host Proxmox, come root, dalla cartella aggiornata del progetto.
# Uso: bash aggiorna.sh
#      LXC=NUMERO bash aggiorna.sh
set -euo pipefail
cd "$(dirname "$0")"

fermati() { echo "ERRORE: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fermati "serve l'utente root."
command -v pct >/dev/null 2>&1 || fermati "questo non sembra un host Proxmox."
for f in server.py index.html; do [ -f "$f" ] || fermati "manca $f nella stessa cartella."; done

if [ -n "${LXC:-}" ]; then
  ID="$LXC"
  pct config "$ID" >/dev/null 2>&1 || fermati "l'LXC $ID non esiste."
else
  TROVATI=()
  while read -r id; do
    [ -n "$id" ] || continue
    if pct config "$id" 2>/dev/null | grep -q '^hostname: condominio$'; then TROVATI+=("$id"); fi
  done < <(pct list | awk 'NR>1 {print $1}')
  [ "${#TROVATI[@]}" -gt 0 ] || fermati "nessun LXC con hostname condominio trovato. Indicalo con LXC=NUMERO."
  [ "${#TROVATI[@]}" -eq 1 ] || fermati "trovati più LXC (${TROVATI[*]}): indica quello giusto con LXC=NUMERO."
  ID="${TROVATI[0]}"
fi

echo "Aggiorno l'LXC $ID (condominio)..."
pct status "$ID" | grep -q running || pct start "$ID"
pct exec "$ID" -- test -f /opt/condominio/server.py || fermati "l'LXC $ID non sembra avere Condominio Koi in /opt/condominio."
pct push "$ID" server.py /opt/condominio/server.py --perms 644
pct push "$ID" index.html /opt/condominio/index.html --perms 644
pct exec "$ID" -- systemctl restart condominio

sleep 2
if ! pct exec "$ID" -- systemctl is-active --quiet condominio; then
  echo "Il servizio non è ripartito. Ultimi messaggi:" >&2
  pct exec "$ID" -- journalctl -u condominio -n 30 --no-pager >&2 || true
  exit 1
fi
echo "Aggiornato. La configurazione in /etc/condominio/config.json non è stata toccata."

STATO="$(pct exec "$ID" -- python3 -c '
import json
try:
    with open("/etc/condominio/config.json", encoding="utf-8") as f:
        c = json.load(f)
except Exception:
    c = {}
a = c.get("accesso") or {}
print("aperto" if not a.get("password") and not a.get("token") else "protetto")
' 2>/dev/null || echo sconosciuto)"

if [ "$STATO" = "aperto" ]; then
  echo
  echo "Nota: la dashboard è ancora senza password, quindi visibile a chi è sulla rete locale."
  echo "Per configurare password, TOTP e modalità di accesso (LAN, Caddy, ZeroTier, Tailscale o manuale):"
  echo "  pct enter $ID"
  echo "  python3 /opt/condominio/server.py --configura /etc/condominio/config.json"
  echo "  systemctl restart condominio"
  echo "  exit"
elif [ "$STATO" = "protetto" ]; then
  echo "Accesso già configurato: le impostazioni esistenti restano valide."
fi
