# Condominio Koi: guide

**English** · [Italiano](LEGGIMI.md)

A pixel art dashboard of a Proxmox node. The list of LXCs and VMs comes from the server: the building assembles itself and updates when you add or remove one.

## Language

English or Italian.

- **Page:** follows the browser language; the menu at the top changes it and the choice stays in that browser.
- **Installers:** `installa.sh` and `installa-windows.ps1` ask at the start and save it in `config.json` (`lingua`).
- **Other commands:** `KOI_LANG=it|en` wins, then `lingua` in the configuration, then the system language.

## A machine's card

Click an apartment, a house or a fish (or "Open the card") to see status, CPU, RAM, disk and, if enabled, the levers to power on, shut down and restart. Close it with × or Esc. For VMs Proxmox does not know the used space: only the allocated size is shown.

### Levers

They are **disabled** until you enable them (the wizard asks, or `bash aggiorna.sh --comandi` for an LXC, `server.py --comandi` on a desktop, `Avvia.cmd -Comandi` on Windows).

- Every action asks for the Proxmox **`root@pam` password**, and the 6-digit code if root uses two-factor authentication (TOTP only, not security keys). The password is not stored or logged.
- They work only if the page is open **over HTTPS** (behind a proxy with `fidati_proxy`) or **from the computer itself**: over HTTP on the home network the password would travel in clear text.
- Shutdown is the clean one (like "Shutdown" in Proxmox).
- **Locked machines:** add the `koi-bloccato` tag in Proxmox, or choose the numbers in the configurator. The dashboard's LXC is locked automatically. The lock applies to the dashboard, not to Proxmox.

## Install on Linux

```bash
bash installa.sh              # asks: Linux desktop or LXC on a Proxmox host
bash installa.sh --desktop    # Linux desktop only (normal user, Python 3.9+)
bash installa.sh --lxc        # Proxmox host only (root)
```

In both cases a wizard asks for:

1. Proxmox address, token ID and secret (skipped if already configured);
2. where to open the dashboard: 1) this computer only, 2) home network, 3) Caddy/HTTPS on the same machine, 4) Caddy on another server via ZeroTier, 5) Caddy on another server via Tailscale, 6) Tailscale Serve on the same machine, 7) other/manual;
3. password (required for LAN and external access) and, if you want, a 6-digit TOTP code.

### Linux desktop

Needs Python 3.9 or later, nothing else. The installer copies the files to `~/.local/share/condominio-koi`, adds **Condominio Koi** to the application menu (start it with `~/.local/share/condominio-koi/avvia.sh`) and asks whether to start it at login. The configuration is in `~/.config/condominio-koi/config.json`.

### Proxmox host (LXC)

1. Copy this folder to the host: `scp -r condominio-koi root@SERVER_IP:/root/`
2. On the host: `bash /root/condominio-koi/installa.sh` and choose option 2.
3. Read the summary and answer `y`. The installer creates an unprivileged Debian LXC (1 core, 256 MB, 2 GB) with autostart and the user `condominio@pve` with a read-only token (`PVEAuditor`). Then the access wizard starts.
4. At the end it prints the address to open.

The installer also asks for the LXC network: DHCP (just press Enter) or a static IP with gateway and DNS, and an optional VLAN. The same choices can be passed as variables, with disk and bridge:

```bash
STORAGE=local-zfs BRIDGE=vmbr1 bash installa.sh --lxc
IP_LXC=192.168.1.50/24 GATEWAY=192.168.1.1 VLAN=20 bash installa.sh --lxc
```

If the bridge has no IPv4, or Proxmox must be reached at another address, use `PVE_IP=...`. With the Caddy options (3, 4, 5) the wizard prepares a `Caddyfile` to copy to the Caddy server.

Never expose it over plain HTTP outside your home. See [configuration](docs/en/CONFIGURATION.md) and [security](docs/en/SECURITY.md).

### Update on Linux

**Installed LXC:** copy the updated folder to the Proxmox host and run:

```bash
cd /root/condominio-koi
bash aggiorna.sh
```

The script finds the LXC with hostname `condominio` (or use `LXC=NUMBER bash aggiorna.sh`), replaces `server.py` and `index.html` in `/opt/condominio`, restarts the service and checks it. Access settings in `/etc/condominio/config.json` are not touched: it only adds the LXC number (`proprio`) to lock its levers. `bash aggiorna.sh --comandi` enables the levers.

To also change how the dashboard is exposed:

```bash
bash aggiorna.sh --zerotier 10.147.20.247 --dominio condominio.example.com
bash aggiorna.sh --tailscale 100.64.0.10 --dominio condominio.example.com
bash aggiorna.sh --caddy --dominio condominio.example.com
```

To configure access after an update:

```bash
pct enter NUMBER
python3 /opt/condominio/server.py --configura /etc/condominio/config.json
systemctl restart condominio
exit
```

**Desktop:** copy the new `server.py` and `index.html` to `~/.local/share/condominio-koi` and restart `avvia.sh`.

### Remove

**LXC:**

```bash
pct stop NUMBER
pct destroy NUMBER
pveum user delete condominio@pve
```

**Desktop:**

```bash
rm -rf ~/.local/share/condominio-koi ~/.config/condominio-koi
rm -f ~/.local/share/applications/condominio-koi.desktop ~/.config/autostart/condominio-koi.desktop
```

## Install on Windows (no Python)

Needs Windows 10 version 1803 or later (PowerShell 5.1 and .NET Framework 4.7.2). From the project folder, in PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File installa-windows.ps1
```

The script copies the files to `%LOCALAPPDATA%\Programs\CondominioKoi`, reads the Proxmox address and token in a window (the token is encrypted with DPAPI in `%APPDATA%\CondominioKoi\config.json`), asks how to open the dashboard and sets password, TOTP and API token.

Create the Proxmox token like this:

1. Datacenter > Permissions > Users > Add: `condominio`, realm `Proxmox VE authentication server`.
2. Datacenter > Permissions > API Tokens > Add: user `condominio@pve`, ID `dashboard`. Copy the secret, it is shown only once.
3. Datacenter > Permissions > Add, twice (user permission and API token permission): path `/`, role `PVEAuditor`.

Afterwards use `%LOCALAPPDATA%\Programs\CondominioKoi\Avvia.cmd`. To change the Proxmox data: `Avvia.cmd -Riconfigura`; to set a password: `Avvia.cmd -ImpostaPassword`; for an API token: `Avvia.cmd -TokenApi name`.

**Update:** close the `Avvia.cmd` window and copy `server.ps1`, `index.html` and `Avvia.cmd` to the installation folder (or run `installa-windows.ps1` again). **Remove:** `powershell -NoProfile -ExecutionPolicy Bypass -File installa-windows.ps1 -Disinstalla`; the configuration in `%APPDATA%\CondominioKoi` stays, delete it by hand if you no longer need it.

## Reading the data

- **Cluster:** with more than one node, buttons let you pick which building to watch; next to each name you see whether it is off or how many machines crashed. If `nodo` is set in the configuration, only that one is shown.
- **CPU:** average of about 30 seconds, as a percentage of the assigned cores.
- **Network:** total traffic, including between LXCs and to the home network. Proxmox updates the counters about every 10 seconds.
- **Disks:** the fullest storage of the node.
- **Red notice:** it was running and stopped without a shutdown command from Proxmox. A shutdown from inside the machine also counts as a crash.
- **Amber dot:** off but set to autostart. Not an alarm.
- **Dashboard restart:** the memory of crashes starts from zero.
- **Fog:** no data is coming in. The reason is shown at the top right.

## If you renew the Proxmox certificate

The dashboard stops on purpose, without sending the token. On Windows reconfigure; on Linux/LXC update `impronta` in `config.json` and restart the backend.

---

Independent project: it is not a Proxmox product and is not affiliated with, approved or sponsored by Proxmox Server Solutions GmbH. Proxmox® is a registered trademark of Proxmox Server Solutions GmbH, mentioned only to state compatibility.
