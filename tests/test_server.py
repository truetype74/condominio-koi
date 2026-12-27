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
def chiedi(riga, host="condominio"):
    k = Sock(f"{riga} HTTP/1.0\r\nHost: {host}\r\n\r\n".encode()); s.gestore(s.Memoria(s.Lettore(finto()[0])), {"condominio"})(k, ("x", 1), None)
    return int(k.o.getvalue().split()[1]), k.o.getvalue()
assert chiedi("GET /api/state")[0] == 200 and b'"jellyfin"' in chiedi("GET /api/state")[1]
assert [chiedi("GET /etc/passwd")[0], chiedi("GET /../server.py")[0], chiedi("POST /")[0], chiedi("GET /", "evil.example")[0]] == [404, 404, 501, 403]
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
print("tutte le prove superate")
