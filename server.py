#!/usr/bin/env python3
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
"""Condominio Koi - backend in sola lettura, da tenere in un LXC.

Legge l'API di Proxmox (solo richieste GET) e la passa alla pagina. Nessuna dipendenza
oltre a Python 3.9+. Configurazione in JSON: url, impronta (SHA-256 del certificato), token, nodo.
"""
import hashlib
import hmac
import http.client
import ipaddress
import json
import math
import os
import socket
import ssl
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

CARTELLA = os.path.dirname(os.path.abspath(__file__))


class Errore(Exception):
    """Errore con un messaggio adatto alla pagina."""


class Pve:
    def __init__(self, cfg):
        u = urlsplit(cfg["url"])
        if u.scheme != "https":
            raise SystemExit("L'indirizzo di Proxmox deve essere https.")
        self.host, self.porta = u.hostname, u.port or 8006
        self.impronta = cfg["impronta"].replace(":", "").strip().lower()
        if len(self.impronta) != 64:
            raise SystemExit("Manca l'impronta SHA-256 del certificato di Proxmox.")
        self.auth = "PVEAPIToken=" + cfg["token"]

    def get(self, percorso):
        """Unico metodo verso Proxmox: GET. Il certificato si controlla prima di inviare il token."""
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE  # sostituito dal confronto dell'impronta qui sotto
        c = http.client.HTTPSConnection(self.host, self.porta, timeout=6, context=ctx)
        try:
            c.connect()
            vista = hashlib.sha256(c.sock.getpeercert(binary_form=True)).hexdigest()
            if not hmac.compare_digest(vista, self.impronta):
                raise Errore("Il certificato di Proxmox è cambiato: token non inviato. Se lo hai rinnovato tu, aggiorna l'impronta.")
            c.request("GET", "/api2/json" + percorso, headers={"Authorization": self.auth})
            r = c.getresponse()
            corpo = r.read()
        except (OSError, http.client.HTTPException):
            raise Errore("Proxmox non è raggiungibile.") from None
        finally:
            c.close()
        if r.status == 401:
            raise Errore("Proxmox ha rifiutato il token (401). Controlla ID e segreto.")
        if r.status == 403:
            raise Errore("Al token manca un permesso di lettura (403).")
        if r.status != 200:
            raise Errore(f"Proxmox ha risposto con errore {r.status}.")
        return json.loads(corpo)["data"]


class Lettore:
    def __init__(self, get, nodo=""):
        self.get, self.nodo = get, nodo
        self.permessi_ok = False
        self.rete, self.medie, self.avvio = {}, {}, {}
        self.accesi, self.fermati, self.registro = set(), {}, (None, -99.0)

    def controlla_permessi(self):
        # Il token deve poter solo leggere: tutti i privilegi di PVEAuditor finiscono in .Audit
        nomi = sorted({p for v in (self.get("/access/permissions") or {}).values() for p in v})
        if not nomi:
            raise Errore("Il token non ha permessi. In Proxmox assegna il ruolo PVEAuditor sul percorso / al token e al suo utente.")
        troppi = [n for n in nomi if not n.endswith(".Audit")]
        if troppi:
            raise Errore(f"Il token può fare più che leggere ({', '.join(troppi[:3])}). Usane uno con il solo ruolo PVEAuditor.")
        self.permessi_ok = True

    def velocita(self, k, giu, su, ora):
        """Mb/s dai contatori, che Proxmox aggiorna circa ogni 10 secondi."""
        v = self.rete.get(k)
        if not v or giu < v["giu"] or su < v["su"]:
            v = self.rete[k] = {"giu": giu, "su": su, "t": ora, "dl": 0.0, "ul": 0.0}
            return v
        s = ora - v["t"]
        if (giu, su) != (v["giu"], v["su"]):
            if s >= 1:
                v.update(dl=(giu - v["giu"]) * 8 / 1e6 / s, ul=(su - v["su"]) * 8 / 1e6 / s, giu=giu, su=su, t=ora)
        elif s > 25:
            v.update(dl=0.0, ul=0.0)
        return v

    def scegli_nodo(self, nodi):
        """Il nodo configurato, altrimenti quello che risponde alle richieste; per ultimo il primo acceso."""
        if not self.nodo:
            try:
                self.nodo = next((n["name"] for n in self.get("/cluster/status") or [] if n.get("type") == "node" and n.get("local")), "")
            except Errore:
                pass
        return self.nodo or next((n["node"] for n in sorted(nodi, key=lambda n: n["node"]) if n.get("status") == "online"), "")

    def motivo_arresto(self, k, nodo, ora):
        """voluto, caduta, attesa (riavvio o backup in corso) o ignoto (registro non leggibile)."""
        if ora - self.registro[1] > 20:
            try:
                self.registro = (self.get(f"/nodes/{nodo}/tasks?source=all&limit=500") or [], ora)
            except Errore:
                self.registro = (None, ora)
        if self.registro[0] is None:
            return "ignoto"
        for t in sorted(self.registro[0], key=lambda t: t.get("starttime") or 0, reverse=True):
            tipo, in_corso = t.get("type", ""), not t.get("endtime")
            if tipo == "vzdump" and in_corso:
                return "attesa"
            if str(t.get("id")) != k:
                continue
            if tipo in ("vzstop", "vzshutdown", "vzsuspend", "qmstop", "qmshutdown", "qmsuspend"):
                if in_corso or str(t.get("status") or "OK").startswith(("OK", "WARNINGS")):
                    return "voluto"
                continue  # arresto non riuscito: la macchina era rimasta accesa
            if tipo in ("vzreboot", "qmreboot"):
                return "attesa" if in_corso else "caduta"
            if tipo in ("vzstart", "qmstart", "qmresume"):
                return "caduta"
        return "caduta"

    def caduta(self, k, nodo, ora):
        """Decide una volta sola: più tardi l'arresto potrebbe non essere più nel registro di Proxmox."""
        if self.fermati[k] in ("attesa", "ignoto"):
            self.fermati[k] = self.motivo_arresto(k, nodo, ora)
        return self.fermati[k] in ("caduta", "ignoto")  # nel dubbio avvisa

    def stato(self, o, k, nodo, pausa, ora):
        """on, paused, off (spento), down (era acceso e si è fermato da solo), unk."""
        if o.get("status") == "running":
            self.accesi.add(k)
            self.fermati.pop(k, None)
            return "paused" if k in pausa else "on"
        if o.get("status") != "stopped":
            return "unk"
        if k in self.accesi:
            self.accesi.discard(k)
            self.fermati[k] = "attesa"
            self.registro = (None, -99.0)
        return "down" if k in self.fermati and self.caduta(k, nodo, ora) else "off"

    def avvio_automatico(self, o, k, nodo, ora):
        a = self.avvio.get(k)
        if not a or ora - a[1] > 300:
            try:  # della configurazione si tiene solo "avvio automatico"
                a = self.avvio[k] = (str(self.get(f"/nodes/{nodo}/{o['type']}/{k}/config").get("onboot", 0)) == "1", ora)
            except Errore:
                pass
        return bool(a and a[0])

    def leggi(self, ora=None):
        if not self.permessi_ok:
            self.controlla_permessi()
        ora = time.monotonic() if ora is None else ora
        tutto = self.get("/cluster/resources") or []
        nodi = [n for n in tutto if n["type"] == "node"]
        nodo = self.scegli_nodo(nodi)
        if not nodo:
            raise Errore("Il token non vede nessun nodo acceso.")
        st = self.get(f"/nodes/{nodo}/status")
        ospiti = sorted((o for o in tutto if o["type"] in ("lxc", "qemu") and o.get("node") == nodo and not o.get("template")), key=lambda o: o["vmid"])
        pausa = set()
        if any(o["type"] == "qemu" and o.get("status") == "running" for o in ospiti):
            try:
                pausa = {str(q["vmid"]) for q in self.get(f"/nodes/{nodo}/qemu?full=1") if q.get("qmpstatus") in ("paused", "suspended")}
            except Errore:
                pass
        elenco = []
        for o in ospiti:
            k, maxmem = str(o["vmid"]), o.get("maxmem") or 0
            s = self.stato(o, k, nodo, pausa, ora)
            cpu = ram = dl = ul = 0.0
            if s in ("on", "paused"):
                cpu = min(100.0, 100 * (o.get("cpu") or 0))
                if k in self.medie:  # media mobile, per non far andare e venire le persone
                    v, t = self.medie[k]
                    cpu = v + (cpu - v) * (1 - math.exp(-(ora - t) / 30))
                self.medie[k] = (cpu, ora)
                ram = min(100.0, 100 * (o.get("mem") or 0) / maxmem) if maxmem else 0.0
                v = self.velocita(k, o.get("netin") or 0, o.get("netout") or 0, ora)
                dl, ul = v["dl"], v["ul"]
            else:
                self.medie.pop(k, None)
                self.rete.pop(k, None)
            elenco.append({"id": int(o["vmid"]), "name": str(o.get("name") or k), "type": "VM" if o["type"] == "qemu" else "LXC", "state": s,
                           "auto": s in ("off", "down") and self.avvio_automatico(o, k, nodo, ora), "cores": o.get("maxcpu") or 0, "gb": round(maxmem / 2**30, 2), "cpu": round(cpu, 1), "ram": round(ram, 1), "dl": round(dl, 3), "ul": round(ul, 3)})
        dischi = [d for d in tutto if d["type"] == "storage" and d.get("node") == nodo and d.get("maxdisk")]
        pieno = max(dischi, key=lambda d: (d.get("disk") or 0) / d["maxdisk"], default=None)
        mem = st["memory"]
        return {"ok": True, "time": time.strftime("%H:%M:%S"),
                "host": {"node": nodo, "nodes": len(nodi), "uptime": int(st.get("uptime") or 0), "cores": int(st["cpuinfo"]["cpus"]),
                         "cpu": round(100 * (st.get("cpu") or 0), 1), "ram": round(100 * mem["used"] / mem["total"], 1),
                         "disk": round(100 * (pieno.get("disk") or 0) / pieno["maxdisk"], 1) if pieno else 0, "diskName": pieno["storage"] if pieno else ""},
                "guests": elenco}


class Memoria:
    """Una sola lettura ogni 4 secondi, qualunque sia il numero di schermi aperti."""

    def __init__(self, lettore):
        self.lettore, self.blocco, self.t, self.dati = lettore, threading.Lock(), -99.0, b""

    def json(self):
        with self.blocco:
            if time.monotonic() - self.t >= 4:
                try:
                    d = self.lettore.leggi()
                except Errore as e:
                    d = {"ok": False, "error": str(e)}
                except Exception as e:  # risposta inattesa: la pagina mostra la nebbia, il dettaglio va nel log
                    print("errore:", repr(e), file=sys.stderr, flush=True)
                    d = {"ok": False, "error": "Risposta di Proxmox non riconosciuta."}
                self.dati, self.t = json.dumps(d, ensure_ascii=False).encode(), time.monotonic()
            return self.dati


def host_ammesso(valore, nomi):
    """Accetta IP e nomi di casa: impedisce a un sito esterno di leggere i dati tramite il browser."""
    try:
        h = (urlsplit("//" + (valore or "")).hostname or "").lower()
    except ValueError:
        return False
    try:
        ipaddress.ip_address(h)
        return True
    except ValueError:
        return h in nomi or h.endswith((".local", ".lan", ".home.arpa", ".internal"))


def gestore(memoria, nomi):
    class H(BaseHTTPRequestHandler):
        timeout = 15

        def do_GET(self):
            p = self.path.split("?")[0]
            if not host_ammesso(self.headers.get("Host"), nomi):
                return self.rispondi(403, "text/plain", b"")
            if p == "/":
                with open(os.path.join(CARTELLA, "index.html"), "rb") as f:
                    return self.rispondi(200, "text/html", f.read().replace(b"<body>", b"<body data-live>", 1))
            if p == "/api/state":
                return self.rispondi(200, "application/json", memoria.json())
            self.rispondi(404, "text/plain", b"")

        def rispondi(self, codice, tipo, corpo):
            self.send_response(codice)
            for k, v in (("Content-Type", tipo + "; charset=utf-8"), ("Content-Length", str(len(corpo))), ("Cache-Control", "no-store"),
                         ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY")):
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(corpo)

        def log_message(self, *a):
            pass

    return H


def main():
    with open(sys.argv[1] if len(sys.argv) > 1 else "/etc/condominio/config.json", encoding="utf-8") as f:
        cfg = json.load(f)
    nomi = {"localhost", socket.gethostname().lower(), *(n.lower() for n in cfg.get("nomi", []))}
    porta = int(cfg.get("porta", 8787))
    memoria = Memoria(Lettore(Pve(cfg).get, cfg.get("nodo", "")))
    print(f"Condominio Koi sulla porta {porta}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", porta), gestore(memoria, nomi)).serve_forever()


if __name__ == "__main__":
    main()
