# Condominio Koi

Dashboard in pixel art di un nodo Proxmox. L'elenco di LXC e VM arriva dal server: il palazzo si costruisce da solo e si aggiorna quando ne aggiungi o togli.

## Lingua

Italiano o inglese ([English guide](GUIDE.md)).

- **Pagina:** segue la lingua del browser; il menu in alto la cambia e la scelta resta in quel browser.
- **Installatori:** `installa.sh` e `installa-windows.ps1` la chiedono all'inizio e la salvano in `config.json` (`lingua`).
- **Altri comandi:** vale `KOI_LANG=it|en`, poi `lingua` in configurazione, poi la lingua del sistema.

## La scheda di una macchina

Cliccando un appartamento, una casetta o una carpa (o con il pulsante "Apri la scheda") si apre una finestra con stato, CPU, RAM, disco e, se abilitate, le levette per accendere, spegnere e riavviare. Si chiude con la × o con Esc. Per le VM Proxmox non conosce lo spazio occupato: si vede solo quello assegnato.

### Levette

Sono **disattivate** finché non le abiliti (lo chiede il wizard, oppure `bash aggiorna.sh --comandi` per un LXC, `server.py --comandi` sul desktop, `Avvia.cmd -Comandi` su Windows).

- Ogni azione chiede la **password di `root@pam`** di Proxmox, e il codice a 6 cifre se root usa la verifica in due passaggi (solo TOTP, non le chiavi di sicurezza). La password non viene salvata né scritta nei log.
- Funzionano solo se la pagina è aperta **via HTTPS** (dietro un proxy con `fidati_proxy`) o **dal computer stesso**: in HTTP sulla rete di casa la password viaggerebbe in chiaro.
- Lo spegnimento è quello pulito (come "Shutdown" in Proxmox).
- **Macchine bloccate:** aggiungi in Proxmox il tag `koi-bloccato`, oppure scegli i numeri nel configuratore. L'LXC della dashboard è bloccato da solo. Il blocco vale per la dashboard, non per Proxmox.

## Installare su Linux

Lo stesso `installa.sh` sceglie il tipo di installazione in base alla macchina:

```bash
bash installa.sh              # chiede: desktop Linux oppure LXC su host Proxmox
bash installa.sh --desktop    # solo desktop Linux (utente normale, Python 3.9+)
bash installa.sh --lxc        # solo host Proxmox (root)
```

In entrambi i casi un wizard chiede:

1. indirizzo di Proxmox, ID e segreto del token (saltato se già configurato);
2. dove aprire la dashboard: 1) solo questo computer, 2) rete di casa, 3) Caddy/HTTPS sulla stessa macchina, 4) Caddy su un altro server via ZeroTier, 5) Caddy su un altro server via Tailscale, 6) Tailscale Serve sulla stessa macchina, 7) Altro/manuale per l'utente esperto. Le opzioni Tailscale restano selezionabili ma il wizard avvisa se `tailscale` non risulta installato;
3. password (obbligatoria per LAN e accesso esterno) e, se vuoi, codice TOTP a 6 cifre.

### Desktop Linux

Serve Python 3.9 o successivo, nessuna dipendenza aggiuntiva. L'installatore copia i file in `~/.local/share/condominio-koi`, crea la voce **Condominio Koi** nel menu applicazioni (avvio con `~/.local/share/condominio-koi/avvia.sh`) e ti chiede se avviarla all'accesso. La configurazione sta in `~/.config/condominio-koi/config.json`.

### Host Proxmox (LXC)

1. Copia questa cartella sull'host: `scp -r condominio-koi root@IP_DEL_SERVER:/root/`
2. Sull'host: `bash /root/condominio-koi/installa.sh` e scegli l'opzione 2.
3. Leggi il riepilogo e rispondi `s`. L'installatore crea un LXC Debian senza privilegi (1 core, 256 MB, 2 GB) con avvio automatico e l'utente `condominio@pve` con un token in sola lettura (`PVEAuditor`). Poi parte il wizard di accesso.
4. Alla fine stampa l'indirizzo da aprire.

L'installatore chiede anche la rete dell'LXC: DHCP (basta Invio) oppure un IP fisso con gateway e DNS, e una VLAN facoltativa. Le stesse scelte si possono passare come variabili, insieme a disco e bridge:

```bash
STORAGE=local-zfs BRIDGE=vmbr1 bash installa.sh --lxc
IP_LXC=192.168.1.50/24 GATEWAY=192.168.1.1 VLAN=20 bash installa.sh --lxc
```

Se il bridge scelto non ha un IPv4, o Proxmox va raggiunto a un altro indirizzo, usa `PVE_IP=...`. Prima di creare il token l'installatore verifica che l'LXC raggiunga Proxmox sulla porta 8006. Il numero dell'LXC è mostrato nel riepilogo finale.

Con le opzioni Caddy (3, 4, 5) il wizard prepara il `Caddyfile` da copiare sul server di Caddy: `Caddyfile.condominio` nella cartella del progetto (LXC), `~/.config/condominio-koi/Caddyfile` (desktop) o `%APPDATA%\CondominioKoi\Caddyfile` (Windows).

Da fuori casa non esporla mai in HTTP: il wizard propone Caddy/HTTPS sulla stessa macchina, Caddy su un altro server via ZeroTier o Tailscale, Tailscale Serve (con avviso se Tailscale non risulta installato) e una modalità manuale per l'utente esperto, con le avvertenze per ogni caso. Dettagli, password, TOTP, token API e nomi consentiti in [docs/CONFIGURAZIONE.md](docs/CONFIGURAZIONE.md) e [docs/SICUREZZA.md](docs/SICUREZZA.md).

### Aggiornare su Linux

**LXC, già installato** — copia la cartella aggiornata sull'host Proxmox e lancia:

```bash
cd /root/condominio-koi
bash aggiorna.sh
```

Lo script trova l'LXC con hostname `condominio` (oppure usa `LXC=NUMERO bash aggiorna.sh`), sostituisce `server.py` e `index.html` in `/opt/condominio`, riavvia il servizio e controlla che risponda. Le impostazioni di accesso in `/etc/condominio/config.json` non vengono toccate: lo script aggiunge solo il numero dell'LXC (`proprio`), per bloccarne le levette. Con `bash aggiorna.sh --comandi` abiliti le levette e scegli le macchine da bloccare.

Se vuoi aggiornare anche come viene esposta la dashboard (senza wizard interattivo), aggiungi una modalità e il dominio pubblico:

```bash
bash aggiorna.sh --zerotier 10.147.20.247 --dominio condominio.example.com
bash aggiorna.sh --tailscale 100.64.0.10 --dominio condominio.example.com
bash aggiorna.sh --caddy --dominio condominio.example.com
```

Lo script imposta `ascolto`, `fidati_proxy` e aggiunge il dominio a `nomi`, conservando token Proxmox, password, TOTP e token API. Con `--zerotier`/`--tailscale` il backend ascolta solo sull'IP VPN; con `--caddy` ascolta in locale. Se la dashboard era senza password, lo script lo segnala e mostra come configurare l'accesso.

In alternativa, a mano (con il numero del tuo LXC):

    pct push NUMERO /root/condominio-koi/server.py /opt/condominio/server.py --perms 644
    pct push NUMERO /root/condominio-koi/index.html /opt/condominio/index.html --perms 644
    pct exec NUMERO -- systemctl restart condominio

Per configurare l'accesso dopo l'aggiornamento, senza rifare l'installazione:

```bash
pct enter NUMERO
python3 /opt/condominio/server.py --configura /etc/condominio/config.json
systemctl restart condominio
exit
```

Il wizard conserva indirizzo e token di Proxmox e chiede solo come esporre la dashboard, password e TOTP facoltativo.

**Desktop:** copia i nuovi `server.py` e `index.html` in `~/.local/share/condominio-koi` e riavvia `avvia.sh`. La configurazione non viene toccata.

### Rimuovere

**LXC** (il numero è quello del riepilogo):

    pct stop NUMERO
    pct destroy NUMERO
    pveum user delete condominio@pve

Se l'installazione si interrompe a metà, usa gli stessi comandi e riparti: quello che non esiste ancora dà solo un errore innocuo.

**Desktop:**

    rm -rf ~/.local/share/condominio-koi ~/.config/condominio-koi
    rm -f ~/.local/share/applications/condominio-koi.desktop ~/.config/autostart/condominio-koi.desktop

## Installare su Windows (senza Python)

Serve Windows 10 versione 1803 o successiva (PowerShell 5.1 e .NET Framework 4.7.2). Python non serve.

Nella cartella del progetto, da PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File installa-windows.ps1
```

Lo script copia i file in `%LOCALAPPDATA%\Programs\CondominioKoi`, legge indirizzo e token di Proxmox con una finestra (il token viene cifrato con DPAPI in `%APPDATA%\CondominioKoi\config.json`), chiede come vuoi aprire la dashboard e imposta password/TOTP/token API. Alla fine propone l'avvio automatico all'accesso e l'avvio immediato.

Il token di Proxmox si crea in Proxmox:

1. Datacenter > Permessi > Utenti > Aggiungi: `condominio`, realm `Proxmox VE authentication server`.
2. Datacenter > Permessi > Token API > Aggiungi: utente `condominio@pve`, ID `dashboard`. Copia il segreto, si vede una volta sola.
3. Datacenter > Permessi > Aggiungi, due volte (permesso utente e permesso token API): percorso `/`, ruolo `PVEAuditor`.

Per la rete di casa (opzione 2) servono i privilegi di amministratore per `netsh http add urlacl` e la regola del firewall; se lo script non è elevato, stampa i due comandi da eseguire. Per Caddy sulla stessa macchina o Tailscale Serve il backend resta in locale; per ZeroTier o Tailscale con Caddy su un altro server ascolta solo sull'IP della VPN. La scelta 7 (esperto) chiede ascolto, proxy fidato e nomi host e stampa le avvertenze.

Dopo l'installazione si usa `%LOCALAPPDATA%\Programs\CondominioKoi\Avvia.cmd`. Per cambiare dati: `Avvia.cmd -Riconfigura`; per impostare una password: `Avvia.cmd -ImpostaPassword`; per un token API: `Avvia.cmd -TokenApi nome`.

**Aggiornare su Windows:** chiudi la finestra di `Avvia.cmd` e ricopia `server.ps1`, `index.html` e `Avvia.cmd` nella cartella d'installazione (oppure rilancia `installa-windows.ps1`, che conserva la configurazione). **Rimuovere:** `powershell -NoProfile -ExecutionPolicy Bypass -File installa-windows.ps1 -Disinstalla`; la configurazione in `%APPDATA%\CondominioKoi` resta, cancellala a mano se non serve più.

## Come si leggono i dati

- **Cluster:** con più nodi compaiono i pulsanti per scegliere quale palazzo guardare; accanto al nome si vede se è spento o quante macchine sono cadute. La scelta resta memorizzata nel browser. Se in configurazione è scritto `nodo`, si vede solo quello.
- **CPU:** media di circa 30 secondi, in percentuale dei core assegnati.
- **Rete:** traffico totale, anche tra LXC e verso la rete di casa. Proxmox aggiorna i contatori circa ogni 10 secondi.
- **Dischi:** lo spazio di archiviazione più pieno del nodo.
- **Avviso rosso:** era acceso e si è fermato senza un comando di arresto da Proxmox. Anche uno spegnimento fatto da dentro la macchina conta come caduta. Torna normale quando riparte.
- **Puntino ambra:** è spento ma ha l'avvio automatico, quindi ripartirà al prossimo riavvio dell'host. Non è un allarme.
- **Riavvio della dashboard:** la memoria delle cadute riparte da zero, quindi non segnala ciò che si è fermato mentre era chiusa.
- **Nebbia:** i dati non arrivano. Il motivo è scritto in alto a destra.

## Se rinnovi il certificato di Proxmox

La dashboard si ferma apposta, senza inviare il token. Su Windows riconfigura; su Linux/LXC aggiorna `impronta` in `config.json` e riavvia il backend.

---

Progetto indipendente: non è un prodotto Proxmox e non è affiliato a Proxmox Server Solutions GmbH, né approvato o sponsorizzato da essa. Proxmox® è un marchio registrato di Proxmox Server Solutions GmbH, citato solo per indicare la compatibilità.
