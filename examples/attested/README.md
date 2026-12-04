# Attested verifier

An issuer-attested CCV for token lanes, built on the kit's `DelegatedMinterVerifier`.
The issuer signs the CCIP message; this verifier checks the signer quorum and the lane,
then delegates the token movement to an issuer-provided `ITokenMessenger`. The messenger
owns the durable replay guard.

This is the generic shape of the BitGo bridge: the issuer keeps the token contracts, the
attestation format, and the burn/mint calls. The verifier only gates and validates.

## Layout

| Path | Purpose |
|---|---|
| `src/components/AttestedVerifier.sol` | The verifier. Extends the kit `DelegatedMinterVerifier` and `SignatureQuorumValidator`. |
| `src/components/AttestedTokenPool.sol` | Concrete `AttestedTokenPool`; the generic behavior is the kit `DelegatedMinterTokenPool`. |
| `src/delegated-minter/interfaces/ITokenMessenger.sol` | The burn/mint surface the issuer implements (kit module). |
| `script/deploy/DeployAttestedVerifier.s.sol` | Deploys the verifier and records it. |
| `test/AttestedVerifier.t.sol` | Source burn, destination mint, signer quorum, lane bounds, and pool tests. |

The generic base verifier and pool are kit modules under `src/delegated-minter`; this
folder holds the attested implementation and its runnable example.

## Flow

1. On the source chain, the OnRamp calls `forwardToVerifier`. The verifier checks the
   lane's source pool, token, amount bounds, and decimals, approves the messenger, and calls
   `burn`.
2. On the destination chain, the OffRamp calls `verifyMessage` with
   `[versionTag][attestationLength][attestation][signatureLength][signatures]`.
3. The verifier checks the attestation against the full `MessageV1` binding and the lane,
   validates the signer quorum over `keccak256(abi.encode(versionTag, attestation))`, then
   calls `mint` on the messenger.
4. The messenger records the message ID. The verifier does not keep a second replay map.

The signature quorum uses the kit's `SignatureQuorumValidator`; signatures are 64 bytes
(`r || s`, `v = 27`) and must be ordered by signer address.

## Run the tests

```bash
FOUNDRY_PROFILE=attested forge test
```

The `attested` profile in [`foundry.toml`](../../foundry.toml) points `src` at `examples/attested/src` and `test`/`script` at this folder, keeping the kit's compiler settings.

## Deploy

```bash
make -f examples/attested/Makefile deploy-attested-verifier \
  CHAIN=sepolia TAG=0x00030001 RPC_URL=$SEPOLIA_RPC_URL MESSENGER=0x...
```

The deploy records `"contract": "AttestedVerifier"`. `verify-attested` extends the kit's
`verify.sh` with the source map.

After the deploy, the owner configures:

- the remote chain configs (`applyRemoteChainConfigUpdates`),
- the signer quorum (`applySignatureConfigs`),
- the lanes (`applyLaneConfigUpdates`).

The lane config binds `sourcePool`, `destPool`, `token`, decimals, and amount bounds.
Source and local decimals must match; the kit's lane validation enforces it. The messenger is
token-specific: the verifier passes the lane's amount and message ID, not the token.

## Adapting an issuer

Implement `ITokenMessenger` in the issuer's token contracts. `burn` moves the source
tokens out of the verifier flow; `mint` delivers them on destination. The messenger must
consume the message ID once, because the verifier does not.

For the BitGo production shape, the same verifier pattern is used with the BitGo
messenger, Factory, and SCC. Those are issuer-specific and stay in the BitGo kit.

## Governance

The generic `DriftCheck` and `SnapshotOperator` targets assume the `CommitteeVerifier`
surface (`getDynamicConfig`, finality, and the committee configure calls). The attested
verifier is not a `CommitteeVerifier`; use its tests and the issuer's own checks. The
deployment record and `verify-attested` still work.
