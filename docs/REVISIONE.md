# Revisione del 28 dicembre 2026

Esaminati `index.html`, `server.py`, `server.ps1`, `installa.sh`, `aggiorna.sh`, `installa-windows.ps1` e i documenti.

I difetti trovati sono **corretti nel progetto**. Una dashboard installata prima di questa data va aggiornata come spiegato nella [guida](../LEGGIMI.md). I punti aperti sono elencati in fondo.

## Accesso da fuori casa

### Cosa c'è ora

- **Accesso con password, TOTP facoltativo, sessioni e token API** in `server.py` e `server.ps1`, con la stessa logica e gli stessi formati.
- **Wizard di installazione con sette scelte:** solo locale, LAN, Caddy sulla stessa macchina, Caddy su un altro server via ZeroTier o Tailscale, Tailscale Serve, modalità manuale per esperti. Tailscale viene controllato ma non imposto: se manca, il wizard lo segnala e resta selezionabile.
- **`aggiorna.sh --zerotier IP --dominio DOM`** (più `--tailscale` e `--caddy`) aggiorna l'esposizione di un LXC esistente senza rifare il wizard e senza toccare token, password o TOTP.
- **Architettura consigliata:** Caddy su un VPS con HTTPS e backend raggiunto via ZeroTier (`10.147.20.x`), senza porte aperte sul router di casa. Non serve Tailscale.

### Correzioni di questa revisione

- **Argomenti da riga di comando:** `--token-api NOME` e `--revoca-token NOME` scambiavano il nome per il percorso della configurazione e fallivano; ora il nome viene prima del percorso facoltativo.
- **Controllo `Host` su Windows:** rifiutava anche gli host corretti quando contenevano la porta (`dominio:8787`) e non veniva applicato in modalità locale; ora riconosce host, IP, IPv6 e porta in entrambi i backend.
- **`HEAD`:** i backend rispondono a `HEAD` su `/` e `/api/state` come a `GET` senza corpo (serve ai controlli di Caddy e `curl -I`).
- **`configura`:** non lascia più un vecchio `fidati_proxy` annidato nella sezione `accesso`.
- **Documenti:** rimossa la sezione duplicata in `CONFIGURAZIONE.md`, corretta la descrizione del segreto TOTP in `SICUREZZA.md` (è salvato in chiaro in `config.json`, non come hash), allineati percorsi `condominio-koi` e comandi.

## Dashboard e backend

I tre difetti principali della revisione precedente sono **corretti nel progetto**. Una dashboard installata prima del 27 dicembre li ha ancora: va aggiornata come spiegato nella [guida](../LEGGIMI.md).

### 1. Una caduta vera poteva restare nascosta

Dopo un arresto fallito, per esempio per tempo scaduto, una caduta successiva veniva scambiata per uno spegnimento voluto.

**Ora** gli arresti conclusi con un errore vengono ignorati. Resta un caso limite: se la macchina si spegne con calma dopo che Proxmox ha già dichiarato fallito l'arresto, compare l'avviso rosso.

### 2. Uno spegnimento voluto poteva diventare un falso allarme

Il motivo veniva cercato ogni volta nelle ultime 500 attività: quando l'arresto usciva da quell'elenco, la macchina diventava "Caduta".

**Ora** si decide una volta sola, quando la macchina si ferma, e il risultato resta fino alla riaccensione. Se in quel momento c'è un backup o un riavvio in corso, oppure il registro non è leggibile, si riprova alla lettura successiva.

### 3. In un cluster poteva mostrare il nodo sbagliato

Senza un nodo configurato veniva scelto il primo acceso in ordine alfabetico.

**Ora** viene scelto il nodo che risponde alle richieste, cioè quello del suo indirizzo. `nodo` nella configurazione ha sempre la precedenza.

## Ancora aperti

- **Pausa:** con "Ferma animazione" e dati veri, la scena salta in avanti ogni 5 secondi a ogni lettura.
- **Google Fonts:** la pagina scarica i caratteri da Google a ogni apertura. Includerli eviterebbe la richiesta esterna.
- **Registro non leggibile:** se la lettura fallisce per un momento, uno spento apposta può apparire "Caduto" per una ventina di secondi. La scelta è voluta: nel dubbio avvisa.
- **Doppio backend:** la stessa logica è scritta in Python e in PowerShell, quindi ogni correzione va fatta due volte.
- **Sessione su un solo backend:** le sessioni sono in memoria, dopo un riavvio serve rifare il login; con più istanze servirebbero sessioni condivise.
- **Windows:** gli script non sono stati eseguiti su un Windows reale con PowerShell 5.1, solo analizzati e provati con PowerShell 7.

## Usarla su qualsiasi Proxmox

Già generico:

- elenco, nomi, core, RAM e dischi arrivano dall'API;
- il palazzo si adatta al numero di LXC e VM;
- l'installatore trova da solo storage, modello Debian, numero libero, indirizzo e certificato;
- l'aggiornamento di un LXC è automatizzato con `aggiorna.sh`.

Ancora da generalizzare:

| Limite | Cosa servirebbe |
|---|---|
| Mostra un solo nodo | scelta del nodo nella pagina, o un palazzo per nodo |
| L'LXC riceve l'indirizzo solo dal DHCP | opzioni per IP fisso, gateway e VLAN |
| L'host deve avere un IPv4 sul bridge scelto | opzione per indicare l'indirizzo di Proxmox |
| Serve internet per scaricare Debian | opzione per usare un modello già presente |
| Configurazione del proxy Caddy da fare a mano | generazione del `Caddyfile` o opzione nel wizard |
| Arredo scelto dal nome | regole personalizzabili; i nomi sconosciuti hanno già uno studio generico |
| Testi solo in italiano | traduzioni |

## Cosa è stato provato

| Prova | Esito |
|---|---|
| `tests/test_server.py` | superata (anche argomenti CLI, token API, host, HEAD, wizard) |
| `tests/test_server.ps1` | superata con PowerShell 7 (anche host con porta, login e blocco tentativi) |
| Sintassi degli script | `bash -n` su `installa.sh`, `aggiorna.sh`, `avvia.sh`; parser PowerShell su `server.ps1`, `installa-windows.ps1`, `tests/test_server.ps1` |
| Installazione su un server vero, nodo singolo | riuscita il 26 dicembre 2026 |
| Aggiornamento dello stesso server | riuscito il 27 dicembre 2026: stesso nodo, stessi stati, nessun falso allarme subito dopo |
| Accesso esterno | verificato il 28 dicembre 2026 su un LXC di prova via ZeroTier `10.147.20.20:8787` e Caddy su VPS con certificato Let's Encrypt: `https://condominio.example.com/` risponde `200`, `/api/state` senza sessione `401` con `X-Condominio-Accesso: 1`, `HEAD` rimosso l'errore `501` |

Non provati: una caduta vera e un arresto fallito su un server, un cluster con più nodi, versioni di Proxmox diverse da quella usata, reti senza DHCP, Windows con PowerShell 5.1 su una macchina reale.
