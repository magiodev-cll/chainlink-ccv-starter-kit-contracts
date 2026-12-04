// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {IVerifiedTermsVerifier} from "../interfaces/IVerifiedTermsVerifier.sol";
import {VerifiedTermsCodec} from "../libraries/VerifiedTermsCodec.sol";
import {VerifiedTermsMessageBinding} from "./VerifiedTermsMessageBinding.sol";

/// @notice Shared pending-terms store and message binding for issuer-owned verifiers.
/// @dev The inheriting verifier records the terms after its own proof checks. The pool hook consumes them.
abstract contract VerifiedTermsVerifier is IVerifiedTermsVerifier, VerifiedTermsMessageBinding {
  error ZeroConsumer();
  error CallerNotConsumer(address caller);
  error NoPendingReleaseOrMint();
  error InvalidReleaseOrMintTerms();
  error InvalidTokenDecimals();

  event ConsumerSet(address indexed consumer);
  event ReleaseOrMintPending(
    bytes32 indexed messageId,
    uint64 indexed sourceChainSelector,
    address indexed recipient,
    uint256 sourceAmount,
    bytes32 termsHash
  );

  struct PendingReleaseOrMint {
    bytes32 termsHash;
    bytes32 messageId;
    bool exists;
  }

  /// @notice The only address allowed to consume the pending terms. Set to the destination pool hook.
  address public consumer;

  /// @dev Packed with `consumer` so an existence flag does not cost its own slot.
  bool internal s_pendingExists;

  /// @dev The OffRamp must verify and release in one transaction; a later record overwrites these slots.
  bytes32 internal s_pendingTermsHash;
  bytes32 internal s_pendingMessageId;

  constructor(
    uint64 localChainSelector
  ) VerifiedTermsMessageBinding(localChainSelector) {}

  /// @notice Sets the consumer that can consume the pending terms.
  /// @dev The inheriting verifier must restrict this call to its owner or admin.
  function _setConsumer(
    address newConsumer
  ) internal {
    if (newConsumer == address(0)) revert ZeroConsumer();
    consumer = newConsumer;
    emit ConsumerSet(newConsumer);
  }

  /// @notice Records the terms the verifier approved for a release or mint.
  /// @dev A later record overwrites the previous one. Verify and release run in the same execution.
  function _recordPendingReleaseOrMint(
    ReleaseOrMintTerms memory terms,
    bytes32 messageId
  ) internal {
    bytes32 termsHash = VerifiedTermsCodec.hash(terms);
    s_pendingTermsHash = termsHash;
    s_pendingMessageId = messageId;
    s_pendingExists = true;
    emit ReleaseOrMintPending(messageId, terms.sourceChainSelector, terms.recipient, terms.sourceAmount, termsHash);
  }

  /// @notice Returns the last verified pending terms hash and message ID.
  function getPendingReleaseOrMint() external view returns (PendingReleaseOrMint memory) {
    return PendingReleaseOrMint({termsHash: s_pendingTermsHash, messageId: s_pendingMessageId, exists: s_pendingExists});
  }

  /// @inheritdoc IVerifiedTermsVerifier
  function consumeReleaseOrMint(
    ReleaseOrMintTerms calldata terms
  ) external virtual override returns (bytes32 messageId) {
    if (msg.sender != consumer) revert CallerNotConsumer(msg.sender);

    if (!s_pendingExists) revert NoPendingReleaseOrMint();
    if (VerifiedTermsCodec.hash(terms) != s_pendingTermsHash) revert InvalidReleaseOrMintTerms();

    messageId = s_pendingMessageId;
    delete s_pendingExists;
    delete s_pendingTermsHash;
    delete s_pendingMessageId;
  }

  /// @notice Converts a source amount to the local token amount.
  /// @dev Rounds down, matching the token pool's conversion.
  function _toLocalAmount(
    uint256 sourceAmount,
    uint8 sourceDecimals,
    uint8 localDecimals
  ) internal pure returns (uint256) {
    if (sourceDecimals == localDecimals) return sourceAmount;

    if (sourceDecimals > localDecimals) {
      uint8 downscale = sourceDecimals - localDecimals;
      if (downscale > 77) revert InvalidTokenDecimals();
      return sourceAmount / (uint256(10) ** downscale);
    }

    uint8 upscale = localDecimals - sourceDecimals;
    if (upscale > 77) revert InvalidTokenDecimals();
    uint256 scale = uint256(10) ** upscale;
    if (sourceAmount > type(uint256).max / scale) revert InvalidTokenDecimals();
    unchecked {
      return sourceAmount * scale;
    }
  }
}
