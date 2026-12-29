"""Prove di server.py con un Proxmox finto: non serve un server. Avvio: python3 tests/test_server.py"""
import io, json, os, sys
os.environ["KOI_LANG"] = "it"   # le prove confrontano i testi italiani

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

c = prova_configura(["", "2", "n", "n"])
assert c["ascolto"] == "rete" and c["nomi"] == [] and "fidati_proxy" not in c
assert c["token"] == "u@pve!d=abc" and s.verifica_password("segreta123", c["accesso"]["password"])
assert not c["accesso"].get("totp")
c = prova_configura(["", "3", "condominio.example.com", "n", "n"])
assert c["ascolto"] == "locale" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "4", "10.147.20.20", "condominio.example.com", "n", "n"])
assert c["ascolto"] == "10.147.20.20" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "5", "100.64.0.10", "condominio.example.com", "n", "n"])
assert c["ascolto"] == "100.64.0.10" and c["fidati_proxy"] is True and c["nomi"] == ["condominio.example.com"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "6", "casa.tail1234.ts.net", "n", "n"])
assert c["ascolto"] == "locale" and c["fidati_proxy"] is True and c["nomi"] == ["casa.tail1234.ts.net"]
assert s.verifica_password("segreta123", c["accesso"]["password"])
c = prova_configura(["", "7", "10.147.20.30", "s", "condominio.example.com, altro.example.com", "n", "n"])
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
# cluster: selettore, cadute sui nodi non guardati, nodo spento, nodo configurato
stati = {"vmid8": "running"}
def get_cluster(p):
    if p == "/access/permissions": return {"/": {"VM.Audit": 1}}
    if p == "/cluster/resources":
        return [{"type": "node", "node": "a", "status": "online"}, {"type": "node", "node": "b", "status": "online"}, {"type": "node", "node": "c", "status": "offline"},
                {"type": "lxc", "vmid": 7, "name": "su-a", "node": "a", "status": "running"}, {"type": "lxc", "vmid": 8, "name": "su-b", "node": "b", "status": stati["vmid8"]}]
    if p == "/cluster/status": return [{"type": "node", "name": "a", "local": 1}]
    if p in ("/nodes/a/status", "/nodes/b/status"): return {"cpuinfo": {"cpus": 1}, "memory": {"used": 1, "total": 2}}
    if p == "/nodes/c/status": raise s.Errore("Proxmox ha risposto con errore 595.")
    if p.startswith("/nodes/b/tasks"): return []
    if p.endswith("/config"): return {}
    raise AssertionError(p)
l = s.Lettore(get_cluster); d = l.leggi(0)
assert d["node"] == "a" and [g["name"] for g in d["guests"]] == ["su-a"] and [n["name"] for n in d["nodes"]] == ["a", "b", "c"]
stati["vmid8"] = "stopped"; d = l.leggi(5)
assert [n["down"] for n in d["nodes"]] == [0, 1, 0], d["nodes"]                 # caduta vista senza guardare b
d = l.leggi(10, "b"); assert d["node"] == "b" and d["guests"][0]["state"] == "down" and [n["down"] for n in d["nodes"]] == [0, 1, 0]
assert l.leggi(15, "inventato")["node"] == "a"
m = s.Memoria(s.Lettore(get_cluster))
assert json.loads(m.json("b"))["node"] == "b" and json.loads(m.json("x" * 50))["node"] == "a" and set(m.letture) == {"", "b"}
spento = json.loads(m.json("c")); assert spento["ok"] is False and "spento" in spento["error"] and spento["node"] == "c" and len(spento["nodes"]) == 3
fisso = s.Lettore(get_cluster, "a").leggi(0, "b"); assert fisso["node"] == "a" and "nodes" not in fisso   # nodo configurato: si vede solo quello
st, corpo, _ = richiesta("GET /api/state?nodo=casa")
assert st == 200 and json.loads(corpo)["node"] == "casa"

# Caddyfile
assert s.testo_caddyfile({"nomi": ["a.example.com"], "ascolto": "locale"}) == "a.example.com {\n\treverse_proxy 127.0.0.1:8787\n}\n"
assert s.testo_caddyfile({"nomi": ["a.example.com", "b.example.com"], "ascolto": "10.147.20.20", "porta": 9000}).startswith("a.example.com, b.example.com {\n\treverse_proxy 10.147.20.20:9000")
assert s.testo_caddyfile({"nomi": [], "ascolto": "locale"}) == "" and s.testo_caddyfile({"nomi": ["a.example.com"], "ascolto": "rete"}) == ""
assert s.testo_caddyfile({"nomi": ["a.example.com {\n evil"], "ascolto": "locale"}) == ""

# installa.sh: rete dell'LXC (solo le funzioni, senza Proxmox)
import shutil, subprocess
if os.name == "posix" and shutil.which("bash"):
    sorgente = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "installa.sh"), encoding="utf-8").read()
    funzioni = sorgente[sorgente.index("# --- rete dell'LXC: inizio ---"):sorgente.index("# --- rete dell'LXC: fine ---")]
    def rete(**variabili):
        codice = 'set -euo pipefail\nfermati() { echo "ERRORE: $*"; exit 1; }\n' + funzioni + "\nchiedi_rete\nrete_lxc vmbr0\n"
        r = subprocess.run(["bash", "-c", codice], env={"PATH": os.environ["PATH"], **variabili}, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        return r.returncode, r.stdout.strip()
    assert rete() == (0, "name=eth0,bridge=vmbr0,ip=dhcp")
    assert rete(IP_LXC="192.168.1.50/24", GATEWAY="192.168.1.1", VLAN="20") == (0, "name=eth0,bridge=vmbr0,ip=192.168.1.50/24,gw=192.168.1.1,tag=20")
    for sbagliato in ({"IP_LXC": "192.168.1.50"}, {"IP_LXC": "192.168.1.50/24"}, {"IP_LXC": "192.168.1.50/24", "GATEWAY": "192.168.2.1"},
                      {"IP_LXC": "192.168.1.0/24", "GATEWAY": "192.168.1.1"}, {"VLAN": "4095"}, {"VLAN": "20,firewall=0"}, {"DNS": "a.b"}):
        assert rete(**sbagliato)[0] == 1, sbagliato
# comandi: password di root, blocchi, canale sicuro
class PveFinto:
    def __init__(self, tfa=False):
        self.tfa, self.inviati = tfa, []
        self.macchine = [{"type": "lxc", "vmid": 101, "name": "a", "node": "casa", "status": "running", "disk": 2**30, "maxdisk": 4 * 2**30, "uptime": 60},
                         {"type": "lxc", "vmid": 102, "name": "dns", "node": "casa", "status": "running", "tags": "rete;koi-bloccato"},
                         {"type": "lxc", "vmid": 103, "name": "koi", "node": "casa", "status": "running"},
                         {"type": "qemu", "vmid": 104, "name": "nas", "node": "casa", "status": "running"},
                         {"type": "qemu", "vmid": 201, "name": "vm", "node": "casa", "status": "stopped", "maxdisk": 8 * 2**30}]
    def get(self, p):
        assert p == "/cluster/resources", p
        return self.macchine
    def post(self, percorso, campi=None, ticket="", csrf=""):
        self.inviati.append((percorso, campi, ticket, csrf))
        if percorso != "/access/ticket":
            return (200, "OK", "UPID:x") if ticket == "PVE:buono" and csrf == "c" else (401, "no", None)
        if "tfa-challenge" in campi:
            giusto = campi["password"] == "totp:123456" and campi["tfa-challenge"] == "PVE:!tfa!x"
        else:
            giusto = campi["password"] == "rootpw"
            if giusto and self.tfa: return 200, "OK", {"ticket": "PVE:!tfa!x", "NeedTFA": 1}
        return (200, "OK", {"ticket": "PVE:buono", "CSRFPreventionToken": "c"}) if giusto else (401, "authentication failure", None)
conf = {"comandi": True, "bloccati": [104, "x"], "proprio": 103, "accesso": {"tentativi": 2, "blocco_minuti": 1}}
def comanda(pve, *a, c=None, ip="10.0.0.1"):
    with contextlib.redirect_stdout(io.StringIO()) as uscita:
        r = (c or s.Comandi(pve, conf)).esegui(ip, *a)
    assert "rootpw" not in uscita.getvalue() and "123456" not in uscita.getvalue()
    return r
pf = PveFinto()
assert comanda(pf, 101, "shutdown", "rootpw")[0] == 200 and pf.inviati[-1][0] == "/nodes/casa/lxc/101/status/shutdown"
assert comanda(pf, 201, "start", "rootpw")[0] == 200 and pf.inviati[-1][0] == "/nodes/casa/qemu/201/status/start"
pf = PveFinto()
for vmid in (102, 103, 104):
    assert comanda(pf, vmid, "shutdown", "rootpw")[0] == 403
assert comanda(pf, 101, "start", "rootpw")[0] == 409 and comanda(pf, 999, "start", "rootpw")[0] == 404
assert comanda(pf, 101, "destroy", "rootpw")[0] == 400 and comanda(pf, "101", "reboot", "rootpw")[0] == 400 and comanda(pf, 101, "reboot", "")[0] == 400
assert pf.inviati == []                                             # la password non è partita
assert comanda(pf, 101, "reboot", "rootpw", c=s.Comandi(pf, {}))[0] == 403 and pf.inviati == []
cm = s.Comandi(pf, conf)
assert [comanda(pf, 101, "reboot", "no", c=cm)[0] for _ in range(3)] == [401, 401, 429]
assert comanda(pf, 101, "reboot", "rootpw", c=cm)[0] == 429 and comanda(pf, 101, "reboot", "rootpw", c=cm, ip="10.0.0.2")[0] == 200
pf = PveFinto(tfa=True)
st, r = comanda(pf, 101, "reboot", "rootpw"); assert st == 401 and r["totp"] is True and len(pf.inviati) == 1
assert comanda(pf, 101, "reboot", "rootpw", "000000")[0] == 401
assert comanda(pf, 101, "reboot", "rootpw", "123456")[0] == 200 and pf.inviati[-1][0].endswith("/status/reboot")
st, _, h = richiesta("GET /api/state"); assert "x-condominio-comandi" not in h
def via_http(corpo, intestazioni=None, client=("127.0.0.1", 5), accesso=None, cfg=conf, riga="POST /api/comando"):
    pf = PveFinto(); h = {"X-Richiesta": "koi"}; h.update(intestazioni or {})
    testa = f"{riga} HTTP/1.0\r\nHost: condominio\r\n" + "".join(f"{k}: {v}\r\n" for k, v in h.items()) + f"Content-Length: {len(corpo)}\r\n\r\n"
    k = Sock(testa.encode() + corpo)
    with contextlib.redirect_stdout(io.StringIO()):
        s.gestore(s.Memoria(s.Lettore(finto()[0])), {"condominio"}, accesso, s.Comandi(pf, cfg))(k, client, None)
    risp = k.o.getvalue().decode("latin1")
    return int(risp.split()[1]), risp.lower(), pf
corpo = b'{"id":101,"azione":"shutdown","password":"rootpw"}'
assert via_http(corpo)[0] == 200
assert via_http(corpo, {"X-Richiesta": "altro"})[0] == 403
for dove in ({"client": ("192.168.1.5", 5)}, {"intestazioni": {"X-Forwarded-For": "1.2.3.4"}}):
    st, _, pf = via_http(corpo, **dove); assert st == 403 and pf.inviati == []
assert via_http(corpo, client=("192.168.1.5", 5), cfg={**conf, "comandi_http": True})[0] == 200
proxy = s.Accesso({"fidati_proxy": True})
assert via_http(corpo, {"X-Forwarded-Proto": "https"}, ("10.0.0.9", 5), proxy)[0] == 200
assert via_http(corpo, {"X-Forwarded-Proto": "http"}, ("127.0.0.1", 5), proxy)[0] == 403
chiuso = s.Accesso({"password": s.hash_password("segreta", 10000), "token": [{"nome": "s", "hash": s.impronta_token("tk")}]})
assert via_http(corpo, accesso=chiuso)[0] == 401 and via_http(corpo, {"Authorization": "Bearer tk"}, accesso=chiuso)[0] == 401
assert via_http(corpo, {"Cookie": "koi_sessione=" + chiuso.login("x", "segreta")[1]}, accesso=chiuso)[0] == 200
assert "x-condominio-comandi: attivi" in via_http(b"", riga="GET /api/state")[1]
assert "x-condominio-comandi: serve-https" in via_http(b"", riga="GET /api/state", client=("192.168.1.5", 5))[1]
# campi nuovi delle macchine
def get_campi(p):
    if p == "/access/permissions": return {"/": {"VM.Audit": 1}}
    if p == "/cluster/resources": return [{"type": "node", "node": "casa", "status": "online"}] + PveFinto().macchine
    if p == "/nodes/casa/status": return {"cpuinfo": {"cpus": 1}, "memory": {"used": 1, "total": 2}}
    return {} if p.endswith("/config") else []
g = {x["id"]: x for x in s.Lettore(get_campi, bloccati=[104], proprio=103).leggi(0)["guests"]}
assert [g[i]["lock"] for i in (101, 102, 103, 104, 201)] == ["", "tag", "dashboard", "config", ""]
assert (g[101]["disk"], g[101]["diskMax"], g[101]["up"], g[201]["disk"], g[201]["diskMax"]) == (1.0, 4.0, 60, 0, 8.0)
# wizard dei comandi: senza Proxmox si scrivono i numeri a mano
def chiedi_comandi(cfg, risposte):
    it, vi = iter(risposte), builtins.input
    try:
        builtins.input = lambda prompt="": next(it)
        with contextlib.redirect_stdout(io.StringIO()): return s.configura_comandi(cfg)
    finally: builtins.input = vi
c = chiedi_comandi({}, ["s", "abc", "105, 100"]); assert c["comandi"] is True and c["bloccati"] == [100, 105]
assert chiedi_comandi(dict(c), ["", ""])["bloccati"] == [100, 105] and chiedi_comandi(dict(c), ["", "-"])["bloccati"] == []
assert chiedi_comandi({}, [""])["comandi"] is False
# lingua: risposte secondo la richiesta, riga di comando secondo scelta o sistema
st, corpo, _ = richiesta("GET /api/state", intestazioni={"X-Lingua": "en"})
assert st == 200
m = s.Memoria(s.Lettore(finto(guasto="/cluster/resources")[0]))
assert json.loads(m.json(lingua="en"))["error"] == "rotto" and json.loads(m.json())["error"] == "rotto"
m = s.Memoria(s.Lettore(finto([])[0]))
assert json.loads(m.json(lingua="en"))["error"].startswith("The token has no permissions") and json.loads(m.json())["error"].startswith("Il token non ha permessi")
assert s.testo(s.M("sì", "yes"), "en") == "yes" and s.testo("libero", "en") == "libero"
salvate = {k: os.environ.pop(k, None) for k in ("KOI_LANG", "LC_ALL", "LC_MESSAGES", "LANG")}
assert s.lingua_scelta() == "it" and s.lingua_scelta({"lingua": "en"}) == "en"
os.environ["LANG"] = "de_DE.UTF-8"; assert s.lingua_scelta() == "en"
os.environ["KOI_LANG"] = "it"; assert s.lingua_scelta({"lingua": "en"}) == "it"
for k, v in salvate.items():
    os.environ.pop(k, None)
    if v is not None: os.environ[k] = v
os.environ["KOI_LANG"] = "it"
s.LINGUA = "it"
print("tutte le prove superate")
