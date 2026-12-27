#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Condominio Koi - installazione. Si lancia sull'host Proxmox, come root.
# Crea: l'utente condominio@pve con un token in sola lettura (PVEAuditor) e un LXC Debian con la dashboard.
# Non tocca gli LXC e le VM esistenti. Per scegliere: STORAGE=... BRIDGE=... bash installa.sh
set -euo pipefail
cd "$(dirname "$0")"

UTENTE='condominio@pve'
TOKEN='dashboard'
BRIDGE="${BRIDGE:-vmbr0}"
PORTA=8787
ARCH="$(dpkg --print-architecture)"
fermati() { echo "ERRORE: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fermati "serve l'utente root."
command -v pct >/dev/null && command -v pveum >/dev/null || fermati "questo non sembra un host Proxmox."
for f in server.py index.html; do [ -f "$f" ] || fermati "manca $f nella stessa cartella."; done
[ -d "/sys/class/net/$BRIDGE" ] || fermati "il bridge $BRIDGE non esiste. Indicalo con BRIDGE=nome."
if pveum user list --output-format json | grep -q "\"$UTENTE\""; then
  fermati "l'utente $UTENTE esiste già: la dashboard sembra già installata. In fondo a LEGGIMI.md c'è come rimuoverla."
fi

STORAGE="${STORAGE:-$(pvesm status --content rootdir | awk 'NR>1 && $3=="active" {print $1; exit}')}"
MODELLI="$(pvesm status --content vztmpl | awk 'NR>1 && $3=="active" {print $1; exit}')"
[ -n "$STORAGE" ] || fermati "nessuno spazio attivo per i dischi degli LXC."
[ -n "$MODELLI" ] || fermati "nessuno spazio attivo per i modelli."
# Resti di un'installazione interrotta: si riconoscono da nome e descrizione, e si eliminano solo se spenti e con conferma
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
CTID="$(pvesh get /cluster/nextid | tr -d '"')"

# Indirizzo dell'host sul bridge e impronta del certificato, letta dal file locale
IP="$(ip -4 -o addr show dev "$BRIDGE" | awk '{split($4,a,"/"); print a[1]; exit}')"
[ -n "$IP" ] || fermati "il bridge $BRIDGE non ha un indirizzo IPv4."
CERT=/etc/pve/local/pveproxy-ssl.pem; [ -f "$CERT" ] || CERT=/etc/pve/local/pve-ssl.pem
IMPRONTA="$(openssl x509 -in "$CERT" -noout -fingerprint -sha256 | cut -d= -f2)"

cat <<RIEPILOGO

Sto per creare:
  LXC $CTID "condominio" (Debian, senza privilegi, 1 core, 256 MB, disco 2 GB su $STORAGE, rete $BRIDGE con DHCP)
  utente $UTENTE con un token in sola lettura (ruolo PVEAuditor)
La pagina sarà visibile, senza password, a chi è collegato alla tua rete di casa.
RIEPILOGO
read -r -p "Procedo? [s/N] " r; [ "$r" = s ] || [ "$r" = S ] || { echo "Non ho creato nulla."; exit 0; }

echo "Cerco il modello Debian..."
pveam update >/dev/null
MODELLO="$(pveam available --section system | awk -v a="_$ARCH[.]" '$2 ~ /^debian-1[23]-standard/ && $2 ~ a {print $2}' | sort -V | tail -1)"
[ -n "$MODELLO" ] || fermati "modello Debian per $ARCH non trovato."
pveam list "$MODELLI" | grep -q "$MODELLO" || pveam download "$MODELLI" "$MODELLO"

echo "Creo l'LXC $CTID..."
pct create "$CTID" "$MODELLI:vztmpl/$MODELLO" --hostname condominio --unprivileged 1 --features nesting=1 \
  --cores 1 --memory 256 --swap 256 --rootfs "$STORAGE:2" --net0 "name=eth0,bridge=$BRIDGE,ip=dhcp" \
  --onboot 1 --description "Dashboard Condominio Koi"
pct start "$CTID"
echo "Aspetto la rete..."
INDIRIZZO=''
for _ in $(seq 40); do
  INDIRIZZO="$(pct exec "$CTID" -- hostname -I 2>/dev/null | tr ' ' '\n' | awk '/^[0-9]+\./ && !v {v=$0} END {print v}')" || true
  [ -n "$INDIRIZZO" ] && break; sleep 1
done
[ -n "$INDIRIZZO" ] || fermati "l'LXC $CTID non ha ricevuto un indirizzo dal DHCP."
pct exec "$CTID" -- sh -c 'command -v python3 >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3; }'

echo "Creo il token in sola lettura..."
pveum user add "$UTENTE" --comment "Dashboard Condominio, sola lettura"
pveum acl modify / --users "$UTENTE" --roles PVEAuditor
# Il segreto passa dal comando al file, senza comparire sullo schermo
TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT; chmod 600 "$TMP"
pveum user token add "$UTENTE" "$TOKEN" --privsep 1 --output-format json |
  python3 -c 'import json,sys; url,imp,porta,ut=sys.argv[1:]; s=json.load(sys.stdin)["value"]; json.dump({"url":url,"impronta":imp,"porta":int(porta),"token":ut+"="+s},sys.stdout)' \
  "https://$IP:8006" "$IMPRONTA" "$PORTA" "$UTENTE!$TOKEN" >"$TMP" 2>/dev/null ||
  fermati "creazione del token non riuscita."
pveum acl modify / --tokens "$UTENTE!$TOKEN" --roles PVEAuditor

echo "Copio la dashboard..."
SERVIZIO="$(mktemp)"; trap 'rm -f "$TMP" "$SERVIZIO"' EXIT
cat >"$SERVIZIO" <<'UNITA'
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
pct push "$CTID" "$SERVIZIO" /etc/systemd/system/condominio.service --perms 644
pct push "$CTID" "$TMP" /etc/condominio/config.json --perms 600
pct exec "$CTID" -- chown condominio:condominio /etc/condominio/config.json
pct exec "$CTID" -- systemctl daemon-reload
pct exec "$CTID" -- systemctl enable --now condominio.service

echo "Controllo..."
sleep 3
pct exec "$CTID" -- python3 -c 'import json,urllib.request as u; d=json.load(u.urlopen("http://127.0.0.1:8787/api/state",timeout=30)); print("Letti %d tra LXC e VM." % len(d["guests"]) if d["ok"] else "La dashboard risponde, ma: "+d["error"])'
echo
echo "Fatto. Apri: http://$INDIRIZZO:$PORTA/"
