#!/bin/bash
# Runs the custom stack flows on the connected device/emulator against a fresh app.
#
#   ./run.sh [gl-testserver data dir | gl-client-bundle.tgz | ""] [flow.yaml ...]
#   ./run.sh --setup-only [gl-testserver data dir | gl-client-bundle.tgz | ""]
#
# --setup-only does every step but the last: it resets the app, forwards the ports and
# pushes the certificates, then stops without running flows. Use it with Maestro Studio,
# which then runs the flows (create_testnet_wallet.yaml first). The Maestro CLI and Studio
# cannot drive the same device at the same time.
#
# The bundle (or the testserver's data dir) holds client.env, metadata.json and the
# certificates. They are pushed to the app before the flows run, since every testserver
# restart creates new ones. Pass "" to skip them: Liquid flows still work, Lightning not.
#
# Before touching the app it checks, in order: the bundle, the installed app, and that the
# app itself (not just adb shell) reaches the Electrum servers. See GUIDE.md "Troubleshooting".
set -euo pipefail

PKG=com.greenaddress.greenbits_android_wallet.dev
HERE="$(cd "$(dirname "$0")" && pwd)"
PROPS="$HERE/../../local.properties"
# adb: ANDROID_HOME, then PATH, then Android Studio's default SDK folder (Linux, macOS)
ADB=""
for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
    [ -n "$sdk" ] && [ -x "$sdk/platform-tools/adb" ] && { ADB="$sdk/platform-tools/adb"; break; }
done
[ -n "$ADB" ] || ADB="$(command -v adb || true)"
for sdk in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk"; do
    [ -n "$ADB" ] && break
    [ -x "$sdk/platform-tools/adb" ] && ADB="$sdk/platform-tools/adb"
done
[ -n "$ADB" ] || { echo "run.sh: adb not found: set ANDROID_HOME to your Android SDK folder" >&2; exit 1; }
MAESTRO="$(command -v maestro || echo "$HOME/.maestro/bin/maestro")"

fail() { echo "run.sh: $*" >&2; exit 1; }
prop() { grep -E "^$1=" "$PROPS" 2>/dev/null | tail -1 | cut -d= -f2- || true; }

SETUP_ONLY=false
if [ "${1:-}" = "--setup-only" ]; then
    SETUP_ONLY=true
    shift
fi
BUNDLE="${1:-}"
[ $# -gt 0 ] && shift
FLOWS=("$@")
if $SETUP_ONLY; then
    [ ${#FLOWS[@]} -eq 0 ] || fail "--setup-only runs no flows: run ${FLOWS[*]} in Maestro Studio"
else
    [ ${#FLOWS[@]} -eq 0 ] && FLOWS=(liquid_receive.yaml enable_lightning.yaml)
    # The app is reset below, so every run starts by creating the wallet
    [[ " ${FLOWS[*]} " == *" create_testnet_wallet.yaml "* ]] || FLOWS=(create_testnet_wallet.yaml "${FLOWS[@]}")
fi

# 1. Certificates, checked before resetting the app so a bad bundle leaves it untouched
if [ -n "$BUNDLE" ]; then
    if [ -f "$BUNDLE" ]; then
        DIR="$(mktemp -d)"
        tar xzf "$BUNDLE" -C "$DIR"
        BUNDLE="$DIR"
    fi
    CERTS="$BUNDLE/gl-testserver/certs"
    # The testserver writes metadata.json once its scheduler is up; certificates come earlier
    [ -f "$BUNDLE/metadata.json" ] ||
        fail "no $BUNDLE/metadata.json: gl-testserver is not ready (docker inspect -f '{{.State.Health.Status}}' gl-testserver)"
    for f in ca.crt users/nobody.crt users/nobody-key.pem; do
        [ -f "$CERTS/$f" ] || fail "missing $CERTS/$f"
    done
    # On Linux the container writes the certificates as root, and nobody-key.pem is
    # readable by root only. Copy them out of the container instead (same files: the
    # data dir is the container's /data).
    if [ ! -r "$CERTS/users/nobody-key.pem" ]; then
        DIR="$(mktemp -d)"
        docker cp -q gl-testserver:/data/gl-testserver/certs "$DIR/" ||
            fail "cannot read $CERTS/users/nobody-key.pem, nor copy it from the gl-testserver container"
        cmp -s "$DIR/certs/ca.crt" "$CERTS/ca.crt" ||
            fail "the running gl-testserver's certificates differ from $CERTS: pass its data dir"
        CERTS="$DIR/certs"
    fi
fi

# 2. The app
"$ADB" get-state >/dev/null 2>&1 || fail "no device: start the emulator and wait for it to boot"
"$ADB" shell pm path "$PKG" >/dev/null 2>&1 ||
    fail "$PKG is not installed: run ./gradlew :androidApp:installDevelopmentDebug first"

# 3. Forward this machine's ports to the device's localhost. Inside the emulator, apps use
# the emulated Wi-Fi, where 10.0.2.2 does not reach this machine: only adb reverse does.
# The testserver certificates only accept localhost anyway: scheduler 2601, nodes 40000-40199.
PORTS=(2601)
for key in STACK_BITCOIN_ELECTRUM STACK_BITCOIN_EXPLORER STACK_LIQUID_ELECTRUM STACK_LIQUID_EXPLORER; do
    if [[ "$(prop "$key")" =~ ^(https?://)?localhost:([0-9]+) ]]; then
        PORTS+=("${BASH_REMATCH[2]}")
    fi
done
for port in "${PORTS[@]}" $(seq 40000 40199); do
    "$ADB" reverse "tcp:$port" "tcp:$port" >/dev/null
done

# 4. The app's own network path to each Electrum server (run-as: debug builds only).
# Android blocks the network of an app that is not running, so start it first: it is
# reset right after anyway. local.properties must match the installed build.
"$ADB" shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10; do
    "$ADB" shell pidof "$PKG" >/dev/null 2>&1 && break
    sleep 1
done
sleep 2
for key in STACK_BITCOIN_ELECTRUM STACK_LIQUID_ELECTRUM; do
    value="$(prop "$key")"
    [ -n "$value" ] || continue
    host="${value%:*}"
    port="${value##*:}"
    "$ADB" shell "run-as $PKG nc -z -w 5 $host $port" >/dev/null 2>&1 ||
        fail "the app cannot reach $key=$value. Is the stack up (docker ps)? If the host is not localhost, use localhost and rebuild"
done
echo "Forwarded ports ${PORTS[*]} and 40000-40199; the app reaches the Electrum servers"

# 5. Reset the app and push the certificates into it
"$ADB" shell pm clear "$PKG" >/dev/null
if [ -n "$BUNDLE" ]; then
    DEST="/sdcard/Android/data/$PKG/files/gl"
    "$ADB" shell mkdir -p "$DEST"
    "$ADB" push "$CERTS/ca.crt" "$DEST/ca.crt" >/dev/null
    "$ADB" push "$CERTS/users/nobody.crt" "$DEST/nobody.crt" >/dev/null
    "$ADB" push "$CERTS/users/nobody-key.pem" "$DEST/nobody-key.pem" >/dev/null
    echo "Pushed Greenlight certificates from $BUNDLE"
fi

# 6. The flows. The custom chain's policy asset, as configured for the app build
LIQUID_ASSET="$(prop STACK_LIQUID_POLICY_ASSET)"
if $SETUP_ONLY; then
    echo "Setup done. In Maestro Studio run create_testnet_wallet.yaml first, then the other flows."
    [ -n "$LIQUID_ASSET" ] && echo "liquid_receive.yaml needs LIQUID_ASSET=$LIQUID_ASSET"
    exit 0
fi
cd "$HERE"
for flow in "${FLOWS[@]}"; do
    "$MAESTRO" test -e "LIQUID_ASSET=$LIQUID_ASSET" "$flow"
done
