# Verified terms

The `verified-terms` module is the hook-based release or mint flow. A verifier records the exact terms it approved, and the destination pool hook consumes them.

## Flow

1. The verifier validates the CCIP message, the issuer proof, and the lane.
2. It records a one-shot `ReleaseOrMintTerms` hash and the message ID.
3. The destination pool hook calls `consumeReleaseOrMint` with the release payload.
4. The hook owns the durable consumed-message map and clears the pending record.

The pending record lives for one execution. The hook's consumed map is the replay guard.

## Contracts

| Contract | Responsibility |
|---|---|
| `IVerifiedTermsVerifier` | `consumeReleaseOrMint` and the canonical `ReleaseOrMintTerms` struct. |
| `VerifiedTermsCodec` | Builds and hashes the terms. |
| `VerifiedTermsLaneValidation` | Shared lane and decimal checks. |
| `VerifiedTermsMessageBinding` | Recomputes the full `MessageV1` hash and binds the local chain. |
| `VerifiedTermsVerifier` | Pending terms store, consumer authorization, and the message binding. |

## Integration

A verifier inherits `VerifiedTermsVerifier` and calls `_recordPendingReleaseOrMint` after its own proof checks. The pool hook calls `consumeReleaseOrMint` and owns the durable replay map. The verifier owner sets the hook as the consumer.

The terms include the source chain, source and destination pools, original sender, source and local amounts, recipient, finality, and local token. The hook and verifier must use the same `VerifiedTermsCodec`.

## BPS fee verifier example

`examples/bps/src/components/BpsFeeBaseVerifier.sol` composes this module with the BPS fee policy
from `examples/bps/src/components/` and `examples/bps/src/libraries/`. It inherits `BaseVerifier` directly, records
the pending terms in `verifyMessage`, and exposes the same committee surface as
`BpsFeeCommitteeVerifier`. See `examples/bps/README.md` for the flow and the deployment
notes.

## Tests

`test/DelegatedMinterVerifier.t.sol` covers the binding, the pending store, consumer authorization, and the exact terms check.

`examples/bps/test/BpsFeeBaseVerifier.t.sol` covers the BPS fee policy and the pending-terms
record on the example verifier.
