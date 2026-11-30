# Removes the Feeds Ledger background tasks, the public tunnel and the desktop
# shortcut. Leaves the app folder, .env and the database untouched (delete the
# folder yourself afterwards if you want it gone).
$ErrorActionPreference = 'Continue'

foreach ($name in 'CoopLedger Server', 'CoopLedger Weekly Reminder', 'CoopLedger Public URL') {
  if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $name
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    Write-Host "Removed task: $name"
  }
}

$appDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
  Where-Object { $_.CommandLine -like "*$appDir*next*start*" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*quick-tunnel.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Get-Process cloudflared -ErrorAction SilentlyContinue |
  Where-Object { $_.Path -eq (Join-Path $appDir 'tools\cloudflared.exe') } |
  Stop-Process -Force

Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Feeds Ledger.url') -ErrorAction SilentlyContinue
Write-Host 'Uninstall complete.' -ForegroundColor Green
