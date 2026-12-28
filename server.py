#!/usr/bin/env python3
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
"""Condominio Koi - backend in sola lettura, da tenere in un LXC.

Legge l'API di Proxmox (solo richieste GET) e la passa alla pagina. Nessuna dipendenza
oltre a Python 3.9+. Configurazione in JSON: url, impronta (SHA-256 del certificato), token, nodo.
"""
import base64
import getpass
import hashlib
import hmac
import http.client
import ipaddress
import json
import math
import os
import re
import secrets
import shutil
import socket
import ssl
import struct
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


COOKIE = "koi_sessione"


def hash_password(password, iterazioni=600000):
    """Hash PBKDF2-HMAC-SHA256 con sale casuale, formato condiviso con server.ps1."""
    sale = secrets.token_bytes(16)
    chiave = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), sale, iterazioni)
    b64 = lambda b: base64.b64encode(b).decode("ascii")
    return f"pbkdf2_sha256${iterazioni}${b64(sale)}${b64(chiave)}"


def verifica_password(password, salvata):
    try:
        schema, iterazioni, sale, atteso = salvata.split("$")
        if schema != "pbkdf2_sha256":
            return False
        iterazioni = int(iterazioni)
        if iterazioni < 10000 or iterazioni > 5000000:
            return False
        sale, atteso = base64.b64decode(sale), base64.b64decode(atteso)
        if len(atteso) < 16:
            return False
    except (ValueError, TypeError, AttributeError):
        return False
    calcolata = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), sale, iterazioni, len(atteso))
    return hmac.compare_digest(calcolata, atteso)


def nuovo_segreto_totp():
    return base64.b32encode(secrets.token_bytes(20)).decode("ascii").rstrip("=")


def codice_totp(segreto, contatore, passo=30):
    chiave = base64.b32decode(segreto.upper() + "=" * (-len(segreto) % 8), casefold=True)
    impronta = hmac.new(chiave, struct.pack(">Q", contatore), hashlib.sha1).digest()
    scarto = impronta[-1] & 0x0F
    numero = (struct.unpack(">I", impronta[scarto:scarto + 4])[0] & 0x7FFFFFFF) % 1000000
    return f"{numero:06d}"


def verifica_totp(segreto, codice, adesso=None, passo=30, tolleranza=1):
    codice = str(codice or "").strip()
    if not segreto or len(codice) != 6 or not codice.isdigit():
        return False
    if adesso is None:
        adesso = time.time()
    try:
        base = int(adesso // passo)
        for scarto in range(-tolleranza, tolleranza + 1):
            if hmac.compare_digest(codice_totp(segreto, base + scarto, passo), codice):
                return True
    except (ValueError, TypeError):
        return False
    return False


def impronta_token(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def leggi_cookie(valore, nome=COOKIE):
    for pezzo in (valore or "").split(";"):
        chiave, _, valore_c = pezzo.strip().partition("=")
        if chiave == nome:
            return valore_c.strip()
    return ""


class Accesso:
    """Password, TOTP, sessioni con cookie e token API in sola lettura.

    La configurazione arriva dalla sezione ``accesso`` di config.json. Se password e
    token mancano, l'accesso e' disattivato e tutto funziona come prima.
    """

    def __init__(self, cfg=None, adesso=None):
        cfg = cfg or {}
        self.password = str(cfg.get("password") or "")
        self.totp = str(cfg.get("totp") or "").strip()
        self.sessione = max(60.0, float(cfg.get("sessione_ore", 12)) * 3600.0)
        self.tentativi_max = max(1, int(cfg.get("tentativi", 5)))
        self.blocco = max(1.0, float(cfg.get("blocco_minuti", 15)) * 60.0)
        self.fidati_proxy = bool(cfg.get("fidati_proxy", False))
        self.token = []
        for t in cfg.get("token", []) or []:
            if isinstance(t, dict) and t.get("hash"):
                atteso = str(t["hash"]).split(":")[-1]
                self.token.append((str(t.get("nome") or "token"), atteso))
        self._ora = adesso or time.monotonic
        self._blocco = threading.Lock()
        self.sessioni = {}
        self.falliti = {}

    @property
    def attivo(self):
        return bool(self.password or self.token)

    @property
    def ha_totp(self):
        return bool(self.totp)

    def _pulisci(self, ora):
        self.sessioni = {k: v for k, v in self.sessioni.items() if v > ora}
        if len(self.falliti) > 1000:
            self.falliti = {k: v for k, v in self.falliti.items() if v.get("fino", 0) > ora}

    def login(self, ip, password, codice=""):
        with self._blocco:
            ora = self._ora()
            v = self.falliti.get(ip)
            if v and v.get("fino", 0) > ora:
                return "bloccato", ""
        esito_password = bool(self.password) and verifica_password(str(password or ""), self.password)
        if esito_password and self.totp:
            esito_password = verifica_totp(self.totp, codice)
        with self._blocco:
            ora = self._ora()
            if esito_password:
                self.falliti.pop(ip, None)
                token = secrets.token_urlsafe(32)
                if len(self.sessioni) > 200:
                    self._pulisci(ora)
                self.sessioni[token] = ora + self.sessione
                return "ok", token
            v = self.falliti.setdefault(ip, {"n": 0, "fino": 0})
            v["n"] = v.get("n", 0) + 1
            if v["n"] >= self.tentativi_max:
                v["n"] = 0
                v["fino"] = ora + self.blocco
                return "bloccato", ""
            return "credenziali", ""

    def sessione_valida(self, token, ora=None):
        if not token:
            return False
        with self._blocco:
            ora = self._ora() if ora is None else ora
            fine = self.sessioni.get(token)
            if fine is None:
                return False
            if fine <= ora:
                self.sessioni.pop(token, None)
                return False
            return True

    def esci(self, token):
        with self._blocco:
            self.sessioni.pop(token, None)

    def token_valido(self, token):
        if not token:
            return False
        impronta = impronta_token(token)
        return any(hmac.compare_digest(impronta, atteso) for _, atteso in self.token)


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


def gestore(memoria, nomi, accesso=None):
    class H(BaseHTTPRequestHandler):
        timeout = 15

        def _ip(self):
            if accesso and accesso.fidati_proxy:
                xff = (self.headers.get("X-Forwarded-For") or "").split(",")[0].strip()
                if xff:
                    return xff
            return self.client_address[0] if self.client_address else ""

        def _https(self):
            return bool(accesso and accesso.fidati_proxy
                        and (self.headers.get("X-Forwarded-Proto") or "").lower() == "https")

        def _cookie_sessione(self):
            return leggi_cookie(self.headers.get("Cookie"))

        def _cookie(self, valore, scadenza):
            testa = f"{COOKIE}={valore}; Path=/; HttpOnly; SameSite=Strict; Max-Age={int(scadenza)}"
            return testa + ("; Secure" if self._https() else "")

        def _json(self, codice, dati, extra=None):
            corpo = json.dumps(dati, ensure_ascii=False).encode("utf-8")
            return self.rispondi(codice, "application/json", corpo, extra)

        def _host_ok(self):
            return host_ammesso(self.headers.get("Host"), nomi)

        def do_GET(self):
            p = self.path.split("?")[0]
            if not self._host_ok():
                return self.rispondi(403, "text/plain", b"")
            if p == "/":
                with open(os.path.join(CARTELLA, "index.html"), "rb") as f:
                    return self.rispondi(200, "text/html", f.read().replace(b"<body>", b"<body data-live>", 1))
            if p == "/api/state":
                if accesso and accesso.attivo:
                    autorizzazione = self.headers.get("Authorization") or ""
                    valido = False
                    if accesso.sessione_valida(self._cookie_sessione()):
                        valido = True
                    elif autorizzazione.lower().startswith("bearer "):
                        valido = accesso.token_valido(autorizzazione.split(None, 1)[1].strip())
                    if not valido:
                        return self._json(401, {"ok": False, "accesso": True, "totp": accesso.ha_totp},
                                          {"X-Condominio-Accesso": "1"})
                    return self.rispondi(200, "application/json", memoria.json(), {"X-Condominio-Accesso": "1"})
                return self.rispondi(200, "application/json", memoria.json())
            self.rispondi(404, "text/plain", b"")

        def do_HEAD(self):
            self.do_GET()

        def do_POST(self):
            p = self.path.split("?")[0]
            if not self._host_ok():
                return self.rispondi(403, "text/plain", b"")
            if not (accesso and accesso.attivo):
                return self.rispondi(404, "text/plain", b"")
            if self.headers.get("X-Richiesta") != "koi":
                return self._json(403, {"ok": False, "errore": "Richiesta non valida."})
            if p == "/api/logout":
                accesso.esci(self._cookie_sessione())
                return self._json(200, {"ok": True}, {"Set-Cookie": self._cookie("", 0)})
            if p != "/api/login":
                return self.rispondi(404, "text/plain", b"")
            try:
                lunghezza = int(self.headers.get("Content-Length") or "0")
            except ValueError:
                lunghezza = -1
            if lunghezza < 0 or lunghezza > 4096:
                return self._json(413, {"ok": False, "errore": "Richiesta troppo grande."})
            try:
                dati = json.loads(self.rfile.read(lunghezza).decode("utf-8"))
                if not isinstance(dati, dict):
                    raise ValueError
            except (ValueError, UnicodeDecodeError):
                return self._json(400, {"ok": False, "errore": "Richiesta non valida."})
            esito, token = accesso.login(self._ip(), dati.get("password", ""), dati.get("codice", ""))
            if esito == "ok":
                return self._json(200, {"ok": True}, {"Set-Cookie": self._cookie(token, accesso.sessione)})
            if esito == "bloccato":
                return self._json(429, {"ok": False, "bloccato": True,
                                        "errore": "Troppi tentativi. Riprova più tardi."},
                                  {"Retry-After": str(int(accesso.blocco))})
            return self._json(401, {"ok": False, "errore": "Password o codice non validi.",
                                   "totp": accesso.ha_totp})

        def rispondi(self, codice, tipo, corpo, extra=None):
            self.send_response(codice)
            intestazioni = [("Content-Type", tipo + "; charset=utf-8"), ("Content-Length", str(len(corpo))),
                            ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"),
                            ("X-Frame-Options", "DENY")]
            if extra:
                intestazioni.extend(extra.items())
            for k, v in intestazioni:
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(corpo)

        def log_message(self, *a):
            pass

    return H


def percorso_config(predefinito=None):
    if predefinito:
        return predefinito
    for p in ("/etc/condominio/config.json",
              os.path.join(os.path.expanduser("~"), ".config", "condominio-koi", "config.json")):
        if os.path.exists(p):
            return p
    return "/etc/condominio/config.json"


def leggi_config(percorso):
    with open(percorso, encoding="utf-8") as f:
        return json.load(f)


def scrivi_config(percorso, cfg):
    """Scrive il JSON conservando proprietario e permessi del file esistente."""
    cartella = os.path.dirname(os.path.abspath(percorso))
    os.makedirs(cartella, exist_ok=True)
    vecchio = os.stat(percorso) if os.path.exists(percorso) else None
    with open(percorso, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)
        f.write("\n")
    if vecchio:
        os.chmod(percorso, vecchio.st_mode & 0o777)
        if hasattr(os, "chown"):
            try:
                os.chown(percorso, vecchio.st_uid, vecchio.st_gid)
            except OSError:
                pass
    else:
        os.chmod(percorso, 0o600)
        if hasattr(os, "chown"):
            try:
                d = os.stat(cartella)
                os.chown(percorso, d.st_uid, d.st_gid)
            except OSError:
                pass


def _chiedi(domanda, predefinito=None):
    """Domanda sì/no. predefinito=True/False sceglie cosa succede con Invio."""
    if predefinito is True:
        suffisso = "[S/n]"
    elif predefinito is False:
        suffisso = "[s/N]"
    else:
        suffisso = "[s/n]"
    try:
        r = input(f"{domanda} {suffisso} ").strip().lower()
    except (EOFError, KeyboardInterrupt):
        print()
        raise SystemExit("Configurazione annullata.")
    if not r:
        return bool(predefinito)
    return r in ("s", "si", "sì", "y", "yes")


def _testo(domanda, predefinito=""):
    try:
        r = input(f"{domanda}" + (f" [{predefinito}]" if predefinito else "") + ": ").strip()
    except (EOFError, KeyboardInterrupt):
        print()
        raise SystemExit("Configurazione annullata.")
    return r or predefinito


def impronta_certificato(host, porta):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        with socket.create_connection((host, porta), timeout=6) as grezzo:
            with ctx.wrap_socket(grezzo, server_hostname=host) as tls:
                impronta = hashlib.sha256(tls.getpeercert(binary_form=True)).hexdigest().upper()
    except OSError as e:
        raise Errore(f"Non riesco a contattare {host}:{porta} ({e}).") from None
    return ":".join(impronta[i:i + 2] for i in range(0, len(impronta), 2))


def _nuova_password():
    while True:
        try:
            prima = getpass.getpass("Nuova password (almeno 8 caratteri): ")
            if len(prima) < 8:
                print("Troppo corta.")
                continue
            if prima != getpass.getpass("Ripeti la password: "):
                print("Le password non coincidono.")
                continue
            return prima
        except (EOFError, KeyboardInterrupt):
            print()
            raise SystemExit("Configurazione annullata.")



_RETI_PRIVATE = tuple(ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
_RETE_TAILSCALE = ipaddress.ip_network("100.64.0.0/10")


def _chiedi_ip(domanda, reti, errore, predefinito=""):
    while True:
        valore = _testo(domanda, predefinito).strip()
        try:
            ip = ipaddress.ip_address(valore)
            if ip.version == 4 and any(ip in rete for rete in reti):
                return valore
        except ValueError:
            pass
        print(errore)


def _chiedi_host(domanda):
    while True:
        nome = _testo(domanda).strip().lower()
        if re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", nome) and ".." not in nome:
            return nome
        print("Nome non valido: usa solo lettere, cifre, punti e trattini.")


def _guida_accesso(cfg, scelta, tailscale_ok=True):
    """Istruzioni per l'utente esperto, diverse per ogni modo di esposizione."""
    dominio = (cfg.get("nomi") or ["condominio.example.com"])[0]
    ascolto = cfg.get("ascolto", "locale")
    porta = cfg.get("porta", 8787)
    if scelta == "3":
        print("\nProssimi passi (Caddy/HTTPS sulla stessa macchina):")
        print(f"  {dominio} {{")
        print(f"      reverse_proxy 127.0.0.1:{porta}")
        print("  }")
        print(f"  - Il backend ascolta solo su 127.0.0.1:{porta}; Caddy deve girare sulla stessa macchina.")
        print("  - Porte 80/443 raggiungibili da internet e DNS del dominio verso questo IP; Caddy emette l'HTTPS.")
        print("  - Se Caddy gira in Docker, un container in rete bridge non vede 127.0.0.1: usa network_mode: host.")
        print("  - Non aprire 8787 né la 8006 di Proxmox e non inoltrare il token Proxmox.")
    elif scelta == "4":
        print("\nProssimi passi (Caddy su un altro server via ZeroTier):")
        print(f"  {dominio} {{")
        print(f"      reverse_proxy {ascolto}:{porta}")
        print("  }")
        print("  - Installa ZeroTier su backend e server Caddy, esegui `zerotier-cli join ID_RETE` e autorizza i nodi (es. in ztncui).")
        print(f"  - Il backend ascolta solo su {ascolto}: verifica dal server Caddy")
        print(f"      curl -sS -m 5 -o /dev/null -w '%{{http_code}}\\n' http://{ascolto}:{porta}/api/state   # deve dare 401")
        print("  - Se Caddy è in Docker e non raggiunge l'IP ZeroTier, usa network_mode: host.")
        print("  - Su Linux, se il backend parte prima di ZeroTier, crea un drop-in systemd con After=zerotier-one.service.")
        print("  - Non aprire 8787 né la 8006: il traffico passa dentro ZeroTier; limitabile con le flow rules.")
    elif scelta == "5":
        if not tailscale_ok:
            print("\nAvviso: il comando `tailscale` non risulta installato su questa macchina: installalo e avvia `tailscale up`.")
        print("\nProssimi passi (Caddy su un altro server via Tailscale):")
        print(f"  {dominio} {{")
        print(f"      reverse_proxy {ascolto}:{porta}")
        print("  }")
        print("  - Installa Tailscale su backend e server Caddy, accedi allo stesso tailnet; sul backend `tailscale ip -4` deve dare l'IP configurato.")
        print(f"  - Verifica dal server Caddy: curl -sS -m 5 -o /dev/null -w '%{{http_code}}\\n' http://{ascolto}:{porta}/api/state (deve dare 401).")
        print("  - Se Caddy è in Docker e non raggiunge l'IP Tailscale, usa network_mode: host.")
        print("  - Non aprire 8787 né la 8006: il traffico passa dentro Tailscale; limita le ACL alla porta 8787.")
    elif scelta == "6":
        if not tailscale_ok:
            print("\nAvviso: il comando `tailscale` non risulta installato su questa macchina: installalo e avvia `tailscale up`.")
        print("\nProssimi passi (Tailscale Serve sulla stessa macchina):")
        print(f"  - Installa/avvia Tailscale su questa macchina (`tailscale up`) e accedi al tuo tailnet.")
        print(f"  - Esponi il backend locale: tailscale serve --bg {porta}")
        print("  - `tailscale serve status` mostra l'URL HTTPS: il suo nome host deve essere esattamente")
        print(f"    {dominio} (altrimenti correggi `nomi` in configurazione o usa quel nome).")
        print(f"  - Il backend resta in locale su 127.0.0.1:{porta}; non aprire porte sul router.")
        print("  - Non esporre 8006 di Proxmox né il token; limita l'accesso con le ACL del tailnet.")
    elif scelta == "7":
        print("\nModalità esperto: prosegui con la tua configurazione.")
        print(f"  - ascolto: {ascolto}" + (" (solo 127.0.0.1)" if ascolto == "locale" else ""))
        print(f"  - fidati_proxy: {'true' if cfg.get('fidati_proxy') else 'false'}")
        print(f"  - nomi: {', '.join(cfg.get('nomi') or []) or '(solo IP e nomi locali)'}")
        print("  - Metti davanti un reverse proxy HTTPS (Caddy, nginx, Traefik), una VPN o un tunnel: termina qui TLS e inoltra al backend.")
        print(f"  - Se il proxy è su un'altra macchina, raggiungi il backend solo via VPN o firewall, mai in HTTP su internet.")
        print("  - fidati_proxy: true solo se il proxy è fidato e invia X-Forwarded-For e X-Forwarded-Proto; altrimenti lascialo false.")
        print("  - Ogni nome pubblico deve stare in `nomi`, altrimenti il controllo Host risponde 403.")
        print("  - Non esporre 8006 di Proxmox né il token Proxmox e non aprire 8787 in chiaro.")
        print("  - Dopo ogni modifica a config.json riavvia il backend (su LXC: systemctl restart condominio).")


def configura(percorso):
    """Wizard di configurazione iniziale, condiviso da Linux desktop e LXC."""
    print("=== Condominio Koi - configurazione ===")
    esistente = {}
    if os.path.exists(percorso):
        try:
            esistente = leggi_config(percorso)
        except (OSError, ValueError):
            esistente = {}
    cfg = dict(esistente)
    accesso = dict(cfg.get("accesso") or {})
    accesso.pop("fidati_proxy", None)

    mantieni = bool(cfg.get("url") and cfg.get("token") and cfg.get("impronta"))
    if mantieni:
        print(f"Trovata configurazione: {percorso}")
        mantieni = _chiedi("Mantengo indirizzo e token di Proxmox già salvati?", True)

    if mantieni:
        print("Uso Proxmox già configurato.")
    else:
        while True:
            grezzo = _testo("Indirizzo di Proxmox (es. 192.168.1.10 oppure https://192.168.1.10:8006)")
            grezzo = grezzo.replace("https://", "").replace("http://", "").split("/")[0]
            if not grezzo:
                continue
            if ":" in grezzo:
                host, _, p = grezzo.rpartition(":")
                if not p.isdigit():
                    print("Indirizzo non valido.")
                    continue
                porta_pve = int(p)
            else:
                host, porta_pve = grezzo, 8006
            if not host or porta_pve < 1 or porta_pve > 65535:
                print("Indirizzo non valido.")
                continue
            try:
                impronta = impronta_certificato(host, porta_pve)
            except Errore as e:
                print(e)
                if not _chiedi("Riprovare?", True):
                    raise SystemExit(1)
                continue
            print(f"Impronta del certificato di {host}:")
            print(f"  {impronta}")
            print("Confrontala in Proxmox (Nodo > Sistema > Certificati: pveproxy-ssl.pem o pve-ssl.pem).")
            if not _chiedi("Corrisponde?", False):
                continue
            token_id = _testo("ID del token (es. condominio@pve!dashboard)")
            if not re.match(r"^[^@\s]+@[^!\s]+![\w.-]+$", token_id):
                print("L'ID del token ha la forma utente@realm!nome.")
                continue
            segreto = getpass.getpass("Segreto del token: ").strip()
            if not re.match(r"^[0-9a-fA-F-]{36}$", segreto):
                print("Il segreto è un codice di 36 caratteri.")
                continue
            nuovo = {"url": f"https://{host}:{porta_pve}", "impronta": impronta, "token": f"{token_id}={segreto}", "nodo": ""}
            try:
                Lettore(Pve(nuovo).get).controlla_permessi()
            except Errore as e:
                print(f"Verifica non riuscita: {e}")
                if _chiedi("Riprovare?", True):
                    continue
                raise SystemExit(1)
            cfg.update(nuovo)
            print("Token verificato: può solo leggere (PVEAuditor).")
            break

    print("\nDove vuoi aprire la dashboard?")
    tailscale_ok = shutil.which("tailscale") is not None
    print("  1) Solo questo computer (127.0.0.1)")
    print("  2) Rete di casa / LAN (serve la password)")
    print("  3) Caddy/HTTPS sulla stessa macchina (serve la password)")
    print("  4) Caddy su un altro server, collegato via ZeroTier (serve la password)")
    print("  5) Caddy su un altro server, collegato via Tailscale (serve la password)")
    print("  6) Tailscale Serve sulla stessa macchina" + ("" if tailscale_ok else " [Tailscale non risulta installato]") + " (serve la password)")
    print("  7) Altro / configurazione manuale (esperto: proxy, VPN o tunnel scelto da te)")
    while True:
        scelta = _testo("Scelta", "1")
        if scelta in ("1", "2", "3", "4", "5", "6", "7"):
            break
        print("Scelta non valida.")
    cfg.pop("fidati_proxy", None)
    if scelta == "1":
        cfg["ascolto"] = "locale"
        cfg["nomi"] = []
        vuole_password = _chiedi("Vuoi una password anche in locale?", bool(accesso.get("password")))
        if not vuole_password and accesso.get("password"):
            if _chiedi("Elimino la password attuale?", False):
                accesso.pop("password", None)
    elif scelta == "2":
        cfg["ascolto"] = "rete"
        cfg["nomi"] = []
        vuole_password = True
    elif scelta == "3":
        cfg["ascolto"] = "locale"
        cfg["fidati_proxy"] = True
        cfg["nomi"] = [_chiedi_host("Dominio pubblico (es. condominio.example.com)")]
        vuole_password = True
    elif scelta == "4":
        cfg["fidati_proxy"] = True
        cfg["ascolto"] = _chiedi_ip(
            "Indirizzo ZeroTier di questa macchina (es. 10.147.20.20)",
            _RETI_PRIVATE,
            "Deve essere un indirizzo IPv4 privato della rete ZeroTier (es. 10.147.20.x).",
        )
        cfg["nomi"] = [_chiedi_host("Dominio pubblico (es. condominio.example.com)")]
        vuole_password = True
    elif scelta == "5":
        if not tailscale_ok:
            print("Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione.")
        cfg["fidati_proxy"] = True
        cfg["ascolto"] = _chiedi_ip(
            "Indirizzo Tailscale di questa macchina (es. 100.64.0.10)",
            (_RETE_TAILSCALE,),
            "Deve essere un indirizzo Tailscale IPv4 (100.64.0.0/10).",
        )
        cfg["nomi"] = [_chiedi_host("Dominio pubblico (es. condominio.example.com)")]
        vuole_password = True
    elif scelta == "6":
        if not tailscale_ok:
            print("Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione.")
        cfg["ascolto"] = "locale"
        cfg["fidati_proxy"] = True
        cfg["nomi"] = [_chiedi_host("Nome completo Tailscale (es. condominio.tail1234.ts.net)")]
        vuole_password = True
    else:
        print("\nModalità esperto: imposta tu proxy, VPN o tunnel davanti al backend.")
        print("  ascolto: 'locale' (127.0.0.1), 'rete' (tutte le interfacce) oppure un IP esplicito.")
        while True:
            ascolto = _testo("Ascolto (locale, rete oppure IP)", "locale").strip().lower()
            if ascolto in ("locale", "rete"):
                break
            try:
                ip = ipaddress.ip_address(ascolto)
                if ip.version == 4:
                    ascolto = str(ip)
                    break
            except ValueError:
                pass
            print("Valore non valido: locale, rete oppure un indirizzo IPv4.")
        cfg["ascolto"] = ascolto
        if _chiedi("Davanti c'è un proxy fidato (Caddy, reverse proxy o tunnel sulla stessa macchina o via VPN)?", False):
            cfg["fidati_proxy"] = True
        grezzi = _testo("Nomi host pubblici accettati, separati da virgola (vuoto = solo IP e nomi locali)", "")
        nomi = []
        for n in grezzi.split(","):
            n = n.strip().lower()
            if not n:
                continue
            if re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", n) and ".." not in n:
                nomi.append(n)
            else:
                print(f"  ignoro nome non valido: {n}")
        cfg["nomi"] = nomi
        if ascolto == "locale":
            vuole_password = _chiedi("Vuoi una password anche in locale?", bool(accesso.get("password")))
            if not vuole_password and accesso.get("password"):
                if _chiedi("Elimino la password attuale?", False):
                    accesso.pop("password", None)
        else:
            vuole_password = True

    if vuole_password:
        if accesso.get("password"):
            if _chiedi("La password è già impostata. Vuoi cambiarla?", False):
                accesso["password"] = hash_password(_nuova_password())
        else:
            accesso["password"] = hash_password(_nuova_password())
    if accesso.get("password"):
        if accesso.get("totp"):
            if _chiedi("TOTP è attivo. Vuoi rigenerarlo?", False):
                accesso["totp"] = nuovo_segreto_totp()
                print(f"Nuovo segreto TOTP: {accesso['totp']}")
        elif _chiedi("Attivare il codice TOTP (6 cifre)?", False):
            accesso["totp"] = nuovo_segreto_totp()
            print(f"Segreto TOTP: {accesso['totp']}")
            print(f"URI: otpauth://totp/Condominio%20Koi?secret={accesso['totp']}&issuer=Condominio%20Koi")
    if accesso.get("totp") and not accesso.get("password"):
        accesso.pop("totp", None)
    cfg["accesso"] = accesso
    scrivi_config(percorso, cfg)

    print(f"\nConfigurazione salvata in {percorso}")
    print(f"  ascolto: {cfg.get('ascolto')}" + (" (dietro proxy fidato)" if cfg.get("fidati_proxy") else ""))
    print(f"  password: {'sì' if accesso.get('password') else 'no'}" + (f", TOTP: sì" if accesso.get("totp") else ""))
    _guida_accesso(cfg, scelta, tailscale_ok)
    if scelta in ("1", "2"):
        print("\nPer cambiare in seguito: server.py --configura /etc/condominio/config.json")
    return cfg


def comando(azione, percorso, riposo):
    if azione == "--configura":
        return configura(percorso)
    try:
        cfg = leggi_config(percorso)
    except FileNotFoundError:
        raise SystemExit(f"Configurazione non trovata: {percorso}")
    accesso = cfg.setdefault("accesso", {})
    if azione == "--password":
        prima = getpass.getpass("Nuova password: ")
        if len(prima) < 8:
            raise SystemExit("La password deve avere almeno 8 caratteri.")
        if prima != getpass.getpass("Ripeti la password: "):
            raise SystemExit("Le password non coincidono.")
        accesso["password"] = hash_password(prima)
        scrivi_config(percorso, cfg)
        print("Password impostata.")
    elif azione in ("--totp", "--totp-nuovo"):
        if azione == "--totp" and accesso.get("totp"):
            segreto = accesso["totp"]
            print("TOTP già attivo. Per rigenerarlo usa --totp-nuovo.")
        else:
            segreto = nuovo_segreto_totp()
            accesso["totp"] = segreto
            scrivi_config(percorso, cfg)
            print("TOTP attivato.")
        etichetta = "Condominio Koi"
        print(f"Segreto: {segreto}")
        print(f"URI: otpauth://totp/Condominio%20Koi?secret={segreto}&issuer=Condominio%20Koi")
    elif azione == "--totp-off":
        accesso.pop("totp", None)
        scrivi_config(percorso, cfg)
        print("TOTP disattivato.")
    elif azione == "--token-api":
        if not riposo or not riposo[0].strip():
            raise SystemExit("Indica un nome: server.py --token-api NOME")
        nome = riposo[0].strip()
        token = secrets.token_urlsafe(32)
        elenco = [t for t in (accesso.get("token") or []) if not (isinstance(t, dict) and t.get("nome") == nome)]
        elenco.append({"nome": nome, "hash": impronta_token(token)})
        accesso["token"] = elenco
        scrivi_config(percorso, cfg)
        print(f"Token API '{nome}' creato. Copialo ora, non verrà mostrato di nuovo:")
        print(token)
    elif azione == "--revoca-token":
        if not riposo or not riposo[0].strip():
            raise SystemExit("Indica un nome: server.py --revoca-token NOME")
        nome = riposo[0].strip()
        prima = accesso.get("token") or []
        elenco = [t for t in prima if not (isinstance(t, dict) and t.get("nome") == nome)]
        if len(elenco) == len(prima):
            raise SystemExit(f"Token '{nome}' non trovato.")
        accesso["token"] = elenco
        scrivi_config(percorso, cfg)
        print(f"Token API '{nome}' revocato.")
    else:
        raise SystemExit(f"Azione sconosciuta: {azione}")


def analizza_argomenti(args):
    """Estrae azione, percorso della configurazione e argomenti dell'azione."""
    args = list(args)
    azione = None
    if args and args[0].startswith("--"):
        azione = args.pop(0)
    if azione in ("--token-api", "--revoca-token"):
        if not args or not args[0].strip():
            raise SystemExit(f"Indica un nome: server.py {azione} NOME [config.json]")
        riposo = [args.pop(0).strip()]
        percorso = percorso_config(args[0] if args else None)
    else:
        percorso = percorso_config(args[0] if args else None)
        riposo = args[1:]
    return azione, percorso, riposo


def main():
    azione, percorso, riposo = analizza_argomenti(sys.argv[1:])
    if azione:
        return comando(azione, percorso, riposo)
    cfg = leggi_config(percorso)
    nomi = {"localhost", socket.gethostname().lower(), *(n.lower() for n in (cfg.get("nomi") or []))}
    porta = int(cfg.get("porta", 8787))
    acc_cfg = dict(cfg.get("accesso") or {})
    acc_cfg["fidati_proxy"] = bool(cfg.get("fidati_proxy", acc_cfg.get("fidati_proxy", False)))
    accesso = Accesso(acc_cfg)
    ascolto = str(cfg.get("ascolto", "rete"))
    host = {"locale": "127.0.0.1", "rete": "0.0.0.0"}.get(ascolto, ascolto)
    memoria = Memoria(Lettore(Pve(cfg).get, cfg.get("nodo", "")))
    print(f"Condominio Koi su {host}:{porta}" + ("" if accesso.attivo else " (senza password)"), flush=True)
    ThreadingHTTPServer((host, porta), gestore(memoria, nomi, accesso)).serve_forever()


if __name__ == "__main__":
    main()
