# Configurazione

[English](en/CONFIGURATION.md)

Le stesse chiavi valgono per `server.py` (Linux desktop, LXC) e `server.ps1` (Windows), salvo dove indicato. Il file è JSON; su Windows si trova in `%APPDATA%\CondominioKoi\config.json`, su Linux in `/etc/condominio/config.json` (LXC) oppure `~/.config/condominio-koi/config.json` (desktop).

## Chiavi principali

| Chiave | Obbligatoria | Significato |
|---|---|---|
| `url` | sì | indirizzo di Proxmox, solo `https`, es. `https://192.168.1.10:8006` |
| `impronta` | sì | SHA-256 del certificato di Proxmox |
| `token` | sì | token API Proxmox con ruolo `PVEAuditor`. **Su Windows è cifrato con DPAPI**, su Linux è in chiaro (file con permessi `600`) |
| `nodo` | no | se indicato si vede solo quel nodo; se manca, in un cluster si sceglie nella pagina e si parte da quello che risponde |
| `lingua` | no | `it` o `en`: lingua dei messaggi a riga di comando e nei log. La scrive il wizard; `KOI_LANG` ha la precedenza. La pagina ha la sua scelta, nel browser |
| `porta` | no | porta HTTP, default `8787` (`server.py`; su Windows usare `-Porta`) |
| `ascolto` | no | `locale` = solo `127.0.0.1`/`localhost`; `rete` = tutte le interfacce; oppure un IP esplicito. Default: `rete` in `server.py` (compatibilità con gli LXC esistenti), `locale` in `server.ps1` |
| `nomi` | no | altri nomi host accettati oltre a IP, `localhost`, `*.local`, `*.lan`, `*.home.arpa`, `*.internal` |
| `fidati_proxy` | no | `true` solo se davanti c'è un proxy fidato (Caddy sulla stessa macchina, Caddy su un altro server via ZeroTier o Tailscale, Tailscale Serve): abilita `X-Forwarded-For` per il limite tentativi e `X-Forwarded-Proto: https` per il cookie `Secure` |
| `accesso` | no | sezione di autenticazione, descritta sotto |
| `comandi` | no | `true` abilita le levette di accensione, spegnimento e riavvio (password di `root@pam` a ogni azione). Default: disattivate |
| `bloccati` | no | numeri delle macchine con le levette bloccate, es. `[100, 105]`. Bloccate anche quelle con il tag Proxmox `koi-bloccato` |
| `proprio` | no | numero dell'LXC della dashboard, sempre bloccato; lo scrivono `installa.sh` e `aggiorna.sh` |
| `comandi_http` | no | `true` accetta i comandi anche in HTTP da altri computer: **la password di root viaggia in chiaro**. Si scrive solo a mano |

Senza `accesso` (o con `password` vuota e nessun token API) la dashboard funziona come prima, senza login.

## Sezione `accesso`

```json
"accesso": {
  "password": "pbkdf2_sha256$600000$...$...",
  "totp": "",
  "sessione_ore": 12,
  "tentativi": 5,
  "blocco_minuti": 15,
  "token": [
    {"nome": "homeassistant", "hash": "..."}
  ]
}
```

| Chiave | Default | Significato |
|---|---|---|
| `password` | vuota | hash PBKDF2-HMAC-SHA256; si imposta con i comandi sotto, mai in chiaro |
| `totp` | vuota | segreto Base32 per il codice a 6 cifre; vuoto = disattivato |
| `sessione_ore` | `12` | durata del cookie di sessione |
| `tentativi` | `5` | tentativi sbagliati prima del blocco temporaneo |
| `blocco_minuti` | `15` | durata del blocco |
| `token` | `[]` | token API in sola lettura per script; si salva solo l'hash SHA-256, il valore si vede una sola volta |

Le sessioni sono in memoria: dopo un riavvio del backend serve rifare il login. I token TOTP sono accettati con ±30 secondi di tolleranza.

## Wizard e comandi

La configurazione guidata si avvia con `python3 server.py --configura [percorso]`: chiede Proxmox (se manca), dove esporre la dashboard, password e TOTP facoltativo. La usano `installa.sh`, `installa-windows.ps1` e il primo avvio dell'LXC; si può rilanciare quando serve, conservando quello che già c'è.

Per modifiche singole, su Linux/LXC (`server.py`), con configurazione predefinita oppure indicando il percorso come ultimo argomento (per `--token-api` e `--revoca-token` il nome viene prima del percorso facoltativo):

```bash
python3 server.py --password              # imposta/cambia password
python3 server.py --comandi               # abilita le levette e sceglie le macchine bloccate
python3 server.py --totp                  # attiva TOTP e stampa segreto + URI
python3 server.py --totp-nuovo            # rigenera il segreto
python3 server.py --totp-off              # disattiva TOTP
python3 server.py --token-api nome        # crea un token API (mostrato una volta)
python3 server.py --revoca-token nome     # revoca il token
python3 server.py --caddyfile             # stampa il Caddyfile per i nomi configurati
python3 server.py --password /etc/condominio/config.json
python3 server.py --token-api casa /etc/condominio/config.json
```

Dentro l'LXC, se il file è di `condominio`:

```bash
sudo -u condominio python3 /opt/condominio/server.py --password /etc/condominio/config.json
systemctl restart condominio
```

Su Windows (da PowerShell o tramite `Avvia.cmd ...`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -ImpostaPassword
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -Comandi
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -DisattivaPassword
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -Totp
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -TotpOff
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -TokenApi homeassistant
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -RevocaToken homeassistant
```

I token API si usano così:

```bash
curl -H "Authorization: Bearer IL_TUO_TOKEN" http://127.0.0.1:8787/api/state
```

## Percorsi tipici

Il wizard di installazione (`installa.sh`, `installa-windows.ps1` o `server.py --configura`) propone queste scelte:

1. solo questo computer;
2. rete di casa / LAN;
3. Caddy/HTTPS sulla stessa macchina;
4. Caddy su un altro server via ZeroTier;
5. Caddy su un altro server via Tailscale;
6. Tailscale Serve sulla stessa macchina (le opzioni 5 e 6 restano selezionabili anche se `tailscale` non risulta installato, con avviso);
7. altro / configurazione manuale per l'utente esperto.

### 1. Solo questo PC

- Linux desktop: `"ascolto": "locale"`, password facoltativa.
- Windows: `"ascolto": "locale"` (predefinito), password facoltativa.

### 2. Rete di casa (LAN)

- Linux/LXC: `"ascolto": "rete"` e **password obbligatoria**.
- Windows: `"ascolto": "rete"`. Per far ascoltare `HttpListener` oltre localhost serve un privilegio o una prenotazione URL, da Amministratore:

```powershell
netsh http add urlacl url=http://+:8787/ user=NomeUtente
New-NetFirewallRule -DisplayName "Condominio Koi" -Direction Inbound -LocalPort 8787 -Protocol TCP -Action Allow
```

### 3. Caddy/HTTPS sulla stessa macchina (opzione 3)

Caddy fa da reverse proxy con certificato HTTPS automatico; il backend resta in locale.

```caddyfile
condominio.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Configurazione del backend: `"ascolto": "locale"`, `"fidati_proxy": true`, `"nomi": ["condominio.example.com"]`, password (e TOTP consigliato).

**Avvertenze:** porte 80/443 raggiungibili da internet e DNS del dominio verso la macchina di Caddy; non aprire 8787 né la 8006 di Proxmox. Se Caddy gira in Docker, un container in rete bridge non vede `127.0.0.1`: usa `network_mode: host`.

### 4. Caddy su un altro server via ZeroTier (opzione 4)

Caddy sta su un'altra macchina (un VPS, una macchina in ufficio, casa di un amico...) e raggiunge il backend attraverso ZeroTier, senza aprire porte sul router di casa.

1. Collega backend e server con Caddy alla stessa rete ZeroTier (per esempio `casa`): installa `zerotier-one` su entrambe, esegui `zerotier-cli join ID_RETE` e autorizza i due nodi nel controller (per esempio ztncui). Nella rete `casa` prendono indirizzi `10.147.20.x`.
2. Sul backend, prendi il suo indirizzo ZeroTier: `ip -4 addr show` sull'interfaccia `zt*`.
3. Configura il backend con `"ascolto": "10.147.20.20"` (o l'IP scelto: così ascolta solo su ZeroTier, non sulla LAN), `"fidati_proxy": true`, `"nomi": ["condominio.example.com"]`, password e TOTP. Il wizard lo propone con l'opzione 4.
4. Sul server con Caddy:

```caddyfile
condominio.example.com {
    reverse_proxy 10.147.20.20:8787
}
```

**Avvertenze:** verifica dal server Caddy `curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://10.147.20.20:8787/api/state` (deve dare `401`). Se Caddy è in Docker e non raggiunge l'IP ZeroTier, usa `network_mode: host`. Su Linux, se il backend parte prima di ZeroTier, aggiungi un drop-in systemd:

```ini
# /etc/systemd/system/condominio.service.d/10-zerotier.conf
[Unit]
After=zerotier-one.service
Wants=zerotier-one.service
```

Poi `systemctl daemon-reload && systemctl restart condominio`. Non aprire 8787 (né 8006): il traffico passa dentro ZeroTier e puoi limitarlo con le flow rules.

In un LXC già installato puoi aggiornare anche questa configurazione senza wizard: `bash aggiorna.sh --zerotier 10.147.20.20 --dominio condominio.example.com` (oppure `--tailscale IP` / `--caddy`).

### 5. Caddy su un altro server via Tailscale (opzione 5)

Stessa architettura del punto 4, ma la rete privata è Tailscale (nessuna porta pubblica sul router di casa).

1. Installa Tailscale su backend e server Caddy e accedi allo stesso tailnet.
2. Sul backend: `tailscale ip -4` (es. `100.64.0.10`).
3. Backend: `"ascolto": "100.64.0.10"`, `"fidati_proxy": true`, `"nomi": ["condominio.example.com"]`, password e TOTP.
4. Caddy:

```caddyfile
condominio.example.com {
    reverse_proxy 100.64.0.10:8787
}
```

**Avvertenze:** se Caddy è in Docker e non raggiunge l'IP Tailscale, usa `network_mode: host`. Non aprire 8787 né 8006: limita le ACL del tailnet alla porta 8787. Il wizard mostra l'opzione 5 anche se `tailscale` non risulta installato, avvisando che va installato e collegato.

### 6. Tailscale Serve sulla stessa macchina (opzione 6)

Nessuna porta pubblica e backend in locale:

```bash
tailscale up
tailscale serve --bg 8787
tailscale serve status
```

Configurazione: `"ascolto": "locale"`, `"fidati_proxy": true`, `"nomi": ["<nome>.ts.net"]` (il nome esatto mostrato da `tailscale serve status`), password e TOTP. Il wizard mostra l'opzione 6 solo come scelta esplicita, segnalando se Tailscale non risulta installato. Non esporre la 8006 di Proxmox.

### 7. Altro / configurazione manuale (opzione 7, utente esperto)

Il wizard chiede espressamente `ascolto` (`locale`, `rete` o un IP), se davanti c'è un proxy fidato (`fidati_proxy`) e i nomi pubblici accettati (`nomi`), poi stampa un promemoria per la configurazione manuale. Scelte tipiche:

- reverse proxy HTTPS (Caddy, nginx, Traefik) davanti al backend;
- VPN o tunnel (WireGuard, ZeroTier, Tailscale, Cloudflare Tunnel...) con TLS terminato dal proxy o dal tunnel;
- ascolto su un IP specifico di una VLAN o interfaccia VPN.

**Avvertenze:** il backend parla HTTP in chiaro; non esporlo mai direttamente su internet. Metti `fidati_proxy: true` solo se il proxy è fidato e invia `X-Forwarded-For` e `X-Forwarded-Proto`; aggiungi ogni nome pubblico a `nomi` (altrimenti il controllo Host risponde 403); non esporre la 8006 di Proxmox né il token; dopo ogni modifica a `config.json` riavvia il servizio. Se il proxy è su un'altra macchina, raggiungi il backend solo via VPN o firewall.

**Regola comune:** mai esporre l'API di Proxmox e mai inoltrare il token Proxmox: il proxy parla solo con il backend sulla porta 8787.

## Impostazioni per ambiente (riepilogo)

| Scenario | `ascolto` | Password | `fidati_proxy` | `nomi` |
|---|---|---|---|---|
| Solo locale | `locale` | facoltativa | `false` | — |
| LAN diretta | `rete` | obbligatoria | `false` | — |
| Caddy locale | `locale` | obbligatoria (+ TOTP) | `true` | dominio pubblico |
| Caddy su altro server + ZeroTier | IP ZeroTier (`10.147.20.x`) | obbligatoria (+ TOTP) | `true` | dominio pubblico |
| Caddy su altro server + Tailscale | IP Tailscale (`100.x.y.z`) | obbligatoria (+ TOTP) | `true` | dominio pubblico |
| Tailscale Serve locale | `locale` | obbligatoria (+ TOTP) | `true` | nome `*.ts.net` |
| Manuale / esperto | `locale`, `rete` o IP | obbligatoria se esposto | solo con proxy fidato | nomi configurati |
