# Condominio Koi

Dashboard in pixel art di un nodo Proxmox. L'elenco di LXC e VM arriva dal server: il palazzo si costruisce da solo e si aggiorna quando ne aggiungi o togli.

## Sul server, in un LXC (consigliato)

1. Copia questa cartella sull'host Proxmox: `scp -r condominio root@IP_DEL_SERVER:/root/`
2. Sull'host lancia: `bash /root/condominio/installa.sh`
3. Leggi il riepilogo e rispondi `s`. Alla fine compare l'indirizzo da aprire.

L'installatore crea:
- un LXC Debian senza privilegi (1 core, 256 MB, 2 GB) che parte con il server;
- l'utente `condominio@pve` con un token che ha solo il ruolo `PVEAuditor`, cioè sola lettura.

Per scegliere disco o rete: `STORAGE=local-zfs BRIDGE=vmbr1 bash installa.sh`

La pagina non ha password: la vede chiunque sia nella tua rete di casa. Non aprirla verso internet.

### Aggiornare

Ricopia la cartella sull'host, poi, con il numero del tuo LXC:

    pct push NUMERO /root/condominio/server.py /opt/condominio/server.py --perms 644
    pct push NUMERO /root/condominio/index.html /opt/condominio/index.html --perms 644
    pct exec NUMERO -- systemctl restart condominio

### Rimuovere tutto

Il numero dell'LXC è quello mostrato nel riepilogo.

    pct stop NUMERO
    pct destroy NUMERO
    pveum user delete condominio@pve

Usa gli stessi comandi se l'installazione si interrompe a metà e vuoi ripartire: quello che non esiste ancora dà solo un errore innocuo.

## Da questo PC Windows

Doppio clic su `Avvia.cmd`. La prima volta chiede indirizzo, ID e segreto del token. Il token si crea in Proxmox:

1. Datacenter > Permessi > Utenti > Aggiungi: `condominio`, realm `Proxmox VE authentication server`.
2. Datacenter > Permessi > Token API > Aggiungi: utente `condominio@pve`, ID `dashboard`. Copia il segreto, si vede una volta sola.
3. Datacenter > Permessi > Aggiungi, due volte (permesso utente e permesso token API): percorso `/`, ruolo `PVEAuditor`.

Il token resta cifrato in `%APPDATA%\CondominioKoi`. La pagina si apre solo da quel PC. Per cambiare dati: `Avvia.cmd -Riconfigura`.

## Come si leggono i dati

- **CPU:** media di circa 30 secondi, in percentuale dei core assegnati.
- **Rete:** traffico totale, anche tra LXC e verso la rete di casa. Proxmox aggiorna i contatori circa ogni 10 secondi.
- **Dischi:** lo spazio di archiviazione più pieno del nodo.
- **Avviso rosso:** era acceso e si è fermato senza un comando di arresto da Proxmox. Anche uno spegnimento fatto da dentro la macchina conta come caduta. Torna normale quando riparte.
- **Puntino ambra:** è spento ma ha l'avvio automatico, quindi ripartirà al prossimo riavvio dell'host. Non è un allarme.
- **Riavvio della dashboard:** la memoria delle cadute riparte da zero, quindi non segnala ciò che si è fermato mentre era chiusa.
- **Nebbia:** i dati non arrivano. Il motivo è scritto in alto a destra.

## Se rinnovi il certificato di Proxmox

La dashboard si ferma apposta, senza inviare il token. Su Windows riconfigura. Nell'LXC aggiorna `impronta` in `/etc/condominio/config.json` e riavvia con `systemctl restart condominio`.

---

Progetto indipendente: non è un prodotto Proxmox e non è affiliato a Proxmox Server Solutions GmbH, né approvato o sponsorizzato da essa. Proxmox® è un marchio registrato di Proxmox Server Solutions GmbH, citato solo per indicare la compatibilità.
