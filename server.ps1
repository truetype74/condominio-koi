# Condominio Koi - backend per Windows
# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Legge l'API di Proxmox e la passa alla pagina su http://localhost. Con il token fa solo richieste GET.
# I comandi (-Comandi per abilitarli) si eseguono con la password di root scritta ogni volta.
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
  [switch]$TotpOff,
  [switch]$Comandi
)
$ErrorActionPreference = 'Stop'

# Lingua: KOI_LANG, poi `lingua` in configurazione, poi quella di Windows
$script:lingua = [string]$env:KOI_LANG
if ($script:lingua -cnotin 'it', 'en') {
  try { $script:lingua = [string](Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json).lingua } catch { $script:lingua = '' }
}
if ($script:lingua -cnotin 'it', 'en') { $script:lingua = 'en'; if ((Get-UICulture).TwoLetterISOLanguageName -eq 'it') { $script:lingua = 'it' } }
function L([string]$it, [string]$en) { if ($script:lingua -eq 'en') { $en } else { $it } }
# Un messaggio per la pagina porta le due lingue: si sceglie quando si risponde
function M([string]$it, [string]$en) { $it + [char]31 + $en }
function Testo([string]$m, [string]$lingua = $script:lingua) { $p = $m.Split([char]31); if ($lingua -eq 'en' -and $p.Count -gt 1) { $p[1] } else { $p[0] } }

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
  // italiano e inglese insieme: lo script sceglie (funzione Testo)
  static string M(string it, string en) { return it + "\u001f" + en; }
  readonly Uri root; readonly string auth; readonly string pin;
  public PveClient(string url, string token, string fingerprint) {
    root = new Uri(url); auth = "PVEAPIToken=" + token; pin = Clean(fingerprint);
    if (root.Scheme != "https" && !root.IsLoopback) throw new Exception(M("L'indirizzo di Proxmox deve essere https.", "The Proxmox address must be https."));
    ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
  }
  static string Clean(string s) { return (s ?? "").Replace(":", "").Trim().ToUpperInvariant(); }
  static string Hash(X509Certificate c) {
    using (var h = SHA256.Create()) return BitConverter.ToString(h.ComputeHash(c.GetRawCertData())).Replace("-", ":");
  }
  // Impronta del certificato, letta senza inviare il token
  public static string Fingerprint(string host, int port) {
    using (var t = new TcpClient()) {
      if (!t.ConnectAsync(host, port).Wait(6000)) throw new Exception(M("Nessuna risposta da " + host + ":" + port, "No answer from " + host + ":" + port));
      using (var s = new SslStream(t.GetStream(), false, (a, b, c, d) => true)) {
        s.AuthenticateAsClient(host, null, System.Security.Authentication.SslProtocols.Tls12, false);
        return Hash(s.RemoteCertificate);
      }
    }
  }
  // Con il token solo GET. Il certificato si controlla prima che il token parta.
  public string Get(string path) {
    var r = (HttpWebRequest)WebRequest.Create(new Uri(root, "/api2/json" + path));
    r.Method = "GET"; r.Timeout = 6000; r.ReadWriteTimeout = 6000; r.AllowAutoRedirect = false; r.Proxy = null;
    r.Headers["Authorization"] = auth;
    r.ServerCertificateValidationCallback = (s, c, ch, e) => pin.Length > 0 ? Clean(Hash(c)) == pin : e == SslPolicyErrors.None;
    try {
      using (var a = (HttpWebResponse)r.GetResponse())
      using (var d = new StreamReader(a.GetResponseStream(), Encoding.UTF8)) {
        if (a.StatusCode != HttpStatusCode.OK) throw new Exception(M("Risposta inattesa da Proxmox: " + (int)a.StatusCode, "Unexpected answer from Proxmox: " + (int)a.StatusCode));
        return d.ReadToEnd();
      }
    } catch (WebException e) {
      var h = e.Response as HttpWebResponse;
      if (h != null) {
        int n = (int)h.StatusCode; h.Close();
        if (n == 401) throw new Exception(M("Proxmox ha rifiutato il token (401). Controlla ID e segreto.", "Proxmox rejected the token (401). Check its ID and secret."));
        if (n == 403) throw new Exception(M("Al token manca un permesso di lettura (403).", "The token is missing a read permission (403)."));
        throw new Exception(M("Proxmox ha risposto con errore " + n + ".", "Proxmox answered with error " + n + "."));
      }
      if (e.Status == WebExceptionStatus.TrustFailure) throw new Exception(M("Il certificato di Proxmox è cambiato: token non inviato. Se lo hai rinnovato tu, riconfigura.", "The Proxmox certificate has changed: token not sent. If you renewed it yourself, reconfigure."));
      throw new Exception(M("Proxmox non è raggiungibile.", "Proxmox is unreachable."));
    }
  }

  // POST per l'accesso di root e per i comandi: restituisce stato, motivo e corpo.
  public string[] Post(string path, string form, string ticket, string csrf) {
    var r = (HttpWebRequest)WebRequest.Create(new Uri(root, "/api2/json" + path));
    r.Method = "POST"; r.Timeout = 20000; r.ReadWriteTimeout = 20000; r.AllowAutoRedirect = false; r.Proxy = null;
    r.ContentType = "application/x-www-form-urlencoded"; r.ServicePoint.Expect100Continue = false;
    if (!String.IsNullOrEmpty(ticket)) {
      r.Headers["Cookie"] = "PVEAuthCookie=" + Uri.EscapeDataString(ticket);
      r.Headers["CSRFPreventionToken"] = csrf;
    }
    r.ServerCertificateValidationCallback = (s, c, ch, e) => pin.Length > 0 ? Clean(Hash(c)) == pin : e == SslPolicyErrors.None;
    try {
      var b = Encoding.UTF8.GetBytes(form ?? ""); r.ContentLength = b.Length;
      using (var u = r.GetRequestStream()) u.Write(b, 0, b.Length);
      using (var a = (HttpWebResponse)r.GetResponse())
      using (var d = new StreamReader(a.GetResponseStream(), Encoding.UTF8))
        return new[] { ((int)a.StatusCode).ToString(), a.StatusDescription, d.ReadToEnd() };
    } catch (WebException e) {
      var h = e.Response as HttpWebResponse;
      if (h != null) { var esito = new[] { ((int)h.StatusCode).ToString(), h.StatusDescription, "" }; h.Close(); return esito; }
      if (e.Status == WebExceptionStatus.TrustFailure) throw new Exception(M("Il certificato di Proxmox è cambiato: non invio credenziali.", "The Proxmox certificate has changed: no credentials sent."));
      throw new Exception(M("Proxmox non è raggiungibile.", "Proxmox is unreachable."));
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
  foreach ($e in (L 'Indirizzo di Proxmox (es. 192.168.1.10)' 'Proxmox address (e.g. 192.168.1.10)'), (L 'ID del token (es. condominio@pve!dashboard)' 'Token ID (e.g. condominio@pve!dashboard)'), (L 'Segreto del token' 'Token secret')) {
    $f.Controls.Add((New-Object Windows.Forms.Label -Property @{ Text = $e; Location = "16,$y"; Size = '408,20' }))
    $t = New-Object Windows.Forms.TextBox -Property @{ Location = "16,$($y + 22)"; Size = '408,26' }
    $f.Controls.Add($t); $campi += $t; $y += 62
  }
  $campi[2].UseSystemPasswordChar = $true
  $ok = New-Object Windows.Forms.Button -Property @{ Text = (L 'Collega' 'Connect'); Location = '324,206'; Size = '100,32'; DialogResult = 'OK' }
  $f.Controls.Add($ok); $f.AcceptButton = $ok
  while ($true) {
    if ($f.ShowDialog() -ne 'OK') { return $null }
    $ind = $campi[0].Text.Trim() -replace '^https?://', '' -replace '/.*$', ''
    $id = $campi[1].Text.Trim(); $seg = $campi[2].Text.Trim()
    if ($ind -notmatch '^([\w.-]+)(?::(\d+))?$') { Show-Avviso (L 'Indirizzo non valido.' 'Invalid address.'); continue }
    $nome = $Matches[1]; $pt = 8006; if ($Matches[2]) { $pt = [int]$Matches[2] }
    if ($id -notmatch '^[^@\s]+@[^!\s]+![\w.-]+$') { Show-Avviso (L "L'ID del token ha la forma utente@pve!nome." "The token ID looks like user@pve!name."); continue }
    if ($seg -notmatch '^[0-9a-fA-F-]{36}$') { Show-Avviso (L 'Il segreto è un codice di 36 caratteri.' 'The secret is a 36-character code.'); continue }
    try { $imp = [PveClient]::Fingerprint($nome, $pt) } catch { Show-Avviso (L "Non riesco a contattare ${nome}:$pt.`n$(Testo $_.Exception.GetBaseException().Message)" "Cannot reach ${nome}:$pt.`n$(Testo $_.Exception.GetBaseException().Message)"); continue }
    $r = [Windows.Forms.MessageBox]::Show((L "Impronta del certificato di ${nome}:`n`n$imp`n`nÈ uguale a quella in Proxmox, sotto Nodo > Sistema > Certificati (pveproxy-ssl.pem oppure pve-ssl.pem)?" "Certificate fingerprint of ${nome}:`n`n$imp`n`nDoes it match the one in Proxmox, under Node > System > Certificates (pveproxy-ssl.pem or pve-ssl.pem)?"), 'Condominio Koi', 'YesNo', 'Question')
    if ($r -ne 'Yes') { continue }
    $c = [ordered]@{ url = "https://${nome}:$pt"; impronta = $imp; nodo = ''; lingua = $script:lingua
      # Cifrato da Windows: lo può aprire solo questo utente su questo PC
      token = (ConvertTo-SecureString "$id=$seg" -AsPlainText -Force | ConvertFrom-SecureString) }
    if ($vecchio) {
      foreach ($k in 'ascolto', 'nomi', 'fidati_proxy', 'accesso', 'porta', 'nodo', 'comandi', 'comandi_http', 'bloccati') {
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
  if (-not (Test-Path -LiteralPath $Config)) { (L 'Configurazione annullata.' 'Setup cancelled.'); exit 1 }
  (L 'Configurazione salvata.' 'Configuration saved.')
  exit 0
}

if ($Comandi) {
  if (-not (Test-Path -LiteralPath $Config)) { (L 'Configurazione non trovata: avvia prima la dashboard.' 'Configuration not found: start the dashboard first.'); exit 1 }
  $cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
  (L 'Levette di accensione, spegnimento e riavvio nella finestra di ogni macchina.' 'Power on, shutdown and restart levers in each machine''s window.')
  (L 'Ogni azione chiede la password di root di Proxmox; funzionano solo via HTTPS o da questo computer.' 'Every action asks for the Proxmox root password; they only work over HTTPS or from this computer.')
  $attivi = (Read-Host (L 'Le abilito? [s/N]' 'Enable them? [y/N]')) -match '^(s|si|y|yes)$'
  $cfg | Add-Member -NotePropertyName comandi -NotePropertyValue ([bool]$attivi) -Force
  if ($attivi) {
    try {
      $chiaro = (New-Object Net.NetworkCredential '', (ConvertTo-SecureString $cfg.token)).Password
      $pve = New-Object PveClient $cfg.url, $chiaro, $cfg.impronta
      (($pve.Get('/cluster/resources') | ConvertFrom-Json).data) | Where-Object { $_.type -in 'lxc', 'qemu' -and $_.template -ne 1 } | Sort-Object vmid | ForEach-Object { '{0,6}  {1}' -f $_.vmid, $_.name }
    } catch { (L "Non riesco a leggere l'elenco delle macchine." "Cannot read the list of machines.") }
    (L 'Si possono bloccare anche da Proxmox, con il tag koi-bloccato.' 'You can also lock them from Proxmox, with the koi-bloccato tag.')
    $attuali = @(); if ($cfg.PSObject.Properties['bloccati']) { $attuali = @($cfg.bloccati) }
    do {
      $r = (Read-Host (L "Numeri da bloccare, separati da virgola (- per nessuno) [$($attuali -join ', ')]" "Numbers to lock, comma separated (- for none) [$($attuali -join ', ')]")).Trim()
    } until ($r -match '^[0-9,; ]*$' -or $r -eq '-')
    if ($r) {
      $nuovi = @([regex]::Matches($r, '\d+') | ForEach-Object { [int]$_.Value } | Sort-Object -Unique)
      $cfg | Add-Member -NotePropertyName bloccati -NotePropertyValue $nuovi -Force
    }
  }
  $cfg | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Config -Encoding UTF8
  (L 'Salvato. Riavvia la dashboard per applicare.' 'Saved. Restart the dashboard to apply.')
  exit 0
}

$azione = $ImpostaPassword -or $DisattivaPassword -or $TokenApi -or $RevocaToken -or $Totp -or $TotpOff
if ($azione) {
  if (-not (Test-Path -LiteralPath $Config)) { (L 'Configurazione non trovata: avvia prima la dashboard.' 'Configuration not found: start the dashboard first.'); exit 1 }
  $cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $cfg.PSObject.Properties['accesso']) { $cfg | Add-Member -NotePropertyName accesso -NotePropertyValue ([pscustomobject]@{}) }
  $acc = $cfg.accesso
  if ($ImpostaPassword) {
    $p1 = (New-Object Net.NetworkCredential '', (Read-Host (L 'Nuova password' 'New password') -AsSecureString)).Password
    if ($p1.Length -lt 8) { (L 'La password deve avere almeno 8 caratteri.' 'The password must be at least 8 characters.'); exit 1 }
    $p2 = (New-Object Net.NetworkCredential '', (Read-Host (L 'Ripeti la password' 'Repeat the password') -AsSecureString)).Password
    if ($p1 -ne $p2) { (L 'Le password non coincidono.' 'The passwords do not match.'); exit 1 }
    $hash = [Sicurezza]::HashPassword($p1)
    if ($acc.PSObject.Properties['password']) { $acc.password = $hash } else { $acc | Add-Member -NotePropertyName password -NotePropertyValue $hash }
    (L 'Password impostata.' 'Password set.')
  }
  if ($DisattivaPassword) {
    if ($acc.PSObject.Properties['password']) { $acc.PSObject.Properties.Remove('password') }
    (L 'Password disattivata.' 'Password removed.')
  }
  if ($Totp) {
    $segreto = [Sicurezza]::NuovoSegretoTotp()
    if ($acc.PSObject.Properties['totp']) { $acc.totp = $segreto } else { $acc | Add-Member -NotePropertyName totp -NotePropertyValue $segreto }
    (L 'TOTP attivato.' 'TOTP turned on.')
    (L "Segreto: $segreto" "Secret: $segreto")
    "URI: otpauth://totp/Condominio%20Koi?secret=$segreto&issuer=Condominio%20Koi"
  }
  if ($TotpOff) {
    if ($acc.PSObject.Properties['totp']) { $acc.PSObject.Properties.Remove('totp') }
    (L 'TOTP disattivato.' 'TOTP turned off.')
  }
  if ($TokenApi) {
    $token = [Sicurezza]::TokenCasuale()
    $elenco = @()
    if ($acc.PSObject.Properties['token'] -and $acc.token) { $elenco = @($acc.token | Where-Object { $_.nome -ne $TokenApi }) }
    $elenco += [pscustomobject]@{ nome = $TokenApi; hash = [Sicurezza]::Sha256Hex($token) }
    if ($acc.PSObject.Properties['token']) { $acc.token = $elenco } else { $acc | Add-Member -NotePropertyName token -NotePropertyValue $elenco }
    (L "Token API '$TokenApi' creato. Copialo ora, non verrà mostrato di nuovo:" "API token '$TokenApi' created. Copy it now, it will not be shown again:")
    $token
  }
  if ($RevocaToken) {
    $prima = @()
    if ($acc.PSObject.Properties['token'] -and $acc.token) { $prima = @($acc.token) }
    $elenco = @($prima | Where-Object { $_.nome -ne $RevocaToken })
    if ($elenco.Count -eq $prima.Count) { (L "Token '$RevocaToken' non trovato." "Token '$RevocaToken' not found."); exit 1 }
    $acc.token = $elenco
    (L "Token API '$RevocaToken' revocato." "API token '$RevocaToken' revoked.")
  }
  $cfg | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Config -Encoding UTF8
  exit 0
}

if ($Riconfigura -or -not (Test-Path -LiteralPath $Config)) { Read-Configurazione }
if (-not (Test-Path -LiteralPath $Config)) { (L 'Nessuna configurazione: chiudo.' 'No configuration: exiting.'); exit 1 }
$cfg = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$chiaro = (New-Object Net.NetworkCredential '', (ConvertTo-SecureString $cfg.token)).Password
$pve = New-Object PveClient $cfg.url, $chiaro, $cfg.impronta
$chiaro = $null

$script:permessiOk = $false
$script:ultimo = $null; $script:ultimoT = [datetime]::MinValue
$rete = @{}; $medie = @{}; $avvio = @{}; $accesi = @{}; $fermati = @{}
$script:nodoLocale = ''; $registri = @{}; $script:nomiNodi = @(); $script:scelta = @{}

function Get-Pve([string]$percorso) { ($pve.Get($percorso) | ConvertFrom-Json).data }

function Test-Permessi {
  # Il token deve poter solo leggere: tutti i privilegi di PVEAuditor finiscono in .Audit
  $p = Get-Pve '/access/permissions'
  $nomi = @($p.PSObject.Properties | ForEach-Object { $_.Value.PSObject.Properties.Name } | Sort-Object -Unique)
  if (-not $nomi.Count) { throw (M "Il token non ha permessi. In Proxmox assegna il ruolo PVEAuditor sul percorso / al token e al suo utente." "The token has no permissions. In Proxmox give the PVEAuditor role on path / to the token and to its user.") }
  $troppi = @($nomi | Where-Object { $_ -notlike '*.Audit' })
  if ($troppi.Count) { throw (M "Il token può fare più che leggere ($($troppi[0..2] -join ', ')). Usane uno con il solo ruolo PVEAuditor." "The token can do more than read ($($troppi[0..2] -join ', ')). Use one with only the PVEAuditor role.") }
  $script:permessiOk = $true
}

function Get-Velocita([string]$k, [double]$giu, [double]$su, [datetime]$ora) {
  # Dopo oltre un minuto senza letture (per esempio guardando un altro nodo) si riparte
  # Proxmox aggiorna i contatori circa ogni 10 secondi: si calcola solo quando cambiano
  $v = $rete[$k]
  if (-not $v -or $giu -lt $v.giu -or $su -lt $v.su -or ($ora - $v.visto).TotalSeconds -gt 60) { $rete[$k] = @{ giu = $giu; su = $su; t = $ora; visto = $ora; dl = 0.0; ul = 0.0 }; return $rete[$k] }
  $v.visto = $ora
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
  $r = $registri[$nodo]
  if (-not $r -or ($ora - $r.t).TotalSeconds -gt 20) {
    try { $r = @{ voci = @(Get-Pve "/nodes/$nodo/tasks?source=all&limit=500" | Sort-Object starttime -Descending); t = $ora } } catch { $r = @{ voci = $null; t = $ora } }
    $registri[$nodo] = $r
  }
  if ($null -eq $r.voci) { return 'ignoto' }
  foreach ($t in $r.voci) {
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

function Get-StatoOspite($o, [string]$k, [string]$nodo, $pausa, [datetime]$ora) {
  # on, paused, off (spento), down (era acceso e si è fermato da solo), unk
  if ($o.status -eq 'running') { $accesi[$k] = $true; $fermati.Remove($k); if ($pausa[$k]) { return 'paused' } else { return 'on' } }
  if ($o.status -ne 'stopped') { return 'unk' }
  if ($accesi[$k]) { $accesi.Remove($k); $fermati[$k] = 'attesa'; $registri.Remove($nodo) }
  if ($fermati[$k] -and (Test-Caduta $k $nodo $ora)) { return 'down' }
  'off'
}

function Read-Proxmox([string]$richiesto) {
  if (-not $script:permessiOk) { Test-Permessi }
  $ora = Get-Date
  $tutto = @(Get-Pve '/cluster/resources')
  $nodi = @($tutto | Where-Object { $_.type -eq 'node' })
  # nodo scritto in configurazione: si vede solo quello
  $script:nomiNodi = @(); if (-not $cfg.nodo) { $script:nomiNodi = @($nodi | ForEach-Object { [string]$_.node } | Sort-Object) }
  $nodo = if ($richiesto -and $script:nomiNodi -ccontains $richiesto) { $richiesto } else { Get-Nodo $nodi }
  if (-not $nodo) { throw (M 'Il token non vede nessun nodo acceso.' 'The token sees no node that is powered on.') }
  $tutti = @($tutto | Where-Object { $_.type -in 'lxc', 'qemu' -and $_.template -ne 1 } | Sort-Object vmid)
  $ospiti = @($tutti | Where-Object { $_.node -eq $nodo })
  # le cadute si seguono anche sui nodi che nessuno sta guardando
  $cadute = @{}
  foreach ($o in $tutti) {
    if ($o.node -ne $nodo -and $script:nomiNodi -ccontains $o.node) {
      if ((Get-StatoOspite $o ([string]$o.vmid) $o.node @{} $ora) -eq 'down') { $cadute[$o.node] = 1 + $cadute[$o.node] }
    }
  }
  $script:scelta = [ordered]@{ node = [string]$nodo }
  if ($script:nomiNodi.Count -gt 1) {
    $script:scelta.nodes = @($nodi | Sort-Object node | ForEach-Object { [ordered]@{ name = [string]$_.node; online = ($_.status -eq 'online'); down = [int]$cadute[$_.node] } })
  }
  try { $st = Get-Pve "/nodes/$nodo/status" } catch {
    if (@($nodi | Where-Object { $_.node -eq $nodo -and $_.status -ne 'online' }).Count) { throw (M "Il nodo $nodo è spento o non raggiungibile." "Node $nodo is off or unreachable.") }
    throw
  }
  $pausa = @{}
  if (@($ospiti | Where-Object { $_.type -eq 'qemu' -and $_.status -eq 'running' }).Count) {
    try { foreach ($q in @(Get-Pve "/nodes/$nodo/qemu?full=1")) { if ($q.qmpstatus -in 'paused', 'suspended') { $pausa[[string]$q.vmid] = $true } } } catch {}
  }
  $elenco = foreach ($o in $ospiti) {
    $k = [string]$o.vmid
    $auto = $false
    $stato = Get-StatoOspite $o $k $nodo $pausa $ora
    if ($stato -in 'off', 'down') {
      $a = $avvio[$k]
      if (-not $a -or ($ora - $a.t).TotalSeconds -gt 300) {
        # Della configurazione si tiene solo "avvio automatico"
        try { $a = @{ si = ((Get-Pve "/nodes/$nodo/$($o.type)/$k/config").onboot -eq 1); t = $ora }; $avvio[$k] = $a } catch {}
      }
      $auto = [bool]($a -and $a.si)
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
    $disco = 0.0; if ($o.type -eq 'lxc') { $disco = [math]::Round($o.disk / 1GB, 2) } # per le VM Proxmox non conosce lo spazio occupato
    [ordered]@{ id = [int]$o.vmid; name = [string]$o.name; type = $tipo; state = $stato; auto = $auto; cores = [double]$o.maxcpu; gb = [math]::Round($o.maxmem / 1GB, 2)
      cpu = [math]::Round($cpu, 1); ram = [math]::Round($ram, 1); dl = [math]::Round($dl, 3); ul = [math]::Round($ul, 3)
      disk = $disco; diskMax = [math]::Round($o.maxdisk / 1GB, 2); up = [int64]$o.uptime; lock = (Get-Blocco $o) }
  }
  $dischi = @($tutto | Where-Object { $_.type -eq 'storage' -and $_.node -eq $nodo -and $_.maxdisk -gt 0 } | Sort-Object { $_.disk / $_.maxdisk } -Descending)
  $disco = 0; $nomeDisco = ''
  if ($dischi.Count) { $disco = [math]::Round(100 * $dischi[0].disk / $dischi[0].maxdisk, 1); $nomeDisco = [string]$dischi[0].storage }
  if ($script:scelta.nodes) {
    foreach ($n in $script:scelta.nodes) { if ($n.name -ceq $nodo) { $n.down = @($elenco | Where-Object { $_.state -eq 'down' }).Count } }
  }
  $uscita = [ordered]@{ ok = $true; time = $ora.ToString('HH:mm:ss')
    host = [ordered]@{ node = [string]$nodo; nodes = $nodi.Count; uptime = [int64]$st.uptime; cores = [int]$st.cpuinfo.cpus; cpu = [math]::Round(100 * $st.cpu, 1)
      ram = [math]::Round(100 * $st.memory.used / $st.memory.total, 1); disk = $disco; diskName = $nomeDisco }
    guests = @($elenco) }
  foreach ($c in $script:scelta.Keys) { $uscita[$c] = $script:scelta[$c] }
  $uscita
}

function Get-Blocco($o) {
  # Perché le levette sono bloccate: tag, dashboard, config; stringa vuota se libere
  if (([string]$o.tags).ToLowerInvariant() -split '[;, ]+' -contains 'koi-bloccato') { return 'tag' }
  if ($cfg.proprio -and [int]$o.vmid -eq [int]$cfg.proprio) { return 'dashboard' }
  if (@($cfg.bloccati | Where-Object { [string]$_ -match '^\d+$' } | ForEach-Object { [int]$_ }) -contains [int]$o.vmid) { return 'config' }
  ''
}

function Send-Pve([string]$percorso, $campi, [string]$ticket = '', [string]$csrf = '') {
  $form = ''
  if ($campi) { $form = @($campi.Keys | ForEach-Object { [Uri]::EscapeDataString($_) + '=' + [Uri]::EscapeDataString([string]$campi[$_]) }) -join '&' }
  $r = $pve.Post($percorso, $form, $ticket, $csrf)
  $dati = $null; if ($r[2]) { try { $dati = ($r[2] | ConvertFrom-Json).data } catch {} }
  @{ stato = [int]$r[0]; motivo = [string]$r[1]; dati = $dati }
}

# Comandi: la password di root serve solo a ottenere un ticket, usato subito e mai salvato
$script:comandiErrati = @{}
function New-Esito([int]$stato, [string]$errore, [bool]$totp = $false) {
  $r = [ordered]@{ ok = ($stato -eq 200) }
  if ($errore) { $r.errore = $errore }
  if ($totp) { $r.totp = $true }
  @{ stato = $stato; risposta = $r }
}

function Add-ComandoFallito([string]$ip) {
  $v = $script:comandiErrati[$ip]
  if (-not $v) { $v = @{ n = 0; fine = 0.0 } }
  $v.n = [int]$v.n + 1
  if ($v.n -ge $script:tentativiMax) { $v.n = 0; $v.fine = (Get-OraMonotona) + $script:bloccoSec }
  $script:comandiErrati[$ip] = $v
}

function Invoke-Azione([string]$ip, [int64]$vmid, [string]$azione, [string]$password, [string]$codice) {
  # la macchina si cerca con il token: nodo, tipo e blocchi non li decide il browser
  $o = @(Get-Pve '/cluster/resources' | Where-Object { $_.type -in 'lxc', 'qemu' -and $_.vmid -eq $vmid -and $_.template -ne 1 })[0]
  if (-not $o -or ($cfg.nodo -and $o.node -ne $cfg.nodo)) { return New-Esito 404 (M 'Macchina non trovata.' 'Machine not found.') }
  if (Get-Blocco $o) { return New-Esito 403 (M 'Questa macchina ha le levette bloccate.' 'The levers of this machine are locked.') }
  $serve = 'running'; if ($azione -eq 'start') { $serve = 'stopped' }
  if ($o.status -ne $serve) { return New-Esito 409 (M 'La macchina non è nello stato giusto per questo comando.' 'The machine is not in the right state for this command.') }
  $r = Send-Pve '/access/ticket' @{ username = 'root@pam'; password = $password }
  if ($r.stato -eq 200 -and $r.dati.NeedTFA) {
    if ($codice -notmatch '^[0-9]{6}$') { return New-Esito 401 (M 'Root usa la verifica in due passaggi: scrivi il codice a 6 cifre.' 'Root uses two-factor authentication: enter the 6-digit code.') $true }
    $r = Send-Pve '/access/ticket' @{ username = 'root@pam'; password = "totp:$codice"; 'tfa-challenge' = [string]$r.dati.ticket }
  }
  if ($r.stato -eq 401) { Add-ComandoFallito $ip; return New-Esito 401 (M 'Password di root o codice non validi.' 'Wrong root password or code.') }
  if ($r.stato -ne 200 -or -not $r.dati.ticket -or $r.dati.NeedTFA) { return New-Esito 502 (M "Proxmox non ha concesso l'accesso (errore $($r.stato))." "Proxmox did not grant access (error $($r.stato)).") }
  $script:comandiErrati.Remove($ip)
  $c = Send-Pve "/nodes/$($o.node)/$($o.type)/$vmid/status/$azione" $null ([string]$r.dati.ticket) ([string]$r.dati.CSRFPreventionToken)
  if ($c.stato -ne 200) { return New-Esito 502 (M "Proxmox ha rifiutato il comando: $($c.motivo)" "Proxmox rejected the command: $($c.motivo)") }
  New-Esito 200 ''
}

function Invoke-Comando([string]$ip, $vmid, [string]$azione, [string]$password, [string]$codice) {
  if ($cfg.comandi -ne $true) { return New-Esito 403 (M 'I comandi sono disattivati in configurazione.' 'Controls are disabled in the configuration.') }
  if ($azione -cnotin 'start', 'shutdown', 'reboot' -or -not ($vmid -is [int] -or $vmid -is [long]) -or -not $password) { return New-Esito 400 (M 'Richiesta non valida.' 'Invalid request.') }
  $v = $script:comandiErrati[$ip]
  if ($v -and [double]$v.fine -gt (Get-OraMonotona)) { return New-Esito 429 (M 'Troppi tentativi. Riprova più tardi.' 'Too many attempts. Try again later.') }
  try { $e = Invoke-Azione $ip $vmid $azione $password $codice.Trim() } catch { $e = New-Esito 502 $_.Exception.GetBaseException().Message }
  $come = L 'inviato' 'sent'; if (-not $e.risposta.ok) { $come = Testo $e.risposta.errore }
  [Console]::WriteLine((L "comando: $azione di $vmid da ${ip}: $come" "command: $azione of $vmid from ${ip}: $come"))
  $e
}

$letture = @{}
function Read-Cache([string]$nodo) {
  $l = $letture[$nodo]
  if (-not $l -or ((Get-Date) - $l.t).TotalSeconds -ge 4) {
    $script:scelta = @{}
    try { $d = Read-Proxmox $nodo } catch {
      $d = [ordered]@{ ok = $false; error = $_.Exception.GetBaseException().Message }
      foreach ($c in $script:scelta.Keys) { $d[$c] = $script:scelta[$c] }
    }
    $json = @{}; $errore = [string]$d.error
    foreach ($li in 'it', 'en') {
      if ($errore) { $d.error = Testo $errore $li }
      $json[$li] = ($d | ConvertTo-Json -Depth 5 -Compress)
    }
    $l = @{ t = Get-Date; dati = $json }; $letture[$nodo] = $l
  }
  $l.dati
}

function Get-Stato([string]$nodo, [string]$lingua = 'it') {
  # Una lettura ogni 4 secondi per nodo; un nome inventato non crea nuove letture
  if ($nodo -and -not $script:nomiNodi.Count) { $null = Read-Cache '' }
  if ($script:nomiNodi -cnotcontains $nodo) { $nodo = '' }
  (Read-Cache $nodo)[$lingua]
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

function Test-Https($richiesta) {
  $script:fidatiProxy -and ([string]$richiesta.Headers['X-Forwarded-Proto']).ToLowerInvariant() -eq 'https'
}

function Test-CanaleSicuro($richiesta) {
  # La password di root viaggia solo su HTTPS o dal computer stesso
  if ((Test-Https $richiesta) -or $cfg.comandi_http -eq $true) { return $true }
  foreach ($h in 'X-Forwarded-For', 'X-Forwarded-Proto', 'Forwarded') { if ($richiesta.Headers[$h]) { return $false } }
  [Net.IPAddress]::IsLoopback($richiesta.RemoteEndPoint.Address)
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

function Get-LinguaRichiesta($richiesta) {
  # chi usa l'API senza intestazione riceve l'italiano, come prima
  if ([string]$richiesta.Headers['X-Lingua'] -ceq 'en') { 'en' } else { 'it' }
}

function Send-Json($x, [int]$codice, $oggetto, [string]$cookie = '') {
  if ($oggetto.errore) { $oggetto.errore = Testo $oggetto.errore (Get-LinguaRichiesta $x.Request) }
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
  (L "Impossibile ascoltare su $ascolto`:$Porta. La porta può essere occupata oppure (per l'ascolto sulla rete) serve avviare come amministratore o registrare l'indirizzo con netsh http add urlacl." "Cannot listen on $ascolto`:$Porta. The port may be in use, or (to listen on the network) you need to run as administrator or register the address with netsh http add urlacl.")
  exit 1
}
"Condominio Koi: $urlLocale"
(L 'Lascia aperta questa finestra. Per fermare: Ctrl+C.' 'Keep this window open. To stop: Ctrl+C.')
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
          $nodoChiesto = [string]$x.Request.QueryString['nodo']
          if ($cfg.comandi -eq $true) {
            $come = 'serve-https'; if (Test-CanaleSicuro $x.Request) { $come = 'attivi' }
            $x.Response.Headers['X-Condominio-Comandi'] = $come
          }
          if (-not $script:authAttiva) {
            Send-Risposta $x 200 'application/json; charset=utf-8' (Get-Stato $nodoChiesto (Get-LinguaRichiesta $x.Request))
          } else {
            $x.Response.Headers['X-Condominio-Accesso'] = '1'
            $token = Get-CookieSessione $x.Request
            $autor = [string]$x.Request.Headers['Authorization']
            $valido = $false
            if ($token -and (Test-Sessione $token)) { $valido = $true }
            elseif ($autor -match '(?i)^bearer\s+(.+)$') { if (Test-TokenApi $Matches[1].Trim()) { $valido = $true } }
            if ($valido) {
              Send-Risposta $x 200 'application/json; charset=utf-8' (Get-Stato $nodoChiesto (Get-LinguaRichiesta $x.Request))
            } else {
              Send-Json $x 401 @{ ok = $false; accesso = $true; totp = [bool]$script:totpSegreto }
            }
          }
        } else { Send-Risposta $x 404 'text/plain; charset=utf-8' '' }
      } elseif ($metodo -eq 'POST') {
        $noto = $percorso -ceq '/api/comando' -or ($script:authAttiva -and $percorso -cin '/api/login', '/api/logout')
        if (-not $noto) {
          Send-Risposta $x 404 'text/plain; charset=utf-8' ''
        } elseif ([string]$x.Request.Headers['X-Richiesta'] -ne 'koi') {
          Send-Json $x 403 @{ ok = $false; errore = (M 'Richiesta non valida.' 'Invalid request.') }
        } elseif ($percorso -eq '/api/logout') {
          $preso = Get-CookieSessione $x.Request
          if ($preso) { $script:sessioni.Remove($preso) }
          Send-Json $x 200 @{ ok = $true } (Nuovo-Cookie '' 0 $x.Request)
        } elseif ($percorso -eq '/api/comando' -and $script:authAttiva -and -not (Test-Sessione (Get-CookieSessione $x.Request))) {
          # il token API dà solo lettura: per comandare serve la sessione della pagina
          Send-Json $x 401 @{ ok = $false; accesso = $true; errore = (M 'Accedi di nuovo alla dashboard.' 'Log in to the dashboard again.') }
        } elseif ($percorso -eq '/api/comando' -and -not (Test-CanaleSicuro $x.Request)) {
          Send-Json $x 403 @{ ok = $false; errore = (M 'La password di root viaggia solo su HTTPS o dal computer stesso.' 'The root password only travels over HTTPS or from the computer itself.') }
        } elseif ($x.Request.ContentLength64 -lt 0 -or $x.Request.ContentLength64 -gt 4096) {
          Send-Json $x 413 @{ ok = $false; errore = (M 'Richiesta troppo grande.' 'Request too large.') }
        } else {
          $dati = $null
          try {
            $lettore = New-Object IO.StreamReader($x.Request.InputStream, [Text.Encoding]::UTF8)
            $testo = $lettore.ReadToEnd(); $lettore.Close()
            $dati = $testo | ConvertFrom-Json
          } catch { $dati = $null }
          if ($null -eq $dati) {
            Send-Json $x 400 @{ ok = $false; errore = (M 'Richiesta non valida.' 'Invalid request.') }
          } elseif ($percorso -eq '/api/comando') {
            $e = Invoke-Comando (Get-IpClient $x.Request) $dati.id ([string]$dati.azione) ([string]$dati.password) ([string]$dati.codice)
            if ($e.risposta.ok) { $letture.Clear() }
            Send-Json $x $e.stato $e.risposta
          } else {
            $r = Test-Credenziali (Get-IpClient $x.Request) ([string]$dati.password) ([string]$dati.codice)
            if ($r.esito -eq 'ok') {
              Send-Json $x 200 @{ ok = $true } (Nuovo-Cookie $r.token ([int]$script:sessioneSec) $x.Request)
            } elseif ($r.esito -eq 'bloccato') {
              $x.Response.Headers['Retry-After'] = [string]([int]$script:bloccoSec)
              Send-Json $x 429 @{ ok = $false; bloccato = $true; errore = (M 'Troppi tentativi. Riprova più tardi.' 'Too many attempts. Try again later.') }
            } else {
              Send-Json $x 401 @{ ok = $false; errore = (M 'Password o codice non validi.' 'Wrong password or code.'); totp = [bool]$script:totpSegreto }
            }
          }
        }
      } else {
        Send-Risposta $x 405 'text/plain; charset=utf-8' ''
      }
    } catch {} finally { try { $x.Response.Close() } catch {} }
  }
} finally { $http.Close() }
