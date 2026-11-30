# Feeds Ledger Setup -- everything a Windows PC needs, in one go.
#
# Run by "Feeds Ledger Setup.exe" or install.bat. On a fresh PC it:
#   1. installs what's missing (Node.js, Git) with winget, or a direct download
#   2. downloads the app from GitHub (or updates it) into "%USERPROFILE%\Feeds Ledger"
#   3. sets up the settings: unlocks the shared database settings (.env.enc)
#      with the passphrase, or asks for the DATABASE_URL
#   4. installs the app's packages and builds it
#   5. runs it in the background: starts with Windows (no sign-in needed),
#      restarts itself if it crashes, plus the weekly Discord reminder
#   6. optionally makes this PC the public HOST of https://feeds-ledger.pages.dev
# Safe to run again: it updates and repairs, and keeps existing settings.
#
# -Unattended (used by the windowed "Feeds Ledger Setup.exe") never asks
# anything: the answers come from -Role host|member, -KeepAwake and these
# environment variables (all optional):
#   SETUP_PASSPHRASE   unlocks .env.enc        SETUP_DATABASE_URL  instead of it
#   SETUP_HOST_KEY     LINK_SECRET for a host when .env.enc doesn't have it
param(
  [string]$LauncherDir = '',
  [string]$AppDir = '',
  [int]$Port = 3100,
  [switch]$Unattended,
  [ValidateSet('', 'host', 'member')][string]$Role = '',
  [switch]$KeepAwake
)

$ErrorActionPreference = 'Stop'
$RepoUrl    = 'https://github.com/jorsen/coop-ledger.git'
$PublicSite = 'https://feeds-ledger.pages.dev'
$MinNode    = [version]'18.18.0'
$TotalSteps = 6
$ServerTask = 'CoopLedger Server'
$CronTask   = 'CoopLedger Weekly Reminder'
$TunnelTask = 'CoopLedger Public URL'

if ($LauncherDir) { try { $LauncherDir = (Resolve-Path $LauncherDir).Path.TrimEnd('\') } catch { $LauncherDir = '' } }
try { $Host.UI.RawUI.WindowTitle = 'Feeds Ledger Setup' } catch { }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

# ------------------------------------------------------ administrator --
# Background tasks that start with Windows need admin rights: ask once.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  if ($Unattended) {
    Write-Host '    [FAIL] Setup needs administrator permission.'
    exit 1
  }
  $argList ="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Port $Port"
  if ($LauncherDir) { $argList += " -LauncherDir `"$LauncherDir`"" }
  if ($AppDir) { $argList += " -AppDir `"$($AppDir.TrimEnd('\'))`"" }
  try {
    $p = Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -PassThru
    exit $p.ExitCode
  } catch {
    Write-Host ''
    Write-Host '  Setup needs administrator permission (Windows asks with a Yes/No box).' -ForegroundColor Yellow
    Write-Host '  Run it again and click Yes.' -ForegroundColor Yellow
    Read-Host '  Press Enter to close' | Out-Null
    exit 1
  }
}

$LogFile = Join-Path $env:TEMP 'feeds-ledger-setup.log'
try { Start-Transcript -Path $LogFile -Force | Out-Null } catch { }

# ------------------------------------------------------------ display --

function Show-Banner {
  if ($Unattended) { return }
  Clear-Host
  Write-Host ''
  Write-Host '   +--------------------------------------------------------+' -ForegroundColor DarkGreen
  Write-Host '   |                                                        |' -ForegroundColor DarkGreen
  Write-Host '   |        F E E D S   L E D G E R    --   Setup           |' -ForegroundColor Green
  Write-Host '   |        Feed cooperative records                        |' -ForegroundColor Gray
  Write-Host '   |                                                        |' -ForegroundColor DarkGreen
  Write-Host '   +--------------------------------------------------------+' -ForegroundColor DarkGreen
  Write-Host ''
  Write-Host '   This installs Feeds Ledger on this PC and runs it. It takes' -ForegroundColor Gray
  Write-Host '   about 5-10 minutes; just answer the questions when asked.' -ForegroundColor Gray
}
function Step([int]$n, [string]$text) {
  Write-Host ''
  Write-Host "  STEP $n of $TotalSteps " -ForegroundColor Black -BackgroundColor DarkGreen -NoNewline
  Write-Host "  $text" -ForegroundColor White
  Write-Host ('  ' + ('-' * 58)) -ForegroundColor DarkGray
}
function Ok([string]$t)   { Write-Host '    [ OK ] ' -ForegroundColor Green -NoNewline; Write-Host $t }
function Info([string]$t) { Write-Host '           ' -NoNewline; Write-Host $t -ForegroundColor Gray }
function Warn([string]$t) { Write-Host '    [ !! ] ' -ForegroundColor Yellow -NoNewline; Write-Host $t -ForegroundColor Yellow }
function Bad([string]$t)  { Write-Host '    [FAIL] ' -ForegroundColor Red -NoNewline; Write-Host $t -ForegroundColor Red }
function Ask([string]$q) {
  Write-Host ''
  Write-Host '    ?  ' -ForegroundColor Cyan -NoNewline
  Write-Host $q -ForegroundColor White
}
function Read-YesNo([string]$question, [bool]$default) {
  $hint = '[y/N]'; if ($default) { $hint = '[Y/n]' }
  for (;;) {
    Ask "$question $hint"
    $a = (Read-Host '       ').Trim().ToLower()
    if (-not $a) { return $default }
    if ($a -in 'y', 'yes') { return $true }
    if ($a -in 'n', 'no') { return $false }
    Warn 'Please type Y or N.'
  }
}
function Stop-Setup([string]$message, [string]$help) {
  Write-Host ''
  Bad $message
  if ($help) { foreach ($line in $help -split "`n") { Info $line } }
  Write-Host ''
  Info "A full log is saved at: $LogFile"
  Info 'Fix the problem above and run Setup again -- it picks up where it left off.'
  try { Stop-Transcript | Out-Null } catch { }
  if (-not $Unattended) { Write-Host ''; Read-Host '    Press Enter to close' | Out-Null }
  exit 1
}

# Runs a command, showing its output dimmed. Returns $true on success.
function Invoke-Quiet([string]$commandLine, [string]$workDir = $null) {
  $old = Get-Location
  if ($workDir) { Set-Location $workDir }
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try {
    & cmd.exe /d /c "$commandLine 2>&1" | ForEach-Object { Write-Host "           $_" -ForegroundColor DarkGray }
    return ($LASTEXITCODE -eq 0)
  } finally {
    $ErrorActionPreference = $prev
    Set-Location $old
  }
}
# Runs a command in this window as-is (for ones that ask questions).
function Invoke-Live([string]$commandLine, [string]$workDir) {
  $old = Get-Location
  Set-Location $workDir
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & cmd.exe /d /c $commandLine; return ($LASTEXITCODE -eq 0) } finally { $ErrorActionPreference = $prev; Set-Location $old }
}

function Update-PathFromSystem {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}
function Get-NodeVersion {
  try { $v = (& node -v 2>$null); if ($v -match 'v(\d+\.\d+\.\d+)') { return [version]$Matches[1] } } catch { }
  return $null
}
function Test-Command([string]$name) { return [bool](Get-Command $name -ErrorAction SilentlyContinue) }
function New-RandomSecret {
  $buf = New-Object byte[] 48
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($buf)
  return ([Convert]::ToBase64String($buf) -replace '[+/=]', '')
}
function Get-EnvMap([string]$file) {
  $map = @{}
  if (Test-Path $file) {
    foreach ($line in Get-Content $file) { if ($line -match '^\s*([A-Z0-9_]+)\s*=\s*(.*)$') { $map[$Matches[1]] = $Matches[2].Trim() } }
  }
  return $map
}
function Add-EnvValue([string]$file, [string]$key, [string]$value) {
  $text = ''
  if (Test-Path $file) { $text = (Get-Content $file -Raw).TrimEnd() }
  if ($text) { $text += "`n" }
  [IO.File]::WriteAllText($file, "$text$key=$value`n", (New-Object Text.UTF8Encoding($false)))
}
# Replaces the key's line, or adds it.
function Set-EnvValue([string]$file, [string]$key, [string]$value) {
  if (-not (Get-EnvMap $file).ContainsKey($key)) { Add-EnvValue $file $key $value; return }
  $lines = Get-Content $file | ForEach-Object { if ($_ -match "^\s*$key\s*=") { "$key=$value" } else { $_ } }
  [IO.File]::WriteAllText($file, (($lines -join "`n").TrimEnd() + "`n"), (New-Object Text.UTF8Encoding($false)))
}

# ---------------------------------------------------------- 1. the PC --

Show-Banner
Step 1 'Checking this PC'

Ok "Windows $([Environment]::OSVersion.Version.Major) ($env:COMPUTERNAME)"
try {
  Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com' -Method Head -TimeoutSec 20 | Out-Null
  Ok 'Internet connection'
} catch {
  Stop-Setup 'No internet connection (could not reach github.com).' 'Connect to the internet, then run Setup again.'
}

# Node.js
$node = Get-NodeVersion
if ($node -and $node -ge $MinNode) {
  Ok "Node.js $node"
} else {
  if ($node) { Warn "Node.js $node is too old (need $MinNode or newer) -- updating it..." } else { Info 'Node.js is not installed -- installing it...' }
  if (Test-Command 'winget') {
    Invoke-Quiet 'winget install --id OpenJS.NodeJS.LTS -e --silent --accept-package-agreements --accept-source-agreements' | Out-Null
    Update-PathFromSystem
  }
  if (-not (Get-NodeVersion) -or (Get-NodeVersion) -lt $MinNode) {
    Info 'Downloading Node.js from nodejs.org...'
    try {
      $lts = (Invoke-RestMethod 'https://nodejs.org/dist/index.json' -TimeoutSec 30 | Where-Object { $_.lts } | Select-Object -First 1).version
      $msi = Join-Path $env:TEMP "node-$lts-x64.msi"
      Invoke-WebRequest -UseBasicParsing "https://nodejs.org/dist/$lts/node-$lts-x64.msi" -OutFile $msi
      Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /passive /norestart" -Wait
      Update-PathFromSystem
    } catch { }
  }
  $node = Get-NodeVersion
  if ($node -and $node -ge $MinNode) { Ok "Node.js $node installed" }
  else { Stop-Setup 'Could not install Node.js.' "Install the LTS version from https://nodejs.org by hand,`nthen run Setup again." }
}

# Git (to download the app and keep it updated)
if (Test-Command 'git') {
  Ok ((& git --version) -replace 'git version', 'Git')
} else {
  Info 'Git is not installed -- installing it...'
  if (Test-Command 'winget') {
    Invoke-Quiet 'winget install --id Git.Git -e --silent --accept-package-agreements --accept-source-agreements' | Out-Null
    Update-PathFromSystem
  }
  if (-not (Test-Command 'git')) {
    Info 'Downloading Git from github.com...'
    try {
      $rel = Invoke-RestMethod 'https://api.github.com/repos/git-for-windows/git/releases/latest' -TimeoutSec 30
      $asset = $rel.assets | Where-Object { $_.name -match '^Git-.*-64-bit\.exe$' } | Select-Object -First 1
      $exe = Join-Path $env:TEMP $asset.name
      Invoke-WebRequest -UseBasicParsing $asset.browser_download_url -OutFile $exe
      Start-Process $exe -ArgumentList '/VERYSILENT /NORESTART' -Wait
      Update-PathFromSystem
    } catch { }
  }
  if (Test-Command 'git') { Ok 'Git installed' }
  else { Stop-Setup 'Could not install Git.' "Install it from https://git-scm.com by hand,`nthen run Setup again." }
}

# ---------------------------------------------------------- 2. the app --

Step 2 'Getting the Feeds Ledger app'

$isCheckout = { param($d) $d -and (Test-Path (Join-Path $d 'package.json')) -and (Test-Path (Join-Path $d 'installer\setup.ps1')) }
$defaultDir = Join-Path $env:USERPROFILE 'Feeds Ledger'
if (-not $AppDir) {
  foreach ($candidate in @($LauncherDir, (Split-Path $PSScriptRoot -Parent))) {
    if ((& $isCheckout $candidate) -and (Test-Path (Join-Path $candidate '.git'))) { $AppDir = $candidate; break }
  }
  if (-not $AppDir) {
    $AppDir = $defaultDir
    foreach ($candidate in @($LauncherDir, (Split-Path $PSScriptRoot -Parent))) {
      if (& $isCheckout $candidate) {
        # A downloaded ZIP (no .git): install a proper copy instead, so it can update itself.
        Info "This copy was downloaded as a ZIP, so it can't update itself."
        Info "Installing a proper copy into $AppDir instead."
        break
      }
    }
  }
}

if (Test-Path (Join-Path $AppDir '.git')) {
  Info "Found it in $AppDir -- updating..."
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $dirty = (& git -C $AppDir status --porcelain --untracked-files=no 2>$null)
  $ErrorActionPreference = $prev
  if ($dirty) {
    Warn 'This copy has local code changes, so it was not updated (they are kept).'
  } elseif (Invoke-Quiet "git -C `"$AppDir`" pull --ff-only") {
    Ok 'Up to date with GitHub'
  } else {
    Warn 'Could not update from GitHub right now -- continuing with the copy already here.'
  }
} else {
  if ((Test-Path $AppDir) -and (Get-ChildItem $AppDir -Force | Select-Object -First 1)) {
    Stop-Setup "The folder $AppDir already exists and isn't a Feeds Ledger copy." 'Rename or delete that folder, then run Setup again.'
  }
  Info "Downloading into $AppDir ..."
  if (-not (Invoke-Quiet "git clone --depth 50 $RepoUrl `"$AppDir`"")) {
    Stop-Setup 'Could not download the app from GitHub.' 'Check the internet connection and run Setup again.'
  }
  Ok 'Downloaded'
}
Set-Location $AppDir
$version = (Get-Content (Join-Path $AppDir 'package.json') -Raw | ConvertFrom-Json).version
$commit = ''
try { $commit = (& git -C $AppDir rev-parse --short HEAD 2>$null) } catch { }
Ok "Feeds Ledger v$version $commit"

# --------------------------------------------------------- 3. settings --

Step 3 'Settings'

$envFile = Join-Path $AppDir '.env'
$envMap = Get-EnvMap $envFile
$encFile = Join-Path $AppDir '.env.enc'
if ($env:SETUP_DATABASE_URL) {
  Set-EnvValue $envFile 'DATABASE_URL' $env:SETUP_DATABASE_URL.Trim()
  Ok 'Database address saved'
} elseif ($env:SETUP_PASSPHRASE) {
  if (-not (Test-Path $encFile)) {
    Stop-Setup 'This version of the app has no shared settings (.env.enc) yet.' 'Use the database URL instead (press Back).'
  }
  $env:ENV_PASSPHRASE = $env:SETUP_PASSPHRASE
  $unlocked = Invoke-Quiet 'node installer\env-secret.js decrypt' $AppDir
  Remove-Item Env:\ENV_PASSPHRASE -ErrorAction SilentlyContinue
  if (-not $unlocked) { Stop-Setup 'Wrong passphrase.' 'Double-check it with the admin, then press Back to enter it again.' }
  Ok 'Passphrase accepted'
} elseif ($envMap['DATABASE_URL']) {
  Ok 'Database settings already on this PC (kept)'
} elseif ($Unattended) {
  Stop-Setup 'No database settings yet.' 'Enter the passphrase or the database URL (press Back).'
} elseif (Test-Path $encFile) {
  Info 'The database settings are stored in the app, locked with a passphrase.'
  Info 'Ask the admin for it (they send it privately).'
  Write-Host ''
  if (-not (Invoke-Live 'node installer\env-secret.js decrypt' $AppDir)) {
    Stop-Setup 'Wrong passphrase.' 'Double-check it with the admin, then run Setup again.'
  }
  Ok 'Passphrase accepted'
} else {
  Info 'Paste the Neon database address (DATABASE_URL), e.g. from the Vercel or Neon dashboard.'
  Ask 'DATABASE_URL:'
  $db = (Read-Host '       ').Trim()
  if (-not $db) { Stop-Setup 'A DATABASE_URL is needed.' }
  Add-EnvValue $envFile 'DATABASE_URL' $db
}
$envMap = Get-EnvMap $envFile
# Per-PC secrets, generated once.
if (-not $envMap['SESSION_SECRET']) { Add-EnvValue $envFile 'SESSION_SECRET' (New-RandomSecret) }
if (-not $envMap['CRON_SECRET'])    { Add-EnvValue $envFile 'CRON_SECRET' (New-RandomSecret) }
if (-not $envMap.ContainsKey('DISCORD_WEBHOOK_URL')) { Add-EnvValue $envFile 'DISCORD_WEBHOOK_URL' '' }
Ok 'Settings saved'

# -------------------------------------------------- 4. install & build --

Step 4 'Installing and building the app'
Info 'This is the longest step (2-5 minutes)...'

# Stop a running copy first so its files can be replaced.
if (Get-ScheduledTask -TaskName $ServerTask -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $ServerTask -ErrorAction SilentlyContinue
}
Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
  Where-Object { $_.CommandLine -like "*$AppDir*next*start*" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

if (-not (Invoke-Quiet 'npm install --no-audit --no-fund --loglevel=error' $AppDir)) {
  Stop-Setup 'Installing the app''s components failed.' 'Check the internet connection and run Setup again.'
}
Ok 'Components installed'
if (-not (Invoke-Quiet 'node installer\env-secret.js check' $AppDir)) {
  Stop-Setup 'Could not connect to the database.' "Check the internet connection and the DATABASE_URL in`n$envFile, then run Setup again."
}
Ok 'The live database answered'
if (-not (Invoke-Quiet 'npm run build' $AppDir)) {
  Stop-Setup 'Building the app failed.' 'See the messages above, then run Setup again.'
}
Ok 'App built'

# ---------------------------------------------- 5. run in background --

Step 5 'Running Feeds Ledger in the background'

$NodeExe = (Get-Command node).Source
$LogDir  = Join-Path $AppDir 'logs'
New-Item -ItemType Directory -Force $LogDir | Out-Null
$startCmd = Join-Path $AppDir 'installer\start-server.cmd'
$nextBin  = Join-Path $AppDir 'node_modules\next\dist\bin\next'
$cmdText = @"
@echo off
rem Generated by installer\setup.ps1 - run Setup again instead of editing this.
cd /d "$AppDir"
set NODE_ENV=production
rem UTC like Vercel: the database driver turns DATE columns into local
rem midnight, which in UTC+8 shows every date one day early.
set TZ=UTC
"$NodeExe" "$nextBin" start -H 127.0.0.1 -p $Port >> "$LogDir\server.log" 2>&1
"@
[IO.File]::WriteAllText($startCmd, $cmdText, (New-Object Text.ASCIIEncoding))

$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$action    = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"$startCmd`"" -WorkingDirectory $AppDir
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $ServerTask -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) `
  -Principal $principal -Settings $settings -Description 'Runs the Feeds Ledger web app' -Force | Out-Null
Start-ScheduledTask -TaskName $ServerTask

Info 'Starting the app'
$up = $false
for ($i = 0; $i -lt 45 -and -not $up; $i++) {
  Start-Sleep -Seconds 2
  try {
    $r = Invoke-WebRequest "http://127.0.0.1:$Port/login" -UseBasicParsing -TimeoutSec 5
    $up = ($r.StatusCode -eq 200 -and $r.Content -match 'Version')
  } catch { }
}
if ($up) { Ok "Running at http://localhost:$Port (starts with Windows, restarts if it crashes)" }
else { Warn "The app is still starting -- see $LogDir\server.log if it doesn't open." }


# ------------------------------------------------------------ 6. host --

Step 6 'Public address'

$wasHost = [bool](Get-ScheduledTask -TaskName $TunnelTask -ErrorAction SilentlyContinue)
Info "The HOST PC serves the app to everyone at $PublicSite"
Info '(any phone or PC, any network). Only ONE PC should be the host:'
Info 'the host that started most recently is the one people reach.'
if ($Role) { $isHost = ($Role -eq 'host') } else { $isHost = Read-YesNo 'Make this PC the HOST?' $true }

if ($isHost) {
  # The host key (LINK_SECRET) normally comes from .env.enc with the passphrase.
  if ($env:SETUP_HOST_KEY) { Set-EnvValue $envFile 'LINK_SECRET' $env:SETUP_HOST_KEY.Trim() }
  if (-not (Get-EnvMap $envFile)['LINK_SECRET'] -and $Unattended) {
    Warn 'No host key (LINK_SECRET): the public address will not point to this PC.'
  } elseif (-not (Get-EnvMap $envFile)['LINK_SECRET']) {
    Info 'This PC needs the host key (LINK_SECRET) to update the public address.'
    Info 'Ask the admin for it, or press Enter to skip (the app then runs on this PC only).'
    Ask 'Host key (typing is hidden):'
    $s = Read-Host '       ' -AsSecureString
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { $key = ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($b)).Trim() } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
    if ($key) { Add-EnvValue $envFile 'LINK_SECRET' $key }
  }
  $tunnel = & (Join-Path $AppDir 'installer\setup-quick-tunnel.ps1') -Port $Port
  if ($tunnel) { Ok "Tunnel running ($tunnel)" } else { Warn "No tunnel link yet -- see $LogDir\tunnel.log" }

  # The tunnel task reports its link to the public address by itself; wait for it.
  $tunnelLog = Join-Path $LogDir 'tunnel.log'
  $linked = $false
  for ($i = 0; $i -lt 45 -and $tunnel -and -not $linked; $i++) {
    Start-Sleep -Seconds 2
    $last = Get-Content $tunnelLog -Tail 3 -ErrorAction SilentlyContinue | Out-String
    if ($last -match 'now points here') { $linked = $true }
    elseif ($last -match 'refused|LINK_SECRET is not') { break }
  }
  if ($linked) { Ok "$PublicSite points to this PC (it updates itself after restarts)" }
  else { Warn "$PublicSite was not updated -- see $tunnelLog (wrong or missing host key?)" }

  # Weekly Discord reminder (Mondays 12:00 UTC, as on Vercel) -- host only, so
  # several installed PCs don't post it several times.
  $utcNoon     = [DateTime]::SpecifyKind([DateTime]::UtcNow.Date.AddHours(12), [DateTimeKind]::Utc)
  $localTime   = $utcNoon.ToLocalTime()
  $cronAction  = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $AppDir 'installer\run-cron.ps1')`" -Port $Port"
  $cronSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
  Register-ScheduledTask -TaskName $CronTask -Action $cronAction `
    -Trigger (New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday -At $localTime) -Principal $principal `
    -Settings $cronSettings -Description 'Posts the weekly "caretaker not updated" Discord reminder' -Force | Out-Null
  if ((Get-EnvMap $envFile)['DISCORD_WEBHOOK_URL']) { Ok ("Weekly Discord reminder: Mondays {0:h:mm tt}" -f $localTime) }
  else { Info 'Weekly Discord reminder is scheduled, but DISCORD_WEBHOOK_URL is empty in .env.' }

  $awake = if ($Unattended) { [bool]$KeepAwake } else { Read-YesNo 'Keep this PC awake (no sleep while plugged in) so the site stays up?' $true }
  if ($awake) {
    & powercfg /change standby-timeout-ac 0 2>$null
    & powercfg /change hibernate-timeout-ac 0 2>$null
    Ok 'Sleep turned off while plugged in'
  } else {
    Info 'Left as is. A sleeping PC takes the site offline.'
  }
} else {
  if (Get-ScheduledTask -TaskName $CronTask -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $CronTask -Confirm:$false
  }
  if ($wasHost) {
    Stop-ScheduledTask -TaskName $TunnelTask -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TunnelTask -Confirm:$false
    Get-Process cloudflared -ErrorAction SilentlyContinue |
      Where-Object { $_.Path -eq (Join-Path $AppDir 'tools\cloudflared.exe') } | Stop-Process -Force -ErrorAction SilentlyContinue
    Info 'This PC is no longer the host.'
  }
  Ok "Not the host -- the app runs on this PC only (http://localhost:$Port)"
}

# Desktop shortcut.
$openUrl = if ($isHost) { $PublicSite } else { "http://localhost:$Port" }
$shortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Feeds Ledger.url'
[IO.File]::WriteAllText($shortcut, "[InternetShortcut]`r`nURL=$openUrl/`r`n", (New-Object Text.ASCIIEncoding))

# --------------------------------------------------------------- done --

Write-Host ''
Write-Host '   +--------------------------------------------------------+' -ForegroundColor Green
Write-Host '   |    All set!  Feeds Ledger is installed and running.    |' -ForegroundColor Green
Write-Host '   +--------------------------------------------------------+' -ForegroundColor Green
Write-Host ''
Write-Host '     On this PC:   ' -NoNewline; Write-Host "http://localhost:$Port" -ForegroundColor Cyan
if ($isHost) { Write-Host '     Public:       ' -NoNewline; Write-Host $PublicSite -ForegroundColor Cyan }
Write-Host '     Desktop:      ' -NoNewline; Write-Host '"Feeds Ledger" shortcut' -ForegroundColor Cyan
Write-Host '     App folder:   ' -NoNewline; Write-Host $AppDir -ForegroundColor Cyan
Write-Host '     Logs:         ' -NoNewline; Write-Host $LogDir -ForegroundColor Cyan
Write-Host ''
Info 'It runs quietly in the background, starts with Windows and restarts'
Info 'itself if it crashes. To update: run Setup again.'
if ($isHost) { Info 'This PC is the HOST: keep it on for the public site.' }
try { Stop-Transcript | Out-Null } catch { }
if (-not $Unattended) {
  Write-Host ''
  Read-Host '    Press Enter to open Feeds Ledger' | Out-Null
  Start-Process $openUrl
}
exit 0
