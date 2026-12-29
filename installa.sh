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

fermati() { echo "$(L ERRORE ERROR): $*" >&2; exit 1; }
uso() {
  if [ "$LINGUA" = en ]; then
    cat <<'FINE'
Usage: bash installa.sh [--desktop | --lxc]

  --desktop   install for the current user in ~/.local/share/condominio-koi
              (needs Python 3.9 or later, not root)
  --lxc       create a Debian LXC on the Proxmox host (needs root)
  (none)      ask what to install, depending on the machine

KOI_LANG=it|en chooses the language.

LXC variables (the network ones are asked if missing):
  STORAGE=... BRIDGE=...   disk and bridge (e.g. STORAGE=local-zfs BRIDGE=vmbr1)
  IP_LXC=dhcp|IP/PREFIX    address of the LXC (e.g. IP_LXC=192.168.1.50/24)
  GATEWAY=IP               required with a static IP
  VLAN=1-4094              VLAN tag; empty = none
  DNS=IP                   if missing, the host's
  PVE_IP=IP                Proxmox address, if the bridge has no usable IPv4
FINE
    return
  fi
  cat <<'FINE'
Uso: bash installa.sh [--desktop | --lxc]

  --desktop   installa per l'utente attuale in ~/.local/share/condominio-koi
              (serve Python 3.9 o successivo, non root)
  --lxc       crea un LXC Debian sull'host Proxmox (serve root)
  (nessuna)   chiede cosa installare in base alla macchina

KOI_LANG=it|en sceglie la lingua.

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
# Lingua dei messaggi: KOI_LANG, altrimenti quella del sistema (italiano se non è impostata)
lingua_di_sistema() {
  local v="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  case "$v" in ''|C|C.*|POSIX|it*) echo it ;; *) echo en ;; esac
}
case "${KOI_LANG:-}" in it|en) LINGUA="$KOI_LANG" ;; *) LINGUA="$(lingua_di_sistema)" ;; esac
L() { if [ "$LINGUA" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
si() { case "$1" in s|S|si|sì|y|Y|yes) return 0 ;; *) return 1 ;; esac; }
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
    read -r -p "$(L "Indirizzo dell'LXC: Invio per il DHCP, oppure IP fisso con prefisso (es. 192.168.1.50/24): " "LXC address: Enter for DHCP, or a static IP with prefix (e.g. 192.168.1.50/24): ")" IP_LXC
  fi
  IP_LXC="${IP_LXC:-dhcp}"
  if [ "$IP_LXC" != dhcp ]; then
    valida_cidr "$IP_LXC" || fermati "$(L "indirizzo non valido: $IP_LXC (serve la forma 192.168.1.50/24)." "invalid address: $IP_LXC (expected form: 192.168.1.50/24).")"
    if [ -z "${GATEWAY:-}" ] && [ "$interattivo" = 1 ]; then read -r -p "$(L "Gateway (es. 192.168.1.1): " "Gateway (e.g. 192.168.1.1): ")" GATEWAY; fi
    [ -n "${GATEWAY:-}" ] || fermati "$(L "con un IP fisso serve il gateway (GATEWAY=...)." "a static IP needs a gateway (GATEWAY=...).")"
    stessa_rete "$IP_LXC" "$GATEWAY" || fermati "$(L "il gateway $GATEWAY non è un altro indirizzo della rete di $IP_LXC." "gateway $GATEWAY is not another address in the network of $IP_LXC.")"
    if [ -z "${DNS+x}" ] && [ "$interattivo" = 1 ]; then read -r -p "$(L "DNS (Invio: quello dell'host): " "DNS (Enter: same as the host): ")" DNS; fi
  else
    GATEWAY=''
  fi
  if [ -z "${VLAN+x}" ] && [ "$interattivo" = 1 ]; then read -r -p "$(L "VLAN (Invio: nessuna): " "VLAN (Enter: none): ")" VLAN; fi
  VLAN="${VLAN:-}"; DNS="${DNS:-}"
  [ -z "$VLAN" ] || valida_vlan "$VLAN" || fermati "$(L "VLAN non valida: $VLAN (da 1 a 4094)." "invalid VLAN: $VLAN (1 to 4094).")"
  [ -z "$DNS" ] || valida_ipv4 "$DNS" || fermati "$(L "DNS non valido: $DNS." "invalid DNS: $DNS.")"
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
  echo "$(L "  Caddyfile pronto: $3 (copialo sul server dove gira Caddy)" "  Caddyfile ready: $3 (copy it to the server running Caddy)")"
}

installa_desktop() {
  [ "$(id -u)" != 0 ] || fermati "$(L "per il desktop Linux esegui lo script come utente normale, senza sudo." "for a Linux desktop run the script as a normal user, without sudo.")"
  command -v python3 >/dev/null 2>&1 || fermati "$(L "serve Python 3.9 o successivo (es. sudo apt install python3)." "Python 3.9 or later is required (e.g. sudo apt install python3).")"
  python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)' || fermati "$(L "serve Python 3.9 o successivo." "Python 3.9 or later is required.")"
  for f in server.py index.html avvia.sh; do [ -f "$f" ] || fermati "$(L "manca $f nella stessa cartella." "$f is missing from this folder.")"; done

  DEST="${PREFIX:-$HOME/.local/share/condominio-koi}"
  CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/condominio-koi/config.json"
  APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  AUTOSTART="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"

  echo "$(L "Installo Condominio Koi in $DEST" "Installing Condominio Koi into $DEST")"
  mkdir -p "$DEST" "$(dirname "$CONFIG")" "$APP_DIR"
  install -m 644 server.py index.html "$DEST/"
  install -m 755 avvia.sh "$DEST/avvia.sh"
  [ -f "$CONFIG" ] && echo "$(L "Trovata configurazione: $CONFIG" "Found configuration: $CONFIG")"

  (cd "$DEST" && python3 server.py --configura "$CONFIG")
  salva_caddyfile "$DEST/server.py" "$CONFIG" "$(dirname "$CONFIG")/Caddyfile"

  cat >"$APP_DIR/condominio-koi.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Condominio Koi
Comment=Proxmox node dashboard
Comment[it]=Dashboard del nodo Proxmox
Exec=$DEST/avvia.sh
Path=$DEST
Terminal=true
Categories=System;Monitor;
StartupNotify=false
EOF
  chmod 644 "$APP_DIR/condominio-koi.desktop"

  if [ -t 0 ]; then
    read -r -p "$(L "Avviare Condominio Koi all'accesso? [s/N] " "Start Condominio Koi at login? [y/N] ")" r || r=''
    if si "$r"; then avvio_auto=1; else avvio_auto=0; fi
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
    echo "$(L "Avvio automatico attivato: $AUTOSTART/condominio-koi.desktop" "Autostart enabled: $AUTOSTART/condominio-koi.desktop")"
  fi

  echo
  echo "$(L "Fatto." "Done.")"
  echo "$(L "  Avvio:          $DEST/avvia.sh (oppure 'Condominio Koi' nel menu applicazioni)" "  Start:          $DEST/avvia.sh (or 'Condominio Koi' in the application menu)")"
  echo "$(L "  Configurazione: $CONFIG" "  Configuration:  $CONFIG")"
  echo "$(L "  Disinstallazione:" "  Uninstall:")"
  echo "    rm -rf '$DEST' '$APP_DIR/condominio-koi.desktop' '$CONFIG' '${AUTOSTART}/condominio-koi.desktop'"
}

installa_lxc() {
  [ "$(id -u)" = 0 ] || fermati "$(L "per l'LXC serve l'utente root." "the LXC needs the root user.")"
  command -v python3 >/dev/null 2>&1 || fermati "$(L "serve python3 su questo host." "python3 is required on this host.")"
  command -v pct >/dev/null 2>&1 && command -v pveum >/dev/null 2>&1 || fermati "$(L "questo non sembra un host Proxmox." "this does not look like a Proxmox host.")"
  for f in server.py index.html; do [ -f "$f" ] || fermati "$(L "manca $f nella stessa cartella." "$f is missing from this folder.")"; done

  local UTENTE='condominio@pve'
  local TOKEN='dashboard'
  local BRIDGE="${BRIDGE:-vmbr0}"
  local PORTA=8787
  local ARCH
  ARCH="$(dpkg --print-architecture)"
  [ -d "/sys/class/net/$BRIDGE" ] || fermati "$(L "il bridge $BRIDGE non esiste. Indicalo con BRIDGE=nome." "bridge $BRIDGE does not exist. Set it with BRIDGE=name.")"
  if pveum user list --output-format json | grep -q "\"$UTENTE\""; then
    fermati "$(L "l'utente $UTENTE esiste già: la dashboard sembra già installata. In fondo a LEGGIMI.md c'è come rimuoverla." "user $UTENTE already exists: the dashboard seems to be installed already. The end of GUIDE.md explains how to remove it.")"
  fi

  local STORAGE MODELLI MODELLO
  STORAGE="${STORAGE:-$(pvesm status --content rootdir | awk 'NR>1 && $3=="active" {print $1; exit}')}"
  MODELLI="$(pvesm status --content vztmpl | awk 'NR>1 && $3=="active" {print $1; exit}')"
  [ -n "$STORAGE" ] || fermati "$(L "nessuno spazio attivo per i dischi degli LXC." "no active storage for LXC disks.")"
  [ -n "$MODELLI" ] || fermati "$(L "nessuno spazio attivo per i modelli." "no active storage for templates.")"

  # Resti di un'installazione interrotta: si riconoscono da nome e descrizione, e si eliminano solo se spenti e con conferma
  local c VECCHIO
  for c in /etc/pve/local/lxc/*.conf; do
    [ -f "$c" ] || continue
    grep -q '^hostname: condominio$' "$c" && grep -q '^#Dashboard.*Condominio' "$c" || continue
    VECCHIO="$(basename "$c" .conf)"
    pct status "$VECCHIO" | grep -q stopped || fermati "$(L "l'LXC $VECCHIO \"condominio\" esiste già ed è acceso." "LXC $VECCHIO \"condominio\" already exists and is running.")"
    echo "$(L "Trovato l'LXC $VECCHIO \"condominio\", spento, rimasto da un'installazione non riuscita." "Found LXC $VECCHIO \"condominio\", stopped, left over from a failed installation.")"
    read -r -p "$(L "Elimino per sempre l'LXC $VECCHIO e ricomincio? [s/N] " "Permanently delete LXC $VECCHIO and start over? [y/N] ")" r
    si "$r" || { echo "$(L "Non ho toccato nulla." "Nothing was changed.")"; exit 0; }
    pct destroy "$VECCHIO"
  done
  local CTID
  CTID="$(pvesh get /cluster/nextid | tr -d '"')"

  # Rete dell'LXC: DHCP o indirizzo fisso, VLAN facoltativa
  chiedi_rete
  if [ "$IP_LXC" != dhcp ] && ping -c1 -W1 "${IP_LXC%/*}" >/dev/null 2>&1; then
    fermati "$(L "l'indirizzo ${IP_LXC%/*} risponde già: scegline uno libero." "address ${IP_LXC%/*} already answers: choose a free one.")"
  fi

  # Indirizzo dell'host sul bridge e impronta del certificato, letta dal file locale
  local IP CERT IMPRONTA
  IP="${PVE_IP:-$(ip -4 -o addr show dev "$BRIDGE" | awk '{split($4,a,"/"); print a[1]; exit}')}"
  [ -n "$IP" ] || fermati "$(L "il bridge $BRIDGE non ha un indirizzo IPv4. Indica quello di Proxmox con PVE_IP=..." "bridge $BRIDGE has no IPv4 address. Give the Proxmox one with PVE_IP=...")"
  valida_ipv4 "$IP" || fermati "$(L "indirizzo di Proxmox non valido: $IP" "invalid Proxmox address: $IP")"
  CERT=/etc/pve/local/pveproxy-ssl.pem; [ -f "$CERT" ] || CERT=/etc/pve/local/pve-ssl.pem
  IMPRONTA="$(openssl x509 -in "$CERT" -noout -fingerprint -sha256 | cut -d= -f2)"

  if [ "$LINGUA" = en ]; then
    cat <<RIEPILOGO

About to create:
  LXC $CTID "condominio" (Debian, unprivileged, 1 core, 256 MB, 2 GB disk on $STORAGE)
  network: bridge $BRIDGE, address $IP_LXC${GATEWAY:+, gateway $GATEWAY}${VLAN:+, VLAN $VLAN}${DNS:+, DNS $DNS}
  Proxmox read at https://$IP:8006
  user $UTENTE with a read-only token (role PVEAuditor)

Right after, I will ask how you want to reach the dashboard
(local only, LAN, Caddy, ZeroTier, Tailscale or manual mode) and set the password.
RIEPILOGO
  else
    cat <<RIEPILOGO

Sto per creare:
  LXC $CTID "condominio" (Debian, senza privilegi, 1 core, 256 MB, disco 2 GB su $STORAGE)
  rete: bridge $BRIDGE, indirizzo $IP_LXC${GATEWAY:+, gateway $GATEWAY}${VLAN:+, VLAN $VLAN}${DNS:+, DNS $DNS}
  Proxmox letto su https://$IP:8006
  utente $UTENTE con un token in sola lettura (ruolo PVEAuditor)

Subito dopo ti chiederò come vuoi raggiungere la dashboard
(solo locale, LAN, Caddy, ZeroTier, Tailscale o modalità manuale) e imposterò la password.
RIEPILOGO
  fi
  local r
  read -r -p "$(L "Procedo? [s/N] " "Proceed? [y/N] ")" r; si "$r" || { echo "$(L "Non ho creato nulla." "Nothing was created.")"; exit 0; }

  echo "$(L "Cerco il modello Debian..." "Looking for the Debian template...")"
  pveam update >/dev/null
  MODELLO="$(pveam available --section system | awk -v a="_$ARCH[.]" '$2 ~ /^debian-1[23]-standard/ && $2 ~ a {print $2}' | sort -V | tail -1)"
  [ -n "$MODELLO" ] || fermati "$(L "modello Debian per $ARCH non trovato." "Debian template for $ARCH not found.")"
  pveam list "$MODELLI" | grep -q "$MODELLO" || pveam download "$MODELLI" "$MODELLO"

  echo "$(L "Creo l'LXC $CTID..." "Creating LXC $CTID...")"
  local OPZIONI_DNS=()
  [ -z "$DNS" ] || OPZIONI_DNS=(--nameserver "$DNS")
  pct create "$CTID" "$MODELLI:vztmpl/$MODELLO" --hostname condominio --unprivileged 1 --features nesting=1 \
    --cores 1 --memory 256 --swap 256 --rootfs "$STORAGE:2" --net0 "$(rete_lxc "$BRIDGE")" "${OPZIONI_DNS[@]}" \
    --onboot 1 --description "Dashboard Condominio Koi"
  pct start "$CTID"
  echo "$(L "Aspetto la rete..." "Waiting for the network...")"
  local INDIRIZZO=''
  for _ in $(seq 40); do
    INDIRIZZO="$(pct exec "$CTID" -- hostname -I 2>/dev/null | tr ' ' '\n' | awk '/^[0-9]+\./ && !v {v=$0} END {print v}')" || true
    [ -n "$INDIRIZZO" ] && break; sleep 1
  done
  [ -n "$INDIRIZZO" ] || fermati "$(L "l'LXC $CTID non ha un indirizzo IPv4: controlla DHCP, bridge e VLAN." "LXC $CTID has no IPv4 address: check DHCP, bridge and VLAN.")"
  pct exec "$CTID" -- sh -c 'command -v python3 >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3; }' ||
    fermati "$(L "non riesco a installare python3 nell'LXC $CTID: controlla gateway e DNS. Poi 'pct stop $CTID' e rilancia." "cannot install python3 in LXC $CTID: check gateway and DNS. Then 'pct stop $CTID' and run again.")"
  pct exec "$CTID" -- python3 -c 'import socket,sys; socket.create_connection((sys.argv[1], 8006), 8).close()' "$IP" 2>/dev/null ||
    fermati "$(L "l'LXC $CTID non raggiunge Proxmox su $IP:8006: controlla VLAN, gateway e firewall. Poi 'pct stop $CTID' e rilancia." "LXC $CTID cannot reach Proxmox at $IP:8006: check VLAN, gateway and firewall. Then 'pct stop $CTID' and run again.")"

  echo "$(L "Creo il token in sola lettura..." "Creating the read-only token...")"
  pveum user add "$UTENTE" --comment "$(L "Dashboard Condominio, sola lettura" "Condominio dashboard, read only")"
  pveum acl modify / --users "$UTENTE" --roles PVEAuditor
  # Il segreto passa dal comando al file, senza comparire sullo schermo
  TMP_CONFIG="$(mktemp)"; chmod 600 "$TMP_CONFIG"
  pveum user token add "$UTENTE" "$TOKEN" --privsep 1 --output-format json |
    python3 -c 'import json,sys; url,imp,porta,ut,ct=sys.argv[1:]; s=json.load(sys.stdin)["value"]; json.dump({"url":url,"impronta":imp,"porta":int(porta),"token":ut+"="+s,"proprio":int(ct)},sys.stdout)' \
    "https://$IP:8006" "$IMPRONTA" "$PORTA" "$UTENTE!$TOKEN" "$CTID" >"$TMP_CONFIG" 2>/dev/null ||
    fermati "$(L "creazione del token non riuscita." "token creation failed.")"
  pveum acl modify / --tokens "$UTENTE!$TOKEN" --roles PVEAuditor

  echo
  echo "$(L "Configuro l'accesso..." "Setting up access...")"
  python3 server.py --configura "$TMP_CONFIG"

  local ASCOLTO NOME_PRIVATO
  ASCOLTO="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("ascolto","locale"))' "$TMP_CONFIG")"
  NOME_PRIVATO="$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("nomi") or [""])[0])' "$TMP_CONFIG")"

  salva_caddyfile ./server.py "$TMP_CONFIG" "$PWD/Caddyfile.condominio"

  echo "$(L "Copio la dashboard..." "Copying the dashboard...")"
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

  echo "$(L "Controllo..." "Checking...")"
  sleep 3
  pct exec "$CTID" -- python3 -c '
import json, sys, urllib.request, urllib.error
T = lambda it, en: en if sys.argv[1] == "en" else it
try:
    with urllib.request.urlopen("http://127.0.0.1:8787/api/state", timeout=30) as r:
        d = json.load(r)
        print(T("Letti %d tra LXC e VM.", "Read %d LXC and VMs.") % len(d["guests"]) if d.get("ok") else T("La dashboard risponde, ma: ", "The dashboard responds, but: ") + str(d.get("error")))
except urllib.error.HTTPError as e:
    print(T("Dashboard attiva: il login e richiesto.", "Dashboard up: login required.") if e.code == 401 else T("La dashboard risponde con HTTP %d.", "The dashboard answers with HTTP %d.") % e.code)
except Exception as e:
    print(T("Controllo non riuscito:", "Check failed:"), e)
' "$LINGUA" || true
  echo
  echo "$(L "Fatto. L'LXC è il numero $CTID." "Done. The LXC is number $CTID.")"
  case "$ASCOLTO" in
    locale)
      echo "$(L "  Backend in ascolto solo in locale dentro l'LXC: http://127.0.0.1:$PORTA/" "  Backend listening only locally inside the LXC: http://127.0.0.1:$PORTA/")"
      echo "$(L "  Per l'accesso da fuori: Caddy locale (opzione 3), ZeroTier (4), Tailscale (5/6) oppure modalità manuale (7) nel wizard." "  For outside access: local Caddy (option 3), ZeroTier (4), Tailscale (5/6) or manual mode (7) in the wizard.")"
      ;;
    rete)
      echo "$(L "  Apri: http://$INDIRIZZO:$PORTA/ (la password è quella appena impostata)" "  Open: http://$INDIRIZZO:$PORTA/ (with the password you just set)")"
      ;;
    *)
      echo "$(L "  Apri: http://$ASCOLTO:$PORTA/" "  Open: http://$ASCOLTO:$PORTA/")"
      ;;
  esac
  if [ -n "$NOME_PRIVATO" ]; then
    echo "$(L "  Nome ammesso nel controllo Host: $NOME_PRIVATO" "  Name allowed by the Host check: $NOME_PRIVATO")"
    if [ "$ASCOLTO" = locale ]; then
      echo "$(L "  Il backend è in locale: Caddy o Tailscale Serve devono girare nella stessa macchina (LXC) e inoltrare verso 127.0.0.1:$PORTA." "  The backend is local: Caddy or Tailscale Serve must run on the same machine (LXC) and forward to 127.0.0.1:$PORTA.")"
    else
      echo "$(L "  Il backend ascolta su $ASCOLTO:$PORTA: Caddy o il proxy deve raggiungere quell'indirizzo (via VPN)." "  The backend listens on $ASCOLTO:$PORTA: Caddy or the proxy must reach that address (via VPN).")"
    fi
  fi
}

MODO="${1:-}"
HA_PVE=0
if [ "$(id -u)" = 0 ] && command -v pct >/dev/null 2>&1 && command -v pveum >/dev/null 2>&1; then HA_PVE=1; fi

case "$MODO" in
  "") ;;
  desktop|--desktop) ;;
  lxc|--lxc|proxmox|--proxmox) [ "$HA_PVE" = 1 ] || fermati "$(L "questo non sembra un host Proxmox (servono root, pct e pveum)." "this does not look like a Proxmox host (root, pct and pveum are required).")" ;;
  -h|--help) uso; exit 0 ;;
  *) uso >&2; fermati "$(L "opzione sconosciuta: $MODO" "unknown option: $MODO")" ;;
esac

# Da terminale, senza KOI_LANG, la lingua si sceglie qui; la eredita anche server.py
if [ -t 0 ] && [ -z "${KOI_LANG:-}" ]; then
  d=1; [ "$LINGUA" = it ] || d=2
  read -r -p "Lingua / Language: 1) Italiano  2) English [$d]: " r || r=''
  case "${r:-$d}" in 1) LINGUA=it ;; *) LINGUA=en ;; esac
fi
export KOI_LANG="$LINGUA"

if [ -z "$MODO" ]; then
  if [ "$HA_PVE" = 1 ]; then
    echo "$(L "Dove vuoi installare Condominio Koi?" "Where do you want to install Condominio Koi?")"
    echo "$(L "  1) Questo computer (desktop Linux, utente attuale, Python 3)" "  1) This computer (Linux desktop, current user, Python 3)")"
    echo "$(L "  2) Host Proxmox (crea un LXC Debian dedicato)" "  2) Proxmox host (creates a dedicated Debian LXC)")"
    read -r -p "$(L "Scelta [1]: " "Choice [1]: ")" r || r=1
    r="${r:-1}"
    case "$r" in
      1) MODO=desktop ;;
      2) MODO=lxc ;;
      *) fermati "$(L "scelta non valida." "invalid choice.")" ;;
    esac
  elif [ "$(id -u)" = 0 ]; then
    fermati "$(L "per il desktop Linux esegui lo script come utente normale; per l'LXC serve un host Proxmox con pct e pveum." "for a Linux desktop run the script as a normal user; the LXC needs a Proxmox host with pct and pveum.")"
  else
    MODO=desktop
  fi
fi

case "$MODO" in
  desktop|--desktop) installa_desktop ;;
  lxc|--lxc|proxmox|--proxmox) installa_lxc ;;
esac
