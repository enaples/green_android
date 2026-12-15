# Custom stack: build, emulator and branch testing

This guide takes you from a clean machine to the development app running on an emulator
against the self-hosted stack (`bitcoin-testing-tools`), with Bitcoin signet, a custom
Liquid chain and a Greenlight testserver. It then shows how to test a feature branch on
the same setup. It works on **Linux and macOS**. Where they differ, both commands are
given. `README.md` in this folder describes the Maestro flows themselves.

Follow the parts in order the first time:

- [Part A. One-time machine setup](#part-a-one-time-machine-setup)
- [Part B. Start the stack](#part-b-start-the-stack)
- [Part C. Configure, build and install the app](#part-c-configure-build-and-install-the-app)
- [Part D. Run the emulator and the flows](#part-d-run-the-emulator-and-the-flows)
- [Part E. Test a feature on another branch](#part-e-test-a-feature-on-another-branch)
- [Part F. Build glsdk 0.3.0-testnet](#part-f-build-glsdk-030-testnet)
- [Troubleshooting](#troubleshooting)
- [Quick reference (every session)](#quick-reference-every-session)

All commands assume these locations. Change them if yours differ:

| | Path |
|---|---|
| This app | `~/Documents/green_android` |
| The stack | `~/Documents/bitcoin-testing-tools` |
| glsdk source (Part F) | `~/Documents/greenlight-glsdk-testnet` |

---

## How the pieces fit

Read this once. Most problems come from forgetting which setting needs what.

| What | Where it lives | When the app reads it | After a change |
|---|---|---|---|
| `STACK_*` settings: scheduler, Electrum servers, explorers, Liquid asset and genesis | `local.properties`, copied into `BuildConfig` by `androidApp/build.gradle.kts` | **At build time.** They're compiled into the APK | Rebuild and reinstall (C.4) |
| Greenlight certificates: `ca.crt`, `nobody.crt`, `nobody-key.pem` | Created by gl-testserver on each start, then pushed to the device by `run.sh` | **At run time**, from `<app external files>/gl/` | Run `run.sh` again. No rebuild |

- Only the `development` flavor reads `STACK_*`. Always build `developmentDebug`.
- If `STACK_GL_SCHEDULER` is blank, the whole custom stack is off and the app uses
  Blockstream's servers.
- With the custom stack on, testnet wallets use your Electrum servers, lose Blockstream's
  multisig and AMP accounts for each chain you replace, and offer a Lightning account
  (glsdk `Network.TESTNET`), without `app_keys.txt`.

**Networking rule: the app reaches everything as `localhost`.** Inside the emulator,
`localhost` is the emulator itself. `run.sh` runs `adb reverse` for every stack port, which
makes the device's `localhost:<port>` reach your computer's `localhost:<port>`.

> Don't use `10.0.2.2`. `adb shell` can reach it, but **the app can't**: on current
> emulator images apps go through an emulated Wi-Fi network where `10.0.2.2` isn't your
> computer. And don't use your computer's LAN IP either: it changes with the network, and
> the Greenlight certificates only accept `localhost`.

The stack's ports:

| Service | Container | Port | Used by |
|---|---|---|---|
| Greenlight scheduler | `gl-testserver` | `2601` | glsdk (`STACK_GL_SCHEDULER`) |
| Greenlight nodes (gRPC) | `gl-testserver` | `40000–40199` | glsdk, after the scheduler assigns a node |
| Bitcoin signet Electrum | `electrs-blockstream` | `60501` | GDK singlesig Bitcoin |
| Liquid Electrum | `electrs-liquid` | `60701` | GDK singlesig Liquid |
| Liquid REST | `electrs-liquid` | `3030` | Only to read the genesis hash (C.1) |
| Explorers | `nginx` | `8080` Bitcoin, `9090` Liquid | "View in explorer" links |
| LSP for JIT channels (LSPS2) | `cln` | `39735`, Docker network only | Greenlight nodes connect to it |
| Payer for tests | `cln2` | Docker network only | Pays the app's invoices (D.5) |

---

## Part A. One-time machine setup

### A.1 Android SDK, JDK and command-line tools

1. **JDK 17.** Check with `java -version`.
   - Linux (Debian/Ubuntu): `sudo apt install openjdk-17-jdk`
   - macOS: `brew install --cask temurin@17`, or use the JDK bundled with Android Studio.
2. **Android Studio**, then in *Settings → Languages & Frameworks → Android SDK*:
   - *SDK Platforms*: **Android 16 (API 36)**.
   - *SDK Tools*: **Android SDK Build-Tools 36**, **Android Emulator**,
     **Android SDK Platform-Tools**, **Android SDK Command-line Tools (latest)**, and
     **NDK (Side by side)** if you will build glsdk (Part F).
3. **Put the SDK on your `PATH`.** Add these lines to `~/.bashrc` (Linux) or `~/.zshrc`
   (macOS), then open a new terminal:

   ```bash
   # Linux
   export ANDROID_HOME="$HOME/Android/Sdk"
   # macOS
   # export ANDROID_HOME="$HOME/Library/Android/sdk"

   export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
   ```

   Check: `adb version` and `emulator -version` must both print a version. Every command
   below assumes `ANDROID_HOME` is set and `adb` is on the `PATH`.

### A.2 Docker

- **Linux:** Docker Engine with the Compose plugin (`docker compose version` must work).
  Add yourself to the `docker` group so you don't need `sudo`, then log out and in again:
  `sudo usermod -aG docker $USER`. Check: `docker ps` works without `sudo`.
- **macOS:** Docker Desktop. On Apple Silicon, gl-testserver runs under Rosetta (it's
  `linux/amd64` only), so its first start is slow.

### A.3 Maestro and small tools

```bash
curl -fsSL "https://get.maestro.mobile.dev" | bash     # installs to ~/.maestro/bin
maestro --version                                      # open a new terminal first

# jq, used in D.5
sudo apt install jq        # Linux
brew install jq            # macOS
```

### A.4 Hardware acceleration for the emulator (Linux only)

The emulator needs KVM:

```bash
emulator -accel-check          # must end with "KVM ... is installed and usable"
```

If it isn't usable: enable virtualization (VT-x / AMD-V) in the BIOS, then
`sudo usermod -aG kvm $USER`, and log out and in again. macOS needs nothing.

### A.5 glsdk 0.3.0-testnet in your local Maven repository

The app depends on `com.blockstream:glsdk:0.3.0-testnet`. It isn't published anywhere:
it must be in your `~/.m2`. Check:

```bash
ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/
# expected: glsdk-android-0.3.0-testnet.aar, .module, .pom (and -sources/-javadoc jars)
```

If the folder is missing, do **Part F** now, then come back.

### A.6 The app checkout

```bash
cd ~/Documents
git clone https://github.com/enaples/green_android.git
cd green_android
git switch custom-test-network      # the branch with the custom-stack support
```

The GDK native libraries are downloaded automatically by the first build
(`:gdk:preBuild` runs `gdk/fetch_android_binaries.sh` when `gdk/src/main/jniLibs` is
missing). You don't need to do anything.

---

## Part B. Start the stack

### B.1 Check the stack's `.env` (one time)

`docker compose` reads `~/Documents/bitcoin-testing-tools/.env`. It must contain exactly:

```bash
# Address gl-testserver gives the app for the scheduler and its nodes. Keep localhost:
# its certificates only accept localhost, and adb reverse forwards it to this machine.
GL_ADVERTISE_HOST=localhost
# Leave GL_LSP unset: gl-testserver then reads cln's current node id on every start.
# GL_LSP=<node_id>@<host>:<port>
```

Two common mistakes:
- `GL_ADVERTISE_HOST` set to an IP address. The app then can't use the Greenlight node
  (TLS errors, or timeouts when the IP changes).
- A leftover `GL_LSP=...` line. It pins an old `cln` node id, so JIT channels never open.

### B.2 Start the Docker Compose services

```bash
cd ~/Documents/bitcoin-testing-tools
docker compose up -d
```

This starts the Bitcoin signet miner, `electrs-blockstream`, `nginx`, `cln`, `cln2`,
`gl-testserver` and more. `electrs-romanz` may exit with an error: the app doesn't use it.

### B.3 Start the Liquid chain and its Electrum server

The Liquid federation and `electrs-liquid` are **not** part of `docker compose up`.

**First time, or to rebuild the Liquid chain from scratch:**

```bash
cd ~/Documents/bitcoin-testing-tools
./setup-liquid-federation.sh          # creates and starts liquid1..liquid5
nohup ./liquid_miner.sh &             # mines Liquid blocks; keep it running
```

> Rebuilding the chain creates a new genesis hash and policy asset. Afterwards, also recreate `electrs-liquid` (below, with its volume removed) and update `local.properties` (C.1).

**After a reboot**, the chain is still there, but its containers and the miner are stopped:

```bash
docker start liquid1 liquid2 liquid3 liquid4 liquid5 electrs-liquid
cd ~/Documents/bitcoin-testing-tools && nohup ./liquid_miner.sh &
```

**Create `electrs-liquid`** (first time, or after rebuilding the chain). It needs the
txid of the chain's initial issuance, which comes from block 0:

```bash
cd ~/Documents/bitcoin-testing-tools
docker build -t electrs-liquid electrs-liquid/         # first time only, slow

E="docker exec liquid1 elements-cli -conf=/elementsd/elements.conf"
PREVTX=$($E getblock "$($E getblockhash 0)" 2 | jq -r '.tx[1].vin[0].txid')
echo "$PREVTX"                                          # a 64-character hex txid

docker rm -f electrs-liquid 2>/dev/null
docker volume rm bitcoin-testing-tools_shared_vol_electrs_liquid 2>/dev/null   # old chain's index
docker run -d --name electrs-liquid --network bitcoin-testing-tools_default \
  -e CUSTOM_LIQUID_ISSUANCE_PREVOUT="$PREVTX" \
  -v bitcoin-testing-tools_shared_vol_electrs_liquid:/electrum \
  -p 60701:60701 -p 3030:3030 \
  electrs-liquid
```

Check that it indexes the current chain. The two heights must match, give or take a block:

```bash
curl -s http://localhost:3030/blocks/tip/height; echo
docker exec liquid1 elements-cli -conf=/elementsd/elements.conf getblockcount
```

### B.4 Wait until everything is ready

```bash
docker ps --format '{{.Names}}\t{{.Status}}'
docker inspect -f '{{.State.Health.Status}}' gl-testserver      # must print: healthy
docker logs gl-testserver 2>&1 | grep LSP                       # LSP: <id>@cln:39735
docker exec cln cli getinfo | jq -r .id                         # the same <id>
```

You need, all `Up`: `btc_sig_miner`, `electrs-blockstream`, `nginx`, `cln`, `cln2`,
`gl-testserver` (healthy), `liquid1`…`liquid5`, `electrs-liquid`.

- **gl-testserver** creates its certificates right away, but its scheduler on port 2601 starts only later. `healthy` means it's ready. On a first start it downloads every Core Lightning version, which can take a long time (hours under Rosetta).
- **If the LSP line says `none`** or shows a different id than `cln`, `cln` wasn't up when gl-testserver started. Run `docker compose restart gl-testserver`.
- **How the app finds the LSP.** The testserver itself never connects its Greenlight nodes to any peer. A watcher in the container (`gl-testserver/lsp-connect.py`) connects every node to `cln` within a few seconds of the app starting it, and again whenever the connection drops. After "Enable Lightning", check:

  ```bash
  docker logs gl-testserver 2>&1 | grep lsp-connect
  #   lsp-connect: connecting every node to <cln id>@cln:39735
  #   lsp-connect: node <app node id> connected to the LSP
  ```
### Patch gl-testerver
Since glsdk has not yet SIGNET, we need to patch gl-testerver python script with:
 ```bash
docker exec gl-testserver sh -c 'F=/opt/venv/lib/python3.10/site-packages/gltesting/scheduler.py; cp $F $F.orig; sed -i "226s|network=req.network,|network=os.environ.get(\"TEST_NETWORK\") or req.network, # the server runs a single chain|" $F; sed -n 224,228p $F'; docker restart gl-testserver >/dev/null; for i in $(seq 1 60); do s=$(docker inspect -f '{{.State.Health.Status}}' gl-testserver); [ "$s" = healthy ] && break; sleep 5; done; echo health=$s; docker exec gl-testserver grep -c 'TEST_NETWORK") or req.network' /opt/venv/lib/python3.10/site-packages/gltesting/scheduler.py
```

**Every gl-testserver start is a fresh server.** It deletes its previous certificates and forgets every node. After any gl-testserver restart, run `run.sh` again (D.3). It resets the app and pushes the new certificates. A wallet from the previous run holds Lightning credentials the new server doesn't know.

---

## Part C. Configure, build and install the app

### C.1 Collect the Liquid values

Two `local.properties` values depend on your Liquid chain. Read them now (B.3 must be
done):

```bash
# STACK_LIQUID_POLICY_ASSET: the value of "bitcoin"
docker exec liquid1 cli dumpassetlabels

# STACK_LIQUID_GENESIS_HASH
curl -s http://localhost:3030/block-height/0; echo
```

They change only when you rebuild the Liquid chain (`setup-liquid-federation.sh`).

### C.2 Write `local.properties`

Create `~/Documents/green_android/local.properties` (it's gitignored). Replace
`sdk.dir` and the two Liquid values. Keep every host `localhost`:

```properties
# Linux: /home/<you>/Android/Sdk   macOS: /Users/<you>/Library/Android/sdk
sdk.dir=/home/<you>/Android/Sdk

# Self-hosted backend (development flavor only). A blank STACK_GL_SCHEDULER turns it all off.
STACK_GL_SCHEDULER=https://localhost:2601

# Bitcoin signet
STACK_BITCOIN_ELECTRUM=localhost:60501
STACK_BITCOIN_EXPLORER=http://localhost:8080

# Custom Liquid chain: set all three of ELECTRUM, POLICY_ASSET and GENESIS_HASH, or none
STACK_LIQUID_ELECTRUM=localhost:60701
STACK_LIQUID_POLICY_ASSET=<"bitcoin" from dumpassetlabels>
STACK_LIQUID_GENESIS_HASH=<block 0 hash>
STACK_LIQUID_EXPLORER=http://localhost:9090

# Optional: logs in automatically on development builds. If you set it, use 111111, the
# PIN the Maestro flows give the wallet: any other value makes every launch try a wrong PIN.
# DEV_PIN_CODE=111111

# Only in a worktree (Part E): a distinct Gradle / Android Studio project name
# project.name=Green_feat_x
```

Rules the code enforces:
- **Liquid is all-or-nothing.** With only some of `STACK_LIQUID_ELECTRUM`,
  `_POLICY_ASSET` and `_GENESIS_HASH`, the app crashes on launch. The explorer is optional.
- **Bitcoin is optional.** Without `STACK_BITCOIN_ELECTRUM`, Bitcoin testnet wallets use
  Blockstream's public testnet while Lightning runs on your signet. Avoid that mix.
- Electrum values are `host:port`, plain TCP, with no `tcp://` prefix.
- Values are trimmed, and a trailing `/` is removed from explorer URLs.

### C.3 Start the emulator

The install in C.4 needs a running device. See D.1 to create an emulator the first time.

```bash
emulator -avd <your AVD name> &
adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = "1" ]; do sleep 2; done
```

### C.4 Build and install

```bash
cd ~/Documents/green_android
./gradlew :androidApp:installDevelopmentDebug
```

- Use `developmentDebug` every time: it's the only variant that reads `STACK_*`, and
  `run.sh` and the flows target its package, `com.greenaddress.greenbits_android_wallet.dev`.
- Gradle reads `local.properties` on every run, so after changing `STACK_*` a normal
  `installDevelopmentDebug` is enough. No `clean` needed.
- The first build takes several minutes (GDK binaries, dependencies).
- To build the APK without installing it: `./gradlew :androidApp:assembleDevelopmentDebug`.
  It's in `androidApp/build/outputs/apk/development/debug/`.

**If the build fails with `Dependency verification failed` on
`com.blockstream:glsdk-android:0.3.0-testnet`**, your glsdk was built on another machine
than the one that recorded the checksums. Native builds aren't byte-for-byte reproducible,
so this is expected after Part F. Record your checksum:

```bash
./gradlew --write-verification-metadata sha256 :androidApp:assembleDevelopmentDebug
git diff gradle/verification-metadata.xml
```

The diff must only add an `<also-trust>` line under `glsdk-android` (or other
`com.blockstream:glsdk*:0.3.0-testnet` entries). Gradle keeps the old checksum and adds
yours, so the file then works on both machines and you can commit it. If other
dependencies show up in the diff, stop and find out why before committing.

### C.5 Check that the build uses the stack

```bash
grep STACK_ androidApp/build/generated/source/buildConfig/development/debug/com/blockstream/green/BuildConfig.java
```

Every value must match `local.properties`, with `localhost` hosts. After the first run
(D.3), GDK also logs each network it repoints:

```bash
adb logcat -d | grep -E "now uses|custom stack not applied"
#   electrum-testnet now uses localhost:60501
#   electrum-testnet-liquid now uses localhost:60701
```

---

## Part D. Run the emulator and the flows

### D.1 Create an emulator (one time)

Pick the system image that matches your CPU:

| Your computer | System image ABI |
|---|---|
| Linux or Intel Mac (x86_64) | `x86_64` |
| Apple Silicon Mac | `arm64-v8a` |

Use Android Studio → *Device Manager* → *Create Virtual Device*, a phone (for example
Pixel 7), API 36, *Google APIs* image with the ABI above. Or from the command line
(replace `x86_64` with `arm64-v8a` on Apple Silicon):

```bash
sdkmanager "system-images;android-36;google_apis;x86_64"
avdmanager create avd -n Stack_API_36 -k "system-images;android-36;google_apis;x86_64" -d pixel_7
emulator -list-avds
```

The `development` flavor ships every ABI, so it runs on either image.

### D.2 Start it

```bash
emulator -avd Stack_API_36 &                     # normal start (uses the snapshot)
emulator -avd Stack_API_36 -no-snapshot-load &   # cold boot
emulator -avd Stack_API_36 -wipe-data &          # factory reset

adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = "1" ]; do sleep 2; done
```

Use `-wipe-data` when the emulator is stuck in a way `pm clear` can't fix, for example
system dialogs that won't go away or a full disk.

### D.3 Run the flows with `run.sh`

**The order matters: stack ready (B.4) → app installed (C.4) → `run.sh`.** `run.sh` resets
whatever app is installed. If you run it before installing a new build, it tests the old
one, with its old `STACK_*` values.

```bash
cd ~/Documents/green_android/maestro/custom-stack
DATA=~/Documents/bitcoin-testing-tools/gl-testserver/data

./run.sh "$DATA"                          # reset app, create wallet, default flows
./run.sh "$DATA" enable_lightning.yaml    # reset app, create wallet, then the flows you name
./run.sh --setup-only "$DATA"             # reset app and push certificates; no flows
maestro test lightning_receive.yaml       # one flow on the current app state, no reset
```

What `run.sh` does, in order. It stops at the first step that fails, with a message
that says what to fix:

1. Checks that gl-testserver is ready (`metadata.json`) and its certificates exist.
2. Checks that the emulator is booted and the development app is installed.
3. Runs `adb reverse` for 2601, 40000–40199, and every `localhost` port in
   `local.properties` (60501, 60701, 8080, 9090).
4. Checks that **the app itself** (not only `adb shell`) can reach both Electrum servers.
5. Clears the app (`pm clear`) and pushes the three certificates to
   `/sdcard/Android/data/com.greenaddress.greenbits_android_wallet.dev/files/gl/`.
   On Linux they're readable by root only on your disk, so `run.sh` copies them out of the
   `gl-testserver` container instead.
6. Runs `create_testnet_wallet.yaml` (PIN 111111), then the flows you named. The default
   is `liquid_receive.yaml enable_lightning.yaml`.

For manual testing: `./run.sh "$DATA" enable_lightning.yaml`, then use the app by hand.
With `--setup-only` you can run the flows from Maestro Studio instead. Start with
`create_testnet_wallet.yaml`. The Maestro CLI and Studio can't drive the device at the same
time.

**`adb reverse` rules are lost when the emulator or the adb server restarts.** Run
`run.sh` again (it resets the app), or restore them without a reset:

```bash
for p in 2601 60501 60701 8080 9090 $(seq 40000 40199); do adb reverse tcp:$p tcp:$p >/dev/null; done
```

### D.4 What a good run looks like

- The new testnet wallet shows **Testnet Liquid Bitcoin**, and `liquid_receive.yaml`
  shows a receive address for your chain's asset.
- `enable_lightning.yaml` ends with the Lightning asset (`lnbtc`) on the wallet home.
- `docker logs gl-testserver` shows a node registration from the app.

### D.5 Test Lightning receive with a JIT channel

The app's new Greenlight node has no channels. `cln` is the LSP: it opens a JIT channel
to the node when a payment for it arrives from another node. So pay from `cln2`, which
has a channel to `cln`. Paying from `cln` itself fails with `Unknown source node`.

One time per stack, open the `cln2 → cln` channel:

```bash
CLN_ID=$(docker exec cln cli getinfo | jq -r .id)
docker exec cln2 cli listpeerchannels | jq -c '.channels[] | {peer_id, state}'
# If no channel to $CLN_ID is in CHANNELD_NORMAL, open one:
docker exec cln2 cli connect "$CLN_ID@cln:39735"
docker exec cln2 cli fundchannel "$CLN_ID" 1000000
# Wait until the channel shows "state":"CHANNELD_NORMAL" (blocks must be mined)
```

Per test:

```bash
cd ~/Documents/green_android/maestro/custom-stack
maestro test lightning_receive.yaml      # creates a 0.001 BTC invoice and shows it
```

Keep the app in the foreground on the invoice screen: the app's signer must approve the
JIT channel. Copy the invoice from the app (the `lightning:` prefix is accepted), then
check that `cln2` is connected to `cln` and pay:

```bash
docker exec cln2 cli listpeerchannels | jq -c '.channels[] | {state, peer_connected}'
# peer_connected false (after a cln restart)? Reconnect:
docker exec cln2 cli connect "$(docker exec cln cli getinfo | jq -r .id)@cln:39735"

docker exec cln2 cli xpay <invoice>
```

A successful payment opens the `cln → app` channel. Check it with
`docker exec cln cli listpeerchannels | jq -c '.channels[] | {peer_id, state}'`.

### D.6 Logs

```bash
adb logcat --pid=$(adb shell pidof -s com.greenaddress.greenbits_android_wallet.dev)
adb logcat -d | grep -i -E "greenlight|glclient|electrum|now uses|lsps"
docker logs -f gl-testserver
docker exec cln tail -f /lightningd/lightningd.log
docker logs -f electrs-liquid
```

---

## Part E. Test a feature on another branch

The custom-stack support lives on the `custom-test-network` branch. A feature branch
doesn't have it. On its own, that branch builds an app that talks to Blockstream's
servers and has no testnet Lightning. To test it on the stack, build **feature +
custom stack** on a throwaway branch.

### E.1 Recommended: a worktree per feature

A worktree is a second checkout of the same repository in another folder, so your main
checkout stays untouched.

```bash
cd ~/Documents/green_android
git fetch origin

# Where the feature is. Blockstream's repository needs a remote, one time:
#   git remote add upstream https://github.com/Blockstream/green_android.git
#   git fetch upstream
# Then pick one:
FEATURE=upstream/feat/x                 # a branch on Blockstream's repository
# FEATURE=origin/feat/x                 # a branch on your fork
# git fetch upstream pull/123/head:pr-123 && FEATURE=pr-123      # a GitHub PR
NAME=feat-x                             # short name, used for folder and branch

git worktree add -b test/$NAME ../green_android-$NAME "$FEATURE"
cd ../green_android-$NAME
git merge --no-ff --no-edit origin/custom-test-network
```

Copy the untracked files the build needs. A new worktree doesn't have them:

```bash
cp ../green_android/local.properties .
echo "" >> local.properties                              # in case the file has no final newline
echo "project.name=Green_$NAME" >> local.properties     # distinct name in Gradle / Android Studio
```

Build, install and test exactly as in Parts C and D:

```bash
./gradlew :androidApp:installDevelopmentDebug   # first build also fetches GDK binaries
maestro/custom-stack/run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data
```

**Merge conflicts.** The feature may change the same files as the custom stack. Likely
ones:

| File | How to resolve |
|---|---|
| `gradle/libs.versions.toml` | Keep the feature's versions, except `blockstream-glsdk = "0.3.0-testnet"`. If the feature moves to a newer glsdk, you need a testnet build of that version (Part F, from the new tag) |
| `gradle/verification-metadata.xml` | Keep both sides' `<component>` entries. If unsure, take the feature's file and run the command in C.4 |
| `data/.../di/Koin.kt`, `GdkSession.kt`, `Gdk.kt`, `KoinAndroid.kt` | Keep the feature's logic and add the custom-stack lines back. They're small, self-contained blocks |

After resolving: `git add <files> && git commit --no-edit`. Then check C.5 before testing.

**Update** after the feature gets new commits:

```bash
cd ~/Documents/green_android-$NAME
git fetch upstream origin
git merge "$FEATURE"            # the custom stack is already merged in
```

**Clean up** when done:

```bash
cd ~/Documents/green_android
git worktree remove ../green_android-$NAME
git branch -D test/$NAME
```

### E.2 Quick alternative: no worktree

Faster for a short look, but it uses your main checkout. Commit or stash your work first.

```bash
cd ~/Documents/green_android
git switch -c test/feat-x upstream/feat/x
git merge --no-ff --no-edit origin/custom-test-network
./gradlew :androidApp:installDevelopmentDebug
# ... test ...
git switch custom-test-network && git branch -D test/feat-x
```

### E.3 Things that hold for every branch

- **There's one app on the device.** Every branch installs as
  `com.greenaddress.greenbits_android_wallet.dev`, so the last install wins. If the
  other branch changed the database or settings format, reset with `run.sh` instead of
  upgrading in place.
- **Wallets and the server.** A wallet keeps its Lightning node only while gl-testserver
  hasn't restarted (B.4).
- **Android Studio.** Open each worktree as its own project. `project.name` keeps their
  names and Gradle caches apart.
- **Disk.** Each worktree has its own `build/` folders (several GB). Remove worktrees
  you no longer need.

---

## Part F. Build glsdk 0.3.0-testnet

Do this when `~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/` is missing
(A.5).

### F.1 What it is

`0.3.0-testnet` is **upstream glsdk 0.3.0** (tag `gl-sdk-v0.3.0` of
`Blockstream/greenlight`) **plus a small patch**, kept in this repository at
`maestro/custom-stack/glsdk-0.3.0-testnet.patch`:

| File | Change |
|---|---|
| `libs/gl-sdk/src/lib.rs` | Adds `Network.TESTNET`. Signet uses the same address and key encoding |
| `libs/gl-sdk/src/node.rs` | A `TESTNET` node accepts signet invoices (`lntbs…`) |
| `libs/gl-sdk-cli/src/util.rs` | The CLI accepts `testnet` and `signet` |
| `libs/gl-sdk-android/gradle.properties` | `libraryVersion=0.3.0-testnet`, so it can't be mistaken for the real 0.3.0 |

You don't need a fork: clone upstream, check out the tag, apply the patch. Don't build
glsdk from `enaples/greenlight`'s `signet-integration` or `working-with-signet` branches:
those are for gl-testserver, not for the library the app uses.

There are two ways to get it. **Option A** is faster if another machine already has it.

### F.2 Option A: copy it from a machine that has it

On the machine that has it:

```bash
cd ~/.m2/repository
tar -czf ~/glsdk-0.3.0-testnet.tgz com/blockstream/glsdk*/0.3.0-testnet
```

Copy `~/glsdk-0.3.0-testnet.tgz` over, then on the new machine:

```bash
mkdir -p ~/.m2/repository
tar -C ~/.m2/repository -xzf ~/glsdk-0.3.0-testnet.tgz
ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/
```

A build from macOS has five folders (`glsdk`, `glsdk-android`, `glsdk-jvm`,
`glsdk-iosarm64`, `glsdk-iossimulatorarm64`). A build from Linux has the first three. Either
works for the Android app. Go back to A.6.

### F.3 Option B, step 1: install the toolchain (one time)

The library is Rust compiled for four Android ABIs, plus Kotlin bindings generated by
UniFFI. It takes 30–60 minutes the first time.

**Linux (Debian/Ubuntu):**

```bash
sudo apt install build-essential protobuf-compiler git curl
# Task runner (https://taskfile.dev), installed to ~/.local/bin (must be on your PATH)
sh -c "$(curl --location https://taskfile.dev/install.sh)" -- -d -b ~/.local/bin
```

**macOS:** install Xcode (the full app, not only the Command Line Tools; publishing on a
Mac also builds the iOS targets), then:

```bash
xcode-select -p                  # must print /Applications/Xcode.app/Contents/Developer
brew install go-task protobuf
```

**Both:**

```bash
# Rust. Upstream CI uses 1.88.0; a newer stable works too. Skip the install if rustup exists.
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source "$HOME/.cargo/env"
rustup target add aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android
# macOS only, for the iOS targets:
# rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios

# Cross-compiling helper, the same version as upstream CI
cargo install cargo-ndk --version 3.5.4

# Kotlin bindings generator, the version the upstream build uses
cargo install --bin gobley-uniffi-bindgen gobley-uniffi-bindgen@0.3.7

# Android NDK (or Android Studio → SDK Tools → NDK (Side by side))
sdkmanager "ndk;30.0.16248370"
```

Check: `task --version`, `protoc --version`, `cargo ndk --version`, and
`ls $ANDROID_HOME/ndk/` lists the NDK version.

### F.4 Option B, step 2: get the source and apply the patch

Use a **separate** clone. Don't reuse `~/Documents/greenlight`, which is on a
gl-testserver branch.

```bash
cd ~/Documents
git clone https://github.com/Blockstream/greenlight.git greenlight-glsdk-testnet
cd greenlight-glsdk-testnet

git switch -c glsdk-0.3.0-testnet gl-sdk-v0.3.0
git apply ~/Documents/green_android/maestro/custom-stack/glsdk-0.3.0-testnet.patch
git diff --stat              # 4 files changed, 11 insertions(+), 3 deletions(-)
git commit -am "glsdk: TESTNET network for the custom stack"
```

The commit keeps the patch safe from a `git checkout .` or `git stash`. If `git apply`
fails, you're not on the tag: `git switch -c glsdk-0.3.0-testnet gl-sdk-v0.3.0` must run
on a clean clone.

### F.5 Option B, step 3: build the native libraries and bindings

```bash
cd ~/Documents/greenlight-glsdk-testnet
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/30.0.16248370"      # your NDK version
echo "sdk.dir=$ANDROID_HOME" > libs/gl-sdk-android/local.properties
```

**macOS:** one command does everything (it's what upstream CI runs):

```bash
task build:kotlin
```

**Linux:** `task build:kotlin` also builds the iOS targets, which needs Xcode, so it
fails. Run its Android steps yourself:

```bash
# 1. libglsdk.so for the four Android ABIs
task build:android

# 2. Kotlin bindings
gobley-uniffi-bindgen --config ./libs/gl-sdk/uniffi.kotlin-multiplatform.toml \
  --library ./target/aarch64-linux-android/debug/libglsdk.a \
  --out-dir target/release/kotlin-multiplatform
cp -a target/release/kotlin-multiplatform/* libs/gl-sdk-android/lib/src/

# 3. The NDK's C++ runtime next to each libglsdk.so
SYSROOT="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib"
JNI=libs/gl-sdk-android/lib/src/androidMain/jniLibs
cp "$SYSROOT/aarch64-linux-android/libc++_shared.so" "$JNI/arm64-v8a/"
cp "$SYSROOT/arm-linux-androideabi/libc++_shared.so" "$JNI/armeabi-v7a/"
cp "$SYSROOT/i686-linux-android/libc++_shared.so"    "$JNI/x86/"
cp "$SYSROOT/x86_64-linux-android/libc++_shared.so"  "$JNI/x86_64/"
```

The first build compiles the whole Rust dependency tree once per ABI and takes a while.
Check the result (both OSes):

```bash
ls libs/gl-sdk-android/lib/src/androidMain/jniLibs/*/
# 4 folders, each with libglsdk.so and libc++_shared.so
grep -c TESTNET libs/gl-sdk-android/lib/src/commonMain/kotlin/com/blockstream/glsdk/glsdk.common.kt
# must print a number greater than 0
```

All generated files are gitignored. `git status` may show `Cargo.lock` as modified. That's
harmless.

### F.6 Option B, step 4: publish to `~/.m2`

```bash
cd ~/Documents/greenlight-glsdk-testnet/libs/gl-sdk-android
./gradlew :lib:publishToMavenLocal
ls ~/.m2/repository/com/blockstream/glsdk-android/0.3.0-testnet/
```

Publishing to Maven Local skips GPG signing, so you don't need a key. JDK 17 works. On
Linux, Gradle warns that iOS targets are disabled. That's expected.

### F.7 Build the app against it

Nothing changes in green_android's Gradle files: `gradle/libs.versions.toml` already asks
for `0.3.0-testnet`, and the root `build.gradle.kts` includes `mavenLocal()`.

- The first build fails with `Dependency verification failed` on
  `glsdk-android-0.3.0-testnet`. That's expected: record your checksum as in **C.4**.
- After you republish the same version (you changed glsdk and rebuilt), Gradle may keep
  the old copy. Build once with `--refresh-dependencies`, and record the checksum again.
- `Unresolved reference 'TESTNET'` in `Koin.kt` means the published library doesn't have
  the patch. Go back to F.4 and check `git log -1` in the glsdk clone.

Go back to A.6.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `run.sh: adb not found` or `no device` | `ANDROID_HOME` unset, or the emulator isn't booted | Set `ANDROID_HOME` (A.1). Wait for `sys.boot_completed` (D.2) |
| `run.sh: the app cannot reach STACK_..._ELECTRUM=10.0.2.2:...` (or a LAN IP) | The app can't use `10.0.2.2` or LAN IPs | Set every host in `local.properties` to `localhost` (C.2), rebuild (C.4), run again |
| `run.sh: the app cannot reach STACK_LIQUID_ELECTRUM=localhost:60701` | `electrs-liquid` isn't running | B.3. Check with `curl -s localhost:3030/blocks/tip/height` |
| `run.sh: the app cannot reach STACK_BITCOIN_ELECTRUM=localhost:60501` | `electrs-blockstream` isn't running | `docker compose up -d electrs-blockstream` |
| `run.sh: no …/metadata.json: gl-testserver is not ready` | The scheduler hasn't started yet | Wait for `healthy` (B.4). Liquid-only tests can run without certificates: `./run.sh "" liquid_receive.yaml` |
| `adb: error: failed to read all of '…/nobody-key.pem': Permission denied` | Linux: the certificates belong to root. An old `run.sh` pushed them directly | Use the current `run.sh`, which copies them from the container |
| `run.sh: … is not installed` | No development build on the device | C.4 |
| Wallet creation hangs right after `run.sh` | The installed build is older than your `local.properties` | Install first, then `run.sh` (D.3) |
| Testnet wallet never syncs, balance stays empty | Electrum unreachable from the app | Run `run.sh` again: step 4 tells you which server and why |
| Liquid balance or transactions missing, Bitcoin fine | `electrs-liquid` indexes an old chain, or Liquid isn't mining | Recreate `electrs-liquid` with its volume removed (B.3). Check `liquid_miner.sh` is running: `pgrep -af liquid_miner` |
| App crashes on launch after a `local.properties` change | Partial Liquid configuration | Set `STACK_LIQUID_ELECTRUM`, `_POLICY_ASSET` and `_GENESIS_HASH` together, or none |
| "Enable Lightning" fails, connection refused or timeout | `adb reverse` rules lost (emulator or adb restart) | Run `run.sh` again, or the loop in D.3. Check `adb reverse --list` |
| "Enable Lightning" fails, TLS or certificate error | Certificates from an older gl-testserver run, or `GL_ADVERTISE_HOST` isn't `localhost` | Fix `.env` (B.1), `docker compose up -d gl-testserver`, then `run.sh` |
| Lightning worked before, fails now | gl-testserver restarted and forgot the node | `run.sh` (full reset) |
| App says it can't find any LSP for a JIT channel | The app's Greenlight node isn't connected to `cln` | Check `docker logs gl-testserver 2>&1 \| grep lsp-connect` (B.4). No `lsp-connect` lines: the image predates the watcher, so run `docker compose build --no-cache gl-testserver && docker compose up -d gl-testserver`, then `run.sh`. `(retrying)` lines: keep the app open, since the connect needs its signer |
| JIT channel never opens, payment fails | gl-testserver uses the wrong LSP: a stale `GL_LSP` in `.env`, or it started before `cln` | Fix `.env` (B.1), `docker compose restart gl-testserver`, check the LSP line (B.4), then `run.sh` |
| `cln` exits: `bind-addr=<id>:39735: Unable to parse address` | An old `lightning.conf` bound to a removed container's hostname | Update `bitcoin-testing-tools` (the entrypoint now rewrites `bind-addr`), then `docker compose build cln && docker compose up -d cln cln2` |
| `xpay`: `unknown_next_peer for the invoice's route hint`, and `cln`'s log shows `No peer channel with scid=…` | `cln` runs the released LSPS2 service, which doesn't intercept the payment, in place of the MPP one the stack builds | Update `bitcoin-testing-tools` (the Dockerfile now installs the MPP plugin over the released one), then `docker compose build cln && docker compose up -d cln cln2`. Check: `docker exec cln cli listconfigs \| jq '.configs["dev-lsps2-collect-timeout"]'` isn't `null` |
| `xpay`: `Could not find a usable set of paths` right after `cln` restarted | `cln2` isn't connected to `cln`: it retries `cln`'s old address | `docker exec cln2 cli connect "$(docker exec cln cli getinfo \| jq -r .id)@cln:39735"` |
| `xpay`: `Unknown source node <cln id>` | Paid from the LSP itself | Pay from `cln2` through its channel to `cln` (D.5) |
| Invoice expired before paying | Invoices last about 1 hour | Create a new one with `lightning_receive.yaml` |
| No Lightning option in the testnet wallet | Not a `development` build, or blank `STACK_GL_SCHEDULER` | Check `BuildConfig` (C.5). Use `installDevelopmentDebug` |
| Gradle: `Could not resolve … maven.pkg.jetbrains.space` | JetBrains Space is shut down | Remove that `maven(...)` line from the root `build.gradle.kts` |
| `Could not find com.blockstream:glsdk:0.3.0-testnet` | Missing from `~/.m2` | Part F |
| `Dependency verification failed` on `glsdk*-0.3.0-testnet` | glsdk was built on this machine | Expected. Record the checksum (C.4) |
| `Dependency verification failed` on anything else | A dependency changed, often after a merge | Check the change is intended, then the command in C.4 |
| `Unresolved reference 'TESTNET'` in `Koin.kt` | The glsdk in `~/.m2` lacks the patch | F.4–F.6, then build with `--refresh-dependencies` |
| `task build:kotlin` fails on Linux (`lipo`, `apple-ios`) | It also builds iOS, which needs a Mac | Use the Linux steps in F.5 |
| `task build:…`: `libc++_shared.so: No such file` | `ANDROID_NDK_HOME` unset or wrong | `export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/<version>"` (F.5) |
| Emulator very slow, or `KVM is not found` (Linux) | No hardware acceleration | A.4 |
| Emulator stalls, Electrum timeouts after about 90 s, but `run.sh` step 4 passed | The computer is out of memory | `./gradlew --stop` after installing, close Android Studio if you use the CLI emulator, stop unused containers, then cold-boot (D.2) |

---

## Quick reference (every session)

```bash
# 1. Stack
cd ~/Documents/bitcoin-testing-tools
docker compose up -d
docker start liquid1 liquid2 liquid3 liquid4 liquid5 electrs-liquid
pgrep -f liquid_miner.sh >/dev/null || nohup ./liquid_miner.sh &
docker inspect -f '{{.State.Health.Status}}' gl-testserver        # wait for: healthy

# 2. Emulator
emulator -avd Stack_API_36 &
adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = "1" ]; do sleep 2; done

# 3. Build and install (after any code or STACK_* change)
cd ~/Documents/green_android
./gradlew :androidApp:installDevelopmentDebug

# 4. Reset app, push certificates, create wallet, enable Lightning
maestro/custom-stack/run.sh ~/Documents/bitcoin-testing-tools/gl-testserver/data enable_lightning.yaml

# Feature branch in a worktree (Part E)
git worktree add -b test/feat-x ../green_android-feat-x upstream/feat/x
cd ../green_android-feat-x && git merge --no-ff --no-edit origin/custom-test-network
cp ../green_android/local.properties . && printf '\nproject.name=Green_feat-x\n' >> local.properties
```
