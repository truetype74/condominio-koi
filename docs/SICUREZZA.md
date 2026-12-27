# Sicurezza

## Protezioni presenti

- **Sola lettura:** il backend sa fare soltanto richieste GET. Il token ha il ruolo `PVEAuditor` e, se risulta avere altri privilegi, la dashboard si rifiuta di partire.
- **Certificato:** l'impronta del certificato di Proxmox viene confrontata prima di inviare il token. Se è cambiata, il token non parte.
- **Token nell'LXC:** è in un file leggibile solo dall'utente `condominio`, con cui gira il servizio.
- **Token su Windows:** è cifrato e lo può aprire solo l'utente che l'ha inserito, su quel PC.
- **LXC senza privilegi**, con un servizio che non può acquisirne.
- **Accesso da altri siti:** il backend risponde solo a indirizzi IP e nomi di rete locale. Così un sito esterno non può leggere i dati passando dal tuo browser.

## Limiti da conoscere

- **La pagina non ha password.** Chi è nella tua rete vede nomi, stati e carichi delle macchine.
- **Il collegamento tra browser e backend è HTTP**, non cifrato.
- **Non pubblicarla** con port forwarding, tunnel o reverse proxy senza un accesso protetto davanti. Da fuori casa è preferibile una VPN.
- **Google Fonts:** la pagina scarica i caratteri da Google, che quindi vede l'indirizzo IP di chi la apre. Senza internet usa i caratteri del sistema.

## Cosa non mettere nel repository

- `config.json`, che contiene il token;
- password, impronte e indirizzi della propria rete;
- schermate o elenchi con i nomi delle macchine vere, se il repository è pubblico.

`.gitignore` esclude già `config.json` e `prova-da-fuori.ps1`, uno strumento di prova che contiene un indirizzo locale. Le schermate vanno controllate a mano.

## Se il token finisce in giro

Sull'host Proxmox, eliminalo subito:

```bash
pveum user token remove condominio@pve dashboard
```

La dashboard smette di leggere i dati. Per ripartire, rimuovi e reinstalla come spiegato nella [guida](../LEGGIMI.md).
