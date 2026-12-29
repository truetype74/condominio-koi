#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Condominio Koi - avvio su desktop Linux. Apre il browser e tiene acceso il backend.
set -euo pipefail
QUI="$(cd "$(dirname "$0")" && pwd)"
CONFIG="${COND_CONFIG:-$HOME/.config/condominio-koi/config.json}"
# Lingua dei messaggi: KOI_LANG, altrimenti quella del sistema (italiano se non è impostata)
lingua_di_sistema() {
  local v="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  case "$v" in ''|C|C.*|POSIX|it*) echo it ;; *) echo en ;; esac
}
case "${KOI_LANG:-}" in it|en) LINGUA="$KOI_LANG" ;; *) LINGUA="$(lingua_di_sistema)" ;; esac
L() { if [ "$LINGUA" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
if [ ! -f "$CONFIG" ]; then
  echo "$(L "Configurazione non trovata: $CONFIG" "Configuration not found: $CONFIG")" >&2
  echo "$(L "Esegui prima: bash installa.sh" "Run first: bash installa.sh")" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "$(L "Serve Python 3.9 o successivo." "Python 3.9 or later is required.")" >&2
  exit 1
fi
# Dopo un attimo apre l'indirizzo giusto (locale, rete o IP configurato)
if [ "${1:-}" != "--senza-browser" ]; then
  python3 - "$CONFIG" <<'PY' &
import json
import sys
import time
import webbrowser

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        cfg = json.load(f)
    ascolto = str(cfg.get("ascolto", "locale"))
    host = "127.0.0.1" if ascolto in ("locale", "rete") else ascolto
    porta = int(cfg.get("porta", 8787))
    time.sleep(1.2)
    webbrowser.open(f"http://{host}:{porta}/")
except Exception:
    pass
PY
fi
exec python3 "$QUI/server.py" "$CONFIG"
