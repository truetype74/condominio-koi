#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Condominio Koi - installazione per Linux.
#   - desktop Linux (utente normale, Python 3.9+)
#   - host Proxmox (root, crea un LXC Debian con la dashboard)
# Uso: bash installa.sh            (chiede dove installare)
#      bash installa.sh --desktop
#      bash installa.sh --lxc      (solo host Proxmox)
set -euo pipefail
cd "$(dirname "$0")"

TMP_CONFIG=''
TMP_SERVIZIO=''
trap 'rm -f "$TMP_CONFIG" "$TMP_SERVIZIO"' EXIT

fermati() { echo "ERRORE: $*" >&2; exit 1; }
uso() {
  cat <<'FINE'
Uso: bash installa.sh [--desktop | --lxc]

  --desktop   installa per l'utente attuale in ~/.local/share/condominio-koi
              (serve Python 3.9 o successivo, non root)
  --lxc       crea un LXC Debian sull'host Proxmox (serve root)
  (nessuna)   chiede cosa installare in base alla macchina

Variabili per l'LXC (quelle di rete, se mancano, vengono chieste):
  STORAGE=... BRIDGE=...   disco e bridge (es. STORAGE=local-zfs BRIDGE=vmbr1)
  IP_LXC=dhcp|IP/PREFISSO  indirizzo dell'LXC (es. IP_LXC=192.168.1.50/24)
  GATEWAY=IP               necessario con un IP fisso
  VLAN=1-4094              etichetta VLAN; vuota = nessuna
  DNS=IP                   se manca, quello dell'host
  PVE_IP=IP                indirizzo di Proxmox, se il bridge non ha un IPv4 utile
FINE
}

# --- rete dell'LXC: inizio ---
valida_ipv4() { python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$1" 2>/dev/null; }
valida_cidr() {
  python3 -c 'import ipaddress,sys
a = sys.argv[1]; i = ipaddress.IPv4Interface(a); n = i.network
sys.exit(not ("/" in a and 8 <= n.prefixlen <= 30 and i.ip not in (n.network_address, n.broadcast_address)))' "$1" 2>/dev/null
}
stessa_rete() { python3 -c 'import ipaddress,sys; i=ipaddress.IPv4Interface(sys.argv[1]); g=ipaddress.IPv4Address(sys.argv[2]); sys.exit(not (g in i.network and g != i.ip))' "$1" "$2" 2>/dev/null; }
valida_vlan() { [[ "$1" =~ ^[0-9]{1,4}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 4094 )); }

# Imposta IP_LXC, GATEWAY, VLAN e DNS: dalle variabili, altrimenti chiedendo (solo da terminale)
chiedi_rete() {
  local interattivo=0; [ -t 0 ] && interattivo=1
  if [ -z "${IP_LXC+x}" ] && [ "$interattivo" = 1 ]; then
    read -r -p "Indirizzo dell'LXC: Invio per il DHCP, oppure IP fisso con prefisso (es. 192.168.1.50/24): " IP_LXC
  fi
  IP_LXC="${IP_LXC:-dhcp}"
  if [ "$IP_LXC" != dhcp ]; then
    valida_cidr "$IP_LXC" || fermati "indirizzo non valido: $IP_LXC (serve la forma 192.168.1.50/24)."
    if [ -z "${GATEWAY:-}" ] && [ "$interattivo" = 1 ]; then read -r -p "Gateway (es. 192.168.1.1): " GATEWAY; fi
    [ -n "${GATEWAY:-}" ] || fermati "con un IP fisso serve il gateway (GATEWAY=...)."
    stessa_rete "$IP_LXC" "$GATEWAY" || fermati "il gateway $GATEWAY non è un altro indirizzo della rete di $IP_LXC."
    if [ -z "${DNS+x}" ] && [ "$interattivo" = 1 ]; then read -r -p "DNS (Invio: quello dell'host): " DNS; fi
  else
    GATEWAY=''
  fi
  if [ -z "${VLAN+x}" ] && [ "$interattivo" = 1 ]; then read -r -p "VLAN (Invio: nessuna): " VLAN; fi
  VLAN="${VLAN:-}"; DNS="${DNS:-}"
  [ -z "$VLAN" ] || valida_vlan "$VLAN" || fermati "VLAN non valida: $VLAN (da 1 a 4094)."
  [ -z "$DNS" ] || valida_ipv4 "$DNS" || fermati "DNS non valido: $DNS."
}

# Valore di --net0 per pct create
rete_lxc() {
  local net="name=eth0,bridge=$1,ip=$IP_LXC"
  [ -z "$GATEWAY" ] || net="$net,gw=$GATEWAY"
  [ -z "$VLAN" ] || net="$net,tag=$VLAN"
  echo "$net"
}
# --- rete dell'LXC: fine ---

# Salva il Caddyfile se nel wizard è stata scelta una modalità con Caddy
salva_caddyfile() {
  python3 -c 'import json,sys; sys.exit(not json.load(open(sys.argv[1])).get("caddy"))' "$2" || return 0
  python3 "$1" --caddyfile "$2" >"$3"
  echo "  Caddyfile pronto: $3 (copialo sul server dove gira Caddy)"
}

installa_desktop() {
  [ "$(id -u)" != 0 ] || fermati "per il desktop Linux esegui lo script come utente normale, senza sudo."
  command -v python3 >/dev/null 2>&1 || fermati "serve Python 3.9 o successivo (es. sudo apt install python3)."
  python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)' || fermati "serve Python 3.9 o successivo."
  for f in server.py index.html avvia.sh; do [ -f "$f" ] || fermati "manca $f nella stessa cartella."; done

  DEST="${PREFIX:-$HOME/.local/share/condominio-koi}"
  CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/condominio-koi/config.json"
  APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  AUTOSTART="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"

  echo "Installo Condominio Koi in $DEST"
  mkdir -p "$DEST" "$(dirname "$CONFIG")" "$APP_DIR"
  install -m 644 server.py index.html "$DEST/"
  install -m 755 avvia.sh "$DEST/avvia.sh"
  [ -f "$CONFIG" ] && echo "Trovata configurazione: $CONFIG"

  (cd "$DEST" && python3 server.py --configura "$CONFIG")
  salva_caddyfile "$DEST/server.py" "$CONFIG" "$(dirname "$CONFIG")/Caddyfile"

  cat >"$APP_DIR/condominio-koi.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Condominio Koi
Comment=Dashboard del nodo Proxmox
Exec=$DEST/avvia.sh
Path=$DEST
Terminal=true
Categories=System;Monitor;
StartupNotify=false
EOF
  chmod 644 "$APP_DIR/condominio-koi.desktop"

  if [ -t 0 ]; then
    read -r -p "Avviare Condominio Koi all'accesso? [s/N] " r || r=''
    case "$r" in s|S|si|sì) avvio_auto=1 ;; *) avvio_auto=0 ;; esac
  else
    avvio_auto=0
  fi
  if [ "$avvio_auto" = 1 ]; then
    mkdir -p "$AUTOSTART"
    cat >"$AUTOSTART/condominio-koi.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Condominio Koi
Exec=$DEST/avvia.sh --senza-browser
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
    chmod 644 "$AUTOSTART/condominio-koi.desktop"
    echo "Avvio automatico attivato: $AUTOSTART/condominio-koi.desktop"
  fi

  echo
  echo "Fatto."
  echo "  Avvio:          $DEST/avvia.sh (oppure 'Condominio Koi' nel menu applicazioni)"
  echo "  Configurazione: $CONFIG"
  echo "  Disinstallazione:"
  echo "    rm -rf '$DEST' '$APP_DIR/condominio-koi.desktop' '$CONFIG' '${AUTOSTART}/condominio-koi.desktop'"
}

installa_lxc() {
  [ "$(id -u)" = 0 ] || fermati "per l'LXC serve l'utente root."
  command -v python3 >/dev/null 2>&1 || fermati "serve python3 su questo host."
  command -v pct >/dev/null 2>&1 && command -v pveum >/dev/null 2>&1 || fermati "questo non sembra un host Proxmox."
  for f in server.py index.html; do [ -f "$f" ] || fermati "manca $f nella stessa cartella."; done

  local UTENTE='condominio@pve'
  local TOKEN='dashboard'
  local BRIDGE="${BRIDGE:-vmbr0}"
  local PORTA=8787
  local ARCH
  ARCH="$(dpkg --print-architecture)"
  [ -d "/sys/class/net/$BRIDGE" ] || fermati "il bridge $BRIDGE non esiste. Indicalo con BRIDGE=nome."
  if pveum user list --output-format json | grep -q "\"$UTENTE\""; then
    fermati "l'utente $UTENTE esiste già: la dashboard sembra già installata. In fondo a LEGGIMI.md c'è come rimuoverla."
  fi

  local STORAGE MODELLI MODELLO
  STORAGE="${STORAGE:-$(pvesm status --content rootdir | awk 'NR>1 && $3=="active" {print $1; exit}')}"
  MODELLI="$(pvesm status --content vztmpl | awk 'NR>1 && $3=="active" {print $1; exit}')"
  [ -n "$STORAGE" ] || fermati "nessuno spazio attivo per i dischi degli LXC."
  [ -n "$MODELLI" ] || fermati "nessuno spazio attivo per i modelli."

  # Resti di un'installazione interrotta: si riconoscono da nome e descrizione, e si eliminano solo se spenti e con conferma
  local c VECCHIO
  for c in /etc/pve/local/lxc/*.conf; do
    [ -f "$c" ] || continue
    grep -q '^hostname: condominio$' "$c" && grep -q '^#Dashboard.*Condominio' "$c" || continue
    VECCHIO="$(basename "$c" .conf)"
    pct status "$VECCHIO" | grep -q stopped || fermati "l'LXC $VECCHIO \"condominio\" esiste già ed è acceso."
    echo "Trovato l'LXC $VECCHIO \"condominio\", spento, rimasto da un'installazione non riuscita."
    read -r -p "Elimino per sempre l'LXC $VECCHIO e ricomincio? [s/N] " r
    [ "$r" = s ] || [ "$r" = S ] || { echo "Non ho toccato nulla."; exit 0; }
    pct destroy "$VECCHIO"
  done
  local CTID
  CTID="$(pvesh get /cluster/nextid | tr -d '"')"

  # Rete dell'LXC: DHCP o indirizzo fisso, VLAN facoltativa
  chiedi_rete
  if [ "$IP_LXC" != dhcp ] && ping -c1 -W1 "${IP_LXC%/*}" >/dev/null 2>&1; then
    fermati "l'indirizzo ${IP_LXC%/*} risponde già: scegline uno libero."
  fi

  # Indirizzo dell'host sul bridge e impronta del certificato, letta dal file locale
  local IP CERT IMPRONTA
  IP="${PVE_IP:-$(ip -4 -o addr show dev "$BRIDGE" | awk '{split($4,a,"/"); print a[1]; exit}')}"
  [ -n "$IP" ] || fermati "il bridge $BRIDGE non ha un indirizzo IPv4. Indica quello di Proxmox con PVE_IP=..."
  valida_ipv4 "$IP" || fermati "indirizzo di Proxmox non valido: $IP"
  CERT=/etc/pve/local/pveproxy-ssl.pem; [ -f "$CERT" ] || CERT=/etc/pve/local/pve-ssl.pem
  IMPRONTA="$(openssl x509 -in "$CERT" -noout -fingerprint -sha256 | cut -d= -f2)"

  cat <<RIEPILOGO

Sto per creare:
  LXC $CTID "condominio" (Debian, senza privilegi, 1 core, 256 MB, disco 2 GB su $STORAGE)
  rete: bridge $BRIDGE, indirizzo $IP_LXC${GATEWAY:+, gateway $GATEWAY}${VLAN:+, VLAN $VLAN}${DNS:+, DNS $DNS}
  Proxmox letto su https://$IP:8006
  utente $UTENTE con un token in sola lettura (ruolo PVEAuditor)

Subito dopo ti chiederò come vuoi raggiungere la dashboard
(solo locale, LAN, Caddy, ZeroTier, Tailscale o modalità manuale) e imposterò la password.
RIEPILOGO
  local r
  read -r -p "Procedo? [s/N] " r; [ "$r" = s ] || [ "$r" = S ] || { echo "Non ho creato nulla."; exit 0; }

  echo "Cerco il modello Debian..."
  pveam update >/dev/null
  MODELLO="$(pveam available --section system | awk -v a="_$ARCH[.]" '$2 ~ /^debian-1[23]-standard/ && $2 ~ a {print $2}' | sort -V | tail -1)"
  [ -n "$MODELLO" ] || fermati "modello Debian per $ARCH non trovato."
  pveam list "$MODELLI" | grep -q "$MODELLO" || pveam download "$MODELLI" "$MODELLO"

  echo "Creo l'LXC $CTID..."
  local OPZIONI_DNS=()
  [ -z "$DNS" ] || OPZIONI_DNS=(--nameserver "$DNS")
  pct create "$CTID" "$MODELLI:vztmpl/$MODELLO" --hostname condominio --unprivileged 1 --features nesting=1 \
    --cores 1 --memory 256 --swap 256 --rootfs "$STORAGE:2" --net0 "$(rete_lxc "$BRIDGE")" "${OPZIONI_DNS[@]}" \
    --onboot 1 --description "Dashboard Condominio Koi"
  pct start "$CTID"
  echo "Aspetto la rete..."
  local INDIRIZZO=''
  for _ in $(seq 40); do
    INDIRIZZO="$(pct exec "$CTID" -- hostname -I 2>/dev/null | tr ' ' '\n' | awk '/^[0-9]+\./ && !v {v=$0} END {print v}')" || true
    [ -n "$INDIRIZZO" ] && break; sleep 1
  done
  [ -n "$INDIRIZZO" ] || fermati "l'LXC $CTID non ha un indirizzo IPv4: controlla DHCP, bridge e VLAN."
  pct exec "$CTID" -- sh -c 'command -v python3 >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3; }' ||
    fermati "non riesco a installare python3 nell'LXC $CTID: controlla gateway e DNS. Poi 'pct stop $CTID' e rilancia."
  pct exec "$CTID" -- python3 -c 'import socket,sys; socket.create_connection((sys.argv[1], 8006), 8).close()' "$IP" 2>/dev/null ||
    fermati "l'LXC $CTID non raggiunge Proxmox su $IP:8006: controlla VLAN, gateway e firewall. Poi 'pct stop $CTID' e rilancia."

  echo "Creo il token in sola lettura..."
  pveum user add "$UTENTE" --comment "Dashboard Condominio, sola lettura"
  pveum acl modify / --users "$UTENTE" --roles PVEAuditor
  # Il segreto passa dal comando al file, senza comparire sullo schermo
  TMP_CONFIG="$(mktemp)"; chmod 600 "$TMP_CONFIG"
  pveum user token add "$UTENTE" "$TOKEN" --privsep 1 --output-format json |
    python3 -c 'import json,sys; url,imp,porta,ut,ct=sys.argv[1:]; s=json.load(sys.stdin)["value"]; json.dump({"url":url,"impronta":imp,"porta":int(porta),"token":ut+"="+s,"proprio":int(ct)},sys.stdout)' \
    "https://$IP:8006" "$IMPRONTA" "$PORTA" "$UTENTE!$TOKEN" "$CTID" >"$TMP_CONFIG" 2>/dev/null ||
    fermati "creazione del token non riuscita."
  pveum acl modify / --tokens "$UTENTE!$TOKEN" --roles PVEAuditor

  echo
  echo "Configuro l'accesso..."
  python3 server.py --configura "$TMP_CONFIG"

  local ASCOLTO NOME_PRIVATO
  ASCOLTO="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("ascolto","locale"))' "$TMP_CONFIG")"
  NOME_PRIVATO="$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("nomi") or [""])[0])' "$TMP_CONFIG")"

  salva_caddyfile ./server.py "$TMP_CONFIG" "$PWD/Caddyfile.condominio"

  echo "Copio la dashboard..."
  TMP_SERVIZIO="$(mktemp)"
  cat >"$TMP_SERVIZIO" <<'UNITA'
[Unit]
Description=Condominio Koi
After=network-online.target
Wants=network-online.target

[Service]
User=condominio
ExecStart=/usr/bin/python3 /opt/condominio/server.py /etc/condominio/config.json
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
UNITA
  pct exec "$CTID" -- sh -c 'id condominio >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin condominio; mkdir -p /opt/condominio /etc/condominio; chgrp condominio /etc/condominio; chmod 750 /etc/condominio'
  pct push "$CTID" server.py /opt/condominio/server.py --perms 644
  pct push "$CTID" index.html /opt/condominio/index.html --perms 644
  pct push "$CTID" "$TMP_SERVIZIO" /etc/systemd/system/condominio.service --perms 644
  pct push "$CTID" "$TMP_CONFIG" /etc/condominio/config.json --perms 600
  pct exec "$CTID" -- chown condominio:condominio /etc/condominio/config.json
  pct exec "$CTID" -- systemctl daemon-reload
  pct exec "$CTID" -- systemctl enable --now condominio.service

  echo "Controllo..."
  sleep 3
  pct exec "$CTID" -- python3 -c '
import json, urllib.request, urllib.error
try:
    with urllib.request.urlopen("http://127.0.0.1:8787/api/state", timeout=30) as r:
        d = json.load(r)
        print("Letti %d tra LXC e VM." % len(d["guests"]) if d.get("ok") else "La dashboard risponde, ma: " + str(d.get("error")))
except urllib.error.HTTPError as e:
    print("Dashboard attiva: il login e richiesto." if e.code == 401 else "La dashboard risponde con HTTP %d." % e.code)
except Exception as e:
    print("Controllo non riuscito:", e)
' || true
  echo
  echo "Fatto. L'LXC è il numero $CTID."
  case "$ASCOLTO" in
    locale)
      echo "  Backend in ascolto solo in locale dentro l'LXC: http://127.0.0.1:$PORTA/"
      echo "  Per l'accesso da fuori: Caddy locale (opzione 3), ZeroTier (4), Tailscale (5/6) oppure modalità manuale (7) nel wizard."
      ;;
    rete)
      echo "  Apri: http://$INDIRIZZO:$PORTA/ (la password è quella appena impostata)"
      ;;
    *)
      echo "  Apri: http://$ASCOLTO:$PORTA/"
      ;;
  esac
  if [ -n "$NOME_PRIVATO" ]; then
    echo "  Nome ammesso nel controllo Host: $NOME_PRIVATO"
    if [ "$ASCOLTO" = locale ]; then
      echo "  Il backend è in locale: Caddy o Tailscale Serve devono girare nella stessa macchina (LXC) e inoltrare verso 127.0.0.1:$PORTA."
    else
      echo "  Il backend ascolta su $ASCOLTO:$PORTA: Caddy o il proxy deve raggiungere quell'indirizzo (via VPN)."
    fi
  fi
}

MODO="${1:-}"
HA_PVE=0
if [ "$(id -u)" = 0 ] && command -v pct >/dev/null 2>&1 && command -v pveum >/dev/null 2>&1; then HA_PVE=1; fi

case "$MODO" in
  "") ;;
  desktop|--desktop) ;;
  lxc|--lxc|proxmox|--proxmox) [ "$HA_PVE" = 1 ] || fermati "questo non sembra un host Proxmox (servono root, pct e pveum)." ;;
  -h|--help) uso; exit 0 ;;
  *) uso >&2; fermati "opzione sconosciuta: $MODO" ;;
esac

if [ -z "$MODO" ]; then
  if [ "$HA_PVE" = 1 ]; then
    echo "Dove vuoi installare Condominio Koi?"
    echo "  1) Questo computer (desktop Linux, utente attuale, Python 3)"
    echo "  2) Host Proxmox (crea un LXC Debian dedicato)"
    read -r -p "Scelta [1]: " r || r=1
    r="${r:-1}"
    case "$r" in
      1) MODO=desktop ;;
      2) MODO=lxc ;;
      *) fermati "scelta non valida." ;;
    esac
  elif [ "$(id -u)" = 0 ]; then
    fermati "per il desktop Linux esegui lo script come utente normale; per l'LXC serve un host Proxmox con pct e pveum."
  else
    MODO=desktop
  fi
fi

case "$MODO" in
  desktop|--desktop) installa_desktop ;;
  lxc|--lxc|proxmox|--proxmox) installa_lxc ;;
esac
