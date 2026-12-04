// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";

/// @notice Shared message binding for issuer-owned verifiers.
/// @dev The verifier recomputes the full MessageV1 hash and binds the destination chain to this verifier.
abstract contract VerifiedTermsMessageBinding {
  error ZeroLocalChainSelector();
  error InvalidDestChain(uint64 expected, uint64 actual);
  error InvalidMessageHash(bytes32 expected, bytes32 actual);

  /// @notice CCIP selector of the chain where this verifier is deployed.
  uint64 public immutable i_localChainSelector;

  constructor(
    uint64 localChainSelector
  ) {
    if (localChainSelector == 0) revert ZeroLocalChainSelector();
    i_localChainSelector = localChainSelector;
  }

  /// @notice Recomputes the full MessageV1 hash and binds the destination chain to this verifier.
  /// @dev This is the verifier-side trust boundary: a compromised OffRamp cannot supply a message that does not
  /// match the signed hash or that targets another chain's verifier.
  function _validateMessageBinding(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId
  ) internal view {
    if (message.destChainSelector != i_localChainSelector) {
      revert InvalidDestChain(i_localChainSelector, message.destChainSelector);
    }

    bytes32 expectedHash = keccak256(MessageV1Codec._encodeMessageV1(message));
    if (expectedHash != messageId) revert InvalidMessageHash(expectedHash, messageId);
  }
}
