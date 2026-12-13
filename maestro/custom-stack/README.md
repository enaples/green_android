# Custom stack flows

Maestro flows for the development build running against the self-hosted stack
(Greenlight testserver on a custom signet, Elements chain as Liquid testnet),
configured through the `STACK_*` entries of `local.properties`.

## Configuration

`local.properties`, development flavor only. A blank `STACK_GL_SCHEDULER` turns the
whole stack off.

```properties
STACK_GL_SCHEDULER=https://<host>:2601
# Signet, optional: blank keeps Blockstream's public testnet
STACK_BITCOIN_ELECTRUM=<host>:60501
STACK_BITCOIN_EXPLORER=http://<host>:8080
# Elements chain with Liquid testnet prefixes, optional: all three or none
STACK_LIQUID_ELECTRUM=<host>:60701
STACK_LIQUID_POLICY_ASSET=<asset id>
STACK_LIQUID_GENESIS_HASH=<block 0 hash>
STACK_LIQUID_EXPLORER=http://<host>:9090
```

Electrum servers are plain TCP. With a custom chain configured, testnet wallets do not get
Blockstream's multisig or AMP 2 accounts for that chain.

All hosts must be `localhost`: `run.sh` forwards each port with `adb reverse`, and apps on
the emulator can't reach `10.0.2.2`. Start the testserver with
`GL_ADVERTISE_HOST=localhost` (the stack's `.env`). See `GUIDE.md` for the whole setup.

## Run

```bash
DATA=~/Documents/bitcoin-testing-tools/gl-testserver/data
./run.sh "$DATA"                     # reset app, push certs, default flows
./run.sh "$DATA" flow.yaml           # reset app, push certs, given flows
./run.sh --setup-only "$DATA"        # reset app, push certs, no flows (Maestro Studio)
maestro test flow.yaml               # current app state, no reset
```

Default flows: `liquid_receive.yaml`, `enable_lightning.yaml`. Since `run.sh` resets the
app, it always runs `create_testnet_wallet.yaml` first (PIN 111111). The other flows start
from `open_wallet.yaml` (launch, PIN login, back to the wallet home), so they also run on
their own with `maestro test` against an existing wallet.

`run.sh` also accepts a `gl-client-bundle.tgz` in place of the data folder. Every
testserver restart creates new certificates and forgets its nodes, so rerun `run.sh` after
each restart.

## Lightning receive

gl-testserver connects the app's Greenlight node to `cln`, the LSP (`lsp-connect.py` in
the stack). `cln` opens a JIT channel when a payment for the node arrives, so pay from
`cln2`, which has a channel to `cln`. Keep the app open on the invoice screen: its signer
must approve the channel.

```bash
maestro test lightning_receive.yaml
docker exec cln2 cli xpay <invoice>
```

`GUIDE.md` (D.5) covers the one-time `cln2 → cln` channel.
