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

function Chiedi([string]$domanda, [string]$predefinito = '') {
  $s = if ($predefinito) { "$domanda [$predefinito]" } else { $domanda }
  $r = Read-Host $s
  if ([string]::IsNullOrWhiteSpace($r)) { return $predefinito }
  return $r.Trim()
}

function Si([string]$domanda, [bool]$predefinito = $false) {
  $pref = if ($predefinito) { 'S' } else { 'N' }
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
    if ($tipo -eq 'tailscale') { Write-Host "Deve essere un indirizzo Tailscale IPv4 (100.64.0.0/10)." }
    else { Write-Host "Deve essere un indirizzo IPv4 privato (10.x, 172.16-31.x, 192.168.x)." }
  }
}

function Chiedi-Host([string]$domanda) {
  while ($true) {
    $nome = (Chiedi $domanda).ToLowerInvariant()
    if ($nome -match '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$' -and $nome -notmatch '\.\.') { return $nome }
    Write-Host "Nome non valido: usa solo lettere, cifre, punti e trattini."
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
  Write-Host "Rimosso $Destinazione e l'avvio automatico."
  Write-Host "La configurazione (con il token cifrato) e' rimasta in ${Config}: cancellala a mano se non serve piu'."
  exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 5) {
  Write-Host "Serve Windows PowerShell 5.1 o successivo."
  exit 1
}
$rilascio = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
if (-not $rilascio -or $rilascio -lt 461808) {
  Write-Host "Serve .NET Framework 4.7.2 o successivo (Windows 10 versione 1803 o successiva)."
  exit 1
}
foreach ($f in 'server.ps1', 'index.html', 'Avvia.cmd') {
  if (-not (Test-Path -LiteralPath (Join-Path $Origine $f))) {
    Write-Host "Manca $f nella stessa cartella di questo script."
    exit 1
  }
}

Write-Host "=== Condominio Koi - installazione Windows ==="
New-Item -ItemType Directory -Force -Path $Destinazione | Out-Null
foreach ($f in 'server.ps1', 'index.html', 'Avvia.cmd') {
  Copy-Item -LiteralPath (Join-Path $Origine $f) -Destination $Destinazione -Force
}
$script:Server = Join-Path $Destinazione 'server.ps1'
$cmd = Join-Path $Destinazione 'Avvia.cmd'

$cfg = Leggi-Config
if (-not $cfg) {
  Write-Host "Prima configurazione di Proxmox..."
  $null = Esegui-Server @('-Config', $Config, '-Configura')
  $cfg = Leggi-Config
  if (-not $cfg) { Write-Host "Configurazione non salvata: installazione interrotta."; exit 1 }
} elseif (Si "La configurazione di Proxmox esiste gia'. Vuoi cambiarla?" $false) {
  $null = Esegui-Server @('-Config', $Config, '-Configura')
  $cfg = Leggi-Config
  if (-not $cfg) { Write-Host "Configurazione non salvata: installazione interrotta."; exit 1 }
}

Write-Host ""
Write-Host "Dove vuoi aprire la dashboard?"
$tailscaleInstallato = $false
if (Get-Command 'tailscale' -ErrorAction SilentlyContinue) { $tailscaleInstallato = $true }
elseif (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe')) { $tailscaleInstallato = $true }
Write-Host "  1) Solo questo PC (127.0.0.1)"
Write-Host "  2) Rete di casa / LAN (serve la password)"
Write-Host "  3) Caddy/HTTPS sulla stessa macchina (serve la password)"
Write-Host "  4) Caddy su un altro server, collegato via ZeroTier (serve la password)"
Write-Host "  5) Caddy su un altro server, collegato via Tailscale (serve la password)"
Write-Host ("  6) Tailscale Serve sulla stessa macchina" + $(if ($tailscaleInstallato) { "" } else { " [Tailscale non risulta installato]" }) + " (serve la password)")
Write-Host "  7) Altro / configurazione manuale (esperto: proxy, VPN o tunnel scelto da te)"
$scelta = '1'
while ($true) {
  $scelta = Chiedi "Scelta" "1"
  if ($scelta -in '1', '2', '3', '4', '5', '6', '7') { break }
  Write-Host "Scelta non valida."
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
    $vuolePassword = Si "Vuoi una password anche in locale?" $haPassword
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
    $dominioAccesso = Chiedi-Host "Dominio pubblico (es. condominio.example.com)"
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '4' {
    Imposta-Campo $cfg 'fidati_proxy' $true
    $ipZeroTier = Chiedi-IPv4 "Indirizzo ZeroTier di questo PC (es. 10.147.20.20)" 'privato'
    Imposta-Campo $cfg 'ascolto' $ipZeroTier
    $dominioAccesso = Chiedi-Host "Dominio pubblico (es. condominio.example.com)"
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '5' {
    if (-not $tailscaleInstallato) { Write-Host "Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione." }
    Imposta-Campo $cfg 'fidati_proxy' $true
    $ipTailscale = Chiedi-IPv4 "Indirizzo Tailscale di questo PC (es. 100.64.0.10)" 'tailscale'
    Imposta-Campo $cfg 'ascolto' $ipTailscale
    $dominioAccesso = Chiedi-Host "Dominio pubblico (es. condominio.example.com)"
    Imposta-Campo $cfg 'nomi' @($dominioAccesso)
    $vuolePassword = $true
  }
  '6' {
    if (-not $tailscaleInstallato) { Write-Host "Avviso: Tailscale non risulta installato; il wizard salva comunque la configurazione." }
    Imposta-Campo $cfg 'ascolto' 'locale'
    Imposta-Campo $cfg 'fidati_proxy' $true
    $nomeTailscale = Chiedi-Host "Nome completo Tailscale (es. condominio.tail1234.ts.net)"
    Imposta-Campo $cfg 'nomi' @($nomeTailscale)
    $vuolePassword = $true
  }
  '7' {
    Write-Host ""
    Write-Host "Modalita' esperto: imposta tu proxy, VPN o tunnel davanti al backend."
    Write-Host "  ascolto: 'locale' (127.0.0.1), 'rete' (tutte le interfacce) oppure un IP esplicito."
    while ($true) {
      $ascoltoManuale = (Chiedi "Ascolto (locale, rete oppure IP)" "locale").ToLowerInvariant()
      if ($ascoltoManuale -in 'locale', 'rete') { break }
      try {
        $ip = [Net.IPAddress]::Parse($ascoltoManuale)
        if ($ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { $ascoltoManuale = $ip.ToString(); break }
      } catch {}
      Write-Host "Valore non valido: locale, rete oppure un indirizzo IPv4."
    }
    Imposta-Campo $cfg 'ascolto' $ascoltoManuale
    if (Si "Davanti c'e' un proxy fidato (Caddy, reverse proxy o tunnel sulla stessa macchina o via VPN)?" $false) {
      Imposta-Campo $cfg 'fidati_proxy' $true
      $proxyManuale = $true
    } elseif ($cfg.PSObject.Properties['fidati_proxy']) {
      $cfg.PSObject.Properties.Remove('fidati_proxy')
    }
    $grezzi = Chiedi "Nomi host pubblici accettati, separati da virgola (vuoto = solo IP e nomi locali)" ""
    foreach ($n in ($grezzi -split ',')) {
      $n = $n.Trim().ToLowerInvariant()
      if (-not $n) { continue }
      if ($n -match '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$' -and $n -notmatch '\.\.') { $nomiManuali += $n }
      else { Write-Host "  ignoro nome non valido: $n" }
    }
    Imposta-Campo $cfg 'nomi' @($nomiManuali)
    if ($ascoltoManuale -eq 'locale') {
      $vuolePassword = Si "Vuoi una password anche in locale?" $haPassword
    } else {
      $vuolePassword = $true
    }
  }
}
Salva-Config $cfg

# Caddyfile pronto per le modalita' con Caddy
if ($scelta -in '3', '4', '5') {
  $destinazioneProxy = switch ($scelta) { '3' { '127.0.0.1' } '4' { $ipZeroTier } '5' { $ipTailscale } }
  $caddyfile = Join-Path (Split-Path $Config) 'Caddyfile'
  [IO.File]::WriteAllText($caddyfile, "$dominioAccesso {`n`treverse_proxy ${destinazioneProxy}:$Porta`n}`n")
  Write-Host "Caddyfile pronto: $caddyfile (copialo sul server dove gira Caddy)"
}

if ($vuolePassword) {
  $cambia = $true
  if ($haPassword) { $cambia = Si "La password e' gia' impostata. Vuoi cambiarla?" $false }
  if ($cambia) {
    $codice = Esegui-Server @('-Config', $Config, '-ImpostaPassword')
    if ($codice -ne 0) { Write-Host "Password non impostata: installazione interrotta."; exit 1 }
    $haPassword = $true
  }
} elseif ($haPassword) {
  if (Si "Vuoi togliere la password attuale?" $false) {
    $null = Esegui-Server @('-Config', $Config, '-DisattivaPassword')
    $haPassword = $false
  }
}

$cfg = Leggi-Config
$haPassword = [bool]($cfg.accesso -and $cfg.accesso.PSObject.Properties['password'] -and $cfg.accesso.password)
if ($haPassword) {
  $haTotp = [bool]($cfg.accesso.PSObject.Properties['totp'] -and $cfg.accesso.totp)
  if ($haTotp) {
    if (Si "TOTP e' attivo. Vuoi rigenerare il segreto?" $false) {
      $null = Esegui-Server @('-Config', $Config, '-Totp')
    }
  } elseif (Si "Attivare il codice TOTP (6 cifre)?" $false) {
    $null = Esegui-Server @('-Config', $Config, '-Totp')
  }
  if (Si "Creare un token API in sola lettura per script?" $false) {
    $nomeTok = ''
    while (-not $nomeTok) {
      $nomeTok = Chiedi "Nome del token API (es. homeassistant)"
      if ($nomeTok -notmatch '^[\w.-]+$') { $nomeTok = ''; Write-Host "Nome non valido." }
    }
    $null = Esegui-Server @('-Config', $Config, '-TokenApi', $nomeTok)
  }
}

if (Si "Vuoi decidere ora sulle levette di accensione e spegnimento (chiedono la password di root)?" $false) {
  $null = Esegui-Server @('-Config', $Config, '-Comandi')
}

if (-not $NoAvvio) {
  if (Si "Avviare Condominio Koi all'accesso di Windows?" $true) {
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
    Write-Host "Registrato l'ascolto sulla rete e la regola del firewall (profilo privato)."
  } else {
    Write-Host ""
    Write-Host "Per ascoltare sulla rete di casa servono questi comandi, da PowerShell come Amministratore:"
    Write-Host "  netsh http add urlacl url=http://+:$Porta/ user=`"$env:USERDOMAIN\$env:USERNAME`""
    Write-Host "  New-NetFirewallRule -DisplayName 'Condominio Koi' -Direction Inbound -LocalPort $Porta -Protocol TCP -Action Allow -Profile Private"
  }
}

Write-Host ""
Write-Host "Fatto."
Write-Host "  Cartella:       $Destinazione"
Write-Host "  Configurazione: $Config (token cifrato con DPAPI)"
Write-Host "  Avvio:          doppio clic su $cmd"
switch ($scelta) {
  '1' { Write-Host "  Apri:           http://localhost:$Porta/" }
  '2' { Write-Host "  Apri:           http://<IP-di-questo-PC>:$Porta/ (dalla rete di casa)" }
  '3' {
    Write-Host ""
    Write-Host "Prossimi passi (Caddy/HTTPS sulla stessa macchina):"
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy 127.0.0.1:$Porta"
    Write-Host "  }"
    Write-Host "  - Caddy deve girare su questo PC, con porte 80/443 raggiungibili e DNS del dominio verso di esso."
    Write-Host "  - Se Caddy gira in Docker, un container bridge non vede 127.0.0.1: usa network_mode: host."
    Write-Host "  - Non aprire $Porta ne' la 8006 di Proxmox e non inoltrare il token Proxmox."
  }
  '4' {
    Write-Host ""
    Write-Host "Prossimi passi (Caddy su un altro server via ZeroTier):"
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy ${ipZeroTier}:$Porta"
    Write-Host "  }"
    Write-Host "  - Installa ZeroTier su questo PC e sul server Caddy, join della stessa rete (es. casa), autorizza i nodi."
    Write-Host "  - Verifica dal server Caddy: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipZeroTier}:$Porta/api/state (deve dare 401)."
    Write-Host "  - Se Caddy e' in Docker e non raggiunge l'IP ZeroTier, usa network_mode: host."
    Write-Host "  - Non aprire $Porta ne' la 8006: il traffico passa dentro ZeroTier (limitable con le flow rules)."
  }
  '5' {
    Write-Host ""
    Write-Host "Prossimi passi (Caddy su un altro server via Tailscale):"
    Write-Host "  $dominioAccesso {"
    Write-Host "      reverse_proxy ${ipTailscale}:$Porta"
    Write-Host "  }"
    Write-Host "  - Installa Tailscale su questo PC e sul server Caddy e accedi allo stesso tailnet."
    Write-Host "  - Verifica dal server Caddy: curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://${ipTailscale}:$Porta/api/state (deve dare 401)."
    Write-Host "  - Se Caddy e' in Docker e non raggiunge l'IP Tailscale, usa network_mode: host."
    Write-Host "  - Non aprire $Porta ne' la 8006: il traffico passa dentro Tailscale (limita le ACL alla porta $Porta)."
  }
  '6' {
    Write-Host ""
    Write-Host "Prossimi passi (Tailscale Serve sulla stessa macchina):"
    Write-Host "  - Installa/avvia Tailscale su questo PC (tailscale up) e accedi al tuo tailnet."
    Write-Host "  - Esponi il backend locale: tailscale serve --bg $Porta"
    Write-Host "  - 'tailscale serve status' mostra l'URL HTTPS: il nome host deve essere esattamente $nomeTailscale."
    Write-Host "  - Il backend resta in locale su 127.0.0.1:$Porta; non aprire porte sul router."
    Write-Host "  - Non esporre la 8006 di Proxmox; limita l'accesso con le ACL del tailnet."
  }
  '7' {
    Write-Host ""
    Write-Host "Modalita' esperto: prosegui con la tua configurazione."
    Write-Host "  - ascolto: $ascoltoManuale$(if ($ascoltoManuale -eq 'locale') { ' (solo 127.0.0.1)' } else { '' })"
    Write-Host "  - fidati_proxy: $(if ($proxyManuale) { 'true' } else { 'false' })"
    Write-Host "  - nomi: $(if ($nomiManuali.Count) { $nomiManuali -join ', ' } else { '(solo IP e nomi locali)' })"
    Write-Host "  - Metti davanti un reverse proxy HTTPS (Caddy, nginx, Traefik), una VPN o un tunnel: termina qui TLS e inoltra al backend."
    Write-Host "  - Se il proxy e' su un'altra macchina, raggiungi il backend solo via VPN o firewall, mai in HTTP su internet."
    Write-Host "  - fidati_proxy: true solo se il proxy e' fidato e invia X-Forwarded-For e X-Forwarded-Proto."
    Write-Host "  - Ogni nome pubblico deve stare in 'nomi', altrimenti il controllo Host risponde 403."
    Write-Host "  - Non esporre la 8006 di Proxmox ne' il token e non aprire $Porta in chiaro."
    Write-Host "  - Dopo ogni modifica a config.json riavvia Condominio Koi."
  }
}

if (-not $NoAvvio) {
  if (Si "Avviare Condominio Koi adesso?" $true) {
    Start-Process -FilePath $cmd -WorkingDirectory $Destinazione
  }
}
