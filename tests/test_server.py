"""Prove di server.py con un Proxmox finto: non serve un server. Avvio: python3 tests/test_server.py"""
import io, json, os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import server as s

GIU = {"extra": 0}
def finto(perm=None, guasto=None):
    chiamate = []
    def get(p):
        chiamate.append(p)
        if guasto and p == guasto: raise s.Errore("rotto")
        if p == "/access/permissions": return {"/": dict.fromkeys(perm if perm is not None else ["VM.Audit", "Sys.Audit"], 1)}
        if p == "/cluster/resources":
            return [{"type": "node", "node": "casa", "status": "online"}, {"type": "node", "node": "altro", "status": "offline"},
                {"type": "storage", "node": "casa", "storage": "local", "disk": 30, "maxdisk": 100}, {"type": "storage", "node": "casa", "storage": "dati", "disk": 78, "maxdisk": 100},
                {"type": "storage", "node": "casa", "storage": "spento", "maxdisk": 0}, {"type": "sdn", "node": "casa"},
                {"type": "lxc", "vmid": 101, "name": "jellyfin", "node": "casa", "status": "running", "maxcpu": 2, "cpu": .5, "mem": 2**30, "maxmem": 4 * 2**30, "netin": 1000000 + GIU["extra"], "netout": 5},
                {"type": "lxc", "vmid": 103, "name": "postgres", "node": "casa", "status": "stopped", "maxcpu": 1, "maxmem": 2**30},
                {"type": "lxc", "vmid": 104, "name": "prova", "node": "casa", "status": "stopped", "maxcpu": 1, "maxmem": 2**30},
                {"type": "lxc", "vmid": 105, "node": "casa", "status": "unknown"},
                {"type": "lxc", "vmid": 900, "name": "modello", "node": "casa", "status": "stopped", "template": 1},
                {"type": "lxc", "vmid": 300, "name": "lontano", "node": "altro", "status": "running"},
                {"type": "qemu", "vmid": 201, "name": "win", "node": "casa", "status": "running", "maxcpu": 4, "cpu": 0, "mem": 3 * 2**30, "maxmem": 4 * 2**30, "netin": 0, "netout": 0}]
        if p == "/nodes/casa/status": return {"uptime": 1234, "cpu": .31, "cpuinfo": {"cpus": 12}, "memory": {"used": 21, "total": 32}}
        if p == "/nodes/casa/qemu?full=1": return [{"vmid": 201, "qmpstatus": "paused"}]
        if p == "/nodes/casa/lxc/103/config": return {"onboot": 1}
        if p == "/nodes/casa/lxc/104/config": return {}
        if p == "/cluster/status": return [{"type": "cluster", "name": "c"}, {"type": "node", "name": "casa", "local": 1}]
        raise AssertionError(p)
    return get, chiamate

def errore(f):
    try: f()
    except s.Errore as e: return str(e)
    raise AssertionError("nessun errore")

get, ch = finto(); l = s.Lettore(get); d = l.leggi(1000)
assert {g["name"]: g["state"] for g in d["guests"]} == {"jellyfin": "on", "postgres": "off", "prova": "off", "105": "unk", "win": "paused"}, d
assert d["host"] == {"node": "casa", "nodes": 2, "uptime": 1234, "cores": 12, "cpu": 31.0, "ram": 65.6, "disk": 78.0, "diskName": "dati"}, d["host"]
assert d["guests"][0]["dl"] == 0 and d["guests"][0]["cpu"] == 50 and d["guests"][0]["ram"] == 25
assert {g["name"]: g["auto"] for g in d["guests"]}["postgres"] is True and not any(g["auto"] for g in d["guests"] if g["name"] != "postgres")
GIU["extra"] = 12500000; d = l.leggi(1010); assert d["guests"][0]["dl"] == 10.0, d          # 12,5 MB in 10 s = 10 Mb/s
d = l.leggi(1020); assert d["guests"][0]["dl"] == 10.0                                       # contatore non ancora aggiornato
d = l.leggi(1040); assert d["guests"][0]["dl"] == 0.0                                        # fermo da oltre 25 s
GIU["extra"] = -500000; d = l.leggi(1050); assert d["guests"][0]["dl"] == 0.0                # riavvio: contatore azzerato
assert ch.count("/access/permissions") == 1 and ch.count("/nodes/casa/lxc/103/config") == 1
assert "PowerMgmt" in errore(s.Lettore(finto(["VM.Audit", "VM.PowerMgmt"])[0]).leggi) and "non ha permessi" in errore(s.Lettore(finto([])[0]).leggi)
g2 = s.Lettore(finto(guasto="/nodes/casa/qemu?full=1")[0]).leggi(1); assert g2["guests"][-1]["state"] == "on"
m = json.loads(s.Memoria(s.Lettore(finto(guasto="/cluster/resources")[0])).json()); assert m == {"ok": False, "error": "rotto"}
for h, v in {"192.168.1.5:8787": True, "[fe80::1]:8787": True, "condominio": True, "condominio.lan": True, "evil.example": False, "192.168.1.5.evil.example": False, None: False, "": False}.items():
    assert s.host_ammesso(h, {"localhost", "condominio"}) is v, h

# richieste HTTP senza rete vera
class Sock:
    def __init__(self, r): self.i, self.o = io.BytesIO(r), io.BytesIO()
    def makefile(self, *a, **k): return self.i
    def sendall(self, b): self.o.write(b)
    def settimeout(self, t): pass
def richiesta(riga, host="condominio", intestazioni=None, corpo=b"", accesso=None, client=("192.168.1.5", 50000)):
    testa = f"{riga} HTTP/1.0\r\nHost: {host}\r\n"
    for k, v in (intestazioni or {}).items(): testa += f"{k}: {v}\r\n"
    if corpo: testa += f"Content-Length: {len(corpo)}\r\n"
    k = Sock((testa + "\r\n").encode() + corpo)
    s.gestore(s.Memoria(s.Lettore(finto()[0])), {"condominio"}, accesso)(k, client, None)
    parti = k.o.getvalue().split(b"\r\n\r\n", 1)
    testa_risp = parti[0].decode("latin1")
    stato = int(testa_risp.split()[1])
    hdr = {}
    for linea in testa_risp.split("\r\n")[1:]:
        n, _, v = linea.partition(":")
        hdr[n.strip().lower()] = v.strip()
    return stato, (parti[1] if len(parti) > 1 else b""), hdr
def chiedi(riga, host="condominio"):
    stato, corpo, _ = richiesta(riga, host)
    return stato, corpo
assert chiedi("GET /api/state")[0] == 200 and b'"jellyfin"' in chiedi("GET /api/state")[1]
st, corpo, testate = richiesta("HEAD /", host="condominio")
assert st == 200 and corpo == b"" and int(testate["content-length"]) > 0
st, corpo, testate = richiesta("HEAD /api/state", host="condominio")
assert st == 200 and corpo == b"" and int(testate["content-length"]) > 0
assert [chiedi("GET /etc/passwd")[0], chiedi("GET /../server.py")[0], chiedi("POST /")[0], chiedi("GET /", "evil.example")[0]] == [404, 404, 404, 403]

# accesso: password, TOTP, sessione, token API, limite tentativi
assert s.verifica_password("segreta", s.hash_password("segreta", 10000)) and not s.verifica_password("sbagliata", s.hash_password("segreta", 10000))
assert not s.verifica_password("x", "rotto") and not s.verifica_password("x", "pbkdf2_sha256$1$AAAA$AAAA")
segreto = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"   # vettore di prova RFC 6238
assert s.codice_totp(segreto, 1) == "287082" and s.verifica_totp(segreto, "287082", adesso=59)
assert s.verifica_totp(segreto, "287082", adesso=89) and not s.verifica_totp(segreto, "000000", adesso=59)
assert not s.verifica_totp("non-valido", "287082", adesso=59) and not s.verifica_totp(segreto, "abc", adesso=59)
orologio = [1000.0]
acc = s.Accesso({"password": s.hash_password("segreta", 10000), "tentativi": 3, "blocco_minuti": 1, "sessione_ore": 1,
                 "token": [{"nome": "script", "hash": "sha256:" + s.impronta_token("token-api-di-prova")}]}, adesso=lambda: orologio[0])
assert acc.attivo and not s.Accesso({}).attivo and not s.Accesso({"token": []}).attivo
esito, sess = acc.login("10.0.0.1", "segreta")
assert esito == "ok" and acc.sessione_valida(sess) and acc.token_valido("token-api-di-prova") and not acc.token_valido("altro")
assert not acc.sessione_valida(sess, orologio[0] + 3601)             # sessione scaduta
esito, sess2 = acc.login("10.0.0.1", "segreta")
assert esito == "ok"
acc.esci(sess2); assert not acc.sessione_valida(sess2)
for _ in range(2): assert acc.login("10.0.0.2", "sbagliata")[0] == "credenziali"
assert acc.login("10.0.0.2", "sbagliata")[0] == "bloccato"
assert acc.login("10.0.0.2", "segreta")[0] == "bloccato"            # bloccato anche con la password giusta
assert acc.login("10.0.0.1", "segreta")[0] == "ok"                  # altro IP non bloccato
orologio[0] += 61
assert acc.login("10.0.0.2", "segreta")[0] == "ok"                  # il blocco scade

# accesso via HTTP: 401, login, cookie, logout, Bearer, CSRF e TOTP
acc = s.Accesso({"password": s.hash_password("segreta", 10000), "totp": segreto, "tentativi": 2,
                 "token": [{"nome": "script", "hash": s.impronta_token("token-api-di-prova")}]}, adesso=lambda: orologio[0])
assert richiesta("GET /api/state", accesso=acc)[0] == 401
assert richiesta("GET /api/state", intestazioni={"Authorization": "Bearer sbagliato"}, accesso=acc)[0] == 401
assert richiesta("GET /api/state", intestazioni={"Authorization": "Bearer token-api-di-prova"}, accesso=acc)[0] == 200
assert richiesta("GET /api/state", accesso=acc)[2].get("x-condominio-accesso") == "1"
codice = s.codice_totp(segreto, int(__import__("time").time() // 30))
import json as _json
def accedi(corpo, intestazioni=None):
    h = {"Content-Type": "application/json", "X-Richiesta": "koi"}; h.update(intestazioni or {})
    return richiesta("POST /api/login", intestazioni=h, corpo=_json.dumps(corpo).encode(), accesso=acc)
assert richiesta("POST /api/login", intestazioni={"Content-Type": "application/json"}, corpo=b"{}", accesso=acc)[0] == 403
st, _, h = accedi({"password": "segreta", "codice": "000000"})
assert st == 401 and "set-cookie" not in h
st, _, h = accedi({"password": "segreta", "codice": codice})
assert st == 200 and "HttpOnly" in h["set-cookie"] and "SameSite=Strict" in h["set-cookie"]
cookie = h["set-cookie"].split(";")[0]
st, _, _ = richiesta("GET /api/state", intestazioni={"Cookie": cookie}, accesso=acc)
assert st == 200
assert richiesta("POST /api/logout", intestazioni={"X-Richiesta": "koi", "Cookie": cookie}, accesso=acc)[0] == 200
assert richiesta("GET /api/state", intestazioni={"Cookie": cookie}, accesso=acc)[0] == 401
assert accedi({"password": "sbagliata", "codice": codice})[0] == 401
assert accedi({"password": "sbagliata", "codice": codice})[0] == 429
# dietro proxy fidato: Secure con HTTPS e IP da X-Forwarded-For
proxy = s.Accesso({"password": s.hash_password("segreta", 10000), "fidati_proxy": True})
st, _, h = richiesta("POST /api/login", intestazioni={"Content-Type": "application/json", "X-Richiesta": "koi",
                    "X-Forwarded-Proto": "https", "X-Forwarded-For": "203.0.113.9"},
                    corpo=b'{"password":"segreta"}', accesso=proxy)
assert st == 200 and "Secure" in h["set-cookie"]
# caduta contro spegnimento voluto
def prova(attivita, dopo="stopped"):
    st = {"s": "running"}
    def get(p):
        if p == "/access/permissions": return {"/": {"VM.Audit": 1}}
        if p == "/cluster/resources": return [{"type": "node", "node": "a", "status": "online"}, {"type": "lxc", "vmid": 7, "name": "x", "node": "a", "status": st["s"]}]
        if p == "/nodes/a/status": return {"cpuinfo": {"cpus": 1}, "memory": {"used": 1, "total": 2}}
        if p == "/cluster/status": return []
        if p.startswith("/nodes/a/tasks"):
            if attivita is None: raise s.Errore("403")
            return attivita
        return {"onboot": 1}
    l = s.Lettore(get); l.leggi(0); st["s"] = dopo; a = l.leggi(5)["guests"][0]["state"]; b = l.leggi(60)["guests"][0]["state"]; assert a == b, (a, b)
    st["s"] = "running"; assert l.leggi(70)["guests"][0]["state"] == "on"; return a
av = {"type": "vzstart", "id": "7", "starttime": 1, "endtime": 2}
assert prova([av]) == "down" and prova([]) == "down" and prova(None) == "down"
assert prova([av, {"type": "vzstop", "id": "7", "starttime": 9, "endtime": 9}]) == "off"
assert prova([av, {"type": "vzstop", "id": "70", "starttime": 9, "endtime": 9}]) == "down"
assert prova([{"type": "vzshutdown", "id": "7", "starttime": 1, "endtime": 1}, {"type": "vzstart", "id": "7", "starttime": 5, "endtime": 6}]) == "down"
assert prova([av, {"type": "vzdump", "id": "", "starttime": 9}]) == "off" and prova([av, {"type": "vzdump", "id": "", "starttime": 9, "endtime": 10}]) == "down"
assert prova([av, {"type": "vzreboot", "id": "7", "starttime": 9}]) == "off" and prova([av, {"type": "vzreboot", "id": "7", "starttime": 9, "endtime": 10}]) == "down"
# un arresto non riuscito non nasconde una caduta; uno concluso con avvisi è comunque voluto
fallito = {"type": "vzshutdown", "id": "7", "starttime": 9, "endtime": 70, "status": "command failed: got timeout"}
assert prova([av, fallito]) == "down"
assert prova([av, dict(fallito, status="WARNINGS: 1")]) == "off" and prova([av, dict(fallito, status="OK")]) == "off"
assert prova([av, {"type": "vzstop", "id": "7", "starttime": 8, "endtime": 9, "status": "OK"}, fallito]) == "off"

# il motivo si decide una volta: conta il registro del momento in cui la macchina si ferma
def sequenza(*registri):
    st = {"s": "running", "r": None}
    def get(p):
        if p == "/access/permissions": return {"/": {"VM.Audit": 1}}
        if p == "/cluster/resources": return [{"type": "node", "node": "a", "status": "online"}, {"type": "lxc", "vmid": 7, "name": "x", "node": "a", "status": st["s"]}]
        if p == "/nodes/a/status": return {"cpuinfo": {"cpus": 1}, "memory": {"used": 1, "total": 2}}
        if p.startswith("/nodes/a/tasks"):
            if st["r"] is None: raise s.Errore("rotto")
            return st["r"]
        return {} if p.endswith("/config") else []
    l = s.Lettore(get); l.leggi(0); st["s"] = "stopped"; esiti = []
    for i, r in enumerate(registri):
        st["r"] = r; esiti.append(l.leggi(100 * (i + 1))["guests"][0]["state"])
    return esiti
stop = {"type": "vzstop", "id": "7", "starttime": 9, "endtime": 9, "status": "OK"}
altre = [{"type": "vncproxy", "id": "1", "starttime": 10 + i, "endtime": 11 + i, "status": "OK"} for i in range(500)]
assert sequenza([av, stop], altre) == ["off", "off"]                     # l'arresto esce dal registro
assert sequenza([av], altre) == ["down", "down"]                         # la caduta resta una caduta
assert sequenza(None, [av, stop]) == ["down", "off"]                     # registro illeggibile: avvisa, poi si corregge
copia = {"type": "vzdump", "id": "", "starttime": 9}
assert sequenza([av, copia], [av, dict(copia, endtime=20)]) == ["off", "down"]  # backup finito e macchina ancora ferma

# nodo: configurato, poi quello che risponde, poi il primo acceso
def nodo(cfg="", stato=(), rotto=False):
    volte = []
    def get(p):
        volte.append(p)
        if rotto: raise s.Errore("rotto")
        return list(stato)
    l = s.Lettore(get, cfg); nodi = [{"node": "b", "status": "online"}, {"node": "a", "status": "online"}, {"node": "0", "status": "offline"}]
    return l.scegli_nodo(nodi), l.scegli_nodo(nodi), len(volte)
cluster = [{"type": "cluster", "name": "c"}, {"type": "node", "name": "a", "local": 0}, {"type": "node", "name": "b", "local": 1}]
assert nodo("z", cluster) == ("z", "z", 0) and nodo("", cluster) == ("b", "b", 1)
assert nodo("", []) == ("a", "a", 2) and nodo("", rotto=True) == ("a", "a", 2)
# wizard di configurazione: mantiene Proxmox, imposta modalità e password
import builtins, getpass, tempfile
def prova_configura(risposte, password="segreta123"):
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "config.json")
        with open(p, "w") as f:
            json.dump({"url": "https://192.0.2.1:8006", "impronta": "00" * 32, "token": "u@pve!d=abc", "porta": 8787}, f)
        it = iter(risposte)
        vi, vg = builtins.input, getpass.getpass
        try:
            builtins.input = lambda prompt="": next(it)
            getpass.getpass = lambda prompt="": password
            s.configura(p)
        finally:
            builtins.input, getpass.getpass = vi, vg
        with open(p) as f:
            return json.load(f)

c = prova_configura(["", "2", "n"])
assert c["ascolto"] == "rete" and c["nomi"] == [] and "fidati_proxy" not in c
assert c["token"] == "u@pve!d=abc" and s.verifica_password("segreta123", c["accesso"]["password"])
assert not c["accesso"].get("totp")
c = prova_configura(["", "3", "condominio.example.com", "n"])
assert c["ascolto"] == "locale" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "4", "10.147.20.20", "condominio.example.com", "n"])
assert c["ascolto"] == "10.147.20.20" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "5", "100.64.0.10", "condominio.example.com", "n"])
assert c["ascolto"] == "100.64.0.10" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "6", "casa.tail1234.ts.net", "n"])
assert c["ascolto"] == "locale" and c["fidati_proxy"] is True and c["nomi"] == ["casa.tail1234.ts.net"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "7", "10.147.20.30", "s", "condominio.example.com, altro.example.com", "n"])
assert c["ascolto"] == "10.147.20.30" and c["fidati_proxy"] is True
assert c["nomi"] == ["condominio.example.com", "altro.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])

# argomenti della riga di comando: nome dell'azione e configurazione facoltativa
assert s.analizza_argomenti(["--token-api", "casa", "/tmp/c.json"]) == ("--token-api", "/tmp/c.json", ["casa"])
assert s.analizza_argomenti(["--revoca-token", "casa", "/tmp/c.json"]) == ("--revoca-token", "/tmp/c.json", ["casa"])
assert s.analizza_argomenti(["--password", "/tmp/c.json"]) == ("--password", "/tmp/c.json", [])
assert s.analizza_argomenti(["--configura", "/tmp/c.json"]) == ("--configura", "/tmp/c.json", [])
assert s.analizza_argomenti(["--token-api", "casa"])[2] == ["casa"]
try:
    s.analizza_argomenti(["--token-api"])
    raise AssertionError("manca il nome del token")
except SystemExit as e:
    assert "NOME" in str(e)

# token API: creazione e revoca da riga di comando
with tempfile.TemporaryDirectory() as d:
    p = os.path.join(d, "config.json")
    with open(p, "w") as f:
        json.dump({"url": "https://192.0.2.1:8006", "impronta": "00" * 32, "token": "u@pve!d=abc", "ascolto": "locale"}, f)
    import contextlib
    with contextlib.redirect_stdout(io.StringIO()) as uscita:
        s.comando("--token-api", p, ["casa"])
    token = uscita.getvalue().strip().splitlines()[-1]
    cfg = json.load(open(p))
    assert cfg["accesso"]["token"] == [{"nome": "casa", "hash": s.impronta_token(token)}]
    assert s.Accesso(cfg["accesso"]).token_valido(token)
    with contextlib.redirect_stdout(io.StringIO()):
        s.comando("--revoca-token", p, ["casa"])
    assert json.load(open(p))["accesso"]["token"] == []
print("tutte le prove superate")
