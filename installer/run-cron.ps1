# Triggers the weekly "caretaker not updated" Discord reminder on the local
# server. Run by the "CoopLedger Weekly Reminder" scheduled task (replaces
# Vercel Cron). Reads CRON_SECRET from the app's .env.
param([int]$Port = 3100)

$ErrorActionPreference = 'Stop'
$envFile = Join-Path $PSScriptRoot '..\.env'
$line = Get-Content $envFile | Where-Object { $_ -match '^\s*CRON_SECRET\s*=' } | Select-Object -First 1
if (-not $line) { throw 'CRON_SECRET not found in .env' }
$secret = ($line -split '=', 2)[1].Trim().Trim('"').Trim("'")

$logDir = Join-Path $PSScriptRoot '..\logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir 'cron.log'

try {
  $res = Invoke-RestMethod "http://127.0.0.1:$Port/api/cron/notify-not-updated" `
    -Headers @{ Authorization = "Bearer $secret" } -TimeoutSec 60
  Add-Content $log ("{0:u} OK {1}" -f (Get-Date), ($res | ConvertTo-Json -Compress))
} catch {
  Add-Content $log ("{0:u} FAILED {1}" -f (Get-Date), $_.Exception.Message)
  exit 1
}
