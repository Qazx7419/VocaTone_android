#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ASSETS="$ROOT/assets"
mkdir -p "$ASSETS"
base='https://raw.githubusercontent.com/hexgrad/misaki/main/misaki/data'
for f in us_gold.json us_silver.json gb_gold.json gb_silver.json; do
  if [ ! -s "$ASSETS/$f" ]; then
    echo "Downloading Malsami dictionary: $f"
    curl -L --fail --retry 3 -o "$ASSETS/$f.tmp" "$base/$f"
    mv "$ASSETS/$f.tmp" "$ASSETS/$f"
  else
    echo "Malsami dictionary already exists: $f"
  fi
done
