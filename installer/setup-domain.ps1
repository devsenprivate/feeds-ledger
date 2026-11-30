# Sets up (or redeploys) the fixed public address https://feeds-ledger.pages.dev
# on a free Cloudflare account. ADMIN ONLY (run it on your own PC when the
# cloudflare code changes): it uses the Cloudflare login wrangler keeps for
# this Windows user. Host PCs never need it -- they report their tunnel link
# with LINK_SECRET (see quick-tunnel.ps1).
#
#   1. logs in to Cloudflare if needed
#   2. creates the LINKS KV store for the current tunnel link (id saved in
#      cloudflare\wrangler.toml)
#   3. creates the Pages project and deploys cloudflare\
#   4. the host PC reports its tunnel link itself (quick-tunnel.ps1).
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'wrangler-common.ps1')

$project = Get-PagesProject
function Write-Step($msg) { Write-Host ""; Write-Host "==> $msg" -ForegroundColor Cyan }

Write-Step 'Cloudflare login'
if ((Invoke-Wrangler @('whoami')).Out -notmatch 'You are logged in') {
  Write-Host '    A browser window opens: log in to (or sign up for) Cloudflare and press Allow.'
  if (-not (Invoke-Wrangler @('login') -Interactive).Ok) { throw 'Cloudflare login did not finish.' }
}
Write-Host '    Logged in.'

Write-Step 'Link store (KV)'
$id = Get-LinksKvId
if (-not $id) {
  $title = "$project-links"
  $list = Invoke-Wrangler @('kv', 'namespace', 'list')
  $json = [regex]::Match($list.Out, '\[[\s\S]*\]').Value
  if ($json) { $id = (ConvertFrom-Json $json | Where-Object { $_.title -eq $title } | Select-Object -First 1).id }
  if (-not $id) {
    $made = Invoke-Wrangler @('kv', 'namespace', 'create', $title)
    $id = [regex]::Match($made.Out, '[0-9a-f]{32}').Value
    if (-not $id) { throw "Could not create the KV store:`n$($made.Out)" }
  }
  $toml = (Get-Content $CfToml -Raw).TrimEnd() +
    "`n`n# Where the host PC saves its current tunnel link (key `"url`").`n[[kv_namespaces]]`nbinding = `"LINKS`"`nid = `"$id`"`n"
  [IO.File]::WriteAllText($CfToml, $toml, (New-Object Text.UTF8Encoding($false)))
}
Write-Host "    KV store: $id"

Write-Step "Pages project `"$project`""
if ((Invoke-Wrangler @('pages', 'project', 'list')).Out -notmatch [regex]::Escape($project)) {
  $made = Invoke-Wrangler @('pages', 'project', 'create', $project, '--production-branch', 'main')
  if (-not $made.Ok -and $made.Out -notmatch 'already exists') { throw "Could not create the Pages project:`n$($made.Out)" }
}
Write-Host '    Project ready.'

Write-Step 'Host secret'
# Lets any host PC update the link without a Cloudflare login: the secret is
# a Pages secret here and travels to host PCs inside the encrypted .env.enc.
$envFile = Join-Path $AppDir '.env'
$secretLine = Get-Content $envFile -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*LINK_SECRET\s*=\s*\S{32,}' } | Select-Object -First 1
if ($secretLine) {
  $linkSecret = ($secretLine -split '=', 2)[1].Trim()
} else {
  $buf = New-Object byte[] 48
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($buf)
  $linkSecret = [Convert]::ToBase64String($buf) -replace '[+/=]', ''
  $text = ''
  if (Test-Path $envFile) { $text = (Get-Content $envFile -Raw).TrimEnd() + "`n" }
  [IO.File]::WriteAllText($envFile, "${text}LINK_SECRET=$linkSecret`n", (New-Object Text.UTF8Encoding($false)))
  Write-Host '    New LINK_SECRET saved in .env -- re-run "node installer\env-secret.js encrypt" and commit .env.enc.'
}
$sec = Invoke-Wrangler @('pages', 'secret', 'put', 'LINK_SECRET', '--project-name', $project) -InputText $linkSecret
if (-not $sec.Ok) { throw "Could not save the host secret:`n$($sec.Out)" }
Write-Host '    Saved on Cloudflare.'

Write-Step 'Deploying'
if (-not (Invoke-Wrangler @('pages', 'deploy', '--project-name', $project, '--branch', 'main', '--commit-dirty=true') -Interactive).Ok) {
  throw 'Deploy failed (see above).'
}

Write-Host ''
Write-Host "Done: https://$project.pages.dev" -ForegroundColor Green
