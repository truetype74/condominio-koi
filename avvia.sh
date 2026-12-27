#!/bin/bash
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Condominio Koi - avvio su desktop Linux. Apre il browser e tiene acceso il backend.
set -euo pipefail
QUI="$(cd "$(dirname "$0")" && pwd)"
CONFIG="${COND_CONFIG:-$HOME/.config/condominio-koi/config.json}"
if [ ! -f "$CONFIG" ]; then
  echo "Configurazione non trovata: $CONFIG" >&2
  echo "Esegui prima: bash installa.sh" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "Serve Python 3.9 o successivo." >&2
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
