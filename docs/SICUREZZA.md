# Sicurezza

[English](en/SECURITY.md)

## Protezioni presenti

- **Token in sola lettura:** con il token il backend fa soltanto richieste GET. Il token ha il ruolo `PVEAuditor` e, se risulta avere altri privilegi, la dashboard si rifiuta di partire.
- **Comandi solo con la password di root:** disattivati se non li abiliti. Ogni accensione, spegnimento o riavvio chiede la password di `root@pam` (e il TOTP se presente), che serve a ottenere un ticket usato subito: non viene salvata né scritta nei log. Accettati solo via HTTPS o dal computer stesso, con blocco temporaneo dopo troppi errori.
- **Certificato:** l'impronta del certificato di Proxmox viene confrontata prima di inviare il token. Se è cambiata, il token non parte.
- **Token Proxmox nell'LXC:** è in un file leggibile solo dall'utente `condominio`, con cui gira il servizio.
- **Token Proxmox su Windows:** è cifrato e lo può aprire solo l'utente che l'ha inserito, su quel PC.
- **LXC senza privilegi**, con un servizio che non può acquisirne.
- **Accesso da altri siti:** il backend risponde solo a indirizzi IP e nomi di rete locale, più gli eventuali nomi elencati in `nomi`. Così un sito esterno non può leggere i dati passando dal tuo browser.
- **Password, sessioni e token API:** attivabili con la sezione `accesso` di `config.json`. Password salvata come hash PBKDF2-HMAC-SHA256 con sale (`600000` iterazioni), cookie di sessione `HttpOnly` + `SameSite=Strict` (+ `Secure` dietro HTTPS), logout, blocco temporaneo dopo troppi tentativi, token API in sola lettura salvati solo come hash.
- **TOTP facoltativo:** codice a 6 cifre (RFC 6238) per il secondo fattore. Il segreto Base32 è salvato in `config.json` (da proteggere come il token Proxmox), non in un hash.
- **CSRF:** le richieste POST richiedono l'header `X-Richiesta: koi` e corpo JSON; il cookie è `SameSite=Strict`.

## Cosa comportano le levette

La password di root passa dal backend: chi riesce a modificare i file della dashboard, o il proxy HTTPS che ha davanti, può intercettarla e controllare l'intero server. Abilita le levette solo se ti fidi di entrambi, proteggi la pagina con password e TOTP, e non usare `comandi_http`.

## Se la usi solo in rete locale

Senza `accesso` nel file di configurazione la pagina non ha password: chi è nella tua rete vede nomi, stati e carichi delle macchine. Per evitarlo basta impostare una password (`server.py --password` / `Avvia.cmd -ImpostaPassword`) e riavviare.

Se la ascolti su `rete`, il collegamento è HTTP non cifrato: sulla LAN è accettabile per una dashboard di casa, ma password e cookie viaggiano in chiaro.

## Accesso da fuori casa

Da esterno servono **password obbligatoria e HTTPS**:

- **ZeroTier + Caddy su un altro server (per esempio un VPS).** Il backend ascolta solo sul suo indirizzo ZeroTier (`10.147.20.x` nella rete `casa`), Caddy pubblica la dashboard con HTTPS e la raggiunge dentro ZeroTier. `fidati_proxy: true`, dominio pubblico in `nomi`, password e TOTP.
- **Caddy con dominio e HTTPS sulla stessa macchina.** Il backend ascolta solo su `127.0.0.1`; Caddy pubblica solo la dashboard con certificato valido. Aggiungere il dominio a `nomi`, `fidati_proxy: true`, password e TOTP.
- **Tailscale:** con Tailscale Serve sulla stessa macchina il backend resta in `locale` e il nome `*.ts.net` va in `nomi`; con Caddy su un altro server il backend ascolta solo sull'IP `100.x.y.z`. In entrambi i casi `fidati_proxy: true`, password e TOTP. Il wizard segnala se Tailscale non risulta installato.
- **Altro / manuale:** il wizard lascia scegliere `ascolto`, `fidati_proxy` e `nomi` e avvisa l'utente esperto. TLS va terminato da un reverse proxy o tunnel, mai esponendo il backend HTTP in chiaro.
- **Caddy in Docker:** un container in rete bridge non vede gli IP della VPN (ZeroTier o Tailscale); se non lo raggiunge, usa `network_mode: host`.
- **Non esporre** l'API di Proxmox (porta 8006), il token Proxmox o il backend HTTP in chiaro su internet.
- **Cloudflare Tunnel** è un'alternativa facile, ma i dati passano da Cloudflare; meglio abbinarci Cloudflare Access.
- `fidati_proxy: true` va usato solo se il proxy è locale o su un canale fidato come ZeroTier o Tailscale: abilita `X-Forwarded-For` e `X-Forwarded-Proto`.

Guida operativa in [CONFIGURAZIONE.md](CONFIGURAZIONE.md).

## Buone pratiche

- Usare password lunga (almeno 12-16 caratteri) e unica; attivare TOTP se esposta su internet.
- Tenere i token API in un gestore di password; revocarli quando non servono.
- Se il token Proxmox finisce in giro, eliminarlo subito dall'host:

```bash
pveum user token remove condominio@pve dashboard
```

La dashboard smette di leggere i dati. Per ripartire, crea un nuovo token o reinstalla come spiegato nella [guida](../LEGGIMI.md).

## Cosa non mettere nel repository

- `config.json`, che contiene il token Proxmox, il segreto TOTP e gli hash di password e token API;
- password, impronte e indirizzi della propria rete;
- schermate o elenchi con i nomi delle macchine vere, se il repository è pubblico.

`.gitignore` esclude già `config.json` e `prova-da-fuori.ps1`, uno strumento di prova che contiene un indirizzo locale. Le schermate vanno controllate a mano.
