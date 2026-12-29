# Condominio Koi

[English](README.md) · **Italiano**

![La dashboard di sera: palazzo, casette e stagno](docs/copertina.jpg)

*Esempio con nomi e valori inventati.*

Dashboard in pixel art per server Proxmox VE. Il server è un condominio: a colpo d'occhio si vede chi è acceso, chi è sotto sforzo e quanta rete passa.

Cliccando una macchina si apre la sua scheda, in stile anni '90. La dashboard di suo legge soltanto. Se le abiliti, le levette della scheda accendono, spengono e riavviano, chiedendo ogni volta la password di root di Proxmox ([come funziona](LEGGIMI.md#levette)).

> Progetto indipendente: non è un prodotto Proxmox e non è affiliato a Proxmox Server Solutions GmbH, né approvato o sponsorizzato da essa. Proxmox® è un marchio registrato di Proxmox Server Solutions GmbH, citato solo per indicare la compatibilità.

## Come si legge la scena

| Nella scena | Sul server |
|---|---|
| Appartamento | un LXC |
| Casetta | una VM |
| Persone in casa | CPU: da 1 (sotto il 10%) a 10 (dal 90%) |
| Scatoloni | RAM: uno ogni 10% |
| Stanza buia | spento |
| Avviso rosso sulla porta | era acceso e si è fermato da solo |
| Puntino ambra | spento, ma con l'avvio automatico |
| Luce blu | VM in pausa |
| Cascata e ruscello | download e upload totali |
| Carpe koi | le 12 macchine accese con più traffico |
| Seminterrato | CPU, RAM e disco più pieno dell'host |
| Temporale | CPU dell'host dall'85% o RAM dal 90% |
| Nebbia | i dati non arrivano |

Il palazzo si costruisce da solo dall'elenco di Proxmox e si aggiorna quando aggiungi o togli una macchina.

## Lingua

Pagina, server, installatori e script PowerShell parlano italiano e inglese. La pagina segue la lingua del browser e si cambia dal menu in alto; gli script seguono quella del sistema, oppure `KOI_LANG=it|en`.

## Provarla senza server

Apri `index.html` nel browser: parte una demo con dati finti, scenari e cursori.

## Installarla

Su Linux (desktop o host Proxmox) c'è un unico script con menu:

```bash
bash installa.sh
```

Per l'LXC sull'host Proxmox, in alternativa:

```bash
scp -r condominio-koi root@IP_DEL_SERVER:/root/
ssh -t root@IP_DEL_SERVER bash /root/condominio-koi/installa.sh
```

L'installatore LXC mostra un riepilogo e chiede conferma; poi crea un piccolo LXC Debian e un utente Proxmox in sola lettura. In entrambi i casi un wizard chiede come raggiungere la dashboard (solo locale, LAN, Caddy sulla stessa macchina, Caddy su un altro server via ZeroTier o Tailscale, Tailscale Serve oppure modalità manuale per esperti) e imposta password, TOTP e token API. Le opzioni Tailscale restano selezionabili, ma il wizard avvisa se `tailscale` non risulta installato.

> **Windows:** la versione attuale di `server.ps1` e `installa-windows.ps1` non è ancora stata eseguita su un PC Windows. Segnala i problemi.

Su Windows si usa `installa-windows.ps1` direttamente dal PC, senza Python e senza LXC. La [guida](LEGGIMI.md) spiega installazione, aggiornamenti e rimozione; [CONFIGURAZIONE.md](docs/CONFIGURAZIONE.md) le opzioni di accesso.

> Senza password la pagina è visibile a chiunque sia nella rete. Per l'accesso da fuori servono password e HTTPS (per esempio con Caddy) oppure una VPN privata (ZeroTier o Tailscale); il wizard copre questi casi e la configurazione manuale per esperti. Dettagli in [SICUREZZA.md](docs/SICUREZZA.md).

### Su quali server funziona

Nulla è legato a un server particolare: macchine, risorse e dischi arrivano dall'API di Proxmox. L'installatore richiede:

- un bridge con indirizzo IPv4 (`vmbr0`, oppure `BRIDGE=nome`);
- un DHCP su quella rete, oppure un IP fisso (con gateway e VLAN facoltativa);
- internet, per scaricare il modello Debian.

Finora è stata provata su un solo server, con un nodo. In un cluster si sceglie il nodo con i pulsanti sopra la scena (provato solo con un Proxmox finto); `nodo` nella [configurazione](docs/ARCHITETTURA.md) la limita a uno. I limiti ancora da superare sono nella [revisione](docs/REVISIONE.md).

## Contenuto

| File | A cosa serve |
|---|---|
| `index.html` | la pagina: grafica, animazione, login e demo |
| `server.py` | il backend per Linux (desktop e LXC, Python 3.9+, nessuna dipendenza) |
| `installa.sh` | l'installatore per Linux: desktop o LXC su host Proxmox |
| `aggiorna.sh` | aggiorna un LXC `condominio` già installato |
| `avvia.sh` | l'avvio sul desktop Linux |
| `server.ps1`, `Avvia.cmd` | il backend per Windows (PowerShell 5.1, senza Python) |
| `installa-windows.ps1` | l'installatore per Windows |
| `tests/` | le prove dei due backend, con dati inventati |

## Documentazione

- [README in inglese](README.md), [guide](GUIDE.md)
- [Guida all'uso](LEGGIMI.md): installare, aggiornare, rimuovere
- [Configurazione](docs/CONFIGURAZIONE.md): chiavi di `config.json`, password, TOTP, token API, accesso da fuori (Caddy, ZeroTier, Tailscale o manuale)
- [Manutenzione](docs/MANUTENZIONE.md): aggiornamenti, backup, recupero password, diagnosi, come aggiungere opzioni
- [Architettura](docs/ARCHITETTURA.md): come funziona, formato dei dati, come modificarla
- [Sicurezza](docs/SICUREZZA.md): permessi, token, password, accesso esterno
- [Revisione](docs/REVISIONE.md): difetti noti e cosa è stato provato

## Provare il codice

Con Python 3.9 o successivo:

```bash
python3 tests/test_server.py
```

Su Windows, per l'altro backend:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_server.ps1
```

## Licenza e crediti

Copyright 2026 truetype74. Il codice è distribuito con licenza [Apache 2.0](LICENSE).

Puoi usarlo, modificarlo e ridistribuirlo, anche a scopo commerciale. Se lo ridistribuisci, conserva il copyright e la licenza, riporta i crediti del file [NOTICE](NOTICE) e segnala i file che hai modificato. È gradito un link a questo progetto anche nella pagina.

Il codice è stato scritto in gran parte con l'aiuto di Claude, un'intelligenza artificiale di Anthropic.
