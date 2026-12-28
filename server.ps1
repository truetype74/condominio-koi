# Condominio Koi - backend in sola lettura
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Legge l'API di Proxmox e la passa alla pagina su http://localhost. Fa solo richieste GET.
# Avvio normale: doppio clic su Avvia.cmd. Per cambiare indirizzo o token: Avvia.cmd -Riconfigura
param(
  [switch]$Riconfigura,
  [switch]$Configura,
  [switch]$NoBrowser,
  [int]$Porta = 8787,
  [string]$Config = (Join-Path $env:APPDATA 'CondominioKoi\config.json'),
  [switch]$ImpostaPassword,
  [switch]$DisattivaPassword,
  [string]$TokenApi = '',
  [string]$RevocaToken = '',
  [switch]$Totp,
  [switch]$TotpOff
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

#pragma warning disable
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

// Funzioni di sicurezza condivise con server.py (formato hash, TOTP, token).
public static class Sicurezza {
  static byte[] Utf8(string s) { return Encoding.UTF8.GetBytes(s ?? ""); }

  public static bool FixedEquals(string a, string b) {
    a = a ?? ""; b = b ?? "";
    int diff = a.Length ^ b.Length;
    int n = Math.Max(a.Length, b.Length);
    for (int i = 0; i < n; i++) {
      char ca = i < a.Length ? a[i] : '\0';
      char cb = i < b.Length ? b[i] : '\0';
      diff |= ca ^ cb;
    }
    return diff == 0;
  }

  public static string Sha256Hex(string testo) {
    using (var h = SHA256.Create()) {
      var b = h.ComputeHash(Utf8(testo));
      var sb = new StringBuilder(b.Length * 2);
      foreach (var x in b) sb.Append(x.ToString("x2"));
      return sb.ToString();
    }
  }

  public static string TokenCasuale() {
    var b = new byte[32];
    using (var r = RandomNumberGenerator.Create()) r.GetBytes(b);
    return Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
  }

  public static string HashPassword(string password, int iterazioni = 600000) {
    var sale = new byte[16];
    using (var r = RandomNumberGenerator.Create()) r.GetBytes(sale);
    byte[] chiave;
    using (var k = new Rfc2898DeriveBytes(password ?? "", sale, iterazioni, HashAlgorithmName.SHA256)) chiave = k.GetBytes(32);
    return "pbkdf2_sha256$" + iterazioni + "$" + Convert.ToBase64String(sale) + "$" + Convert.ToBase64String(chiave);
  }

  public static bool VerificaPassword(string password, string salvata) {
    try {
      if (salvata == null) return false;
      var p = salvata.Split('$');
      if (p.Length != 4 || p[0] != "pbkdf2_sha256") return false;
      int iter = int.Parse(p[1]);
      if (iter < 10000 || iter > 5000000) return false;
      var sale = Convert.FromBase64String(p[2]);
      var atteso = Convert.FromBase64String(p[3]);
      if (atteso.Length < 16) return false;
      byte[] calcolata;
      using (var k = new Rfc2898DeriveBytes(password ?? "", sale, iter, HashAlgorithmName.SHA256)) calcolata = k.GetBytes(atteso.Length);
      int diff = 0;
      for (int i = 0; i < atteso.Length; i++) diff |= calcolata[i] ^ atteso[i];
      return diff == 0;
    } catch { return false; }
  }

  static byte[] Base32(string s) {
    const string alfabeto = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    s = (s ?? "").ToUpperInvariant().Replace(" ", "").TrimEnd('=');
    var uscita = new List<byte>();
    int val = 0, bit = 0;
    foreach (char c in s) {
      int v = alfabeto.IndexOf(c);
      if (v < 0) throw new FormatException();
      val = (val << 5) | v; bit += 5;
      if (bit >= 8) { bit -= 8; uscita.Add((byte)((val >> bit) & 255)); }
    }
    return uscita.ToArray();
  }

  public static string NuovoSegretoTotp() {
    const string alfabeto = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    var b = new byte[20];
    using (var r = RandomNumberGenerator.Create()) r.GetBytes(b);
    var sb = new StringBuilder();
    int val = 0, bit = 0;
    foreach (byte x in b) {
      val = (val << 8) | x; bit += 8;
      while (bit >= 5) { bit -= 5; sb.Append(alfabeto[(val >> bit) & 31]); }
    }
    if (bit > 0) sb.Append(alfabeto[(val << (5 - bit)) & 31]);
    return sb.ToString();
  }

  public static bool VerificaTotp(string segreto, string codice, long secondi) {
    try {
      if (String.IsNullOrWhiteSpace(segreto) || codice == null) return false;
      codice = codice.Trim();
      if (codice.Length != 6) return false;
      foreach (char c in codice) if (c < '0' || c > '9') return false;
      var chiave = Base32(segreto);
      if (chiave.Length == 0) return false;
      long baseStep = secondi / 30;
      for (long d = -1; d <= 1; d++) {
        long passo = baseStep + d;
        var msg = new byte[8];
        ulong u = (ulong)passo;
        for (int i = 7; i >= 0; i--) { msg[i] = (byte)(u & 255); u >>= 8; }
        using (var h = new HMACSHA1(chiave)) {
          var hash = h.ComputeHash(msg);
          int off = hash[hash.Length - 1] & 15;
          int num = ((hash[off] & 127) << 24) | (hash[off + 1] << 16) | (hash[off + 2] << 8) | hash[off + 3];
          int val = num % 1000000;
          if (val.ToString("D6") == codice) return true;
        }
      }
      return false;
    } catch { return false; }
  }

  public static long UnixSecondi() {
    return (long)(DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
  }
}
'@

function Show-Avviso([string]$testo, [string]$tipo = 'Warning') {
  [void][Windows.Forms.MessageBox]::Show($testo, 'Condominio Koi', 'OK', $tipo)
}

function Read-Configurazione {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  [Windows.Forms.Application]::EnableVisualStyles()
  $vecchio = $null
  if (Test-Path -LiteralPath $Config) { try { $vecchio = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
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
    if ($vecchio) {
      foreach ($k in 'ascolto', 'nomi', 'fidati_proxy', 'accesso', 'porta', 'nodo') {
        if ($vecchio.PSObject.Properties[$k] -and $null -ne $vecchio.$k) { $c[$k] = $vecchio.$k }
      }
    }
    [void](New-Item -ItemType Directory -Force (Split-Path $Config))
    $c | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Config -Encoding UTF8
    return
  }
}

if ($Configura) {
  Read-Configurazione
  if (-not (Test-Path -LiteralPath $Config)) { 'Configurazione annullata.'; exit 1 }
  'Configurazione salvata.'
  exit 0
}

$azione = $ImpostaPassword -or $DisattivaPassword -or $TokenApi -or $RevocaToken -or $Totp -or $TotpOff
if ($azione) {
  if (-not (Test-Path -LiteralPath $Config)) { 'Configurazione non trovata: avvia prima la dashboard.'; exit 1 }
  $cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $cfg.PSObject.Properties['accesso']) { $cfg | Add-Member -NotePropertyName accesso -NotePropertyValue ([pscustomobject]@{}) }
  $acc = $cfg.accesso
  if ($ImpostaPassword) {
    $p1 = (New-Object Net.NetworkCredential '', (Read-Host 'Nuova password' -AsSecureString)).Password
    if ($p1.Length -lt 8) { 'La password deve avere almeno 8 caratteri.'; exit 1 }
    $p2 = (New-Object Net.NetworkCredential '', (Read-Host 'Ripeti la password' -AsSecureString)).Password
    if ($p1 -ne $p2) { 'Le password non coincidono.'; exit 1 }
    $hash = [Sicurezza]::HashPassword($p1)
    if ($acc.PSObject.Properties['password']) { $acc.password = $hash } else { $acc | Add-Member -NotePropertyName password -NotePropertyValue $hash }
    'Password impostata.'
  }
  if ($DisattivaPassword) {
    if ($acc.PSObject.Properties['password']) { $acc.PSObject.Properties.Remove('password') }
    'Password disattivata.'
  }
  if ($Totp) {
    $segreto = [Sicurezza]::NuovoSegretoTotp()
    if ($acc.PSObject.Properties['totp']) { $acc.totp = $segreto } else { $acc | Add-Member -NotePropertyName totp -NotePropertyValue $segreto }
    'TOTP attivato.'
    "Segreto: $segreto"
    "URI: otpauth://totp/Condominio%20Koi?secret=$segreto&issuer=Condominio%20Koi"
  }
  if ($TotpOff) {
    if ($acc.PSObject.Properties['totp']) { $acc.PSObject.Properties.Remove('totp') }
    'TOTP disattivato.'
  }
  if ($TokenApi) {
    $token = [Sicurezza]::TokenCasuale()
    $elenco = @()
    if ($acc.PSObject.Properties['token'] -and $acc.token) { $elenco = @($acc.token | Where-Object { $_.nome -ne $TokenApi }) }
    $elenco += [pscustomobject]@{ nome = $TokenApi; hash = [Sicurezza]::Sha256Hex($token) }
    if ($acc.PSObject.Properties['token']) { $acc.token = $elenco } else { $acc | Add-Member -NotePropertyName token -NotePropertyValue $elenco }
    "Token API '$TokenApi' creato. Copialo ora, non verrà mostrato di nuovo:"
    $token
  }
  if ($RevocaToken) {
    $prima = @()
    if ($acc.PSObject.Properties['token'] -and $acc.token) { $prima = @($acc.token) }
    $elenco = @($prima | Where-Object { $_.nome -ne $RevocaToken })
    if ($elenco.Count -eq $prima.Count) { "Token '$RevocaToken' non trovato."; exit 1 }
    $acc.token = $elenco
    "Token API '$RevocaToken' revocato."
  }
  $cfg | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Config -Encoding UTF8
  exit 0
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

# Accesso: stessa logica e stesso formato di configurazione di server.py
function Get-Prop($oggetto, [string]$nome, $predefinito) {
  if ($null -ne $oggetto -and $oggetto.PSObject.Properties[$nome] -and $null -ne $oggetto.$nome -and [string]$oggetto.$nome -ne '') { return $oggetto.$nome }
  return $predefinito
}
$script:Accesso = $null
if ($cfg.PSObject.Properties['accesso']) { $script:Accesso = $cfg.accesso }
$script:passwordHash = [string](Get-Prop $script:Accesso 'password' '')
$script:totpSegreto = [string](Get-Prop $script:Accesso 'totp' '')
$script:sessioneSec = [double](Get-Prop $script:Accesso 'sessione_ore' 12) * 3600.0
if ($script:sessioneSec -lt 60) { $script:sessioneSec = 60 }
$script:tentativiMax = [int](Get-Prop $script:Accesso 'tentativi' 5)
if ($script:tentativiMax -lt 1) { $script:tentativiMax = 1 }
$script:bloccoSec = [double](Get-Prop $script:Accesso 'blocco_minuti' 15) * 60.0
if ($script:bloccoSec -lt 1) { $script:bloccoSec = 1 }
$script:elencoToken = @()
if ($script:Accesso -and $script:Accesso.PSObject.Properties['token'] -and $script:Accesso.token) { $script:elencoToken = @($script:Accesso.token) }
$script:fidatiProxy = [bool](Get-Prop $cfg 'fidati_proxy' $false)
$script:authAttiva = $false
if ($script:passwordHash -or $script:elencoToken.Count -gt 0) { $script:authAttiva = $true }
$script:sessioni = @{}
$script:tentativiErrati = @{}

function Get-OraMonotona { [double]([DateTime]::UtcNow.Ticks / 1e7) }

function Get-CookieSessione($richiesta) {
  $crudo = [string]$richiesta.Headers['Cookie']
  if (-not $crudo) { return '' }
  foreach ($parte in $crudo.Split(';')) {
    $p = $parte.Trim(); $i = $p.IndexOf('=')
    if ($i -lt 0) { continue }
    if ($p.Substring(0, $i).Trim() -eq 'koi_sessione') { return $p.Substring($i + 1).Trim() }
  }
  return ''
}

function Test-Sessione([string]$token) {
  if (-not $token) { return $false }
  $fine = $script:sessioni[$token]
  if ($null -eq $fine) { return $false }
  if ([double]$fine -le (Get-OraMonotona)) { $script:sessioni.Remove($token); return $false }
  return $true
}

function Test-TokenApi([string]$token) {
  if (-not $token) { return $false }
  $h = [Sicurezza]::Sha256Hex($token)
  foreach ($tk in $script:elencoToken) {
    if ($tk -and $tk.hash) {
      $atteso = ([string]$tk.hash).Split(':')[-1]
      if ([Sicurezza]::FixedEquals($h, $atteso)) { return $true }
    }
  }
  return $false
}

function Get-IpClient($richiesta) {
  if ($script:fidatiProxy) {
    $xff = [string]$richiesta.Headers['X-Forwarded-For']
    if ($xff) { return $xff.Split(',')[0].Trim() }
  }
  return $richiesta.RemoteEndPoint.Address.ToString()
}

function Test-Credenziali([string]$ip, [string]$password, [string]$codice) {
  $ora = Get-OraMonotona
  $v = $script:tentativiErrati[$ip]
  if ($v -and [double]$v.fine -gt $ora) { return @{ esito = 'bloccato'; token = '' } }
  $ok = $false
  if ($script:passwordHash -and [Sicurezza]::VerificaPassword($password, $script:passwordHash)) {
    if (-not $script:totpSegreto -or [Sicurezza]::VerificaTotp($script:totpSegreto, $codice, [Sicurezza]::UnixSecondi())) { $ok = $true }
  }
  if ($ok) {
    $script:tentativiErrati.Remove($ip)
    $t = [Sicurezza]::TokenCasuale()
    if ($script:sessioni.Count -gt 200) {
      foreach ($k in @($script:sessioni.Keys)) { if ([double]$script:sessioni[$k] -le $ora) { $script:sessioni.Remove($k) } }
    }
    $script:sessioni[$t] = $ora + $script:sessioneSec
    return @{ esito = 'ok'; token = $t }
  }
  if (-not $v) { $v = @{ n = 0; fine = 0.0 } }
  $v.n = [int]$v.n + 1
  if ($v.n -ge $script:tentativiMax) {
    $v.n = 0; $v.fine = $ora + $script:bloccoSec; $script:tentativiErrati[$ip] = $v
    return @{ esito = 'bloccato'; token = '' }
  }
  $script:tentativiErrati[$ip] = $v
  return @{ esito = 'credenziali'; token = '' }
}

function Test-HostAmmesso($richiesta) {
  $grezzo = [string]$richiesta.UserHostName
  if (-not $grezzo) { return $false }
  # UserHostName può contenere la porta (es. dominio:8787): si tiene solo il nome host
  $u = $null
  if (-not [Uri]::TryCreate("http://$grezzo/", [UriKind]::Absolute, [ref]$u) -or -not $u) { return $false }
  $h = $u.Host.ToLowerInvariant().Trim([char[]]'[]')
  if (-not $h) { return $false }
  if ($h -eq 'localhost') { return $true }
  $ind = [Net.IPAddress]::Any
  if ([Net.IPAddress]::TryParse($h, [ref]$ind)) { return $true }
  $nomi = @()
  if ($env:COMPUTERNAME) { $nomi += $env:COMPUTERNAME.ToLowerInvariant() }
  try { $nomi += [Net.Dns]::GetHostName().ToLowerInvariant() } catch {}
  if ($cfg.PSObject.Properties['nomi'] -and $cfg.nomi) { $nomi += @($cfg.nomi | ForEach-Object { ([string]$_).ToLowerInvariant() }) }
  if ($nomi -contains $h) { return $true }
  return ($h.EndsWith('.local') -or $h.EndsWith('.lan') -or $h.EndsWith('.home.arpa') -or $h.EndsWith('.internal'))
}

function Send-Risposta($x, [int]$codice, [string]$tipo, [string]$corpo, [string]$cookie = '') {
  $b = [Text.Encoding]::UTF8.GetBytes([string]$corpo)
  $x.Response.StatusCode = $codice
  $x.Response.ContentType = $tipo
  $x.Response.Headers['Cache-Control'] = 'no-store'
  $x.Response.Headers['X-Content-Type-Options'] = 'nosniff'
  $x.Response.Headers['X-Frame-Options'] = 'DENY'
  if ($cookie) { $x.Response.AppendHeader('Set-Cookie', $cookie) }
  $x.Response.ContentLength64 = $b.Length
  if ($x.Request.HttpMethod -ne 'HEAD') { $x.Response.OutputStream.Write($b, 0, $b.Length) }
}

function Send-Json($x, [int]$codice, $oggetto, [string]$cookie = '') {
  Send-Risposta $x $codice 'application/json; charset=utf-8' ($oggetto | ConvertTo-Json -Compress -Depth 5) $cookie
}

function Nuovo-Cookie([string]$valore, [int]$secondi, $richiesta) {
  $c = "koi_sessione=$valore; Path=/; HttpOnly; SameSite=Strict; Max-Age=$secondi"
  if ($script:fidatiProxy -and ([string]$richiesta.Headers['X-Forwarded-Proto']).ToLowerInvariant() -eq 'https') { $c += '; Secure' }
  return $c
}

$pagina = Join-Path $PSScriptRoot 'index.html'
$http = New-Object Net.HttpListener
$ascolto = [string](Get-Prop $cfg 'ascolto' 'locale')
if ($ascolto -eq 'locale') {
  # "localhost": raggiungibile solo da questo PC
  $http.Prefixes.Add("http://localhost:$Porta/")
  $urlLocale = "http://localhost:$Porta/"
} elseif ($ascolto -eq 'rete') {
  $http.Prefixes.Add("http://+:$Porta/")
  $urlLocale = "http://localhost:$Porta/"
} else {
  $http.Prefixes.Add("http://${ascolto}:$Porta/")
  $urlLocale = "http://${ascolto}:$Porta/"
}
try { $http.Start() } catch {
  "Impossibile ascoltare su $ascolto`:$Porta. La porta può essere occupata oppure (per l'ascolto sulla rete) serve avviare come amministratore o registrare l'indirizzo con netsh http add urlacl."
  exit 1
}
"Condominio Koi: $urlLocale"
'Lascia aperta questa finestra. Per fermare: Ctrl+C.'
if (-not $NoBrowser) { Start-Process $urlLocale }
try {
  $attesa = $http.BeginGetContext($null, $null)
  while ($true) {
    if (-not $attesa.AsyncWaitHandle.WaitOne(300)) { continue }
    $x = $http.EndGetContext($attesa); $attesa = $http.BeginGetContext($null, $null)
    try {
      $metodo = $x.Request.HttpMethod
      $percorso = $x.Request.Url.AbsolutePath
      if (-not (Test-HostAmmesso $x.Request)) {
        Send-Risposta $x 403 'text/plain; charset=utf-8' ''
      } elseif ($metodo -eq 'GET' -or $metodo -eq 'HEAD') {
        if ($percorso -eq '/') {
          Send-Risposta $x 200 'text/html; charset=utf-8' ([IO.File]::ReadAllText($pagina).Replace('<body>', '<body data-live>'))
        } elseif ($percorso -eq '/api/state') {
          if (-not $script:authAttiva) {
            Send-Risposta $x 200 'application/json; charset=utf-8' (Get-Stato)
          } else {
            $x.Response.Headers['X-Condominio-Accesso'] = '1'
            $token = Get-CookieSessione $x.Request
            $autor = [string]$x.Request.Headers['Authorization']
            $valido = $false
            if ($token -and (Test-Sessione $token)) { $valido = $true }
            elseif ($autor -match '(?i)^bearer\s+(.+)$') { if (Test-TokenApi $Matches[1].Trim()) { $valido = $true } }
            if ($valido) {
              Send-Risposta $x 200 'application/json; charset=utf-8' (Get-Stato)
            } else {
              Send-Json $x 401 @{ ok = $false; accesso = $true; totp = [bool]$script:totpSegreto }
            }
          }
        } else { Send-Risposta $x 404 'text/plain; charset=utf-8' '' }
      } elseif ($metodo -eq 'POST') {
        if (-not $script:authAttiva) {
          Send-Risposta $x 404 'text/plain; charset=utf-8' ''
        } elseif ([string]$x.Request.Headers['X-Richiesta'] -ne 'koi') {
          Send-Json $x 403 @{ ok = $false; errore = 'Richiesta non valida.' }
        } elseif ($percorso -eq '/api/logout') {
          $preso = Get-CookieSessione $x.Request
          if ($preso) { $script:sessioni.Remove($preso) }
          Send-Json $x 200 @{ ok = $true } (Nuovo-Cookie '' 0 $x.Request)
        } elseif ($percorso -eq '/api/login') {
          if ($x.Request.ContentLength64 -lt 0 -or $x.Request.ContentLength64 -gt 4096) {
            Send-Json $x 413 @{ ok = $false; errore = 'Richiesta troppo grande.' }
          } else {
            $dati = $null
            try {
              $lettore = New-Object IO.StreamReader($x.Request.InputStream, [Text.Encoding]::UTF8)
              $testo = $lettore.ReadToEnd(); $lettore.Close()
              $dati = $testo | ConvertFrom-Json
            } catch { $dati = $null }
            if ($null -eq $dati) {
              Send-Json $x 400 @{ ok = $false; errore = 'Richiesta non valida.' }
            } else {
              $ip = Get-IpClient $x.Request
              $r = Test-Credenziali $ip ([string]$dati.password) ([string]$dati.codice)
              if ($r.esito -eq 'ok') {
                Send-Json $x 200 @{ ok = $true } (Nuovo-Cookie $r.token ([int]$script:sessioneSec) $x.Request)
              } elseif ($r.esito -eq 'bloccato') {
                $x.Response.Headers['Retry-After'] = [string]([int]$script:bloccoSec)
                Send-Json $x 429 @{ ok = $false; bloccato = $true; errore = 'Troppi tentativi. Riprova più tardi.' }
              } else {
                Send-Json $x 401 @{ ok = $false; errore = 'Password o codice non validi.'; totp = [bool]$script:totpSegreto }
              }
            }
          }
        } else { Send-Risposta $x 404 'text/plain; charset=utf-8' '' }
      } else {
        Send-Risposta $x 405 'text/plain; charset=utf-8' ''
      }
    } catch {} finally { try { $x.Response.Close() } catch {} }
  }
} finally { $http.Close() }
