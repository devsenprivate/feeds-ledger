# Shared helpers for running Cloudflare's wrangler CLI (dot-source this file).
# wrangler is installed once into tools\wrangler (pinned major version) instead
# of "npx wrangler" so every run is fast and uses the same version.

$script:AppDir   = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:CfDir    = Join-Path $script:AppDir 'cloudflare'
$script:CfToml   = Join-Path $script:CfDir 'wrangler.toml'
$script:WrJs     = Join-Path $script:AppDir 'tools\wrangler\node_modules\wrangler\bin\wrangler.js'

function Get-NodeExe {
  $n = (Get-Command node -ErrorAction SilentlyContinue).Source
  if (-not $n) { $n = Join-Path $env:ProgramFiles 'nodejs\node.exe' }
  return $n
}

function Initialize-Wrangler {
  if (Test-Path $script:WrJs) { return }
  $npm = Join-Path (Split-Path (Get-NodeExe)) 'npm.cmd'
  & $npm install --prefix (Join-Path $script:AppDir 'tools\wrangler') wrangler@4 --no-audit --no-fund | Out-Null
  if (-not (Test-Path $script:WrJs)) { throw 'Could not install wrangler.' }
}

# Runs wrangler from cloudflare\ (so it never reads the app's .env) and returns
# @{ Ok; Out }. -Interactive passes the console through (for "login").
function Invoke-Wrangler([string[]]$WrArgs, [switch]$Interactive, [string]$InputText) {
  Initialize-Wrangler
  # wrangler writes warnings to stderr; in Windows PowerShell those must not
  # become terminating errors.
  $ErrorActionPreference = 'Continue'
  $env:WRANGLER_SEND_METRICS = 'false'
  Push-Location $script:CfDir
  try {
    if ($Interactive) {
      & (Get-NodeExe) $script:WrJs @WrArgs
      return @{ Ok = ($LASTEXITCODE -eq 0); Out = '' }
    }
    if ($InputText) {
      $out = $InputText | & (Get-NodeExe) $script:WrJs @WrArgs 2>&1 | Out-String
    } else {
      $out = & (Get-NodeExe) $script:WrJs @WrArgs 2>&1 | Out-String
    }
    return @{ Ok = ($LASTEXITCODE -eq 0); Out = $out }
  } finally {
    Pop-Location
  }
}

function Get-LinksKvId {
  $m = Select-String -Path $script:CfToml -Pattern 'id = "([0-9a-f]{32})"' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($m) { return $m.Matches[0].Groups[1].Value }
  return $null
}

function Get-PagesProject {
  $m = Select-String -Path $script:CfToml -Pattern '^name = "([^"]+)"' | Select-Object -First 1
  return $m.Matches[0].Groups[1].Value
}
