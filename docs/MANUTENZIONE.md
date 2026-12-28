# Manutenzione e sviluppo

Guida per chi mette mano al progetto dopo l'installazione iniziale.

## Come è fatto

- `index.html`: pagina unica (grafica, animazione, demo, login). Nessuna libreria esterna.
- `server.py`: backend Python 3.9+ senza dipendenze, per LXC e desktop Linux.
- `server.ps1`: backend PowerShell 5.1 per Windows desktop; contiene anche le funzioni di sicurezza C# compilate al volo con `Add-Type`.
- `Avvia.cmd`: avvio e comandi rapidi su Windows.
- `installa.sh`: installatore Linux con menu (desktop o host Proxmox/LXC).
- `aggiorna.sh`: aggiorna un LXC `condominio` esistente, con opzioni per aggiornare anche l'esposizione (`--zerotier`, `--tailscale`, `--caddy`, `--dominio`).
- `avvia.sh`: avvio sul desktop Linux (apre il browser e tiene acceso il backend).
- `installa-windows.ps1`: installatore Windows senza Python (copia i file, config, accesso, avvio automatico).
- `tests/test_server.py` e `tests/test_server.ps1`: prove con un Proxmox finto.

**Regola d'oro:** la logica di lettura, gli stati e l'autenticazione devono restare equivalenti nei due backend. Una modifica di comportamento va fatta in `server.py` **e** in `server.ps1`, poi verificata con entrambe le suite. I formati condivisi sono:

- JSON di `/api/state` (campi e significati);
- hash password: `pbkdf2_sha256$<iterazioni>$<sale_base64>$<hash_base64>`;
- TOTP: RFC 6238, SHA-1, 6 cifre, 30 secondi, tolleranza ±1 passo;
- token API: stringa casuale mostrata una volta, salvata come SHA-256 esadecimale;
- nomi di cookie, header e endpoint (`koi_sessione`, `X-Richiesta: koi`, `X-Condominio-Accesso`, `/api/login`, `/api/logout`).

## Procedura per aggiornare

### LXC Proxmox

Dall'host, con la cartella aggiornata del progetto:

```bash
bash aggiorna.sh
```

`aggiorna.sh` cerca l'LXC con hostname `condominio` (oppure usa `LXC=NUMERO bash aggiorna.sh`), copia `server.py` e `index.html`, riavvia il servizio e verifica che sia attivo. La configurazione in `/etc/condominio/config.json` non viene toccata.

Per aggiornare anche l'esposizione senza wizard:

```bash
bash aggiorna.sh --zerotier 10.147.20.247 --dominio condominio.example.com
bash aggiorna.sh --tailscale 100.64.0.10 --dominio condominio.example.com
bash aggiorna.sh --caddy --dominio condominio.example.com
```

Imposta `ascolto`, `fidati_proxy` e il dominio in `nomi`, conservando il resto della configurazione.

In alternativa a mano, con il numero dell'LXC (vedi riepilogo dell'installazione):

```bash
pct push NUMERO server.py /opt/condominio/server.py --perms 644
pct push NUMERO index.html /opt/condominio/index.html --perms 644
pct exec NUMERO -- systemctl restart condominio
```

Se l'installazione è precedente all'autenticazione, dopo l'aggiornamento la dashboard resta raggiungibile senza password: per configurare accesso, TOTP e modalità di esposizione usa `pct enter NUMERO`, poi `python3 /opt/condominio/server.py --configura /etc/condominio/config.json` e `systemctl restart condominio`.

### Desktop Linux

Sostituire `server.py` e `index.html` nella cartella da cui si avvia il backend, poi riavviarlo.

### Windows

Chiudere la finestra di `Avvia.cmd`, sostituire `server.ps1` e `index.html`, riavviare `Avvia.cmd`. La configurazione in `%APPDATA%\CondominioKoi` resta.

## Backup e ripristino

- **Linux/LXC:** copiare `/etc/condominio/config.json` (contiene il token Proxmox, il segreto TOTP e gli hash di password e token API). Permessi `600`; non metterlo nel repository.
- **Desktop Linux:** copiare `~/.config/condominio-koi/config.json`.
- **Windows:** copiare `%APPDATA%\CondominioKoi\config.json`. Il token è cifrato con DPAPI: si può ripristinare solo con lo stesso utente sullo stesso PC (o riconfigurare).
- Il resto sono solo file del progetto.

## Password dimenticata o accesso bloccato

Non c'è recupero via web (di proposito). Dal computer dove gira il backend:

- Linux/LXC: `sudo -u condominio python3 /opt/condominio/server.py --password /etc/condominio/config.json` (oppure `python3 server.py --password`), poi riavviare il servizio.
- Windows: `Avvia.cmd -ImpostaPassword`.
- Se il blocco tentativi è attivo, attendere `blocco_minuti` oppure riavviare il backend (il contatore è in memoria).
- Se si è perso l'accesso al telefono per il TOTP: `--totp-off` / `-TotpOff`, poi rigenerarlo.

## Token e certificati

- **Token API:** crearli con `--token-api NOME [config.json]` / `-TokenApi NOME`, salvarli nel gestore password del client (vengono mostrati una sola volta), revocarli con `--revoca-token NOME [config.json]` / `-RevocaToken NOME`.
- **Token Proxmox compromesso:** `pveum user token remove condominio@pve dashboard`, poi reinstallare o creare un nuovo token e aggiornare `config.json`.
- **Certificato Proxmox rinnovato:** aggiornare `impronta` in `config.json` (o rifare la configurazione) e riavviare. Il backend si rifiuta di partire con l'impronta sbagliata.
- **Certificato HTTPS esterno (Caddy):** lo rinnova Caddy; il backend non lo vede.

## Dietro un proxy o una VPN (Caddy, Tailscale, ZeroTier)

- Caddy sulla stessa macchina o Tailscale Serve: `"ascolto": "locale"`; Caddy su un altro server via ZeroTier/Tailscale: ascolta solo sull'IP VPN (`"ascolto": "10.147.20.20"` oppure `"100.x.y.z"`).
- Mettere `"fidati_proxy": true` **solo** quando il proxy gira sulla stessa macchina o su un canale fidato (ZeroTier/Tailscale): abilita `X-Forwarded-For` (limite tentativi per IP reale) e `X-Forwarded-Proto` (cookie `Secure`).
- Aggiungere il nome pubblico esatto a `"nomi"` (es. `condominio.example.com` o `<nome>.ts.net`), altrimenti il controllo Host risponde 403.
- Se cambia il dominio, aggiornare `nomi`. Non esporre mai la porta 8006 di Proxmox.
- Modalità manuale (opzione 7): l'utente esperto sceglie `ascolto`, `fidati_proxy` e `nomi`; il wizard stampa le avvertenze su TLS, proxy e VPN. Dopo ogni modifica riavvia il servizio.

## Diagnosi dei problemi

| Sintomo | Controllo |
|---|---|
| 403 su ogni richiesta | `Host` non in `nomi` e non è IP/dominio locale |
| `501` su `curl -I` | backend vecchio senza supporto `HEAD`: aggiornalo con `aggiorna.sh` |
| Caddy non raggiunge il backend | dal server Caddy prova `curl http://IP:8787/api/state` (401 atteso); se fallisce controlla ZeroTier/ACL; se funziona dall'host ma non dal container usa `network_mode: host` |
| 401 su `/api/state` | nessuna sessione valida o token API errato; rifare login |
| 429 al login | troppi tentativi falliti; attendere o riavviare il backend |
| Il login non compare | manca la sezione `accesso` con `password` o token API |
| Cookie non viene salvato da remoto | usare HTTPS, `fidati_proxy: true` e verificare che il proxy invii `X-Forwarded-Proto: https` |
| TOTP sempre rifiutato | orologio della macchina e del telefono allineati; segreto Base32 corretto |
| Windows non ascolta sulla LAN | serve `netsh http add urlacl` (Amministratore) e regola firewall |
| Porta occupata | chiudere l'altra istanza o cambiare `porta` / `-Porta` |
| `server.ps1` non parte su Windows vecchio | serve .NET Framework 4.7.2+ (Windows 10 1803 o successivo) per PBKDF2-SHA256 |

Per vedere gli errori, avviare il backend a mano in primo piano: stampa la porta e gli errori imprevisti su standard error; i log del servizio LXC sono in `journalctl -u condominio -f`.

## Aggiungere un'opzione di configurazione

1. Documentarla in `docs/CONFIGURAZIONE.md`.
2. Leggerla con un default sicuro in `server.py` e in `server.ps1` (`Get-Prop`).
3. Aggiornare la logica equivalente in entrambi i backend.
4. Aggiungere almeno un caso a `tests/test_server.py` e, se tocca stati/errori, a `tests/test_server.ps1`.
5. Aggiornare `ARCHITETTURA.md` e `SICUREZZA.md` se cambia il comportamento visibile.

## Eseguire le prove

```bash
python3 tests/test_server.py
```

Su Windows (o con PowerShell 7 installato):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_server.ps1
```

Le prove Python coprono anche hash password, TOTP, sessioni, cookie, token API, CSRF e limite tentativi; `test_server.ps1` controlla il backend Windows con un Proxmox finto.
