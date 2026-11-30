# Sets up the free Cloudflare Quick Tunnel (random trycloudflare.com URL) as a
# background task that starts with Windows, and waits for its first link.
# Needs Administrator. Called by installer\setup.ps1.
# Returns the tunnel URL (or $null if none came up in time).
param([int]$Port = 3100)

$ErrorActionPreference = 'Stop'
$TaskName = 'CoopLedger Public URL'
$AppDir   = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$ToolsDir = Join-Path $AppDir 'tools'
$Exe      = Join-Path $ToolsDir 'cloudflared.exe'
$UrlFile  = Join-Path $AppDir 'logs\public-url.txt'

if (-not (Test-Path $Exe)) {
  Write-Host '           Downloading cloudflared (Cloudflare''s tunnel program, ~55 MB)...' -ForegroundColor Gray
  New-Item -ItemType Directory -Force $ToolsDir | Out-Null
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest -UseBasicParsing -OutFile "$Exe.part" `
    'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe'
  Move-Item -Force "$Exe.part" $Exe
}

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
}
# Old tunnel runner + tunnel processes of this app.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*quick-tunnel.ps1*' -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process cloudflared -ErrorAction SilentlyContinue |
  Where-Object { $_.Path -eq $Exe } | Stop-Process -Force -ErrorAction SilentlyContinue
Remove-Item $UrlFile -ErrorAction SilentlyContinue
# Fresh log, so setup.ps1 only sees what this run reports.
$tunnelLog = Join-Path $AppDir 'logs\tunnel.log'
if (Test-Path $tunnelLog) { Move-Item -Force $tunnelLog (Join-Path $AppDir 'logs\tunnel.previous.log') }

$script    = Join-Path $PSScriptRoot 'quick-tunnel.ps1'
$action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
  -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Port $Port"
$trigger   = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
  -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) `
  -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
  -Settings $settings -Description 'Free Cloudflare Quick Tunnel for Feeds Ledger' -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

Write-Host '           Waiting for Cloudflare to give this PC a tunnel link' -NoNewline -ForegroundColor Gray
for ($i = 0; $i -lt 60 -and -not (Test-Path $UrlFile); $i++) { Write-Host '.' -NoNewline -ForegroundColor Gray; Start-Sleep 2 }
Write-Host ''
if (Test-Path $UrlFile) { return (Get-Content $UrlFile -First 1).Trim() }
return $null
