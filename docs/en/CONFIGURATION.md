# Configuration

[Italiano](../CONFIGURAZIONE.md)

The same keys apply to `server.py` (Linux desktop, LXC) and `server.ps1` (Windows), unless noted. The file is JSON: on Windows `%APPDATA%\CondominioKoi\config.json`, on Linux `/etc/condominio/config.json` (LXC) or `~/.config/condominio-koi/config.json` (desktop). Key names are Italian.

## Main keys

| Key | Required | Meaning |
|---|---|---|
| `url` | yes | Proxmox address, `https` only, e.g. `https://192.168.1.10:8006` |
| `impronta` | yes | SHA-256 fingerprint of the Proxmox certificate |
| `token` | yes | Proxmox API token with the `PVEAuditor` role. Encrypted with DPAPI on Windows, plain text on Linux (file mode `600`) |
| `nodo` | no | show only this node; if missing, in a cluster you choose in the page |
| `lingua` | no | `it` or `en`: language of command line messages and logs. Written by the wizard; `KOI_LANG` wins. The page has its own choice, in the browser |
| `porta` | no | HTTP port, default `8787` (`server.py`; on Windows use `-Porta`) |
| `ascolto` | no | listen address: `locale` = `127.0.0.1` only; `rete` = all interfaces; or an explicit IP. Default: `rete` in `server.py`, `locale` in `server.ps1` |
| `nomi` | no | other accepted host names besides IPs, `localhost`, `*.local`, `*.lan`, `*.home.arpa`, `*.internal` |
| `fidati_proxy` | no | `true` only with a trusted proxy in front: enables `X-Forwarded-For` for the attempt limit and `X-Forwarded-Proto: https` for the `Secure` cookie |
| `accesso` | no | authentication section, below |
| `comandi` | no | `true` enables the power levers (`root@pam` password for every action). Default: disabled |
| `bloccati` | no | numbers of machines with locked levers, e.g. `[100, 105]`. Machines with the `koi-bloccato` tag are locked too |
| `proprio` | no | number of the dashboard's LXC, always locked; written by `installa.sh` and `aggiorna.sh` |
| `comandi_http` | no | `true` accepts commands over HTTP from other computers: **the root password travels in clear text**. Set by hand only |

Without `accesso` there is no login.

## The `accesso` section

```json
"accesso": {
  "password": "pbkdf2_sha256$600000$...$...",
  "totp": "",
  "sessione_ore": 12,
  "tentativi": 5,
  "blocco_minuti": 15,
  "token": [{"nome": "homeassistant", "hash": "..."}]
}
```

| Key | Default | Meaning |
|---|---|---|
| `password` | empty | PBKDF2-HMAC-SHA256 hash, set with the commands below |
| `totp` | empty | Base32 secret for the 6-digit code; empty = off |
| `sessione_ore` | `12` | session cookie lifetime, in hours |
| `tentativi` | `5` | wrong attempts before a temporary block |
| `blocco_minuti` | `15` | block duration, in minutes |
| `token` | `[]` | read-only API tokens for scripts; only the SHA-256 hash is stored |

Sessions live in memory: after a backend restart you log in again. TOTP codes are accepted with ±30 seconds of tolerance.

## Wizard and commands

Guided setup: `python3 server.py --configura [path]`. Single changes, on Linux/LXC:

```bash
python3 server.py --password              # set or change the password
python3 server.py --comandi               # enable the levers and choose locked machines
python3 server.py --totp                  # turn TOTP on and print secret + URI
python3 server.py --totp-nuovo            # new secret
python3 server.py --totp-off              # turn TOTP off
python3 server.py --token-api name        # create an API token (shown once)
python3 server.py --revoca-token name     # revoke it
python3 server.py --caddyfile             # print the Caddyfile for the configured names
python3 server.py --token-api home /etc/condominio/config.json
```

Inside the LXC:

```bash
sudo -u condominio python3 /opt/condominio/server.py --password /etc/condominio/config.json
systemctl restart condominio
```

On Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -ImpostaPassword
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -Comandi
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -DisattivaPassword
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -Totp
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -TotpOff
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -TokenApi homeassistant
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -RevocaToken homeassistant
```

Using an API token (add `-H "X-Lingua: en"` for error messages in English):

```bash
curl -H "Authorization: Bearer YOUR_TOKEN" http://127.0.0.1:8787/api/state
```

## Access scenarios

| Scenario (wizard option) | `ascolto` | Password | `fidati_proxy` | `nomi` |
|---|---|---|---|---|
| 1. This computer only | `locale` | optional | `false` | — |
| 2. Home network (LAN) | `rete` | required | `false` | — |
| 3. Caddy on the same machine | `locale` | required (+ TOTP) | `true` | public domain |
| 4. Caddy elsewhere + ZeroTier | ZeroTier IP | required (+ TOTP) | `true` | public domain |
| 5. Caddy elsewhere + Tailscale | Tailscale IP (`100.x.y.z`) | required (+ TOTP) | `true` | public domain |
| 6. Tailscale Serve | `locale` | required (+ TOTP) | `true` | `*.ts.net` name |
| 7. Manual / expert | `locale`, `rete` or IP | required if exposed | only with a trusted proxy | configured names |

### Caddy

```caddyfile
condominio.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

With Caddy on another server, replace `127.0.0.1` with the backend's VPN address and check from that server that `curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://VPN_IP:8787/api/state` returns `401`. If Caddy runs in Docker and cannot reach the address, use `network_mode: host`.

On Linux, if the backend starts before ZeroTier, add a systemd drop-in:

```ini
# /etc/systemd/system/condominio.service.d/10-zerotier.conf
[Unit]
After=zerotier-one.service
Wants=zerotier-one.service
```

Then `systemctl daemon-reload && systemctl restart condominio`.

### Tailscale Serve

```bash
tailscale up
tailscale serve --bg 8787
tailscale serve status
```

Put the exact name shown by `tailscale serve status` in `nomi`.

### Listening on the LAN on Windows

As Administrator:

```powershell
netsh http add urlacl url=http://+:8787/ user=UserName
New-NetFirewallRule -DisplayName "Condominio Koi" -Direction Inbound -LocalPort 8787 -Protocol TCP -Action Allow
```

**Common rule:** never expose the Proxmox API (port 8006) or forward the Proxmox token: the proxy talks only to the backend on port 8787.
