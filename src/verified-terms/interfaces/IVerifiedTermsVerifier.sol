// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

/// @notice Consumes the last verified release-or-mint from the token pool hook.
/// @dev The hook passes the release-or-mint payload; the verifier hashes it, compares the hash with the pending
/// terms hash, and returns the message ID. The verifier must authorize the calling hook and clear the pending record
/// before returning. The hook owns the durable consumed-messageId map.
interface IVerifiedTermsVerifier {
  struct ReleaseOrMintTerms {
    uint64 sourceChainSelector;
    address sourcePool;
    address destPool;
    address originalSender;
    uint256 sourceAmount;
    uint256 localAmount;
    address recipient;
    bytes4 finality;
    address localToken;
  }

  function consumeReleaseOrMint(
    ReleaseOrMintTerms calldata terms
  ) external returns (bytes32 messageId);
}
