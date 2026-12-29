# Condominio Koi

**English** · [Italiano](README.it.md)

![The dashboard in the evening: building, houses and pond](docs/copertina.jpg)

*Example with made-up names and values.*

A pixel art dashboard for Proxmox VE servers. The server is an apartment building: at a glance you see who is on, who is under strain and how much network traffic is flowing.

Click a machine to open its card, 90s style. By default the dashboard only reads. If you enable them, the levers on the card power on, shut down and restart, asking for the Proxmox root password every time ([how it works](GUIDE.md#levers)).

> Independent project: it is not a Proxmox product and is not affiliated with, approved or sponsored by Proxmox Server Solutions GmbH. Proxmox® is a registered trademark of Proxmox Server Solutions GmbH, mentioned only to state compatibility.

## Reading the scene

| In the scene | On the server |
|---|---|
| Apartment | an LXC |
| Small house | a VM |
| People at home | CPU: from 1 (below 10%) to 10 (90% and up) |
| Boxes | RAM: one every 10% |
| Dark room | off |
| Red notice on the door | it was running and stopped on its own |
| Amber dot | off, but set to autostart |
| Blue light | paused VM |
| Waterfall and stream | total download and upload |
| Koi fish | the 12 running machines with most traffic |
| Basement | host CPU, RAM and fullest disk |
| Thunderstorm | host CPU at 85% or more, or RAM at 90% or more |
| Fog | no data is coming in |

The building assembles itself from the Proxmox list and updates when you add or remove a machine.

## Language

The page, the server, the installers and the PowerShell scripts speak English and Italian. The page follows the browser language and has a menu at the top; the scripts follow the system language, or `KOI_LANG=it|en`. Some file names and configuration keys are Italian (`installa.sh` installs, `aggiorna.sh` updates, `avvia.sh` / `Avvia.cmd` start).

## Try it without a server

Open `index.html` in a browser: a demo starts with fake data, scenarios and sliders.

## Install

On Linux (desktop or Proxmox host) a single script with a menu:

```bash
bash installa.sh
```

For the LXC on the Proxmox host, alternatively:

```bash
scp -r condominio-koi root@SERVER_IP:/root/
ssh -t root@SERVER_IP bash /root/condominio-koi/installa.sh
```

The LXC installer shows a summary and asks for confirmation, then creates a small Debian LXC and a read-only Proxmox user. In both cases a wizard asks how to reach the dashboard (local only, LAN, Caddy on the same machine, Caddy on another server via ZeroTier or Tailscale, Tailscale Serve or a manual mode for experts) and sets password, TOTP and API tokens.

> **Windows:** the current version of `server.ps1` and `installa-windows.ps1` has not been run on a Windows PC yet. Please report problems.

On Windows use `installa-windows.ps1` directly from the PC, without Python and without LXC. The [guide](GUIDE.md) covers installation, updates and removal; [CONFIGURATION.md](docs/en/CONFIGURATION.md) the access options.

> Without a password the page is visible to anyone on the network. Access from outside needs a password and HTTPS (for example with Caddy) or a private VPN (ZeroTier or Tailscale). Details in [SECURITY.md](docs/en/SECURITY.md).

### Which servers it works on

Nothing is tied to a particular server: machines, resources and disks come from the Proxmox API. The installer needs:

- a bridge with an IPv4 address (`vmbr0`, or `BRIDGE=name`);
- DHCP on that network, or a static IP (with gateway and optional VLAN);
- internet access, to download the Debian template.

So far it has been tried on one server with one node. In a cluster you pick the node with the buttons above the scene (tested only against a fake Proxmox).

## Contents

| File | What it is for |
|---|---|
| `index.html` | the page: graphics, animation, login and demo |
| `server.py` | the Linux backend (desktop and LXC, Python 3.9+, no dependencies) |
| `installa.sh` | Linux installer: desktop or LXC on a Proxmox host |
| `aggiorna.sh` | updates an installed `condominio` LXC |
| `avvia.sh` | start on a Linux desktop |
| `server.ps1`, `Avvia.cmd` | Windows backend (PowerShell 5.1, no Python) |
| `installa-windows.ps1` | Windows installer |
| `tests/` | tests for both backends, with made-up data |

## Documentation

- [Guide](GUIDE.md): install, update, remove
- [Configuration](docs/en/CONFIGURATION.md): `config.json` keys, password, TOTP, API tokens, access from outside
- [Security](docs/en/SECURITY.md): permissions, tokens, passwords, external access

In Italian only: [maintenance](docs/MANUTENZIONE.md), [architecture](docs/ARCHITETTURA.md), [review and known issues](docs/REVISIONE.md).

## Testing the code

With Python 3.9 or later:

```bash
python3 tests/test_server.py
```

On Windows, for the other backend:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_server.ps1
```

## License and credits

Copyright 2026 truetype74. The code is released under the [Apache 2.0](LICENSE) license.

You can use, modify and redistribute it, also commercially. If you redistribute it, keep the copyright and license, carry over the credits in the [NOTICE](NOTICE) file and state which files you changed. A link to this project on the page is appreciated.

The code was written largely with the help of Claude, an AI by Anthropic.
