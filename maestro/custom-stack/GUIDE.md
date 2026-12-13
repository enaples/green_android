# Custom stack: build, emulator and branch testing

How to build the development app against the self-hosted stack
(`~/Documents/bitcoin-testing-tools`), run it on the emulator, and test a feature branch
on that same setup. `README.md` in this folder covers the Maestro flows. This guide covers
everything around them.

- [How the pieces fit](#how-the-pieces-fit)
- [1. Build the app with new settings and certificates](#1-build-the-app-with-new-settings-and-certificates)
- [2. Run the emulator](#2-run-the-emulator)
- [3. Test a feature on another branch](#3-test-a-feature-on-another-branch)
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
  If it's missing, or you changed glsdk, publish it again from
  `~/Documents/greenlight-glsdk-testnet/libs/gl-sdk-android` with
  `./gradlew publishToMavenLocal`, after rebuilding its native libraries the way that
  repository does. If you republish the same version string, build the app once with
  `--refresh-dependencies`.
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
  fail to resolve it.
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
| `Could not find com.blockstream:glsdk:0.3.0-testnet` | Missing from `~/.m2` (new machine, cleaned cache) | Publish it again (1.1) |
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
