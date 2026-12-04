# Delegated minter verifier

The `delegated-minter` module is the issuer-attested token flow. `DelegatedMinterVerifier` builds on the upstream `BaseVerifier` and leaves the issuer payload, proof, token contracts, and replay guard to the concrete verifier.

It supports both token models:

- source lock and destination release;
- source burn and destination mint.

## What the base owns

`DelegatedMinterVerifier` owns:

- the 4-byte verifier version prefix;
- `_onlyOffRamp` and the RMN checks;
- the sender allowlist check in `forwardToVerifier`;
- the full `MessageV1` hash and local-chain binding;
- the non-view `verifyMessage` and `forwardToVerifier` skeletons;
- the `applyRemoteChainConfigUpdates` owner wrapper.

The concrete verifier implements two hooks:

```solidity
function _lockOrBurn(
  MessageV1Codec.MessageV1 calldata message,
  bytes32 messageId,
  address feeToken,
  uint256 feeTokenAmount,
  bytes calldata verifierArgs
) internal virtual returns (bytes memory);

function _releaseOrMint(
  MessageV1Codec.MessageV1 calldata message,
  bytes32 messageId,
  bytes calldata verifierResults
) internal virtual;
```

`_lockOrBurn` runs on source. It can lock the token or burn it.
`_releaseOrMint` runs on destination. It can release the token or mint it, after the issuer-specific proof checks.

## What the issuer owns

The concrete verifier keeps:

- the attestation or proof format;
- the issuer signature or quorum scheme;
- the issuer token contracts and gateways;
- the lane-specific configuration;
- the durable replay guard.

The base is non-view and gated, but it is not the replay guard. The issuer's transmitter, mailbox, or token adapter owns that guard. A second map in the base would duplicate or conflict with it.

## Thin pool

`DelegatedMinterTokenPool` is the matching pool base:

- outbound token movement forwards to the verifier implementation from the resolver;
- inbound token movement is a no-op because the verifier releases or mints;
- `getRequiredCCVs` returns the verifier resolver plus `address(0)`, which expands to the lane's default CCVs.

## Example shape

```solidity
contract ExampleVerifier is DelegatedMinterVerifier {
  constructor(
    string[] memory storageLocations,
    address rmn,
    bytes4 versionTag,
    uint64 localChainSelector
  ) DelegatedMinterVerifier(storageLocations, rmn, versionTag, localChainSelector) {}

  function typeAndVersion() external pure override returns (string memory) {
    return "ExampleVerifier 1.0.0";
  }

  function _lockOrBurn(...) internal override returns (bytes memory) {
    // Lock or burn through the issuer gateway.
  }

  function _releaseOrMint(...) internal override {
    // Verify the issuer payload and release or mint through the issuer gateway.
  }
}
```

## Attested verifier example

[`examples/attested/`](../examples/attested/README.md) is the concrete issuer-attested
implementation on top of this module: signer quorum, lane config, attestation decoding,
and an `ITokenMessenger` seam for the issuer's burn and mint calls. [`examples/attested/`](../examples/attested/README.md) shows
the deploy, tests, and commands.

## Tests

`test/DelegatedMinterVerifier.t.sol` covers the caller gates, the version prefix, the full message binding, the two hooks, the pending terms store, and the thin pool surface.
