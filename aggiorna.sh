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

# Lingua dei messaggi: KOI_LANG, altrimenti quella del sistema (italiano se non è impostata)
lingua_di_sistema() {
  local v="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  case "$v" in ''|C|C.*|POSIX|it*) echo it ;; *) echo en ;; esac
}
case "${KOI_LANG:-}" in it|en) LINGUA="$KOI_LANG" ;; *) LINGUA="$(lingua_di_sistema)" ;; esac
L() { if [ "$LINGUA" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
fermati() { echo "$(L ERRORE ERROR): $*" >&2; exit 1; }

MODO=""
COMANDI=""
IP_VPN=""
DOMINIO=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dominio)
      [ "$#" -ge 2 ] || fermati "$(L "--dominio richiede un nome host." "--dominio needs a host name.")"
      DOMINIO="$(printf '%s' "$2" | tr 'A-Z' 'a-z')"; shift 2 ;;
    --zerotier|--tailscale)
      [ "$#" -ge 2 ] || fermati "$(L "$1 richiede un indirizzo IP." "$1 needs an IP address.")"
      [ -z "$MODO" ] || fermati "$(L "indica una sola modalità (--zerotier, --tailscale o --caddy)." "choose only one mode (--zerotier, --tailscale or --caddy).")"
      MODO="${1#--}"; IP_VPN="$2"; shift 2 ;;
    --caddy)
      [ -z "$MODO" ] || fermati "$(L "indica una sola modalità (--zerotier, --tailscale o --caddy)." "choose only one mode (--zerotier, --tailscale or --caddy).")"
      MODO="caddy"; shift ;;
    --comandi)
      COMANDI=1; shift ;;
    -h|--help)
      if [ "$LINGUA" = en ]; then
        cat <<'FINE'
Updates Condominio Koi in an existing "condominio" LXC.
Run it on the Proxmox host, as root, from the updated project folder.
Usage: bash aggiorna.sh
       LXC=NUMBER bash aggiorna.sh
       bash aggiorna.sh --zerotier 10.147.20.247 --dominio condominio.example.com
       bash aggiorna.sh --tailscale 100.64.0.10 --dominio condominio.example.com
       bash aggiorna.sh --caddy --dominio condominio.example.com
Power levers and locked machines: bash aggiorna.sh --comandi
Language: KOI_LANG=it|en
FINE
      else
        sed -n '4,11p' "$0" | sed 's/^# \{0,1\}//'; echo "Lingua: KOI_LANG=it|en"
      fi
      exit 0 ;;
    *)
      fermati "$(L "opzione sconosciuta: $1 (usa --help)" "unknown option: $1 (use --help)")" ;;
  esac
done
if [ -n "$MODO" ]; then
  [ -n "$DOMINIO" ] || fermati "$(L "indica anche --dominio (es. --dominio condominio.example.com)." "also give --dominio (e.g. --dominio condominio.example.com).")"
  [[ "$DOMINIO" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] && [[ "$DOMINIO" != *..* ]] || fermati "$(L "dominio non valido: $DOMINIO" "invalid domain: $DOMINIO")"
fi

[ "$(id -u)" = 0 ] || fermati "$(L "serve l'utente root." "the root user is required.")"
command -v pct >/dev/null 2>&1 || fermati "$(L "questo non sembra un host Proxmox." "this does not look like a Proxmox host.")"
for f in server.py index.html; do [ -f "$f" ] || fermati "$(L "manca $f nella stessa cartella." "$f is missing from this folder.")"; done

if [ -n "${LXC:-}" ]; then
  ID="$LXC"
  pct config "$ID" >/dev/null 2>&1 || fermati "$(L "l'LXC $ID non esiste." "LXC $ID does not exist.")"
else
  TROVATI=()
  while read -r id; do
    [ -n "$id" ] || continue
    if pct config "$id" 2>/dev/null | grep -q '^hostname: condominio$'; then TROVATI+=("$id"); fi
  done < <(pct list | awk 'NR>1 {print $1}')
  [ "${#TROVATI[@]}" -gt 0 ] || fermati "$(L "nessun LXC con hostname condominio trovato. Indicalo con LXC=NUMERO." "no LXC with hostname condominio found. Give it with LXC=NUMBER.")"
  [ "${#TROVATI[@]}" -eq 1 ] || fermati "$(L "trovati più LXC (${TROVATI[*]}): indica quello giusto con LXC=NUMERO." "found several LXCs (${TROVATI[*]}): pick the right one with LXC=NUMBER.")"
  ID="${TROVATI[0]}"
fi

echo "$(L "Aggiorno l'LXC $ID (condominio)..." "Updating LXC $ID (condominio)...")"
pct status "$ID" | grep -q running || pct start "$ID"
pct exec "$ID" -- test -f /opt/condominio/server.py || fermati "$(L "l'LXC $ID non sembra avere Condominio Koi in /opt/condominio." "LXC $ID does not seem to have Condominio Koi in /opt/condominio.")"
# Senza KOI_LANG vale la lingua salvata nella configurazione dell'LXC
if [ -z "${KOI_LANG:-}" ]; then
  SALVATA="$(pct exec "$ID" -- python3 -c 'import json; print(json.load(open("/etc/condominio/config.json")).get("lingua",""))' 2>/dev/null || true)"
  case "$SALVATA" in it|en) LINGUA="$SALVATA" ;; esac
fi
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
  pct exec "$ID" -- env KOI_LANG="$LINGUA" python3 /opt/condominio/server.py --comandi /etc/condominio/config.json
fi

if [ -n "$MODO" ]; then
  pct exec "$ID" -- python3 -c '
import ipaddress, json, sys
modo, ip_vpn, dominio, lingua = sys.argv[1:5]
T = lambda it, en: en if lingua == "en" else it
ascolto = "locale"
if modo != "caddy":
    ip = ipaddress.ip_address(ip_vpn)
    reti = (ipaddress.ip_network("100.64.0.0/10"),) if modo == "tailscale" else (
        ipaddress.ip_network("10.0.0.0/8"), ipaddress.ip_network("172.16.0.0/12"), ipaddress.ip_network("192.168.0.0/16"))
    if ip.version != 4 or not any(ip in rete for rete in reti):
        raise SystemExit(T("Indirizzo IP non valido per ", "Invalid IP address for ") + modo + ": " + ip_vpn)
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
print(T("Configurazione aggiornata", "Configuration updated") + ": ascolto=%s, nomi=%s" % (ascolto, ", ".join(nomi)))
' "$MODO" "$IP_VPN" "$DOMINIO" "$LINGUA"
fi

pct exec "$ID" -- systemctl restart condominio

sleep 2
if ! pct exec "$ID" -- systemctl is-active --quiet condominio; then
  echo "$(L "Il servizio non è ripartito. Ultimi messaggi:" "The service did not restart. Latest messages:")" >&2
  pct exec "$ID" -- journalctl -u condominio -n 30 --no-pager >&2 || true
  exit 1
fi
if [ -n "$MODO" ]; then
  pct exec "$ID" -- python3 /opt/condominio/server.py --caddyfile /etc/condominio/config.json >Caddyfile.condominio
  echo "$(L "Caddyfile pronto: $PWD/Caddyfile.condominio (copialo sul server dove gira Caddy)." "Caddyfile ready: $PWD/Caddyfile.condominio (copy it to the server running Caddy).")"
  echo "$(L "Aggiornato. Configurazione di esposizione aggiornata in /etc/condominio/config.json." "Updated. Exposure settings updated in /etc/condominio/config.json.")"
else
  echo "$(L "Aggiornato. Le impostazioni di accesso in /etc/condominio/config.json non sono state toccate." "Updated. The access settings in /etc/condominio/config.json were not touched.")"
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
  echo "$(L "Nota: la dashboard è ancora senza password, quindi visibile a chi è sulla rete locale." "Note: the dashboard still has no password, so anyone on the local network can see it.")"
  echo "$(L "Per configurare password, TOTP e modalità di accesso (LAN, Caddy, ZeroTier, Tailscale o manuale):" "To set up password, TOTP and access mode (LAN, Caddy, ZeroTier, Tailscale or manual):")"
  echo "  pct enter $ID"
  echo "  python3 /opt/condominio/server.py --configura /etc/condominio/config.json"
  echo "  systemctl restart condominio"
  echo "  exit"
elif [ "$STATO" = "protetto" ]; then
  echo "$(L "Accesso già configurato: le impostazioni esistenti restano valide." "Access already configured: the existing settings still apply.")"
fi
