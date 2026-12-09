# Build the Android APK, Linux bundle and/or web app in Docker. Artifacts go to dist/.
#   .\buildenv\build.ps1            # android + linux + web
#   .\buildenv\build.ps1 android
#   .\buildenv\build.ps1 linux
#   .\buildenv\build.ps1 web        # also copied to server/webapp for the server image
param([ValidateSet('all', 'android', 'linux', 'web')][string]$Target = 'all')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

docker build -t ideas-tracker-builder "$PSScriptRoot"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

New-Item -ItemType Directory -Force "$root\dist" | Out-Null
docker run --rm --memory 5g `
  -v "${root}\app:/src:ro" `
  -v "${root}\dist:/out" `
  -v ideas-tracker-gradle:/root/.gradle `
  -v ideas-tracker-pub:/root/.pub-cache `
  ideas-tracker-builder $Target
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($Target -in @('web', 'all')) {
  $webapp = "$root\server\webapp"
  Get-ChildItem $webapp -Force | Where-Object Name -ne '.gitkeep' | Remove-Item -Recurse -Force
  Copy-Item -Recurse "$root\dist\web\*" $webapp
  Write-Host "Web app copied to server/webapp (rebuild the server image to deploy it)."
}
