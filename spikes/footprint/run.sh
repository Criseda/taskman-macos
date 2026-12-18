#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Builds each variant as a .app, runs it, and reports `footprint` with the window open and 15 s after closing.
set -e
OUT=${1:?output dir}
cd "${0:A:h}"
for v in ${=VARIANTS:-A_SwiftUILifecycle B_AppKitLifecycle Minimal}; do
  app="$OUT/$v.app"; rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string io.github.criseda.taskman.spike.$v" \
    -c "Add :CFBundleExecutable string $v" -c "Add :CFBundlePackageType string APPL" \
    -c "Add :LSMinimumSystemVersion string 26.0" "$app/Contents/Info.plist" >/dev/null
  swiftc -O -parse-as-library -swift-version 6 Shared.swift $v.swift -o "$app/Contents/MacOS/$v" 2>&1 | grep error: || true
  codesign -s - -f "$app" 2>/dev/null
  log="$OUT/$v.log"; : > "$log"
  open -n --stdout "$log" --stderr "$log" "$app" --args ${=APPARGS:-}
  until grep -q "PHASE" "$log" 2>/dev/null; do sleep 0.2; done
  pid=$(sed -nE 's/.*pid=([0-9]+).*/\1/p' "$log" | head -1)
  until grep -q "PHASE open" "$log"; do sleep 0.2; done; sleep 2
  open_fp=$(footprint -p $pid 2>/dev/null | sed -nE 's/.*Footprint: ([0-9.]+ [KMG]B).*/\1/p' | head -1)
  until grep -q "PHASE closed" "$log"; do sleep 0.2; done; sleep 15
  closed_fp=$(footprint -p $pid 2>/dev/null | sed -nE 's/.*Footprint: ([0-9.]+ [KMG]B).*/\1/p' | head -1)
  cpu=$(top -l 2 -s 5 -pid $pid -stats cpu | tail -1)
  [ -n "$DETAIL" ] && footprint -p $pid 2>/dev/null | sed -n '5,16p'
  echo "$v: window open $open_fp | window closed $closed_fp | CPU closed ${cpu}%"
  kill $pid
done
