# Copyright 2026 truetype74
# SPDX-License-Identifier: Apache-2.0
# Condominio Koi - installazione per Windows (PowerShell 5.1, nessun Python richiesto).
# Uso: powershell -NoProfile -ExecutionPolicy Bypass -File installa-windows.ps1
param(
  [string]$Destinazione = (Join-Path $env:LOCALAPPDATA 'Programs\CondominioKoi'),
  [switch]$NoAvvio,
  [switch]$Disinstalla
)
$ErrorActionPreference = 'Stop'
$Config = Join-Path $env:APPDATA 'CondominioKoi\config.json'
$Origine = $PSScriptRoot
$Porta = 8787

$Lingua = [string]$env:KOI_LANG
if ($Lingua -cnotin 'it', 'en') { $Lingua = 'en'; if ((Get-UICulture).TwoLetterISOLanguageName -eq 'it') { $Lingua = 'it' } }
function L([string]$it, [string]$en) { if ($script:Lingua -eq 'en') { $en } else { $it } }

function Chiedi([string]$domanda, [string]$predefinito = '') {
  $s = if ($predefinito) { "$domanda [$predefinito]" } else { $domanda }
  $r = Read-Host $s
  if ([string]::IsNullOrWhiteSpace($r)) { return $predefinito }
  return $r.Trim()
}

function Si([string]$domanda, [bool]$predefinito = $false) {
  $pref = if ($predefinito) { L 'S' 'Y' } else { 'N' }
  $r = Chiedi $domanda $pref
  return ($r -match '^(s|si|sì|y|yes)$')
}

function Chiedi-IPv4([string]$domanda, [string]$tipo = 'privato') {
  while ($true) {
    $valore = Chiedi $domanda
    try {
      $ip = [Net.IPAddress]::Parse($valore)
      if ($ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) { throw }
      $b = $ip.GetAddressBytes()
      if ($tipo -eq 'tailscale') {
        $ok = ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127)
      } else {
        $ok = ($b[0] -eq 10) -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168)
      }
      if ($ok) { return $valore }
    } catch {}
    if ($tipo -eq 'tailscale') { Write-Host (L "Deve essere un indirizzo Tailscale IPv4 (100.64.0.0/10)." "It must be a Tailscale IPv4 address (100.64.0.0/10).") }
    else { Write-Host (L "Deve essere un indirizzo IPv4 privato (10.x, 172.16-31.x, 192.168.x)." "It must be a private IPv4 address (10.x, 172.16-31.x, 192.168.x).") }
  }
}

function Chiedi-Host([string]$domanda) {
  while ($true) {
    $nome = (Chiedi $domanda).ToLowerInvariant()
    if ($nome -match '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$' -and $nome -notmatch '\.\.') { return $nome }
    Write-Host (L "Nome non valido: usa solo lettere, cifre, punti e trattini." "Invalid name: use only letters, digits, dots and hyphens.")
  }
}

function Leggi-Config {
  if (-not (Test-Path -LiteralPath $Config)) { return $null }
  try { return (Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Salva-Config($cfg) {
  New-Item -ItemType Directory -Force (Split-Path $Config) | Out-Null
  $cfg | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Config -Encoding UTF8
}

function Imposta-Campo($cfg, [string]$nome, $valore) {
  if ($cfg.PSObject.Properties[$nome]) { $cfg.$nome = $valore }
  else { $cfg | Add-Member -NotePropertyName $nome -NotePropertyValue $valore }
}

function Esegui-Server([string[]]$argomenti) {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:Server @argomenti | Out-Host
  return $LASTEXITCODE
}

if ($Disinstalla) {
  $scorciatoia = Join-Path ([Environment]::GetFolderPath('Startup')) 'Condominio Koi.lnk'
  if (Test-Path -LiteralPath $scorciatoia) { Remove-Item -LiteralPath $scorciatoia -Force }
  if (Test-Path -LiteralPath $Destinazione) { Remove-Item -LiteralPath $Destinazione -Recurse -Force }
  Write-Host (L "Rimosso $Destinazione e l'avvio automatico." "Removed $Destinazione and the autostart entry.")
  Write-Host (L "La configurazione (con il token cifrato) e' rimasta in ${Config}: cancellala a mano se non serve piu'." "The configuration (with the encrypted token) is still in ${Config}: delete it by hand if you no longer need it.")
  exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 5) {
  Write-Host (L "Serve Windows PowerShell 5.1 o successivo." "Windows PowerShell 5.1 or later is required.")
  exit 1
}
$rilascio = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
if (-not $rilascio -or $rilascio -lt 461808) {
  Write-Host (L "Serve .NET Framework 4.7.2 o successivo (Windows 10 versione 1803 o successiva)." ".NET Framework 4.7.2 or later is required (Windows 10 version 1803 or later).")
  exit 1
}
foreach ($f in 'server.ps1', 'index.html', 'Avvia.cmd') {
  if (-not (Test-Path -LiteralPath (Join-Path $Origine $f))) {
    Write-Host (L "Manca $f nella stessa cartella di questo script." "$f is missing from the folder of this script.")
    exit 1
  }
}

if (-not $env:KOI_LANG) {
  $pref = if ($Lingua -eq 'it') { '1' } else { '2' }
  $r = Chiedi "Lingua / Language: 1) Italiano  2) English" $pref
  $Lingua = if ($r -eq '1') { 'it' } else { 'en' }
}
$env:KOI_LANG = $Lingua   # la ereditano le chiamate a server.ps1
Write-Host (L "=== Condominio Koi - installazione Windows ===" "=== Condominio Koi - Windows setup ===")
New-Item -ItemType Directory -Force -Path $Destinazione | Out-Null
foreach ($f in 'server.ps1', 'index.html', 'Avvia.cmd') {
  Copy-Item -LiteralPath (Join-Path $Origine $f) -Destination $Destinazione -Force
}
$script:Server = Join-Path $Destinazione 'server.ps1'
$cmd = Join-Path $Destinazione 'Avvia.cmd'

$cfg = Leggi-Config
if (-not $cfg) {
  Write-Host (L "Prima configurazione di Proxmox..." "First Proxmox setup...")
  $null = Esegui-Server @('-Config', $Config, '-Configura')
  $cfg = Leggi-Config
  if (-not $cfg) { Write-Host (L "Configurazione non salvata: installazione interrotta." "Configuration not saved: installation stopped."); exit 1 }
} elseif (Si (L "La configurazione di Proxmox esiste gia'. Vuoi cambiarla?" "The Proxmox configuration already exists. Do you want to change it?") $false) {
  $null = Esegui-Server @('-Config', $Config, '-Configura')
  $cfg = Leggi-Config
  if (-not $cfg) { Write-Host (L "Configurazione non salvata: installazione interrotta." "Configuration not saved: installation stopped."); exit 1 }
}

Write-Host ""
Write-Host (L "Dove vuoi aprire la dashboard?" "Where do you want to open the dashboard?")
$tailscaleInstallato = $false
if (Get-Command 'tailscale' -ErrorAction SilentlyContinue) { $tailscaleInstallato = $true }
elseif (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe')) { $tailscaleInstallato = $true }
Write-Host (L "  1) Solo questo PC (127.0.0.1)" "  1) This PC only (127.0.0.1)")
Write-Host (L "  2) Rete di casa / LAN (serve la password)" "  2) Home network / LAN (password required)")
Write-Host (L "  3) Caddy/HTTPS sulla stessa macchina (serve la password)" "  3) Caddy/HTTPS on this machine (password required)")
Write-Host (L "  4) Caddy su un altro server, collegato via ZeroTier (serve la password)" "  4) Caddy on another server, connected via ZeroTier (password required)")
Write-Host (L "  5) Caddy su un altro server, collegato via Tailscale (serve la password)" "  5) Caddy on another server, connected via Tailscale (password required)")
Write-Host ((L "  6) Tailscale Serve sulla stessa macchina" "  6) Tailscale Serve on this machine") + $(if ($tailscaleInstallato) { "" } else { L " [Tailscale non risulta installato]" " [Tailscale is not installed]" }) + (L " (serve la password)" " (password required)"))
Write-Host (L "  7) Altro / configurazione manuale (esperto: proxy, VPN o tunnel scelto da te)" "  7) Other / manual configuration (expert: your own proxy, VPN or tunnel)")
$scelta = '1'
while ($true) {
  $scelta = Chiedi (L "Scelta" "Choice") "1"
  if ($scelta -in '1', '2', '3', '4', '5', '6', '7') { break }
  Write-Host (L "Scelta non valida." "Invalid choice.")
}

if (-not $cfg.PSObject.Properties['accesso'] -or $null -eq $cfg.accesso) {
  Imposta-Campo $cfg 'accesso' ([pscustomobject]@{})
}
$accesso = $cfg.accesso
$haPassword = [bool]($accesso.PSObject.Properties['password'] -and $accesso.password)
$vuolePassword = $false
$dominioAccesso = ''
$ipZeroTier = ''
$ipTailscale = ''
$nomeTailscale = ''
$ascoltoManuale = 'locale'
$proxyManuale = $false
$nomiManuali = @()
switch ($scelta) {
  '1' {
    Imposta-Campo $cfg 'ascolto' 'locale'
    if ($cfg.PSObject.Properties['fidati_proxy']) { $cfg.PSObject.Properties.Remove('fidati_proxy') }
    Imposta-Campo $cfg 'nomi' @()
    $vuolePassword = Si (L "Vuoi una password anche in locale?" "Do you want a password for local access too?") $haPassword
  }
  '2' {
    Imposta-Campo $cfg 'ascolto' 'rete'
    if ($cfg.PSObject.Properties['fidati_proxy']) { $cfg.PSObject.Properties.Remove('fidati_proxy') }
    Imposta-Campo $cfg 'nomi' @()
    $vuolePassword = $true
  }
  '3' {
    Imposta-Campo $cfg 'ascolto' 'locale'
    Imposta-Campo $cfg 'fidati_proxy' $true
    $dominioAccesso = Chiedi-Host (L "Dominio pubblico (es. condominio.example.com)" "Public domain (e.g. condominio.example.com)")
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '4' {
    Imposta-Campo $cfg 'fidati_proxy' $true
    $ipZeroTier = Chiedi-IPv4 (L "Indirizzo ZeroTier di questo PC (es. 10.147.20.20)" "ZeroTier address of this PC (e.g. 10.147.20.20)") 'privato'
    Imposta-Campo $cfg 'ascolto' $ipZeroTier
    $dominioAccesso = Chiedi-Host (L "Dominio pubblico (es. condominio.example.com)" "Public domain (e.g. condominio.example.com)")
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '5' {
    if (-not $tailscaleInstallato) { Write-Host (L "Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione." "Warning: Tailscale is not installed; the wizard saves the configuration anyway.") }
    Imposta-Campo $cfg 'fidati_proxy' $true
    $ipTailscale = Chiedi-IPv4 (L "Indirizzo Tailscale di questo PC (es. 100.64.0.10)" "Tailscale address of this PC (e.g. 100.64.0.10)") 'tailscale'
    Imposta-Campo $cfg 'ascolto' $ipTailscale
    $dominioAccesso = Chiedi-Host (L "Dominio pubblico (es. condominio.example.com)" "Public domain (e.g. condominio.example.com)")
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '6' {
    if (-not $tailscaleInstallato) { Write-Host (L "Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione." "Warning: Tailscale is not installed; the wizard saves the configuration anyway.") }
    Imposta-Campo $cfg 'ascolto' 'locale'
    Imposta-Campo $cfg 'fidati_proxy' $true
    $nomeTailscale = Chiedi-Host (L "Nome completo Tailscale (es. condominio.tail1234.ts.net)" "Full Tailscale name (e.g. condominio.tail1234.ts.net)")
    Imposta-Campo $cfg 'nomi' @($nomeTailscale)
    $vuolePassword = $true
  }
  '7' {
    Write-Host ""
    Write-Host (L "Modalita' esperto: imposta tu proxy, VPN o tunnel davanti al backend." "Expert mode: set up your own proxy, VPN or tunnel in front of the backend.")
    Write-Host (L "  ascolto: 'locale' (127.0.0.1), 'rete' (tutte le interfacce) oppure un IP esplicito." "  ascolto: 'locale' (127.0.0.1), 'rete' (all interfaces) or an explicit IP.")
    while ($true) {
      $ascoltoManuale = (Chiedi (L "Ascolto (locale, rete oppure IP)" "Listen on (locale, rete or IP)") "locale").ToLowerInvariant()
      if ($ascoltoManuale -in 'locale', 'rete') { break }
      try {
        $ip = [Net.IPAddress]::Parse($ascoltoManuale)
        if ($ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { $ascoltoManuale = $ip.ToString(); break }
      } catch {}
      Write-Host (L "Valore non valido: locale, rete oppure un indirizzo IPv4." "Invalid value: locale, rete or an IPv4 address.")
    }
    Imposta-Campo $cfg 'ascolto' $ascoltoManuale
    if (Si (L "Davanti c'e' un proxy fidato (Caddy, reverse proxy o tunnel sulla stessa macchina o via VPN)?" "Is there a trusted proxy in front (Caddy, reverse proxy or tunnel on this machine or via VPN)?") $false) {
      Imposta-Campo $cfg 'fidati_proxy' $true
      $proxyManuale = $true
    } elseif ($cfg.PSObject.Properties['fidati_proxy']) {
      $cfg.PSObject.Properties.Remove('fidati_proxy')
    }
    $grezzi = Chiedi (L "Nomi host pubblici accettati, separati da virgola (vuoto = solo IP e nomi locali)" "Accepted public host names, comma separated (empty = IPs and local names only)") ""
    foreach ($n in ($grezzi -split ',')) {
      $n = $n.Trim().ToLowerInvariant()
      if (-not $n) { continue }
      if ($n -match '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$' -and $n -notmatch '\.\.') { $nomiManuali += $n }
      else { Write-Host (L "  ignoro nome non valido: $n" "  ignoring invalid name: $n") }
    }
    Imposta-Campo $cfg 'nomi' @($nomiManuali)
    if ($ascoltoManuale -eq 'locale') {
      $vuolePassword = Si (L "Vuoi una password anche in locale?" "Do you want a password for local access too?") $haPassword
    } else {
      $vuolePassword = $true
    }
  }
}
Imposta-Campo $cfg 'lingua' $Lingua
Salva-Config $cfg

# Caddyfile pronto per le modalita' con Caddy
if ($scelta -in '3', '4', '5') {
  $destinazioneProxy = switch ($scelta) { '3' { '127.0.0.1' } '4' { $ipZeroTier } '5' { $ipTailscale } }
  $caddyfile = Join-Path (Split-Path $Config) 'Caddyfile'
  [IO.File]::WriteAllText($caddyfile, "$dominioAccesso {`n`treverse_proxy ${destinazioneProxy}:$Porta`n}`n")
  Write-Host (L "Caddyfile pronto: $caddyfile (copialo sul server dove gira Caddy)" "Caddyfile ready: $caddyfile (copy it to the server running Caddy)")
}

if ($vuolePassword) {
  $cambia = $true
  if ($haPassword) { $cambia = Si (L "La password e' gia' impostata. Vuoi cambiarla?" "A password is already set. Do you want to change it?") $false }
  if ($cambia) {
    $codice = Esegui-Server @('-Config', $Config, '-ImpostaPassword')
    if ($codice -ne 0) { Write-Host (L "Password non impostata: installazione interrotta." "Password not set: installation stopped."); exit 1 }
    $haPassword = $true
  }
} elseif ($haPassword) {
  if (Si (L "Vuoi togliere la password attuale?" "Do you want to remove the current password?") $false) {
    $null = Esegui-Server @('-Config', $Config, '-DisattivaPassword')
    $haPassword = $false
  }
}

$cfg = Leggi-Config
$haPassword = [bool]($cfg.accesso -and $cfg.accesso.PSObject.Properties['password'] -and $cfg.accesso.password)
if ($haPassword) {
  $haTotp = [bool]($cfg.accesso.PSObject.Properties['totp'] -and $cfg.accesso.totp)
  if ($haTotp) {
    if (Si (L "TOTP e' attivo. Vuoi rigenerare il segreto?" "TOTP is on. Do you want to regenerate the secret?") $false) {
      $null = Esegui-Server @('-Config', $Config, '-Totp')
    }
  } elseif (Si (L "Attivare il codice TOTP (6 cifre)?" "Turn on the TOTP code (6 digits)?") $false) {
    $null = Esegui-Server @('-Config', $Config, '-Totp')
  }
  if (Si (L "Creare un token API in sola lettura per script?" "Create a read-only API token for scripts?") $false) {
    $nomeTok = ''
    while (-not $nomeTok) {
      $nomeTok = Chiedi (L "Nome del token API (es. homeassistant)" "API token name (e.g. homeassistant)")
      if ($nomeTok -notmatch '^[\w.-]+$') { $nomeTok = ''; Write-Host (L "Nome non valido." "Invalid name.") }
    }
    $null = Esegui-Server @('-Config', $Config, '-TokenApi', $nomeTok)
  }
}

if (Si (L "Vuoi decidere ora sulle levette di accensione e spegnimento (chiedono la password di root)?" "Do you want to set up the power levers now (they ask for the root password)?") $false) {
  $null = Esegui-Server @('-Config', $Config, '-Comandi')
}

if (-not $NoAvvio) {
  if (Si (L "Avviare Condominio Koi all'accesso di Windows?" "Start Condominio Koi when you sign in to Windows?") $true) {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) 'Condominio Koi.lnk'))
    $lnk.TargetPath = $cmd
    $lnk.WorkingDirectory = $Destinazione
    $lnk.WindowStyle = 7
    $lnk.Description = 'Condominio Koi'
    $lnk.Save()
  }
}

if ($scelta -eq '2') {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($admin) {
    try { & netsh http add urlacl "url=http://+:$Porta/" "user=$env:USERDOMAIN\$env:USERNAME" | Out-Null } catch {}
    if (-not (Get-NetFirewallRule -DisplayName 'Condominio Koi' -ErrorAction SilentlyContinue)) {
      New-NetFirewallRule -DisplayName 'Condominio Koi' -Direction Inbound -LocalPort $Porta -Protocol TCP -Action Allow -Profile Private | Out-Null
    }
    Write-Host (L "Registrato l'ascolto sulla rete e la regola del firewall (profilo privato)." "Network listening registered and firewall rule added (private profile).")
  } else {
    Write-Host ""
    Write-Host (L "Per ascoltare sulla rete di casa servono questi comandi, da PowerShell come Amministratore:" "To listen on the home network, run these commands in PowerShell as Administrator:")
    Write-Host "  netsh http add urlacl url=http://+:$Porta/ user=`"$env:USERDOMAIN\$env:USERNAME`""
    Write-Host "  New-NetFirewallRule -DisplayName 'Condominio Koi' -Direction Inbound -LocalPort $Porta -Protocol TCP -Action Allow -Profile Private"
  }
}

Write-Host ""
Write-Host (L "Fatto." "Done.")
Write-Host (L "  Cartella:       $Destinazione" "  Folder:         $Destinazione")
Write-Host (L "  Configurazione: $Config (token cifrato con DPAPI)" "  Configuration:  $Config (token encrypted with DPAPI)")
Write-Host (L "  Avvio:          doppio clic su $cmd" "  Start:          double-click $cmd")
switch ($scelta) {
  '1' { Write-Host (L "  Apri:           http://localhost:$Porta/" "  Open:           http://localhost:$Porta/") }
  '2' { Write-Host (L "  Apri:           http://<IP-di-questo-PC>:$Porta/ (dalla rete di casa)" "  Open:           http://<IP-of-this-PC>:$Porta/ (from the home network)") }
  '3' {
    Write-Host ""
    Write-Host (L "Prossimi passi (Caddy/HTTPS sulla stessa macchina):" "Next steps (Caddy/HTTPS on this machine):")
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy 127.0.0.1:$Porta"
    Write-Host "  }"
    Write-Host (L "  - Caddy deve girare su questo PC, con porte 80/443 raggiungibili e DNS del dominio verso di esso." "  - Caddy must run on this PC, with ports 80/443 reachable and the domain's DNS pointing to it.")
    Write-Host (L "  - Se Caddy gira in Docker, un container bridge non vede 127.0.0.1: usa network_mode: host." "  - If Caddy runs in Docker, a bridge container cannot see 127.0.0.1: use network_mode: host.")
    Write-Host (L "  - Non aprire $Porta ne' la 8006 di Proxmox e non inoltrare il token Proxmox." "  - Do not open $Porta or Proxmox's 8006 and do not forward the Proxmox token.")
  }
  '4' {
    Write-Host ""
    Write-Host (L "Prossimi passi (Caddy su un altro server via ZeroTier):" "Next steps (Caddy on another server via ZeroTier):")
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy ${ipZeroTier}:$Porta"
    Write-Host "  }"
    Write-Host (L "  - Installa ZeroTier su questo PC e sul server Caddy, join della stessa rete (es. casa), autorizza i nodi." "  - Install ZeroTier on this PC and on the Caddy server, join the same network, authorise the nodes.")
    Write-Host (L "  - Verifica dal server Caddy: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipZeroTier}:$Porta/api/state (deve dare 401)." "  - Check from the Caddy server: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipZeroTier}:$Porta/api/state (must return 401).")
    Write-Host (L "  - Se Caddy e' in Docker e non raggiunge l'IP ZeroTier, usa network_mode: host." "  - If Caddy is in Docker and cannot reach the ZeroTier IP, use network_mode: host.")
    Write-Host (L "  - Non aprire $Porta ne' la 8006: il traffico passa dentro ZeroTier (limitable con le flow rules)." "  - Do not open $Porta or 8006: traffic goes inside ZeroTier (you can restrict it with flow rules).")
  }
  '5' {
    Write-Host ""
    Write-Host (L "Prossimi passi (Caddy su un altro server via Tailscale):" "Next steps (Caddy on another server via Tailscale):")
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy ${ipTailscale}:$Porta"
    Write-Host "  }"
    Write-Host (L "  - Installa Tailscale su questo PC e sul server Caddy e accedi allo stesso tailnet." "  - Install Tailscale on this PC and on the Caddy server and join the same tailnet.")
    Write-Host (L "  - Verifica dal server Caddy: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipTailscale}:$Porta/api/state (deve dare 401)." "  - Check from the Caddy server: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipTailscale}:$Porta/api/state (must return 401).")
    Write-Host (L "  - Se Caddy e' in Docker e non raggiunge l'IP Tailscale, usa network_mode: host." "  - If Caddy is in Docker and cannot reach the Tailscale IP, use network_mode: host.")
    Write-Host (L "  - Non aprire $Porta ne' la 8006: il traffico passa dentro Tailscale (limita le ACL alla porta $Porta)." "  - Do not open $Porta or 8006: traffic goes inside Tailscale (restrict the ACLs to port $Porta).")
  }
  '6' {
    Write-Host ""
    Write-Host (L "Prossimi passi (Tailscale Serve sulla stessa macchina):" "Next steps (Tailscale Serve on this machine):")
    Write-Host (L "  - Installa/avvia Tailscale su questo PC (tailscale up) e accedi al tuo tailnet." "  - Install/start Tailscale on this PC (tailscale up) and join your tailnet.")
    Write-Host (L "  - Esponi il backend locale: tailscale serve --bg $Porta" "  - Expose the local backend: tailscale serve --bg $Porta")
    Write-Host (L "  - 'tailscale serve status' mostra l'URL HTTPS: il nome host deve essere esattamente $nomeTailscale." "  - 'tailscale serve status' shows the HTTPS URL: its host name must be exactly $nomeTailscale.")
    Write-Host (L "  - Il backend resta in locale su 127.0.0.1:$Porta; non aprire porte sul router." "  - The backend stays local on 127.0.0.1:$Porta; do not open ports on the router.")
    Write-Host (L "  - Non esporre la 8006 di Proxmox; limita l'accesso con le ACL del tailnet." "  - Do not expose Proxmox's 8006; restrict access with the tailnet ACLs.")
  }
  '7' {
    Write-Host ""
    Write-Host (L "Modalita' esperto: prosegui con la tua configurazione." "Expert mode: carry on with your own configuration.")
    Write-Host "  - ascolto: $ascoltoManuale$(if ($ascoltoManuale -eq 'locale') { L ' (solo 127.0.0.1)' ' (127.0.0.1 only)' } else { '' })"
    Write-Host "  - fidati_proxy: $(if ($proxyManuale) { 'true' } else { 'false' })"
    Write-Host "  - nomi: $(if ($nomiManuali.Count) { $nomiManuali -join ', ' } else { L '(solo IP e nomi locali)' '(IPs and local names only)' })"
    Write-Host (L "  - Metti davanti un reverse proxy HTTPS (Caddy, nginx, Traefik), una VPN o un tunnel: termina qui TLS e inoltra al backend." "  - Put an HTTPS reverse proxy (Caddy, nginx, Traefik), a VPN or a tunnel in front: it terminates TLS and forwards to the backend.")
    Write-Host (L "  - Se il proxy e' su un'altra macchina, raggiungi il backend solo via VPN o firewall, mai in HTTP su internet." "  - If the proxy is on another machine, reach the backend only through a VPN or firewall, never plain HTTP over the internet.")
    Write-Host (L "  - fidati_proxy: true solo se il proxy e' fidato e invia X-Forwarded-For e X-Forwarded-Proto." "  - fidati_proxy: true only if the proxy is trusted and sends X-Forwarded-For and X-Forwarded-Proto.")
    Write-Host (L "  - Ogni nome pubblico deve stare in 'nomi', altrimenti il controllo Host risponde 403." "  - Every public name must be in 'nomi', otherwise the Host check answers 403.")
    Write-Host (L "  - Non esporre la 8006 di Proxmox ne' il token e non aprire $Porta in chiaro." "  - Do not expose Proxmox's 8006 or the token and do not open $Porta in plain HTTP.")
    Write-Host (L "  - Dopo ogni modifica a config.json riavvia Condominio Koi." "  - After every change to config.json restart Condominio Koi.")
  }
}

if (-not $NoAvvio) {
  if (Si (L "Avviare Condominio Koi adesso?" "Start Condominio Koi now?") $true) {
    Start-Process -FilePath $cmd -WorkingDirectory $Destinazione
  }
}
