# Runs a free Cloudflare Quick Tunnel (https://<random>.trycloudflare.com) to the
# local app and keeps it running. Quick Tunnel URLs change every time the tunnel
# starts, so each new URL is:
#   - written to logs\public-url.txt
#   - reported to https://feeds-ledger.pages.dev (POST /__host/link with the
#     LINK_SECRET from .env), so that address never changes. No Cloudflare
#     login or API token is needed on this PC.
#   - otherwise posted to Discord if DISCORD_WEBHOOK_URL is set in .env
# Run by the "CoopLedger Public URL" scheduled task (as SYSTEM).
param(
  [int]$Port = 3100,
  [string]$PublicSite = 'https://feeds-ledger.pages.dev'
)

$AppDir  = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Exe     = Join-Path $AppDir 'tools\cloudflared.exe'
$LogDir  = Join-Path $AppDir 'logs'
$UrlFile = Join-Path $LogDir 'public-url.txt'
$RunLog  = Join-Path $LogDir 'tunnel.log'
New-Item -ItemType Directory -Force $LogDir | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Write-Log($msg) { Add-Content $RunLog ("{0:u} {1}" -f (Get-Date), $msg) }

function Get-EnvValue([string]$name) {
  $line = Get-Content (Join-Path $AppDir '.env') -ErrorAction SilentlyContinue |
    Where-Object { $_ -match "^\s*$name\s*=" } | Select-Object -First 1
  if ($line) { return ($line -split '=', 2)[1].Trim().Trim('"').Trim("'") }
  return ''
}

# Points the fixed address at this PC. Retries because the network may still
# be coming up right after boot.
function Publish-FixedAddress([string]$url) {
  $secret = Get-EnvValue 'LINK_SECRET'
  if (-not $secret) { Write-Log 'LINK_SECRET is not in .env -- fixed address not updated.'; return $false }
  $body = @{ url = $url } | ConvertTo-Json -Compress
  for ($try = 1; $try -le 6; $try++) {
    try {
      Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$PublicSite/__host/link" -TimeoutSec 30 `
        -Headers @{ Authorization = "Bearer $secret" } -ContentType 'application/json' -Body $body | Out-Null
      Write-Log "$PublicSite now points here."
      return $true
    } catch {
      $code = $null
      try { $code = [int]$_.Exception.Response.StatusCode } catch { }
      if ($code -eq 404) { Write-Log 'Fixed address refused the update (wrong LINK_SECRET?).'; return $false }
      Write-Log "Could not update the fixed address (try $try): $($_.Exception.Message)"
      Start-Sleep -Seconds (15 * $try)
    }
  }
  return $false
}

while ($true) {
  $errLog = Join-Path $LogDir 'cloudflared.err.log'
  $outLog = Join-Path $LogDir 'cloudflared.out.log'
  $proc = Start-Process -FilePath $Exe -NoNewWindow -PassThru `
    -ArgumentList 'tunnel', '--no-autoupdate', '--url', "http://127.0.0.1:$Port" `
    -RedirectStandardError $errLog -RedirectStandardOutput $outLog

  $url = $null
  for ($i = 0; $i -lt 90 -and -not $proc.HasExited -and -not $url; $i++) {
    Start-Sleep -Seconds 1
    $m = Select-String -Path $errLog, $outLog -Pattern 'https://(?!api\.)[a-z0-9-]+\.trycloudflare\.com' -ErrorAction SilentlyContinue |
      Select-Object -First 1
    if ($m) { $url = $m.Matches[0].Value }
  }

  if ($url) {
    Set-Content -Path $UrlFile -Value $url -Encoding ASCII
    Write-Log "Public URL: $url"
    $fixed = Publish-FixedAddress $url
    $hook = Get-EnvValue 'DISCORD_WEBHOOK_URL'
    # With the fixed pages.dev address the link never changes, so no need to announce it.
    if ($hook -and -not $fixed) {
      try {
        $body = @{ content = "Feeds Ledger is online. New link: $url" } | ConvertTo-Json
        Invoke-RestMethod -Method Post -Uri $hook -ContentType 'application/json' -Body $body | Out-Null
      } catch {
        Write-Log "Discord post failed: $($_.Exception.Message)"
      }
    }
  } else {
    Write-Log 'No URL received from cloudflared (see cloudflared.err.log)'
    # Cloudflare rate-limits new quick tunnels (429): wait longer before retrying.
    if (Select-String -Path $errLog -Pattern '429' -Quiet -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 60 }
  }

  $proc.WaitForExit()
  Remove-Item $UrlFile -ErrorAction SilentlyContinue
  Write-Log "cloudflared exited (code $($proc.ExitCode)); restarting in 10s"
  Start-Sleep -Seconds 10
}
