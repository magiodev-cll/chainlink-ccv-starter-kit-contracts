// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice The token movement the issuer keeps when it delegates verification to
///         {AttestedVerifier}.
/// @dev The verifier gates the message and validates the issuer attestation. The mover
///      owns the token calls and the durable replay guard.
interface IIssuerTokenMover {
  /// @notice Move the source tokens out of the pool/verifier flow.
  function burn(uint64 destChainSelector, address token, uint256 amount, bytes32 messageId) external;

  /// @notice Deliver the destination tokens to the recipient.
  function mint(
    uint64 sourceChainSelector,
    address token,
    address recipient,
    uint256 amount,
    bytes32 messageId
  ) external;
}
