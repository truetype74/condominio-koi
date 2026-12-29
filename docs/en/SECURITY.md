# Security

[Italiano](../SICUREZZA.md)

## Protections

- **Read-only token:** with the token the backend only makes GET requests. The token has the `PVEAuditor` role and, if it turns out to have other privileges, the dashboard refuses to start.
- **Commands only with the root password:** disabled unless you enable them. Every power on, shutdown or restart asks for the `root@pam` password (and TOTP if set), used to get a ticket that is consumed at once: it is not stored or logged. Accepted only over HTTPS or from the computer itself, with a temporary block after too many errors.
- **Certificate:** the Proxmox certificate fingerprint is checked before the token is sent. If it changed, the token is not sent.
- **Proxmox token in the LXC:** in a file readable only by the `condominio` user that runs the service.
- **Proxmox token on Windows:** encrypted; only the user who entered it can open it, on that PC.
- **Unprivileged LXC**, with a service that cannot gain privileges.
- **Requests from other sites:** the backend answers only to IP addresses and local network names, plus the names listed in `nomi`.
- **Password, sessions and API tokens:** enabled with the `accesso` section. PBKDF2-HMAC-SHA256 with salt (`600000` iterations), `HttpOnly` + `SameSite=Strict` session cookie (+ `Secure` behind HTTPS), logout, temporary block after too many attempts, read-only API tokens stored only as hashes.
- **Optional TOTP** (RFC 6238). The secret is stored in `config.json`: protect it like the Proxmox token.
- **CSRF:** POST requests require the `X-Richiesta: koi` header and a JSON body.

## What the levers imply

The root password passes through the backend: whoever can modify the dashboard files, or the HTTPS proxy in front of it, can capture it and control the whole server. Enable the levers only if you trust both, protect the page with password and TOTP, and do not use `comandi_http`.

## Local network only

Without `accesso` the page has no password: anyone on your network sees machine names, states and load. Set a password (`server.py --password` / `Avvia.cmd -ImpostaPassword`) and restart.

With `ascolto: rete` the connection is unencrypted HTTP: acceptable on a home LAN for a dashboard, but password and cookie travel in clear text.

## Access from outside

This needs **a password and HTTPS**:

- **ZeroTier or Tailscale + Caddy on another server:** the backend listens only on its VPN address, `fidati_proxy: true`, public domain in `nomi`, password and TOTP.
- **Caddy on the same machine:** the backend listens only on `127.0.0.1`.
- **Tailscale Serve:** the backend stays `locale`, the `*.ts.net` name goes in `nomi`.
- **Never expose** the Proxmox API (port 8006), the Proxmox token or the plain HTTP backend to the internet.
- **Cloudflare Tunnel** is an easy alternative, but data goes through Cloudflare; pair it with Cloudflare Access.
- Use `fidati_proxy: true` only if the proxy is local or on a trusted channel.

See [CONFIGURATION.md](CONFIGURATION.md).

## Good practices

- Long, unique password (12-16 characters or more); TOTP if exposed to the internet.
- Keep API tokens in a password manager; revoke them when not needed.
- If the Proxmox token leaks, delete it at once from the host:

```bash
pveum user token remove condominio@pve dashboard
```

## What not to commit

- `config.json` (Proxmox token, TOTP secret, password and token hashes);
- passwords, fingerprints and addresses of your network;
- screenshots or lists with real machine names, if the repository is public.
