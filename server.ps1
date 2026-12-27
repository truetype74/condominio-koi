# Condominio Koi - backend in sola lettura
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Legge l'API di Proxmox e la passa alla pagina su http://localhost. Fa solo richieste GET.
# Avvio normale: doppio clic su Avvia.cmd. Per cambiare indirizzo o token: Avvia.cmd -Riconfigura
param(
  [switch]$Riconfigura,
  [switch]$NoBrowser,
  [int]$Porta = 8787,
  [string]$Config = (Join-Path $env:APPDATA 'CondominioKoi\config.json')
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

public class PveClient {
  readonly Uri root; readonly string auth; readonly string pin;
  public PveClient(string url, string token, string fingerprint) {
    root = new Uri(url); auth = "PVEAPIToken=" + token; pin = Clean(fingerprint);
    if (root.Scheme != "https" && !root.IsLoopback) throw new Exception("L'indirizzo di Proxmox deve essere https.");
    ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
  }
  static string Clean(string s) { return (s ?? "").Replace(":", "").Trim().ToUpperInvariant(); }
  static string Hash(X509Certificate c) {
    using (var h = SHA256.Create()) return BitConverter.ToString(h.ComputeHash(c.GetRawCertData())).Replace("-", ":");
  }
  // Impronta del certificato, letta senza inviare il token
  public static string Fingerprint(string host, int port) {
    using (var t = new TcpClient()) {
      if (!t.ConnectAsync(host, port).Wait(6000)) throw new Exception("Nessuna risposta da " + host + ":" + port);
      using (var s = new SslStream(t.GetStream(), false, (a, b, c, d) => true)) {
        s.AuthenticateAsClient(host, null, System.Security.Authentication.SslProtocols.Tls12, false);
        return Hash(s.RemoteCertificate);
      }
    }
  }
  // Unico metodo verso Proxmox: GET. Il certificato si controlla prima che il token parta.
  public string Get(string path) {
    var r = (HttpWebRequest)WebRequest.Create(new Uri(root, "/api2/json" + path));
    r.Method = "GET"; r.Timeout = 6000; r.ReadWriteTimeout = 6000; r.AllowAutoRedirect = false; r.Proxy = null;
    r.Headers["Authorization"] = auth;
    r.ServerCertificateValidationCallback = (s, c, ch, e) => pin.Length > 0 ? Clean(Hash(c)) == pin : e == SslPolicyErrors.None;
    try {
      using (var a = (HttpWebResponse)r.GetResponse())
      using (var d = new StreamReader(a.GetResponseStream(), Encoding.UTF8)) {
        if (a.StatusCode != HttpStatusCode.OK) throw new Exception("Risposta inattesa da Proxmox: " + (int)a.StatusCode);
        return d.ReadToEnd();
      }
    } catch (WebException e) {
      var h = e.Response as HttpWebResponse;
      if (h != null) {
        int n = (int)h.StatusCode; h.Close();
        if (n == 401) throw new Exception("Proxmox ha rifiutato il token (401). Controlla ID e segreto.");
        if (n == 403) throw new Exception("Al token manca un permesso di lettura (403).");
        throw new Exception("Proxmox ha risposto con errore " + n + ".");
      }
      if (e.Status == WebExceptionStatus.TrustFailure) throw new Exception("Il certificato di Proxmox è cambiato: token non inviato. Se lo hai rinnovato tu, riconfigura.");
      throw new Exception("Proxmox non è raggiungibile.");
    }
  }
}
'@

function Show-Avviso([string]$testo, [string]$tipo = 'Warning') {
  [void][Windows.Forms.MessageBox]::Show($testo, 'Condominio Koi', 'OK', $tipo)
}

function Read-Configurazione {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  [Windows.Forms.Application]::EnableVisualStyles()
  $f = New-Object Windows.Forms.Form -Property @{ Text = 'Condominio Koi'; ClientSize = '440,250'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; StartPosition = 'CenterScreen'; TopMost = $true; Font = (New-Object Drawing.Font 'Segoe UI', 10) }
  $campi = @(); $y = 14
  foreach ($e in 'Indirizzo di Proxmox (es. 192.168.1.10)', 'ID del token (es. condominio@pve!dashboard)', 'Segreto del token') {
    $f.Controls.Add((New-Object Windows.Forms.Label -Property @{ Text = $e; Location = "16,$y"; Size = '408,20' }))
    $t = New-Object Windows.Forms.TextBox -Property @{ Location = "16,$($y + 22)"; Size = '408,26' }
    $f.Controls.Add($t); $campi += $t; $y += 62
  }
  $campi[2].UseSystemPasswordChar = $true
  $ok = New-Object Windows.Forms.Button -Property @{ Text = 'Collega'; Location = '324,206'; Size = '100,32'; DialogResult = 'OK' }
  $f.Controls.Add($ok); $f.AcceptButton = $ok
  while ($true) {
    if ($f.ShowDialog() -ne 'OK') { return $null }
    $ind = $campi[0].Text.Trim() -replace '^https?://', '' -replace '/.*$', ''
    $id = $campi[1].Text.Trim(); $seg = $campi[2].Text.Trim()
    if ($ind -notmatch '^([\w.-]+)(?::(\d+))?$') { Show-Avviso 'Indirizzo non valido.'; continue }
    $nome = $Matches[1]; $pt = 8006; if ($Matches[2]) { $pt = [int]$Matches[2] }
    if ($id -notmatch '^[^@\s]+@[^!\s]+![\w.-]+$') { Show-Avviso "L'ID del token ha la forma utente@pve!nome."; continue }
    if ($seg -notmatch '^[0-9a-fA-F-]{36}$') { Show-Avviso 'Il segreto è un codice di 36 caratteri.'; continue }
    try { $imp = [PveClient]::Fingerprint($nome, $pt) } catch { Show-Avviso "Non riesco a contattare ${nome}:$pt.`n$($_.Exception.GetBaseException().Message)"; continue }
    $r = [Windows.Forms.MessageBox]::Show("Impronta del certificato di ${nome}:`n`n$imp`n`nÈ uguale a quella in Proxmox, sotto Nodo > Sistema > Certificati (pveproxy-ssl.pem oppure pve-ssl.pem)?", 'Condominio Koi', 'YesNo', 'Question')
    if ($r -ne 'Yes') { continue }
    $c = [ordered]@{ url = "https://${nome}:$pt"; impronta = $imp; nodo = ''
      # Cifrato da Windows: lo può aprire solo questo utente su questo PC
      token = (ConvertTo-SecureString "$id=$seg" -AsPlainText -Force | ConvertFrom-SecureString) }
    [void](New-Item -ItemType Directory -Force (Split-Path $Config))
    $c | ConvertTo-Json | Set-Content -LiteralPath $Config -Encoding UTF8
    return
  }
}

if ($Riconfigura -or -not (Test-Path -LiteralPath $Config)) { Read-Configurazione }
if (-not (Test-Path -LiteralPath $Config)) { 'Nessuna configurazione: chiudo.'; exit 1 }
$cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$chiaro = (New-Object Net.NetworkCredential '', (ConvertTo-SecureString $cfg.token)).Password
$pve = New-Object PveClient $cfg.url, $chiaro, $cfg.impronta
$chiaro = $null

$script:permessiOk = $false
$script:ultimo = $null; $script:ultimoT = [datetime]::MinValue
$rete = @{}; $medie = @{}; $avvio = @{}; $accesi = @{}; $fermati = @{}
$script:nodoLocale = ''; $script:registro = @(); $script:registroT = [datetime]::MinValue

function Get-Pve([string]$percorso) { ($pve.Get($percorso) | ConvertFrom-Json).data }

function Test-Permessi {
  # Il token deve poter solo leggere: tutti i privilegi di PVEAuditor finiscono in .Audit
  $p = Get-Pve '/access/permissions'
  $nomi = @($p.PSObject.Properties | ForEach-Object { $_.Value.PSObject.Properties.Name } | Sort-Object -Unique)
  if (-not $nomi.Count) { throw "Il token non ha permessi. In Proxmox assegna il ruolo PVEAuditor sul percorso / al token e al suo utente." }
  $troppi = @($nomi | Where-Object { $_ -notlike '*.Audit' })
  if ($troppi.Count) { throw "Il token può fare più che leggere ($($troppi[0..2] -join ', ')). Usane uno con il solo ruolo PVEAuditor." }
  $script:permessiOk = $true
}

function Get-Velocita([string]$k, [double]$giu, [double]$su, [datetime]$ora) {
  # Proxmox aggiorna i contatori circa ogni 10 secondi: si calcola solo quando cambiano
  $v = $rete[$k]
  if (-not $v -or $giu -lt $v.giu -or $su -lt $v.su) { $rete[$k] = @{ giu = $giu; su = $su; t = $ora; dl = 0.0; ul = 0.0 }; return $rete[$k] }
  $s = ($ora - $v.t).TotalSeconds
  if ($giu -ne $v.giu -or $su -ne $v.su) {
    if ($s -ge 1) { $v.dl = ($giu - $v.giu) * 8 / 1e6 / $s; $v.ul = ($su - $v.su) * 8 / 1e6 / $s; $v.giu = $giu; $v.su = $su; $v.t = $ora }
  } elseif ($s -gt 25) { $v.dl = 0.0; $v.ul = 0.0 }
  $v
}

function Get-Nodo($nodi) {
  # Il nodo configurato, altrimenti quello che risponde alle richieste; per ultimo il primo acceso
  if ($cfg.nodo) { return $cfg.nodo }
  if (-not $script:nodoLocale) {
    try { $script:nodoLocale = @(Get-Pve '/cluster/status' | Where-Object { $_.type -eq 'node' -and $_.local -eq 1 })[0].name } catch {}
  }
  if ($script:nodoLocale) { return $script:nodoLocale }
  @($nodi | Where-Object { $_.status -eq 'online' } | Sort-Object node)[0].node
}

function Get-MotivoArresto([string]$k, [string]$nodo, [datetime]$ora) {
  # voluto, caduta, attesa (riavvio o backup in corso) o ignoto (registro non leggibile)
  if (($ora - $script:registroT).TotalSeconds -gt 20) {
    try { $script:registro = @(Get-Pve "/nodes/$nodo/tasks?source=all&limit=500" | Sort-Object starttime -Descending) } catch { $script:registro = $null }
    $script:registroT = $ora
  }
  if ($null -eq $script:registro) { return 'ignoto' }
  foreach ($t in $script:registro) {
    if ($t.type -eq 'vzdump' -and -not $t.endtime) { return 'attesa' }
    if ([string]$t.id -ne $k) { continue }
    if ($t.type -in 'vzstop', 'vzshutdown', 'vzsuspend', 'qmstop', 'qmshutdown', 'qmsuspend') {
      if (-not $t.endtime -or -not $t.status -or $t.status -match '^(OK|WARNINGS)') { return 'voluto' }
      continue # arresto non riuscito: la macchina era rimasta accesa
    }
    if ($t.type -in 'vzreboot', 'qmreboot') { if ($t.endtime) { return 'caduta' } else { return 'attesa' } }
    if ($t.type -in 'vzstart', 'qmstart', 'qmresume') { return 'caduta' }
  }
  'caduta'
}

function Test-Caduta([string]$k, [string]$nodo, [datetime]$ora) {
  # Decide una volta sola: più tardi l'arresto potrebbe non essere più nel registro di Proxmox
  if ($fermati[$k] -in 'attesa', 'ignoto') { $fermati[$k] = Get-MotivoArresto $k $nodo $ora }
  $fermati[$k] -in 'caduta', 'ignoto' # nel dubbio avvisa
}

function Read-Proxmox {
  if (-not $script:permessiOk) { Test-Permessi }
  $ora = Get-Date
  $tutto = @(Get-Pve '/cluster/resources')
  $nodi = @($tutto | Where-Object { $_.type -eq 'node' })
  $nodo = Get-Nodo $nodi
  if (-not $nodo) { throw 'Il token non vede nessun nodo acceso.' }
  $st = Get-Pve "/nodes/$nodo/status"
  $ospiti = @($tutto | Where-Object { $_.type -in 'lxc', 'qemu' -and $_.node -eq $nodo -and $_.template -ne 1 } | Sort-Object vmid)
  $pausa = @{}
  if (@($ospiti | Where-Object { $_.type -eq 'qemu' -and $_.status -eq 'running' }).Count) {
    try { foreach ($q in @(Get-Pve "/nodes/$nodo/qemu?full=1")) { if ($q.qmpstatus -in 'paused', 'suspended') { $pausa[[string]$q.vmid] = $true } } } catch {}
  }
  $elenco = foreach ($o in $ospiti) {
    $k = [string]$o.vmid
    $stato = 'unk'; $auto = $false
    if ($o.status -eq 'running') { $stato = 'on'; $accesi[$k] = $true; $fermati.Remove($k); if ($pausa[$k]) { $stato = 'paused' } }
    elseif ($o.status -eq 'stopped') {
      $stato = 'off'; $a = $avvio[$k]
      if (-not $a -or ($ora - $a.t).TotalSeconds -gt 300) {
        # Della configurazione si tiene solo "avvio automatico"
        try { $a = @{ si = ((Get-Pve "/nodes/$nodo/$($o.type)/$k/config").onboot -eq 1); t = $ora }; $avvio[$k] = $a } catch {}
      }
      $auto = [bool]($a -and $a.si)
      # "down" solo se era acceso e si è fermato senza un comando di Proxmox
      if ($accesi[$k]) { $accesi.Remove($k); $fermati[$k] = 'attesa'; $script:registroT = [datetime]::MinValue }
      if ($fermati[$k] -and (Test-Caduta $k $nodo $ora)) { $stato = 'down' }
    }
    $cpu = 0.0; $ram = 0.0; $dl = 0.0; $ul = 0.0
    if ($stato -in 'on', 'paused') {
      $m = $medie[$k]; $adesso = [math]::Min(100, 100 * [double]$o.cpu)
      if ($m) { $q = 1 - [math]::Exp( - ($ora - $m.t).TotalSeconds / 30); $adesso = $m.v + ($adesso - $m.v) * $q }
      $medie[$k] = @{ v = $adesso; t = $ora }; $cpu = $adesso
      if ($o.maxmem) { $ram = [math]::Min(100, 100 * $o.mem / $o.maxmem) }
      $v = Get-Velocita $k $o.netin $o.netout $ora; $dl = $v.dl; $ul = $v.ul
    } else { $medie.Remove($k); $rete.Remove($k) }
    $tipo = 'LXC'; if ($o.type -eq 'qemu') { $tipo = 'VM' }
    [ordered]@{ id = [int]$o.vmid; name = [string]$o.name; type = $tipo; state = $stato; auto = $auto; cores = [double]$o.maxcpu; gb = [math]::Round($o.maxmem / 1GB, 2)
      cpu = [math]::Round($cpu, 1); ram = [math]::Round($ram, 1); dl = [math]::Round($dl, 3); ul = [math]::Round($ul, 3) }
  }
  $dischi = @($tutto | Where-Object { $_.type -eq 'storage' -and $_.node -eq $nodo -and $_.maxdisk -gt 0 } | Sort-Object { $_.disk / $_.maxdisk } -Descending)
  $disco = 0; $nomeDisco = ''
  if ($dischi.Count) { $disco = [math]::Round(100 * $dischi[0].disk / $dischi[0].maxdisk, 1); $nomeDisco = [string]$dischi[0].storage }
  [ordered]@{ ok = $true; time = $ora.ToString('HH:mm:ss')
    host = [ordered]@{ node = [string]$nodo; nodes = $nodi.Count; uptime = [int64]$st.uptime; cores = [int]$st.cpuinfo.cpus; cpu = [math]::Round(100 * $st.cpu, 1)
      ram = [math]::Round(100 * $st.memory.used / $st.memory.total, 1); disk = $disco; diskName = $nomeDisco }
    guests = @($elenco) }
}

function Get-Stato {
  if (((Get-Date) - $script:ultimoT).TotalSeconds -ge 4) {
    try { $d = Read-Proxmox } catch { $d = @{ ok = $false; error = $_.Exception.GetBaseException().Message } }
    $script:ultimo = $d | ConvertTo-Json -Depth 5 -Compress; $script:ultimoT = Get-Date
  }
  $script:ultimo
}

$pagina = Join-Path $PSScriptRoot 'index.html'
$http = New-Object Net.HttpListener
# "localhost": raggiungibile solo da questo PC
$http.Prefixes.Add("http://localhost:$Porta/")
try { $http.Start() } catch { "La porta $Porta è già occupata: forse la dashboard è già aperta su http://localhost:$Porta/"; exit 1 }
"Condominio Koi: http://localhost:$Porta/"
'Lascia aperta questa finestra. Per fermare: Ctrl+C.'
if (-not $NoBrowser) { Start-Process "http://localhost:$Porta/" }
try {
  $attesa = $http.BeginGetContext($null, $null)
  while ($true) {
    if (-not $attesa.AsyncWaitHandle.WaitOne(300)) { continue }
    $x = $http.EndGetContext($attesa); $attesa = $http.BeginGetContext($null, $null)
    try {
      $codice = 200; $tipo = 'text/plain; charset=utf-8'; $corpo = ''
      if ($x.Request.HttpMethod -ne 'GET') { $codice = 405 }
      elseif ($x.Request.Url.AbsolutePath -eq '/') { $tipo = 'text/html; charset=utf-8'; $corpo = [IO.File]::ReadAllText($pagina).Replace('<body>', '<body data-live>') }
      elseif ($x.Request.Url.AbsolutePath -eq '/api/state') { $tipo = 'application/json; charset=utf-8'; $corpo = Get-Stato }
      else { $codice = 404 }
      $b = [Text.Encoding]::UTF8.GetBytes($corpo)
      $x.Response.StatusCode = $codice; $x.Response.ContentType = $tipo
      $x.Response.Headers['Cache-Control'] = 'no-store'; $x.Response.Headers['X-Content-Type-Options'] = 'nosniff'; $x.Response.Headers['X-Frame-Options'] = 'DENY'
      $x.Response.OutputStream.Write($b, 0, $b.Length)
    } catch {} finally { try { $x.Response.Close() } catch {} }
  }
} finally { $http.Close() }
