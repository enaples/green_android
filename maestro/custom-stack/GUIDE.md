# Custom stack: build, emulator and branch testing

How to build the development app against the self-hosted stack
(`~/Documents/bitcoin-testing-tools`), run it on the emulator, and test a feature branch
on that same setup. `README.md` in this folder covers the Maestro flows. This guide covers
everything around them.

- [How the pieces fit](#how-the-pieces-fit)
- [1. Build the app with new settings and certificates](#1-build-the-app-with-new-settings-and-certificates)
- [2. Run the emulator](#2-run-the-emulator)
- [3. Test a feature on another branch](#3-test-a-feature-on-another-branch)
- [4. Get glsdk 0.3.0-testnet on a new machine](#4-get-glsdk-030-testnet-on-a-new-machine)
- [Troubleshooting](#troubleshooting)
- [Quick reference](#quick-reference)

---

## How the pieces fit

There are two kinds of configuration, and they reach the app at different times:

| What | Where it lives | When the app reads it | After a change |
|---|---|---|---|
| `STACK_*` settings (scheduler, Electrum servers, explorers, Liquid asset and genesis) | `local.properties`, copied into `BuildConfig` by `androidApp/build.gradle.kts` | **At build time.** They're compiled into the APK | Rebuild and reinstall |
| Greenlight certificates (`ca.crt`, `nobody.crt`, `nobody-key.pem`) | gl-testserver data folder, then pushed to the device | **At run time.** `KoinAndroid.customStack()` points `GL_CA_CRT`, `GL_NOBODY_CRT` and `GL_NOBODY_KEY` at `<external files>/gl/` | Push them again and reset the app. No rebuild |

Only the `development` flavor reads the `STACK_*` settings. The production flavors always
get empty strings. If `STACK_GL_SCHEDULER` is blank, the whole custom stack is off and the
app uses Blockstream's servers.

When the custom stack is on (`CustomStack` isn't `null`):
- `Gdk.useCustomStack()` repoints `electrum-testnet` and, if configured,
  `electrum-testnet-liquid` to your Electrum servers. It keeps testnet address encoding:
  the chain must be a signet, and the Elements chain must use Liquid testnet prefixes.
- Testnet wallets lose Blockstream's multisig and AMP accounts for each chain you replace.
- Lightning is enabled without `app_keys.txt`. glsdk uses `Network.TESTNET`, and the
  testnet wallet offers a Lightning account.

The stack and its ports, as the emulator reaches them:

| Service | Host port | Used by |
|---|---|---|
| Greenlight scheduler | `2601` | glsdk (`STACK_GL_SCHEDULER`) |
| Greenlight nodes (gRPC) | `40000–40199` | glsdk, after the scheduler assigns a node |
| Bitcoin signet Electrum (`electrs-blockstream`) | `60501` | GDK singlesig Bitcoin |
| Liquid Electrum (`electrs-liquid`) | `60701` | GDK singlesig Liquid |
| Liquid REST (`electrs-liquid`) | `3030` | Only to read the genesis hash |
| Explorers (nginx) | `8080` Bitcoin, `9090` Liquid | "View in explorer" links |
| `cln` (LSPS2 / JIT LSP) | `39735`, inside Docker only | Greenlight nodes connect to it |

---

## 1. Build the app with new settings and certificates

### 1.1 One-time prerequisites

- **JDK 17** and the Android SDK (Build-tools 36, Platform API 36), as in `BUILD.md`.
  `local.properties` sets `sdk.dir`.
- **glsdk `0.3.0-testnet` in `~/.m2`.** `gradle/libs.versions.toml` asks for
  `blockstream-glsdk = "0.3.0-testnet"`, which exists only in your local Maven
  repository. The root `build.gradle.kts` already includes `mavenLocal()`. Check that it's
  there:
  ```bash
  ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/
  ```
  If it's missing, follow **section 4**. It covers a machine without the glsdk checkout
  too: you don't need a fork. If you already have `~/Documents/greenlight-glsdk-testnet`
  and only changed glsdk, rebuild and publish it again (4.5 and 4.6). If you republish
  the same version string, build the app once with `--refresh-dependencies`.
- **GDK native libraries.** You don't need to do anything: `:gdk:preBuild` runs
  `gdk/fetch_android_binaries.sh` when `gdk/src/main/jniLibs` is missing. This matters for
  new worktrees (section 3), which start without them.

### 1.2 Start, or restart, the stack

```bash
cd ~/Documents/bitcoin-testing-tools
GL_ADVERTISE_HOST=localhost docker compose up -d
docker ps --format '{{.Names}}\t{{.Status}}'
```

**Wait until gl-testserver is `healthy` before going further.** It creates its
certificates right away, but the scheduler on port 2601 only starts later. Docker still
accepts connections on 2601 and drops them. On a first start, or after its CLN cache
volume is lost, it downloads every Core Lightning version under Rosetta, which can take
hours. `healthy` means `metadata.json` exists:

```bash
docker inspect -f '{{.State.Health.Status}}' gl-testserver   # must print: healthy
ls ~/Documents/bitcoin-testing-tools/gl-testserver/data/metadata.json
```

`GL_ADVERTISE_HOST` is the address the testserver gives the app for its nodes. Keep it
`localhost`: the testserver's certificates only accept `localhost`, and `adb reverse`
(section 2.3) forwards the device's `localhost` to your Mac.

**Every gl-testserver start is a fresh server.** Its entrypoint deletes the previous
certificates and the scheduler forgets every node. After any gl-testserver restart:
1. Push the new certificates (1.5).
2. Reset the app (`pm clear`) and create a new wallet. A wallet from the previous run
   holds Lightning credentials the new server doesn't know.

### 1.3 Collect the settings

| Setting | How to get it |
|---|---|
| `STACK_GL_SCHEDULER` | Always `https://localhost:2601`, through `adb reverse` |
| `STACK_BITCOIN_ELECTRUM` | `<host>:60501` (plain TCP, no `tcp://` prefix) |
| `STACK_BITCOIN_EXPLORER` | `http://<host>:8080` |
| `STACK_LIQUID_ELECTRUM` | `<host>:60701` |
| `STACK_LIQUID_POLICY_ASSET` | `docker exec liquid1 cli dumpassetlabels`: the value of `"bitcoin"` (an asset id, not an issuance txid) |
| `STACK_LIQUID_GENESIS_HASH` | `curl -s http://localhost:3030/block-height/0` |
| `STACK_LIQUID_EXPLORER` | `http://<host>:9090` |

The policy asset and genesis hash only change when you rebuild the Elements chain from
scratch (`setup-liquid-federation.sh`). Check them again after that.

**Pick `<host>` with care. It's the most common reason a build "stops working".** Three
options:

| `<host>` | Works on | Survives a Wi-Fi or IP change | Notes |
|---|---|---|---|
| Your Mac's LAN IP, e.g. `192.168.4.151` | Emulator and physical device | **No**: rebuild whenever it changes | What `local.properties` uses today |
| `10.0.2.2` | Emulator only | Yes | The emulator's fixed alias for the host machine. No `adb reverse` needed |
| `localhost` | Emulator and USB device | Yes | Needs `adb reverse` for `60501 60701 8080 9090`. `run.sh` doesn't forward those yet |

> As of this writing, `local.properties` points at `10.113.157.107`, but the Mac is at
> `192.168.4.151`. A build with the current file can't reach either Electrum server.
> For emulator-only work, `10.0.2.2` is the simplest fix.

### 1.4 Write `local.properties`

`local.properties` sits at the repo root and is gitignored. The full custom-stack block:

```properties
sdk.dir=/Users/emanuele/Library/Android/sdk

# Optional: auto-login on development/debug builds (6 digits). The Maestro flows use 111111.
# DEV_PIN_CODE=111111

# Self-hosted backend (development flavor). A blank STACK_GL_SCHEDULER turns it all off.
STACK_GL_SCHEDULER=https://localhost:2601

# Signet. Leave both blank to keep Blockstream's public testnet for Bitcoin.
STACK_BITCOIN_ELECTRUM=10.0.2.2:60501
STACK_BITCOIN_EXPLORER=http://10.0.2.2:8080

# Custom Elements chain as Liquid testnet: all three of the first three, or none
STACK_LIQUID_ELECTRUM=10.0.2.2:60701
STACK_LIQUID_POLICY_ASSET=b4abbbfab053bf46c55ba2a98204e5217d4b76b3c53f23fd68cd600f898df557
STACK_LIQUID_GENESIS_HASH=f1c63691b02b3474de5753d30209b9d8452eda28e5278c088bb546701cb7b0e6
STACK_LIQUID_EXPLORER=http://10.0.2.2:9090

# Only in a worktree: a distinct Gradle/Android Studio project name (see section 3)
# project.name=Green_feat_x
```

Rules the code enforces:
- **Liquid is all-or-nothing.** If you set only some of `STACK_LIQUID_ELECTRUM`,
  `_POLICY_ASSET` and `_GENESIS_HASH`, `CustomStack.from()` throws when the app starts,
  and the app crashes on launch. The explorer is optional.
- **Bitcoin is optional.** Without `STACK_BITCOIN_ELECTRUM`, Bitcoin testnet wallets use
  Blockstream's public testnet while Lightning runs on your signet. Avoid that mix if you
  test Lightning swaps or on-chain closes.
- Values are trimmed, and trailing `/` is removed from explorer URLs.

### 1.5 Get the certificates onto the device

> **Run `run.sh` only after installing the build (1.6).** It resets whatever app is
> installed and creates a wallet with it. Run before the install, it uses the previous
> build and its old `STACK_*` hosts, so wallet creation hangs. The correct order is:
> stack healthy → `installDevelopmentDebug` → `run.sh`.

The app needs three files from the running testserver, at these device paths:

| On the Mac | On the device |
|---|---|
| `~/Documents/bitcoin-testing-tools/gl-testserver/data/gl-testserver/certs/ca.crt` | `/sdcard/Android/data/com.greenaddress.greenbits_android_wallet.dev/files/gl/ca.crt` |
| `…/certs/users/nobody.crt` | `…/files/gl/nobody.crt` |
| `…/certs/users/nobody-key.pem` | `…/files/gl/nobody-key.pem` |

You don't need to download a `gl-client-bundle.tgz`. `run.sh` also accepts the
testserver's data folder, which the container mounts and keeps current:

```bash
maestro/custom-stack/run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data
```

The bundles in `~/Downloads` are from October and November, so their certificates are
no longer valid.

Doing it by hand:

```bash
PKG=com.greenaddress.greenbits_android_wallet.dev
CERTS=~/Documents/bitcoin-testing-tools/gl-testserver/data/gl-testserver/certs
DEST=/sdcard/Android/data/$PKG/files/gl

adb shell mkdir -p $DEST
adb push $CERTS/ca.crt               $DEST/ca.crt
adb push $CERTS/users/nobody.crt     $DEST/nobody.crt
adb push $CERTS/users/nobody-key.pem $DEST/nobody-key.pem
adb shell ls -l $DEST
```

Order matters:
- `pm clear` deletes this folder too. Push **after** clearing the app.
- Push **before** you enable Lightning. glsdk reads the files when it first connects to
  the scheduler.
- The certificates aren't part of the APK, so a new testserver run never needs a rebuild.

### 1.6 Build and install

From the repo root:

```bash
./gradlew :androidApp:installDevelopmentDebug     # build and install on the running emulator
# or only build:
./gradlew :androidApp:assembleDevelopmentDebug
# APK: androidApp/build/outputs/apk/development/debug/
```

- Use `developmentDebug` every time. The Maestro flows and `run.sh` target
  `com.greenaddress.greenbits_android_wallet.dev`, and only the development flavor
  reads `STACK_*`.
- The `development` flavor doesn't filter ABIs, so it runs on the arm64 emulator.
- Gradle reads `local.properties` on every run. After changing `STACK_*`, a normal
  `installDevelopmentDebug` regenerates `BuildConfig`, so you don't need `clean`.
- If dependency verification fails ("Dependency verification failed for …"), a
  dependency changed without its checksum. Check that the change is intended, then run
  `./gradlew --write-verification-metadata sha256 help` and review the diff in
  `gradle/verification-metadata.xml`.

### 1.7 Check that the build uses the stack

```bash
# The values compiled in
grep STACK_ androidApp/build/generated/source/buildConfig/development/debug/com/blockstream/green/BuildConfig.java

# At run time: GDK logs each network it repoints
adb logcat -d | grep -E "now uses|custom stack not applied"
#   electrum-testnet now uses 10.0.2.2:60501
#   electrum-testnet-liquid now uses 10.0.2.2:60701
```

In the app, a new testnet wallet should show Testnet Liquid Bitcoin with your chain's
balance, and **Settings → Lightning** should offer "Enable Lightning".

---

## 2. Run the emulator

### 2.1 Which emulator

Your existing AVD is `Medium_Phone_API_37.0`, an arm64 image that runs natively on Apple
Silicon. To see what's installed:

```bash
SDK=~/Library/Android/sdk
$SDK/emulator/emulator -list-avds
$SDK/platform-tools/adb devices -l
```

To create another one, use Android Studio → Device Manager, or:

```bash
$SDK/cmdline-tools/latest/bin/sdkmanager "system-images;android-36;google_apis;arm64-v8a"
$SDK/cmdline-tools/latest/bin/avdmanager create avd -n Stack_API_36 \
  -k "system-images;android-36;google_apis;arm64-v8a" -d pixel_7
```

### 2.2 Start it

```bash
$SDK/emulator/emulator -avd Medium_Phone_API_37.0 &           # normal start (uses the snapshot)
$SDK/emulator/emulator -avd Medium_Phone_API_37.0 -no-snapshot-load &   # cold boot
$SDK/emulator/emulator -avd Medium_Phone_API_37.0 -wipe-data &          # factory reset

# Wait until Android has fully booted before running adb or Maestro
adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = "1" ]; do sleep 2; done
```

Use `-wipe-data` when the emulator ends up somewhere `pm clear` can't fix, for example
stuck system dialogs or a full disk.

### 2.3 Networking: what "localhost" means

Inside the emulator, `localhost` is **the emulator itself**, not your Mac. There are two
ways to reach the Mac:

- **`10.0.2.2`**: the emulator's built-in alias for the Mac's loopback. Always available,
  emulator only.
- **`adb reverse tcp:P tcp:P`**: makes device `localhost:P` reach Mac `localhost:P`. Works on
  emulators and USB devices. **The rules disappear when the emulator or adb server
  restarts.**

The Greenlight parts **must** go through `adb reverse`, because the testserver's
certificates are only valid for `localhost`:

```bash
adb reverse tcp:2601 tcp:2601                                       # scheduler
for p in $(seq 40000 40199); do adb reverse tcp:$p tcp:$p >/dev/null; done   # nodes
adb reverse --list | head
```

`run.sh` sets these up on every run. After restarting the emulator, run `run.sh` again or
the loop above. Otherwise "Enable Lightning" fails to connect.

If you chose `localhost` for the Electrum servers and explorers (1.3), forward those too:

```bash
for p in 60501 60701 8080 9090; do adb reverse tcp:$p tcp:$p; done
```

### 2.4 Run the flows

```bash
cd maestro/custom-stack
./run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data                 # reset, push certs, default flows
./run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data lightning_receive.yaml
maestro test lightning_receive.yaml                                           # no reset, current state
```

`run.sh` clears the app (`pm clear`), sets up `adb reverse` for 2601 and 40000–40199,
pushes the certificates, then runs `create_testnet_wallet.yaml` followed by the flows you
name (default: `liquid_receive.yaml enable_lightning.yaml`).

For manual testing, run `run.sh … create_testnet_wallet.yaml enable_lightning.yaml` once,
then use the app by hand.

### 2.5 Test Lightning receive with a JIT channel

`cln` is the LSPS2 (JIT) service. Paying the app's invoice **from `cln` itself fails** with
`Unknown source node <cln id>`: the invoice's route hint starts at `cln`, and a JIT channel
only opens when `cln` gets a payment from another node to pass on. Pay from `cln2`, through
a channel `cln2 → cln`:

```bash
# cln2's `cli` wrapper calls /usr/bin/lightning-cli, which doesn't exist: use the full command
C2="docker exec cln2 lightning-cli --conf=/lightningd/lightning.conf"
CLN_ID=$(docker exec cln cli getinfo | jq -r .id)

# One time per stack: channel cln2 -> cln, then wait for confirmations
$C2 connect "$CLN_ID@cln:39735"
$C2 fundchannel "$CLN_ID" 1000000
$C2 listpeerchannels | jq '.channels[] | {state, short_channel_id}'   # wait for CHANNELD_NORMAL

# Per test: create the invoice in the app and keep it in the foreground
# (the app's signer must approve the JIT channel), then:
maestro test lightning_receive.yaml
$C2 xpay <invoice>
```

The `cln → Greenlight node` channel opens during that payment. You don't need
`fundchannel` from `cln`: that's the manual route in `README.md`, which doesn't use JIT.

### 2.6 Logs

```bash
adb logcat --pid=$(adb shell pidof -s com.greenaddress.greenbits_android_wallet.dev)
adb logcat -d | grep -i -E "greenlight|glclient|electrum|now uses|lsps"
docker logs -f gl-testserver
docker exec cln tail -f /lightningd/lightningd.log
```

---

## 3. Test a feature on another branch

### 3.1 The problem

The custom-stack support exists only as **uncommitted changes on `master`**: 14 modified
files plus the new `CustomStack.kt`, `CustomStackTest.kt` and `maestro/`. Another
branch doesn't have it. Checking that branch out on its own gives you an app that talks
to Blockstream's servers and has no testnet Lightning.

Every option below starts by making the custom stack a commit you can reuse.

### 3.2 One time: put the custom stack on its own local branch

```bash
cd ~/Documents/green_android
git switch -c dev/custom-stack            # your uncommitted changes come along

git add androidApp compose data/src gradle gradle.properties maestro
git status                                # data/gdk-iphone-sim-x86_64.tar.gz must stay untracked
git commit -m "chore(dev): self-hosted custom stack for the development flavor"

git switch master                         # master is clean again
```

- Leave `data/gdk-iphone-sim-x86_64.tar.gz` out: it's a downloaded binary.
- `local.properties` and the certificates are gitignored, so they never end up in the commit.
- Keep `dev/custom-stack` **local**: don't push it, and don't base PRs on it. It sets
  `glsdk 0.3.0-testnet`, which exists only in your `~/.m2`. Any CI or teammate would
  fail to resolve it until they follow section 4.
- When `master` moves: `git switch dev/custom-stack && git rebase master`.

### 3.3 Recommended: a worktree per feature branch, with a throwaway test branch

A worktree is a second checkout of the same repo in another folder. You can test a
branch while `master` (or your own work) stays untouched. The test branch is
`feature + custom stack` and gets deleted afterwards. It never touches the feature branch.

```bash
cd ~/Documents/green_android
git fetch origin

# The feature: a remote branch, a local branch, or a PR
#   origin/feat/x          ->  FEATURE=origin/feat/x
#   GitHub PR 123          ->  git fetch origin pull/123/head:pr-123 ; FEATURE=pr-123
FEATURE=origin/feat/x
NAME=feat-x

git worktree add -b test/$NAME ../green_android-$NAME $FEATURE
cd ../green_android-$NAME
git merge --no-ff --no-edit dev/custom-stack
```

Then the untracked files the build needs, which a worktree doesn't have:

```bash
cp ../green_android/local.properties .
echo "project.name=Green_$NAME" >> local.properties   # distinct name in Android Studio / Gradle
# Optional, only if you use it: cp ../green_android/app_keys.txt .
```

Build, install and test exactly as in sections 1 and 2:

```bash
./gradlew :androidApp:installDevelopmentDebug   # first build fetches GDK binaries and is slower
maestro/custom-stack/run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data
```

**Merge conflicts.** The feature branch may change the same files as the custom stack.
The likely ones:

| File | How to resolve |
|---|---|
| `gradle/libs.versions.toml` | Keep the feature's versions, but `blockstream-glsdk = "0.3.0-testnet"`. If the feature bumps glsdk, you need a testnet build of that version in `~/.m2` |
| `gradle/verification-metadata.xml` | Keep both sides' `<component>` entries. If unsure, take the feature's file and run `./gradlew --write-verification-metadata sha256 help` |
| `data/.../di/Koin.kt`, `GdkSession.kt`, `Gdk.kt`, `KoinAndroid.kt` | Keep the feature's logic and add the custom-stack lines back on top. They're small, self-contained blocks |

After resolving: `git add … && git commit`. Before testing, check that the custom stack is
active (section 1.7).

**Updating** after the feature branch gets new commits:

```bash
cd ../green_android-$NAME
git fetch origin
git merge origin/feat/x          # the custom stack is already merged in
```

**Cleaning up:**

```bash
cd ~/Documents/green_android
git worktree remove ../green_android-$NAME
git branch -D test/$NAME
```

### 3.4 Quick alternative: one checkout, no worktree

Faster for a short look, but it changes your main checkout:

```bash
cd ~/Documents/green_android
git switch -c test/feat-x origin/feat/x
git merge --no-ff --no-edit dev/custom-stack
./gradlew :androidApp:installDevelopmentDebug
# ... test ...
git switch master && git branch -D test/feat-x
```

`local.properties` and the GDK binaries are already there. Commit or stash your other
work first.

### 3.5 Things that hold for every branch

- **There's only one app on the device.** Every branch installs as
  `com.greenaddress.greenbits_android_wallet.dev`, so the last install wins. Wallets
  survive the reinstall because the debug signing key is shared. But if the other branch
  changed the database or settings format, reset with `run.sh` (it runs `pm clear`)
  instead of upgrading in place.
- **Wallet data vs. server state.** A wallet keeps working across branches only while
  gl-testserver hasn't restarted (1.2).
- **Android Studio.** Open each worktree as its own project. `project.name` keeps their
  names and Gradle caches apart.
- **Disk.** Each worktree has its own `build/` folders (several GB). Remove worktrees you
  no longer need.

---

## 4. Get glsdk 0.3.0-testnet on a new machine

Use this section when `~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/` is
missing, for example on a new Mac or after clearing `~/.m2`, and you don't have
`~/Documents/greenlight-glsdk-testnet`.

### 4.1 What 0.3.0-testnet is, and why you don't need a fork

`0.3.0-testnet` is **upstream glsdk 0.3.0** (tag `gl-sdk-v0.3.0` in
`Blockstream/greenlight`) **plus a small patch**:

| File | Change |
|---|---|
| `libs/gl-sdk/src/lib.rs` | Adds `Network.TESTNET`, which maps to Bitcoin testnet. Signet uses the same address and key encoding |
| `libs/gl-sdk/src/node.rs` | A `TESTNET` node accepts signet invoices (`lntbs…`) |
| `libs/gl-sdk-cli/src/util.rs` | The CLI accepts `testnet` and `signet` |
| `libs/gl-sdk-android/gradle.properties` | `libraryVersion=0.3.0-testnet`, so it can't be mistaken for the real 0.3.0 from Maven Central |

The app needs the patch because `data/.../di/Koin.kt` passes `Network.TESTNET` to glsdk
when the custom stack is on. Upstream 0.3.0 has only `BITCOIN` and `REGTEST`.

**The patch was never committed or pushed.** It isn't in `Blockstream/greenlight`, and it
isn't in `enaples/greenlight` either. A copy lives in this repo:
`maestro/custom-stack/glsdk-0.3.0-testnet.patch`. So:

- **You don't need to fork anything.** Clone upstream, check out the tag, apply the patch.
  You only need read access to a public repository.
- The `signet-integration` and `working-with-signet` branches of `enaples/greenlight` are
  for gl-testserver (the Docker stack), not for the glsdk the app uses. Don't build
  glsdk from them.
- Fork only to keep your own glsdk changes beyond this patch. In that case, push a branch
  to your fork and regenerate the patch file from it.

There are two ways to get the artifact. Pick one:

| | 4.2 Copy `~/.m2` from another Mac | 4.3–4.7 Build from source |
|---|---|---|
| Needs | A Mac that already has the artifact | Xcode, Rust, the Android NDK, about 30–60 min the first time |
| Checksums in `verification-metadata.xml` | Match the copy from the original build, nothing to update | Differ, because native builds aren't byte-for-byte reproducible. Update them (4.7) |

### 4.2 Option A: copy it from a machine that has it

On the Mac that has it:

```bash
tar -C ~/.m2/repository -czf glsdk-0.3.0-testnet.tgz \
  com/blockstream/glsdk/0.3.0-testnet \
  com/blockstream/glsdk-android/0.3.0-testnet \
  com/blockstream/glsdk-jvm/0.3.0-testnet \
  com/blockstream/glsdk-iosarm64/0.3.0-testnet \
  com/blockstream/glsdk-iossimulatorarm64/0.3.0-testnet
```

On the new Mac:

```bash
mkdir -p ~/.m2/repository
tar -C ~/.m2/repository -xzf glsdk-0.3.0-testnet.tgz
ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/   # .aar, .module, .pom
```

Then go straight to 4.7. Copy all five folders: `com.blockstream:glsdk` is a Kotlin
Multiplatform library, and its root module points Gradle to the per-platform modules.

### 4.3 Option B, step 1: install the toolchain (one time)

The glsdk Android library is Rust compiled for four Android ABIs, plus Kotlin bindings
generated by UniFFI. Publishing it on a Mac also builds its iOS targets, so you need
Xcode as well.

```bash
# Xcode (full app, not only the Command Line Tools), then:
xcode-select -p                      # must print /Applications/Xcode.app/Contents/Developer

# Task runner and protobuf compiler
brew install go-task protobuf

# Rust. Upstream CI uses 1.88.0. A newer stable works as well
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh   # skip if rustup exists
rustup target add aarch64-linux-android armv7-linux-androideabi i686-linux-android \
  x86_64-linux-android aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios

# Cross-compiling helper, the same version as upstream CI
cargo install cargo-ndk --version 3.5.4

# Android NDK (any recent one; this Mac uses 30.0.16248370)
~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager "ndk;30.0.16248370"
```

`gobley-uniffi-bindgen` doesn't need to be installed separately: the build task installs it
(4.5).

### 4.4 Option B, step 2: get the source and apply the patch

Use a **separate** clone. Don't reuse `~/Documents/greenlight`: that one is on
`signet-integration` for gl-testserver.

```bash
cd ~/Documents
git clone https://github.com/Blockstream/greenlight.git greenlight-glsdk-testnet
cd greenlight-glsdk-testnet

git switch -c glsdk-0.3.0-testnet gl-sdk-v0.3.0     # local branch at the upstream tag
git apply ~/Documents/green_android/maestro/custom-stack/glsdk-0.3.0-testnet.patch

git diff --stat                                      # 4 files changed, 11 insertions(+), 3 deletions(-)
grep libraryVersion libs/gl-sdk-android/gradle.properties   # libraryVersion=0.3.0-testnet
```

Optional, but useful later: `git commit -am "glsdk: TESTNET network for the custom stack"`.
A commit keeps the patch safe from a `git checkout .` or `git stash`.

If `git apply` reports a conflict, you're not on `gl-sdk-v0.3.0`. Check with
`git tag --points-at HEAD`: the list must include `gl-sdk-v0.3.0`.

### 4.5 Option B, step 3: build the native libraries and bindings

```bash
cd ~/Documents/greenlight-glsdk-testnet
export ANDROID_NDK_HOME=~/Library/Android/sdk/ndk/30.0.16248370
echo "sdk.dir=$HOME/Library/Android/sdk" > libs/gl-sdk-android/local.properties

task build:kotlin
```

`task build:kotlin` is what upstream CI runs (`.github/workflows/kotlin.yml`). It:

1. builds `libglsdk.so` for `arm64-v8a`, `armeabi-v7a`, `x86` and `x86_64` with
   `cargo ndk`, into `libs/gl-sdk-android/lib/src/androidMain/jniLibs/`;
2. builds the iOS static libraries;
3. generates the Kotlin bindings with `gobley-uniffi-bindgen` and copies them into
   `libs/gl-sdk-android/lib/src/`;
4. copies the NDK's `libc++_shared.so` next to each `libglsdk.so`.

The first run compiles the whole Rust dependency tree seven times and takes a while.
Check the result:

```bash
ls libs/gl-sdk-android/lib/src/androidMain/jniLibs/*/          # libglsdk.so + libc++_shared.so, 4 ABIs
grep -c TESTNET libs/gl-sdk-android/lib/src/commonMain/kotlin/com/blockstream/glsdk/glsdk.common.kt   # > 0
```

Everything generated here is gitignored, so `git status` stays at the 4 patched files.

### 4.6 Option B, step 4: publish to `~/.m2`

```bash
cd ~/Documents/greenlight-glsdk-testnet/libs/gl-sdk-android
./gradlew :lib:publishToMavenLocal
ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/
```

Publishing to Maven Local skips GPG signing, so you don't need a key. JDK 17 works, and
upstream CI uses 21.

### 4.7 Build green_android against it

Nothing changes in green_android's Gradle files: `libs.versions.toml` already asks for
`0.3.0-testnet`, and the root `build.gradle.kts` already includes `mavenLocal()`.

```bash
cd ~/Documents/green_android
./gradlew :androidApp:assembleDevelopmentDebug
```

- **With option A (copy)**, this should pass as is.
- **With option B (build)**, expect `Dependency verification failed` on the
  `com.blockstream:glsdk*:0.3.0-testnet` artifacts. `gradle/verification-metadata.xml`
  holds the checksums of the original Mac's build. Record yours, then check that only
  glsdk entries changed:

  ```bash
  ./gradlew --write-verification-metadata sha256 help
  git diff gradle/verification-metadata.xml     # only com.blockstream glsdk* 0.3.0-testnet hashes
  ```

  These hashes belong to your machine. Keep them on your local `dev/custom-stack` branch
  (3.2), and don't push them.
- If you republish the same version later, Gradle may keep the old copy. Build once with
  `--refresh-dependencies`.
- `Unresolved reference 'TESTNET'` in `Koin.kt` means the published library doesn't
  have the patch. Go back to 4.4 and check `git diff --stat`.

Then continue with section 1.2.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Wallet creation hangs. Logcat shows `gdk_electrum … connection timed out` after about 90 s, but the ports answer from `adb shell nc` | The Mac is out of memory (`sysctl vm.swapusage` near full), so the emulator stalls and may crash | Free memory: `./gradlew --stop` after installing, close Android Studio if you run the emulator from the CLI, stop unused containers. Then cold-boot the emulator |
| Wallet creation hangs right after `run.sh` | `run.sh` ran before the new build was installed, so it used the old `STACK_*` hosts | Install first, then `run.sh` (1.5) |
| `run.sh`: `No …/metadata.json: gl-testserver is not ready yet` | The scheduler hasn't started (it's still downloading CLN versions) | Wait for `healthy` (1.2). Liquid-only tests can run without certificates: `./run.sh "" liquid_receive.yaml` |
| Testnet wallet never syncs, balance stays empty | Electrum host unreachable, usually because the Mac's IP changed | `ipconfig getifaddr en0`, then update `STACK_*` and rebuild. Better: switch to `10.0.2.2` (1.3) |
| App crashes on launch right after a `local.properties` change | Partial Liquid configuration | Set all three `STACK_LIQUID_*` core values, or none |
| "Enable Lightning" fails, connection refused or timeout | `adb reverse` rules lost after an emulator or adb restart | Run `run.sh` again, or the loop in 2.3. Check with `adb reverse --list` |
| "Enable Lightning" fails, TLS or certificate error | Certificates from an older testserver run, or none pushed | Push them again from `gl-testserver/data` (1.5), `pm clear`, new wallet |
| Lightning worked yesterday, fails today | gl-testserver restarted and forgot the node | `run.sh` with the current data folder (a full reset) |
| No Lightning option in the testnet wallet | Not a `development` build, or blank `STACK_GL_SCHEDULER` | Check `BuildConfig` (1.7) and use `installDevelopmentDebug` |
| `Could not find com.blockstream:glsdk:0.3.0-testnet` | Missing from `~/.m2` (new machine, cleaned cache) | Copy it from another Mac (4.2) or build it from upstream plus the patch (4.3–4.6) |
| `Unresolved reference 'TESTNET'` in `Koin.kt` | The glsdk in `~/.m2` was built without the testnet patch | Apply `glsdk-0.3.0-testnet.patch` (4.4), rebuild, publish, then `--refresh-dependencies` |
| `task build:kotlin`: `libc++_shared.so: No such file` | `ANDROID_NDK_HOME` isn't set, or points to the wrong folder | `export ANDROID_NDK_HOME=~/Library/Android/sdk/ndk/<version>` (4.5) |
| `Dependency verification failed` on `glsdk*-0.3.0-testnet` | glsdk was rebuilt, so its checksums are new | Expected after 4.6: record them (4.7) |
| `Dependency verification failed` | A dependency changed (often after a merge) | Review, then `./gradlew --write-verification-metadata sha256 help` |
| `xpay`: `Unknown source node <cln id>` | Paid from the LSP itself | Pay from `cln2` through a `cln2 → cln` channel (2.5) |
| `docker exec cln2 cli …`: `/usr/bin/lightning-cli: No such file` | Wrong path in `cln2`'s wrapper | Use `docker exec cln2 lightning-cli --conf=/lightningd/lightning.conf …` |
| Invoice expired before paying | Invoices last about 1 hour | Create a new one with `lightning_receive.yaml` |

---

## Quick reference

```bash
# Stack
cd ~/Documents/bitcoin-testing-tools && GL_ADVERTISE_HOST=localhost docker compose up -d

# Emulator
~/Library/Android/sdk/emulator/emulator -avd Medium_Phone_API_37.0 &
adb wait-for-device

# Build (after any STACK_* change)
cd ~/Documents/green_android && ./gradlew :androidApp:installDevelopmentDebug

# Reset app + certificates + wallet + Lightning
maestro/custom-stack/run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data \
  create_testnet_wallet.yaml enable_lightning.yaml

# Feature branch in a worktree
git worktree add -b test/feat-x ../green_android-feat-x origin/feat/x
cd ../green_android-feat-x && git merge --no-ff --no-edit dev/custom-stack
cp ../green_android/local.properties . && echo "project.name=Green_feat-x" >> local.properties
```
