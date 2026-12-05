# Build the Android APK and/or Linux bundle in Docker. Artifacts go to dist/.
#   .\buildenv\build.ps1            # android + linux
#   .\buildenv\build.ps1 android
#   .\buildenv\build.ps1 linux
param([ValidateSet('all', 'android', 'linux')][string]$Target = 'all')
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
exit $LASTEXITCODE
