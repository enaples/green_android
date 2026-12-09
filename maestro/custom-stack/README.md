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

The testserver hands the app the address of its Greenlight nodes, so start it with an
address the device can reach: `GL_ADVERTISE_HOST=<host> docker compose up -d gl-testserver`.

## Run

```bash
./run.sh ~/Downloads/gl-client-bundle.tgz            # reset app, push certs, default flows
./run.sh ~/Downloads/gl-client-bundle.tgz flow.yaml  # reset app, push certs, given flows
maestro test flow.yaml                               # current app state, no reset
```

Default flows: `liquid_receive.yaml`, `enable_lightning.yaml`. Since `run.sh` resets the
app, it always runs `create_testnet_wallet.yaml` first. The other flows start from
`open_wallet.yaml` (launch, PIN login, back to the wallet home), so they also run on
their own with `maestro test` against an existing wallet.

The bundle holds the testserver's `client.env` and certificates. Every testserver
restart creates new certificates and forgets its nodes, so build a new bundle and
rerun `run.sh` after each restart.

## Lightning receive

The Greenlight node registered by `enable_lightning.yaml` has no channels, so it
cannot create invoices yet. Open one from `cln` on the stack machine, keeping the app
open on the wallet: the node needs its signer to accept the channel.

```bash
# Connect the most recently started Greenlight node to cln. Greenlight nodes run
# --offline, so the connection has to come from the node side.
CLN_ID=$(docker exec cln cli getinfo | jq -r .id)
docker exec -i gl-testserver python - "$CLN_ID@cln:39735" <<'EOF'
import glob, os, sys
from pyln.client import LightningRpc
sock = max(glob.glob("/tmp/**/node-*/signet/lightning-rpc", recursive=True), key=os.path.getmtime)
rpc = LightningRpc(sock)
rpc.connect(sys.argv[1])
print(rpc.getinfo()["id"])
EOF

# Fund a channel to the printed node id, then wait for it to confirm
docker exec cln cli fundchannel <greenlight_node_id> 1000000
```

Once the channel is active, create an invoice and pay it from `cln2`:

```bash
maestro test lightning_receive.yaml
docker exec cln2 cli xpay <invoice>
```
