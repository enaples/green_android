#!/bin/bash
# Runs the custom stack flows on the connected device/emulator against a fresh app.
#
#   ./run.sh [gl-client-bundle.tgz | extracted bundle dir] [flow.yaml ...]
#
# The bundle comes from the gl-testserver data directory (client.env + certs). It is
# pushed to the app before the flows run, since every testserver restart creates new
# certificates. Without it the Liquid flows still work, Lightning does not.
set -euo pipefail

PKG=com.greenaddress.greenbits_android_wallet.dev
HERE="$(cd "$(dirname "$0")" && pwd)"
ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
MAESTRO="$(command -v maestro || echo "$HOME/.maestro/bin/maestro")"

BUNDLE="${1:-}"
[ $# -gt 0 ] && shift
FLOWS=("$@")
[ ${#FLOWS[@]} -eq 0 ] && FLOWS=(liquid_receive.yaml enable_lightning.yaml)
# The app is reset below, so every run starts by creating the wallet
[[ " ${FLOWS[*]} " == *" create_testnet_wallet.yaml "* ]] || FLOWS=(create_testnet_wallet.yaml "${FLOWS[@]}")

"$ADB" shell pm clear "$PKG" >/dev/null

# The testserver certificates only accept localhost, so the app reaches the scheduler
# (STACK_GL_SCHEDULER=https://localhost:2601) and its nodes (GL_ADVERTISE_HOST=localhost)
# through the device's loopback, forwarded to this machine
"$ADB" reverse tcp:2601 tcp:2601 >/dev/null
for port in $(seq 40000 40199); do
    "$ADB" reverse "tcp:$port" "tcp:$port" >/dev/null
done

if [ -n "$BUNDLE" ]; then
    if [ -f "$BUNDLE" ]; then
        DIR="$(mktemp -d)"
        tar xzf "$BUNDLE" -C "$DIR"
        BUNDLE="$DIR"
    fi
    CERTS="$BUNDLE/gl-testserver/certs"
    DEST="/sdcard/Android/data/$PKG/files/gl"
    "$ADB" shell mkdir -p "$DEST"
    "$ADB" push "$CERTS/ca.crt" "$DEST/ca.crt" >/dev/null 2>&1
    "$ADB" push "$CERTS/users/nobody.crt" "$DEST/nobody.crt" >/dev/null 2>&1
    "$ADB" push "$CERTS/users/nobody-key.pem" "$DEST/nobody-key.pem" >/dev/null 2>&1
    echo "Pushed Greenlight certificates from $BUNDLE"
fi

# The custom chain's policy asset, as configured for the app build
LIQUID_ASSET="$(grep -E '^STACK_LIQUID_POLICY_ASSET=' "$HERE/../../local.properties" 2>/dev/null | cut -d= -f2- || true)"

cd "$HERE"
for flow in "${FLOWS[@]}"; do
    "$MAESTRO" test -e "LIQUID_ASSET=$LIQUID_ASSET" "$flow"
done
