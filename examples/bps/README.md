# BPS fee verifier with verified terms

`BpsFeeBaseVerifier` is a worked example of composing two pieces:

- the BPS fee policy, `fee = transferValueUSD * feeBps` clamped to
  `[minFeeUSDCents, capUSDCents]`, and
- the [`verified-terms`](../../src/verified-terms/) release-or-mint flow.

The fee surface matches `BpsFeeCommitteeVerifier`. The difference is that this verifier
inherits `BaseVerifier` directly, so it can record the approved release-or-mint terms in
`verifyMessage` for a destination pool hook to consume.

## Layout

| Path | Purpose |
|---|---|
| `src/bps/` | `BpsFeeCommitteeVerifier`, `BpsFeeBaseVerifier`, `BpsFeeConfig`, and the interface. |
| `src/price-adapters/` | `IPriceAdapter` plus the wstETH L1 and L2 adapters. |
| `src/lib/` | `BpsConfigLib` and `PriceAdapterLib`, the BPS config and record helpers. |
| `script/` | Deploy and configure scripts for the BPS verifier and price adapters. |
| `test/` | BPS tests and mocks. |

The generic kit stays in `src/verified-terms/`, `src/delegated-minter/`, and `src/lib/`.
The BPS example uses relative imports into those folders.

## Run the tests

```bash
FOUNDRY_PROFILE=bps forge test
```

The `bps` profile in [`foundry.toml`](../../foundry.toml) points `src`, `test`, and `script`
at this folder and keeps the kit's compiler settings. The default profile does not compile
the example.

## Flow

1. The source verifier prices the transferred tokens with the registered
   `IPriceAdapter` contracts and charges the BPS fee on the source chain.
2. `verifyMessage` validates the committee signatures and the lane, then records one
   pending `ReleaseOrMintTerms` hash bound to the full `MessageV1` and the local chain.
3. The destination pool hook calls `consumeReleaseOrMint` with the release payload.
   The hook owns the durable replay map.
4. Data-only messages skip the pending record.

## Deploying

This example is not wired into `make deploy-bps-verifier`, which deploys
`BpsFeeCommitteeVerifier`. Deploy `BpsFeeBaseVerifier` the same way and register it
behind the `VersionedVerifierResolver` with its own `versionTag`. Configure the fee
policy, price adapters, and the destination hook consumer as described in
[Deploying](../../docs/src/deploy.md) and [Verified terms](../../docs/src/verified-terms.md).

The operator tooling for this verifier lives outside this repository. The contracts here
are a reference, not a deployment record.

## Deploy and configure

Run the example targets from the repository root so the `config/` paths resolve:

```bash
make -f examples/bps/Makefile deploy-bps-committee-verifier CHAIN=sepolia TAG=0x00020001 RPC_URL=$SEPOLIA_RPC_URL
make -f examples/bps/Makefile deploy-bps-base-verifier     CHAIN=sepolia TAG=0x00030001 RPC_URL=$SEPOLIA_RPC_URL
make -f examples/bps/Makefile deploy-price-adapter        CHAIN=sepolia TOKEN=<wstETH> RPC_URL=$SEPOLIA_RPC_URL
make -f examples/bps/Makefile apply-bps-config            CHAIN=sepolia TAG=0x00020001 RPC_URL=$SEPOLIA_RPC_URL OUTPUT_MODE=SAFE SAFE_ADDRESS=0x...
```

`apply-bps-config` registers the recorded price adapters, each lane's `bpsFeeConfig`, and
`requireAllTokensPriced`. Run it after `apply-remote-config`. To retire a token:

```bash
make -f examples/bps/Makefile remove-price-adapter CHAIN=sepolia TOKEN=<wstETH> RPC_URL=$SEPOLIA_RPC_URL OUTPUT_MODE=SAFE SAFE_ADDRESS=0x...
```

The BPS keys are optional additions to the generic config:

- `config/operator/lanes/<lane>.json` → `bpsFeeConfig`: `enabled`, `feeBps`,
  `minFeeUSDCents`, `capUSDCents`. Absent means the flat `remoteChainConfig.feeUSDCents`.
- `config/operator/chains/<alias>.json` → `verifiers[].requireAllTokensPriced`: when true,
  `getFee` reverts for a token with no registered adapter.
- `config/operator/chains/<alias>.json` → `priceAdapters[]`: one entry per token, with the
  constructor arguments of `WstETHUSDPriceAdapter` or `WstETHUSDL2PriceAdapter`.
- `config/deployments/<alias>.json` → `priceAdapters[]`: written by `deploy-price-adapter`.

## Checks

```bash
make -f examples/bps/Makefile validate-bps-config
make -f examples/bps/Makefile drift-bps CHAIN=sepolia RPC_URL=$SEPOLIA_RPC_URL
make -f examples/bps/Makefile snapshot-bps CHAIN=sepolia RPC_URL=$SEPOLIA_RPC_URL
make -f examples/bps/Makefile verify-bps CHAIN=sepolia
```

`validate-bps-config` checks the BPS keys without RPC. `drift-bps` and `snapshot-bps` add
the BPS checks and fields to the generic `script/governance` scripts. `verify-bps` extends
`script/deploy/verify.sh` with the example's contract-to-source map.
