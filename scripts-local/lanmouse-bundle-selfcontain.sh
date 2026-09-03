#!/bin/sh
# Make a lan-mouse .app bundle genuinely self-contained.
#
# Upstream's scripts/copy-macos-dylib.sh only vendors dependencies whose
# RECORDED path contains the Homebrew prefix. Libraries recorded as
# @rpath/<name> are skipped, so they keep resolving via an LC_RPATH that
# points into Homebrew: fine on the build machine, broken anywhere else.
#
# Run this ON THE BUILD MACHINE (Homebrew must be present), then transfer.
#   ./lanmouse-bundle-selfcontain.sh "target/release/bundle/osx/Lan Mouse.app"

set -eu
APP="${1:?usage: $0 /path/to/Lan Mouse.app}"
BREW="$(brew --prefix)"
FWK="$APP/Contents/Frameworks"
EXE="$APP/Contents/MacOS/lan-mouse"
MARK="$(mktemp)"
mkdir -p "$FWK"

pass=0
while : ; do
  pass=$((pass + 1))
  : > "$MARK"
  echo "== pass $pass =="
  for bin in "$EXE" "$FWK"/*.dylib; do
    [ -f "$bin" ] || continue
    otool -L "$bin" | tail -n +2 | awk '{print $1}' | while read -r dep; do
      case "$dep" in /usr/lib/*|/System/*) continue ;; esac
      base="${dep##*/}"
      src=""
      case "$dep" in
        /*) [ -f "$dep" ] && src="$dep" ;;
        *)  [ -f "$BREW/lib/$base" ] && src="$BREW/lib/$base" ;;
      esac
      if [ ! -f "$FWK/$base" ] && [ -n "$src" ]; then
        echo "  vendoring $base"
        cp -f "$src" "$FWK/$base"
        chmod 644 "$FWK/$base"
        install_name_tool -id "@rpath/$base" "$FWK/$base"
        echo changed >> "$MARK"
      fi
      if [ "$dep" != "@rpath/$base" ] && [ -f "$FWK/$base" ]; then
        install_name_tool -change "$dep" "@rpath/$base" "$bin" 2>/dev/null || true
      fi
    done
  done
  [ -s "$MARK" ] || break
done
rm -f "$MARK"

otool -l "$EXE" | grep -q "@executable_path/../Frameworks" || \
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$EXE"

codesign --force --deep --sign - "$APP"

echo
echo "--- remaining external deps (MUST be empty) ---"
for bin in "$EXE" "$FWK"/*.dylib; do
  [ -f "$bin" ] || continue
  otool -L "$bin" | tail -n +2 | awk '{print $1}' \
    | grep -vE '^(@rpath|@loader_path|@executable_path|/usr/lib|/System)' || true
done
echo "--- end ---"
