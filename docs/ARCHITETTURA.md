# Architettura

```
browser  --ogni 5 s-->  backend (LXC o Windows)  --GET------->  API di Proxmox :8006
         GET/HEAD /api/state                       token PVEAuditor
browser  --comando--->  backend                 --POST------>  ticket di root@pam, usato una volta
```

Con l'accesso da fuori casa, tra browser e backend può esserci un reverse proxy HTTPS (per esempio Caddy) o una VPN privata (ZeroTier o Tailscale), come descritto in [CONFIGURAZIONE.md](CONFIGURAZIONE.md).

Il token resta nel backend: il browser riceve soltanto i valori da disegnare.

## Backend

Ci sono due versioni equivalenti, che seguono le stesse regole e restituiscono lo stesso JSON:

- `server.py` gira nell'LXC come servizio `condominio`, sulla porta 8787;
- `server.ps1` gira su Windows e per impostazione predefinita risponde solo su `localhost`; con `ascolto` può ascoltare sulla LAN o su un IP specifico (per esempio di una VPN).

**Una modifica alla logica va fatta in entrambi.**

Percorsi serviti:

| Percorso | Metodo | Risposta |
|---|---|---|
| `/` | GET, HEAD | `index.html`, con `<body>` cambiato in `<body data-live>` (contiene la schermata di login) |
| `/api/state` | GET, HEAD | lo stato in JSON; richiede sessione o token API se l'accesso è attivo |
| `/api/login` | POST | `{"password": "...", "codice": "123456"}`; imposta il cookie `koi_sessione` |
| `/api/logout` | POST | invalida la sessione e cancella il cookie |
| `/api/comando` | POST | `{"id": 101, "azione": "start\|shutdown\|reboot", "password": "...", "codice": "123456"}`; solo con `comandi: true` |

### Comandi

Il token resta in sola lettura. Per un comando il backend: richiede `X-Richiesta: koi`, la sessione della pagina se l'accesso è attivo (il token API non basta) e un canale sicuro (HTTPS dal proxy fidato o loopback senza intestazioni di inoltro); cerca la macchina con il token e controlla blocchi e stato; ottiene un ticket con `POST /access/ticket` (con `tfa-challenge` e `totp:CODICE` se serve); chiama `POST /nodes/{nodo}/{tipo}/{id}/status/{azione}`. Password errate: blocco temporaneo per IP con gli stessi limiti del login. Ogni richiesta lascia una riga nel log, senza segreti.

`GET /api/state` risponde con `X-Condominio-Comandi: attivi` o `serve-https` quando i comandi sono abilitati. Ogni macchina ha `disk` e `diskMax` (GB; per le VM `disk` è 0), `up` (secondi) e `lock` (`""`, `tag`, `dashboard`, `config`).

Proxmox viene letto al massimo una volta ogni 4 secondi per nodo, qualunque sia il numero di schermi aperti.

`/api/state?nodo=NOME` chiede un nodo preciso; un nome sconosciuto vale come nessun nome. La risposta ha `node` e, in un cluster senza `nodo` configurato, `nodes`: per ciascuno `name`, `online` e `down` (quante macchine cadute). Le cadute vengono seguite su tutti i nodi a ogni lettura, anche su quelli non mostrati.

## Accesso

Sezione facoltativa `accesso` in `config.json` (dettagli in [CONFIGURAZIONE.md](CONFIGURAZIONE.md)). Se manca, tutto resta aperto come prima.

- **Password:** hash PBKDF2-HMAC-SHA256 con sale; mai in chiaro.
- **Sessione:** cookie `koi_sessione`, `HttpOnly`, `SameSite=Strict`, `Secure` dietro HTTPS; token casuale in memoria con scadenza.
- **TOTP:** facoltativo, RFC 6238, 6 cifre, 30 s, tolleranza ±1.
- **Token API:** `Authorization: Bearer ...`, in sola lettura, salvati come hash SHA-256.
- **Limite tentativi:** per IP, blocco temporaneo dopo `tentativi` errori (429).
- **CSRF:** le POST richiedono l'header `X-Richiesta: koi` e corpo JSON; il cookie è `SameSite=Strict`.
- **Proxy:** con `fidati_proxy: true` il backend usa `X-Forwarded-For` e `X-Forwarded-Proto` solo perché il proxy è locale/fidato.

`server.py` e `server.ps1` implementano gli stessi formati e gli stessi endpoint: una modifica va fatta in entrambi.

### Chiamate a Proxmox

| Chiamata | Uso | Quando |
|---|---|---|
| `/access/permissions` | verifica che il token possa solo leggere | finché il controllo non riesce |
| `/cluster/resources` | elenco, stato, CPU, RAM, traffico, dischi | a ogni lettura |
| `/cluster/status` | quale nodo sta rispondendo | una volta, se `nodo` non è configurato |
| `/nodes/{nodo}/status` | valori dell'host | a ogni lettura |
| `/nodes/{nodo}/qemu?full=1` | VM in pausa | a ogni lettura, se c'è una VM accesa |
| `/nodes/{nodo}/{tipo}/{id}/config` | avvio automatico | ogni 5 minuti, solo per chi è spento |
| `/nodes/{nodo}/tasks` | arresto voluto o caduta | quando qualcuno si ferma, finché il motivo non è deciso |

### Calcoli

- **CPU:** media mobile con costante di 30 secondi, per non far andare e venire le persone.
- **Rete:** `netin` e `netout` sono contatori cumulativi, quindi la velocità è la differenza divisa per il tempo. Dopo 25 secondi senza variazioni diventa zero. Se un contatore torna indietro, il calcolo riparte.
- **Disco:** lo storage più pieno del nodo.

### Stati

| `state` | Significato |
|---|---|
| `on` | acceso |
| `paused` | VM in pausa |
| `off` | spento |
| `down` | era acceso e si è fermato senza un comando di Proxmox |
| `unk` | Proxmox non ne conosce lo stato |

Per distinguere `off` da `down`, il backend ricorda chi ha visto acceso e, quando si ferma, guarda l'ultima attività nel registro di Proxmox. Gli arresti falliti non contano. Decide una volta sola e conserva il risultato finché la macchina non riparte. La memoria si perde quando il backend riparte. Un backup o un riavvio in corso sospende l'allarme. Se il registro non è leggibile, vale `down` finché non torna leggibile: nel dubbio avvisa.

### Formato di `/api/state`

```json
{
  "ok": true,
  "time": "21:30:00",
  "host": {"node": "pve", "nodes": 1, "uptime": 86400, "cores": 8,
           "cpu": 12.5, "ram": 60.0, "disk": 48.0, "diskName": "local-lvm"},
  "guests": [
    {"id": 101, "name": "esempio", "type": "LXC", "state": "on", "auto": false,
     "cores": 2, "gb": 4.0, "cpu": 5.0, "ram": 30.0, "dl": 1.2, "ul": 0.3}
  ]
}
```

- `cpu`, `ram` e `disk` sono percentuali; per una macchina, `cpu` è riferita ai suoi core.
- `dl` e `ul` sono in Mb/s, `gb` è la RAM assegnata, `uptime` è in secondi.
- `auto` è vero solo per chi è spento e ha l'avvio automatico.
- Se qualcosa non va: `{"ok": false, "error": "motivo"}`. La pagina mostra la nebbia e il motivo.

### Configurazione

Nell'LXC è `/etc/condominio/config.json`:

| Chiave | Contenuto |
|---|---|
| `url` | indirizzo di Proxmox, solo `https` |
| `impronta` | SHA-256 del certificato di Proxmox |
| `token` | `utente@pve!nome=segreto` |
| `porta` | facoltativa, 8787 se manca |
| `nodo` | facoltativa; se indicata si vede solo quel nodo, altrimenti si parte da quello che risponde a `url` |
| `nomi` | facoltativa, altri nomi host con cui aprire la pagina |
| `ascolto` | facoltativa: `locale` (127.0.0.1), `rete` (0.0.0.0) o un IP |
| `fidati_proxy` | facoltativa, `true` solo dietro proxy locale fidato o su canale VPN fidato |
| `accesso` | facoltativa: password, TOTP, token API, durata sessione, limite tentativi |

Su Windows il file è `%APPDATA%\CondominioKoi\config.json`, con il token cifrato. Su Linux desktop si usa `~/.config/condominio-koi/config.json`.

Comandi di servizio (fuori dall'orario di lavoro del backend): `--password`, `--totp`, `--totp-nuovo`, `--totp-off`, `--token-api NOME [config.json]`, `--revoca-token NOME [config.json]`. Su Windows i corrispondenti sono `-ImpostaPassword`, `-DisattivaPassword`, `-Totp`, `-TotpOff`, `-TokenApi NOME`, `-RevocaToken NOME`.

## Pagina

È un solo file senza librerie. L'attributo `data-live` distingue i dati veri dalla demo.

| Funzione | Compito |
|---|---|
| `poll`, `apply` | leggono `/api/state` e aggiornano i dati |
| `layout` | decide piani, stanze, casette e dimensione della scena |
| `drawStatic` | dipinge una volta le parti ferme (`paint...`) |
| `step` | fa avanzare persone e carpe, circa 30 volte al secondo |
| `draw` | disegna un fotogramma |
| `ui`, `describe` | aggiornano il pannello e i testi |

Se cambia l'elenco delle macchine, la scena viene ricostruita; se cambiano solo i valori, si aggiornano e basta.

Stanze per piano, in base al numero di LXC:

| LXC | Stanze per piano |
|---|---|
| fino a 6 | 2 |
| 7-12 | 3 |
| 13-20 | 4 |
| 21-36 | 5 |
| oltre 36 | 6 |

Oltre 12 LXC ogni VM ha una casetta propria; altrimenti le VM condividono una o due casette a più piani.

### Modifiche frequenti

- **Arredo di una stanza:** dipende dal nome. Le regole sono in `KINDS` e vale la prima che corrisponde.
- **Numero di persone:** le soglie sono in `need`.
- **Colori delle carpe:** `KOI`.
- **Soglie del temporale:** `storm`, nella funzione `sky`.

I caratteri sono incorporati nella pagina: non ci sono richieste esterne.

Il backend rilegge `index.html` a ogni apertura: dopo averlo sostituito basta ricaricare la pagina. Se cambia `server.py`, va riavviato il servizio.

## Lingua

Ogni testo sta accanto alla sua traduzione, senza file di dizionario: `T(it,en)` nella pagina, `M(it,en)` (messaggi per la pagina, scelti alla risposta) e `L(it,en)` (riga di comando) in `server.py` e `server.ps1`, `L "it" "en"` negli script bash. La pagina manda `X-Lingua: it|en` e il server traduce gli errori; senza intestazione risponde in italiano. Aggiungendo un testo, scrivi sempre le due lingue.
