# Configurazione

Le stesse chiavi valgono per `server.py` (Linux desktop, LXC) e `server.ps1` (Windows), salvo dove indicato. Il file è JSON; su Windows si trova in `%APPDATA%\CondominioKoi\config.json`, su Linux in `/etc/condominio/config.json` (LXC) oppure `~/.config/condominio-koi/config.json` (desktop).

## Chiavi principali

| Chiave | Obbligatoria | Significato |
|---|---|---|
| `url` | sì | indirizzo di Proxmox, solo `https`, es. `https://192.168.1.10:8006` |
| `impronta` | sì | SHA-256 del certificato di Proxmox |
| `token` | sì | token API Proxmox con ruolo `PVEAuditor`. **Su Windows è cifrato con DPAPI**, su Linux è in chiaro (file con permessi `600`) |
| `nodo` | no | nodo da mostrare; se manca si usa quello che risponde |
| `porta` | no | porta HTTP, default `8787` (`server.py`; su Windows usare `-Porta`) |
| `ascolto` | no | `locale` = solo `127.0.0.1`/`localhost`; `rete` = tutte le interfacce; oppure un IP esplicito. Default: `rete` in `server.py` (compatibilità con gli LXC esistenti), `locale` in `server.ps1` |
| `nomi` | no | altri nomi host accettati oltre a IP, `localhost`, `*.local`, `*.lan`, `*.home.arpa`, `*.internal` |
| `fidati_proxy` | no | `true` solo se davanti c'è un proxy locale fidato (Caddy, Tailscale Serve): abilita `X-Forwarded-For` per il limite tentativi e `X-Forwarded-Proto: https` per il cookie `Secure` |
| `accesso` | no | sezione di autenticazione, descritta sotto |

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

Per modifiche singole:


Su Linux/LXC (`server.py`), con configurazione predefinita o indicandola come ultimo argomento:

```bash
python3 server.py --password              # imposta/cambia password
python3 server.py --totp                  # attiva TOTP e stampa segreto + URI
python3 server.py --totp-nuovo            # rigenera il segreto
python3 server.py --totp-off              # disattiva TOTP
python3 server.py --token-api nome        # crea un token API (mostrato una volta)
python3 server.py --revoca-token nome     # revoca il token
python3 server.py --password /etc/condominio/config.json
```

Dentro l'LXC, se il file è di `condominio`:

```bash
sudo -u condominio python3 /opt/condominio/server.py --password /etc/condominio/config.json
systemctl restart condominio
```

Su Windows (da PowerShell o tramite `Avvia.cmd ...`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1 -ImpostaPassword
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

In alternativa su Windows si può restare in locale e usare Tailscale Serve (sotto).

### 3. Da fuori casa con Tailscale (consigliato)

Nessuna porta pubblica: solo i dispositivi del tuo tailnet vedono la dashboard.

1. Installa Tailscale sulla macchina che esegue il backend (LXC, PC Linux o Windows).
2. backend: `"ascolto": "locale"`, password obbligatoria, `"fidati_proxy": true`.
3. aggiungi il nome completo del nodo Tailscale a `nomi`, es. `"condominio.tail1234.ts.net"`.
4. esponi il backend locale con Tailscale Serve, per esempio:

```bash
tailscale serve --bg 8787
```

Il nome esatto da inserire in `nomi` e i comandi disponibili dipendono dalla versione di Tailscale: `tailscale serve status` mostra l'indirizzo HTTPS finale.

### 4. Da fuori casa con Caddy e dominio (Caddy sulla stessa macchina)

Caddy fa da reverse proxy con certificato HTTPS automatico (porta 443/80 sul router verso la macchina di Caddy; il backend resta in locale).

```caddyfile
condominio.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Configurazione del backend: `"ascolto": "locale"`, `"fidati_proxy": true`, `"nomi": ["condominio.example.com"]`, password (e TOTP consigliato).

### 5. Da fuori casa con Caddy su un altro server (per esempio un VPS) e una VPN (Tailscale o ZeroTier)

Caddy sta su un'altra macchina (un VPS, una macchina in ufficio, casa di un amico...) e raggiunge il backend attraverso una VPN tra le due macchine, senza aprire porte sul router di casa.

1. Collega backend e server con Caddy alla stessa rete VPN:
   - **Tailscale:** installalo su entrambe le macchine e accedi allo stesso tailnet; indirizzo `100.x.y.z`.
   - **ZeroTier:** installa `zerotier-one` su entrambe, esegui `zerotier-cli join ID_RETE` e autorizza i due nodi nel controller (per esempio ztncui); nella rete `casa` prendono indirizzi `10.147.20.x`.
2. Sul backend, prendi il suo indirizzo VPN (per ZeroTier: `ip -4 addr show` sull'interfaccia `zt*`; per Tailscale: `tailscale ip -4`).
3. Configura il backend con `"ascolto": "10.147.20.20"` (o l'IP VPN scelto: così ascolta solo sulla VPN, non sulla LAN di casa), `"fidati_proxy": true`, `"nomi": ["condominio.example.com"]`, password e TOTP. Il wizard Python lo propone con l'opzione 5.
4. Sul server con Caddy:

```caddyfile
condominio.example.com {
    reverse_proxy 10.147.20.20:8787
}
```

Caddy deve poter raggiungere l'IP VPN del backend: se gira in Docker, verifica dalla macchina host (es. `curl -sS -m 5 http://10.147.20.20:8787/`); se il container non ci arriva, usa la rete host di Docker per Caddy (`network_mode: host`).

**Sicurezza:** non aprire la porta 8787 (né la 8006 di Proxmox) sul router o sul firewall del VPS; il traffico tra i due server passa cifrato dentro la VPN. In ZeroTier puoi limitare con le flow rules chi può raggiungere l'IP del backend sulla porta 8787; in Tailscale con le ACL.

**Mai esporre l'API di Proxmox** e mai inoltrare il token Proxmox: Caddy parla solo con il backend sulla porta 8787.

## Impostazioni per ambiente (riepilogo)

| Scenario | `ascolto` | Password | `fidati_proxy` | `nomi` |
|---|---|---|---|---|
| Solo locale | `locale` | facoltativa | `false` | — |
| LAN diretta | `rete` | obbligatoria | `false` | — |
| Dietro Tailscale Serve | `locale` | obbligatoria | `true` | nome `*.ts.net` |
| Dietro Caddy locale | `locale` | obbligatoria (+ TOTP) | `true` | dominio pubblico |
| Caddy su altro server + VPN | IP VPN (`10.147.20.x` ZeroTier o `100.x.y.z` Tailscale) | obbligatoria (+ TOTP) | `true` | dominio pubblico |
