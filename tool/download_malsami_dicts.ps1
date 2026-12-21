$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$assets = Join-Path $root 'assets'
New-Item -ItemType Directory -Force -Path $assets | Out-Null
$base = 'https://raw.githubusercontent.com/hexgrad/misaki/main/misaki/data'
foreach ($name in @('us_gold.json','us_silver.json','gb_gold.json','gb_silver.json')) {
  $target = Join-Path $assets $name
  if (-not (Test-Path $target) -or ((Get-Item $target).Length -eq 0)) {
    Write-Host "Downloading Malsami dictionary: $name"
    Invoke-WebRequest -Uri "$base/$name" -OutFile "$target.tmp"
    Move-Item -Force "$target.tmp" $target
  } else { Write-Host "Malsami dictionary already exists: $name" }
}
