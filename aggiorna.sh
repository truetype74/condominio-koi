#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Aggiorna Condominio Koi in un LXC "condominio" esistente.
# Si lancia sull'host Proxmox, come root, dalla cartella aggiornata del progetto.
# Uso: bash aggiorna.sh
#      LXC=NUMERO bash aggiorna.sh
#      bash aggiorna.sh --zerotier 10.147.20.247 --dominio condominio.example.com
#      bash aggiorna.sh --tailscale 100.64.0.10 --dominio condominio.example.com
#      bash aggiorna.sh --caddy --dominio condominio.example.com
# Levette di accensione/spegnimento e macchine bloccate: bash aggiorna.sh --comandi
set -euo pipefail
cd "$(dirname "$0")"

fermati() { echo "ERRORE: $*" >&2; exit 1; }

MODO=""
COMANDI=""
IP_VPN=""
DOMINIO=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dominio)
      [ "$#" -ge 2 ] || fermati "--dominio richiede un nome host."
      DOMINIO="$(printf '%s' "$2" | tr 'A-Z' 'a-z')"; shift 2 ;;
    --zerotier|--tailscale)
      [ "$#" -ge 2 ] || fermati "$1 richiede un indirizzo IP."
      [ -z "$MODO" ] || fermati "indica una sola modalità (--zerotier, --tailscale o --caddy)."
      MODO="${1#--}"; IP_VPN="$2"; shift 2 ;;
    --caddy)
      [ -z "$MODO" ] || fermati "indica una sola modalità (--zerotier, --tailscale o --caddy)."
      MODO="caddy"; shift ;;
    --comandi)
      COMANDI=1; shift ;;
    -h|--help)
      sed -n '2,11p' "$0"; exit 0 ;;
    *)
      fermati "opzione sconosciuta: $1 (usa --help)" ;;
  esac
done
if [ -n "$MODO" ]; then
  [ -n "$DOMINIO" ] || fermati "indica anche --dominio (es. --dominio condominio.example.com)."
  [[ "$DOMINIO" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] && [[ "$DOMINIO" != *..* ]] || fermati "dominio non valido: $DOMINIO"
fi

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
# l'LXC della dashboard non si spegne dalle sue levette: se ne scrive il numero in configurazione
pct exec "$ID" -- python3 -c '
import json, sys
percorso = "/etc/condominio/config.json"
with open(percorso, encoding="utf-8") as f:
    cfg = json.load(f)
if cfg.get("proprio") != int(sys.argv[1]):
    cfg["proprio"] = int(sys.argv[1])
    with open(percorso, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)
        f.write("\n")
' "$ID"
if [ -n "$COMANDI" ]; then
  pct exec "$ID" -- python3 /opt/condominio/server.py --comandi /etc/condominio/config.json
fi

if [ -n "$MODO" ]; then
  pct exec "$ID" -- python3 -c '
import ipaddress, json, sys
modo, ip_vpn, dominio = sys.argv[1], sys.argv[2], sys.argv[3]
ascolto = "locale"
if modo != "caddy":
    ip = ipaddress.ip_address(ip_vpn)
    reti = (ipaddress.ip_network("100.64.0.0/10"),) if modo == "tailscale" else (
        ipaddress.ip_network("10.0.0.0/8"), ipaddress.ip_network("172.16.0.0/12"), ipaddress.ip_network("192.168.0.0/16"))
    if ip.version != 4 or not any(ip in rete for rete in reti):
        raise SystemExit("Indirizzo IP non valido per " + modo + ": " + ip_vpn)
    ascolto = ip_vpn
percorso = "/etc/condominio/config.json"
with open(percorso, encoding="utf-8") as f:
    cfg = json.load(f)
cfg["ascolto"] = ascolto
cfg["fidati_proxy"] = True
nomi = cfg.get("nomi") if isinstance(cfg.get("nomi"), list) else []
if dominio not in nomi:
    nomi.append(dominio)
cfg["nomi"] = nomi
cfg["caddy"] = True
with open(percorso, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
print("Configurazione aggiornata: ascolto=%s, nomi=%s" % (ascolto, ", ".join(nomi)))
' "$MODO" "$IP_VPN" "$DOMINIO"
fi

pct exec "$ID" -- systemctl restart condominio

sleep 2
if ! pct exec "$ID" -- systemctl is-active --quiet condominio; then
  echo "Il servizio non è ripartito. Ultimi messaggi:" >&2
  pct exec "$ID" -- journalctl -u condominio -n 30 --no-pager >&2 || true
  exit 1
fi
if [ -n "$MODO" ]; then
  pct exec "$ID" -- python3 /opt/condominio/server.py --caddyfile /etc/condominio/config.json >Caddyfile.condominio
  echo "Caddyfile pronto: $PWD/Caddyfile.condominio (copialo sul server dove gira Caddy)."
  echo "Aggiornato. Configurazione di esposizione aggiornata in /etc/condominio/config.json."
else
  echo "Aggiornato. Le impostazioni di accesso in /etc/condominio/config.json non sono state toccate."
fi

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
