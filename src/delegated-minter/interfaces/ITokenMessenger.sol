// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice The token movement the issuer keeps when it delegates verification to
///         {AttestedVerifier}.
/// @dev The verifier gates the message and validates the issuer attestation. The messenger
///      owns the token calls and the durable replay guard.
interface ITokenMessenger {
  /// @notice Move the source tokens out of the pool/verifier flow.
  /// @dev The lane config binds the token; the messenger is the issuer's token-specific gateway.
  function burn(
    uint64 destChainSelector,
    uint256 amount,
    bytes32 messageId
  ) external;

  /// @notice Deliver the destination tokens to the recipient.
  function mint(
    uint64 sourceChainSelector,
    address recipient,
    uint256 amount,
    bytes32 messageId
  ) external;
}
