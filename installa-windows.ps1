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
Write-Host "  1) Solo questo PC (127.0.0.1)"
Write-Host "  2) Rete di casa / LAN (serve la password)"
Write-Host "  3) Da fuori con ZeroTier e Caddy su un altro server (serve la password)"
Write-Host "  4) Da fuori con Caddy/HTTPS sulla stessa macchina (serve la password)"
$scelta = '1'
while ($true) {
  $scelta = Chiedi "Scelta" "1"
  if ($scelta -in '1', '2', '3', '4') { break }
  Write-Host "Scelta non valida."
}

if (-not $cfg.PSObject.Properties['accesso'] -or $null -eq $cfg.accesso) {
  Imposta-Campo $cfg 'accesso' ([pscustomobject]@{})
}
$accesso = $cfg.accesso
$haPassword = [bool]($accesso.PSObject.Properties['password'] -and $accesso.password)
$vuolePassword = $false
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
    Imposta-Campo $cfg 'fidati_proxy' $true
    $ipZt = ''
    while (-not $ipZt) {
      $ipZt = Chiedi "Indirizzo ZeroTier di questo PC (es. 10.147.20.20)"
      $ok = $false
      try {
        $ip = [Net.IPAddress]::Parse($ipZt)
        $b = $ip.GetAddressBytes()
        $privato = ($b[0] -eq 10) -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168)
        if ($ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and $privato) { $ok = $true }
      } catch {}
      if (-not $ok) { $ipZt = ''; Write-Host "Indirizzo IPv4 privato non valido." }
    }
    Imposta-Campo $cfg 'ascolto' $ipZt
    $dominio = ''
    while (-not $dominio) {
      $dominio = (Chiedi "Dominio pubblico (es. condominio.example.com)").ToLowerInvariant()
      if ($dominio -notmatch '^[a-z0-9.-]+$') { $dominio = ''; Write-Host "Nome non valido." }
    }
    Imposta-Campo $cfg 'nomi' @($dominio)
    $vuolePassword = $true
  }
  '4' {
    Imposta-Campo $cfg 'ascolto' 'locale'
    Imposta-Campo $cfg 'fidati_proxy' $true
    $dominio = ''
    while (-not $dominio) {
      $dominio = (Chiedi "Dominio pubblico (es. condominio.example.com)").ToLowerInvariant()
      if ($dominio -notmatch '^[a-z0-9.-]+$') { $dominio = ''; Write-Host "Nome non valido." }
    }
    Imposta-Campo $cfg 'nomi' @($dominio)
    $vuolePassword = $true
  }
}
Salva-Config $cfg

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
    Write-Host "  Prossimo passo: sul server con Caddy, raggiungibile via ZeroTier, usa:"
    Write-Host "    reverse_proxy ${ipZt}:$Porta"
  }
  '4' {
    Write-Host "  Prossimo passo: metti Caddy davanti a 127.0.0.1:$Porta con il dominio configurato."
  }
}

if (-not $NoAvvio) {
  if (Si "Avviare Condominio Koi adesso?" $true) {
    Start-Process -FilePath $cmd -WorkingDirectory $Destinazione
  }
}
