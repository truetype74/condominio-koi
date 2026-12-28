# Prove di allarme e scelta del nodo in server.ps1, con un Proxmox finto: non serve un server.
# Avvio: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_server.ps1
$ErrorActionPreference = 'Stop'
$errori = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\server.ps1'), [ref]$null, [ref]$errori)
if ($errori.Count) { $errori; exit 1 }
# Prende solo le funzioni, senza avviare il server
foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }

$script:falliti = 0
function Assert-Uguale([string]$nome, $avuto, $atteso) {
  if ("$avuto" -eq "$atteso") { "ok      $nome" } else { $script:falliti++; "ERRORE  $nome (avuto: $avuto, atteso: $atteso)" }
}
function New-Attivita($type, $id, $starttime, $endtime, $status) { [pscustomobject]@{ type = $type; id = $id; starttime = $starttime; endtime = $endtime; status = $status } }

# Proxmox finto: risponde alle stesse chiamate di quello vero
$script:stato = 'running'; $script:tasks = $null; $script:cluster = @()
function Get-Pve([string]$p) {
  if ($p -eq '/cluster/resources') { return [pscustomobject]@{ type = 'node'; node = 'a'; status = 'online' }, [pscustomobject]@{ type = 'lxc'; vmid = 7; name = 'x'; node = 'a'; status = $script:stato; maxmem = 1GB } }
  if ($p -eq '/cluster/status') { if ($null -eq $script:cluster) { throw 'rotto' }; return $script:cluster }
  if ($p -eq '/nodes/a/status') { return [pscustomobject]@{ uptime = 1; cpu = 0; cpuinfo = @{ cpus = 1 }; memory = @{ used = 1; total = 2 } } }
  if ($p -like '/nodes/a/tasks*') { if ($null -eq $script:tasks) { throw 'rotto' }; return $script:tasks }
  if ($p -like '*/config') { return [pscustomobject]@{ onboot = 1 } }
  throw "chiamata inattesa: $p"
}
function Reset-Memoria {
  $script:permessiOk = $true; $script:nodoLocale = ''; $script:registro = @(); $script:registroT = [datetime]::MinValue
  $script:cfg = @{ nodo = '' }; foreach ($n in 'rete', 'medie', 'avvio', 'accesi', 'fermati') { Set-Variable $n @{} -Scope Script }
}
function Get-Sequenza([object[]]$registri) {
  Reset-Memoria; $script:stato = 'running'; [void](Read-Proxmox); $script:stato = 'stopped'
  $esiti = foreach ($r in $registri) { $script:tasks = $r; $script:registroT = [datetime]::MinValue; (Read-Proxmox).guests[0].state }
  $esiti -join ','
}

$avvio1 = New-Attivita 'vzstart' '7' 1 2 'OK'
$stop = New-Attivita 'vzstop' '7' 9 9 'OK'
$fallito = New-Attivita 'vzshutdown' '7' 9 70 'command failed: got timeout'
$avvisi = New-Attivita 'vzshutdown' '7' 9 70 'WARNINGS: 1'
$copia = New-Attivita 'vzdump' '' 9 $null $null
$copiaFinita = New-Attivita 'vzdump' '' 9 20 'OK'
$altre = 1..500 | ForEach-Object { New-Attivita 'vncproxy' '1' (10 + $_) (11 + $_) 'OK' }

Assert-Uguale 'caduta vera' (Get-Sequenza @(, @($avvio1))) 'down'
Assert-Uguale 'arresto voluto' (Get-Sequenza @(, @($avvio1, $stop))) 'off'
Assert-Uguale 'arresto concluso con avvisi' (Get-Sequenza @(, @($avvio1, $avvisi))) 'off'
Assert-Uguale 'arresto fallito, poi caduta' (Get-Sequenza @(, @($avvio1, $fallito))) 'down'
Assert-Uguale 'arresto voluto che esce dal registro' (Get-Sequenza @(@($avvio1, $stop), $altre)) 'off,off'
Assert-Uguale 'la caduta resta una caduta' (Get-Sequenza @(@($avvio1), $altre)) 'down,down'
Assert-Uguale 'registro illeggibile, poi leggibile' (Get-Sequenza @($null, @($avvio1, $stop))) 'down,off'
Assert-Uguale 'backup in corso, poi finito' (Get-Sequenza @(@($avvio1, $copia), @($avvio1, $copiaFinita))) 'off,down'

$nodi = [pscustomobject]@{ node = 'b'; status = 'online' }, [pscustomobject]@{ node = 'a'; status = 'online' }, [pscustomobject]@{ node = '0'; status = 'offline' }
Reset-Memoria; $script:cluster = [pscustomobject]@{ type = 'cluster'; name = 'c' }, [pscustomobject]@{ type = 'node'; name = 'a'; local = 0 }, [pscustomobject]@{ type = 'node'; name = 'b'; local = 1 }
Assert-Uguale 'nodo che risponde' (Get-Nodo $nodi) 'b'
$script:cfg = @{ nodo = 'z' }; Assert-Uguale 'nodo configurato' (Get-Nodo $nodi) 'z'
Reset-Memoria; $script:cluster = $null; Assert-Uguale 'nodo sconosciuto: primo acceso' (Get-Nodo $nodi) 'a'

# Funzioni di sicurezza C# e autenticazione
$sorgente = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\server.ps1')
$marca = "Add-Type -TypeDefinition @'"
$inizio = $sorgente.IndexOf($marca) + $marca.Length
$fine = $sorgente.IndexOf("'@", $inizio)
Add-Type -TypeDefinition $sorgente.Substring($inizio, $fine - $inizio) -ErrorAction Stop

$hash = [Sicurezza]::HashPassword('segreta', 10000)
Assert-Uguale 'hash password' ([Sicurezza]::VerificaPassword('segreta', $hash)) $true
Assert-Uguale 'password sbagliata' ([Sicurezza]::VerificaPassword('altra', $hash)) $false
$totp = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
Assert-Uguale 'TOTP RFC 6238' ([Sicurezza]::VerificaTotp($totp, '287082', 59)) $true
Assert-Uguale 'TOTP sbagliato' ([Sicurezza]::VerificaTotp($totp, '000000', 59)) $false
Assert-Uguale 'token SHA-256' ([Sicurezza]::Sha256Hex('abc')) 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
Assert-Uguale 'token casuali diversi' ([Sicurezza]::TokenCasuale() -ne [Sicurezza]::TokenCasuale()) $true

$script:cfg = [pscustomobject]@{ nomi = @('condominio.example.com') }
Assert-Uguale 'host esterno rifiutato' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = 'evil.example' })) $false
Assert-Uguale 'host configurato ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = 'condominio.example.com' })) $true
Assert-Uguale 'host configurato con porta ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = 'condominio.example.com:8787' })) $true
Assert-Uguale 'host esterno con porta rifiutato' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = 'evil.example:8787' })) $false
Assert-Uguale 'host IP ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = '192.168.1.5' })) $true
Assert-Uguale 'host IP con porta ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = '192.168.1.5:8787' })) $true
Assert-Uguale 'host IPv6 ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = '[fe80::1]:8787' })) $true
Assert-Uguale 'localhost con porta ammesso' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = 'localhost:8787' })) $true
Assert-Uguale 'host vuoto rifiutato' (Test-HostAmmesso ([pscustomobject]@{ UserHostName = '' })) $false
$script:passwordHash = $hash; $script:totpSegreto = ''; $script:tentativiMax = 2; $script:bloccoSec = 60; $script:sessioneSec = 3600
$script:tentativiErrati = @{}; $script:sessioni = @{}
$token = (Test-Credenziali '10.0.0.1' 'segreta' '').token
Assert-Uguale 'sessione valida' (Test-Sessione $token) $true
Assert-Uguale 'login sbagliato 1' (Test-Credenziali '10.0.0.2' 'no' '').esito 'credenziali'
Assert-Uguale 'login sbagliato 2' (Test-Credenziali '10.0.0.2' 'no' '').esito 'bloccato'
Assert-Uguale 'bloccato anche con password giusta' (Test-Credenziali '10.0.0.2' 'segreta' '').esito 'bloccato'
Assert-Uguale 'altro IP non bloccato' (Test-Credenziali '10.0.0.1' 'segreta' '').esito 'ok'

# Avvio vero del server, con un Proxmox che non risponde: accesso aperto e token API
$exe = (Get-Process -Id $PID).Path
$server = Join-Path $PSScriptRoot '..\server.ps1'
$prova = Join-Path ([IO.Path]::GetTempPath()) "koi-prova-$PID"
[void](New-Item -ItemType Directory -Force $prova)
$file = Join-Path $prova 'config.json'

function Get-PortaLibera {
  $l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
  $l.Start(); $n = $l.LocalEndpoint.Port; $l.Stop(); $n
}
function Get-Codice([int]$porta, [string]$bearer = '') {
  $r = [Net.HttpWebRequest]::Create("http://localhost:$porta/api/state"); $r.Proxy = $null; $r.Timeout = 20000
  if ($bearer) { $r.Headers['Authorization'] = "Bearer $bearer" }
  try { $a = $r.GetResponse() } catch { $a = $_.Exception.GetBaseException().Response; if (-not $a) { return 0 } }
  $n = [int]$a.StatusCode; $a.Close(); $n
}
function Test-Avvio([bool]$conToken) {
  @{ url = 'http://localhost:9'; impronta = ''; nodo = ''
     token = (ConvertTo-SecureString 'finto@pve!prova=00000000-0000-0000-0000-000000000000' -AsPlainText -Force | ConvertFrom-SecureString)
  } | ConvertTo-Json | Set-Content -LiteralPath $file -Encoding UTF8
  $bearer = ''
  if ($conToken) { $bearer = @(& $exe -NoProfile -ExecutionPolicy Bypass -File $server -Config $file -TokenApi prova)[-1] }
  $porta = Get-PortaLibera
  $p = Start-Process $exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$server`" -Config `"$file`" -Porta $porta -NoBrowser" -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $prova 'uscita.txt') -RedirectStandardError (Join-Path $prova 'errori.txt')
  try {
    $senza = 0
    for ($i = 0; $i -lt 60 -and -not $senza -and -not $p.HasExited; $i++) { Start-Sleep -Milliseconds 500; $senza = Get-Codice $porta }
    if ($conToken) {
      Assert-Uguale 'avvio con token API: senza token' $senza 401
      Assert-Uguale 'avvio con token API: con il token' (Get-Codice $porta $bearer) 200
    } else {
      Assert-Uguale 'avvio senza sezione accesso: dashboard aperta' $senza 200
    }
  } finally {
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }
    [void]$p.WaitForExit(5000)
  }
}
try { Test-Avvio $false; Test-Avvio $true }
finally { Remove-Item -LiteralPath $prova -Recurse -Force -ErrorAction SilentlyContinue }

if ($script:falliti) { "$($script:falliti) prove non superate"; exit 1 }
'tutte le prove superate'
