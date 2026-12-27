# Revisione del 27 dicembre 2026

Esaminati `index.html`, `server.py`, `server.ps1`, `installa.sh` e `Avvia.cmd`.

I tre difetti principali sono **corretti nel progetto**. Una dashboard installata prima di questa data li ha ancora: va aggiornata come spiegato nella [guida](../LEGGIMI.md). I punti minori restano aperti.

## Difetti corretti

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

## Usarla su qualsiasi Proxmox

Già generico:

- elenco, nomi, core, RAM e dischi arrivano dall'API;
- il palazzo si adatta al numero di LXC e VM;
- l'installatore trova da solo storage, modello Debian, numero libero, indirizzo e certificato.

Ancora da generalizzare:

| Limite | Cosa servirebbe |
|---|---|
| Mostra un solo nodo | scelta del nodo nella pagina, o un palazzo per nodo |
| L'LXC riceve l'indirizzo solo dal DHCP | opzioni per IP fisso, gateway e VLAN |
| L'host deve avere un IPv4 sul bridge scelto | opzione per indicare l'indirizzo di Proxmox |
| Serve internet per scaricare Debian | opzione per usare un modello già presente |
| Aggiornamento con comandi a mano | uno script `aggiorna.sh` |
| Arredo scelto dal nome | regole personalizzabili; i nomi sconosciuti hanno già uno studio generico |
| Testi solo in italiano | traduzioni |

## Cosa è stato provato

| Prova | Esito |
|---|---|
| `tests/test_server.py` | superata; eseguita con Python nel browser |
| `tests/test_server.ps1` | superata |
| Installazione su un server vero, nodo singolo | riuscita il 26 dicembre 2026 |
| Aggiornamento dello stesso server con le correzioni | riuscito il 27 dicembre 2026: stesso nodo, stessi stati, nessun falso allarme subito dopo |

Non provati: una caduta vera e un arresto fallito su un server, un cluster con più nodi, versioni di Proxmox diverse da quella usata, reti senza DHCP.
