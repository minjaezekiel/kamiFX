#!/usr/bin/env bash
# Compile the deployed KamiFX sources with MetaEditor under the MT5 Wine wrapper.
# Usage: tools/compile.sh [relative\\path\\inside\\MQL5.mq5 ...]
set -uo pipefail

WINE="${WINE_BIN:-/Applications/MetaTrader 5.app/Contents/SharedSupport/wine/bin/wine}"
export WINEPREFIX="${WINEPREFIX:-$HOME/Library/Application Support/net.metaquotes.wine.metatrader5}"
export WINEDEBUG="${WINEDEBUG:--all}"
MT5_ROOT="$WINEPREFIX/drive_c/Program Files/MetaTrader 5"
EDITOR="$MT5_ROOT/MetaEditor64.exe"

[[ -x "$WINE"   ]] || { echo "wine not found at: $WINE" >&2; exit 1; }
[[ -f "$EDITOR" ]] || { echo "MetaEditor64.exe not found at: $EDITOR" >&2; exit 1; }

if [[ $# -gt 0 ]]; then
  targets=("$@")
else
  targets=(
    'MQL5\Scripts\KamiFX\KamiFX_AccountFitScan.mq5'
    'MQL5\Scripts\KamiFX\KamiFX_BrokerSpecAudit.mq5'
    'MQL5\Experts\KamiFX\KamiFX_FitScanEA.mq5'
    'MQL5\Experts\KamiFX\KamiFX_Synthetics.mq5'
  )
fi

cd "$MT5_ROOT" || exit 1
status=0
for t in "${targets[@]}"; do
  base="$(basename "${t//\\//}")"
  stem="${base%.mq5}"
  rm -f "MQL5/$stem.compile.log"
  echo "=== $base ==="
  "$WINE" "./MetaEditor64.exe" /portable /compile:"$t" /log:"MQL5\\$stem.compile.log" >/dev/null 2>&1
  log="MQL5/$stem.compile.log"
  if [[ -f "$log" ]]; then
    out="$(iconv -f UTF-16LE -t UTF-8 "$log" 2>/dev/null || cat "$log")"
    # keep the diagnostics, drop the code-generation progress spam
    echo "$out" | grep -vE "generating code( [0-9]+%)?$" | grep -vE "^\s*$"
    echo "$out" | grep -qE "Result: 0 errors" || status=1
  else
    echo "(no log produced)"; status=1
  fi
done
exit $status
