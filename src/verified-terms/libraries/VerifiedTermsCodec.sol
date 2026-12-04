// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {IVerifiedTermsVerifier} from "../interfaces/IVerifiedTermsVerifier.sol";

/// @notice Canonical terms encoding shared by the verifier and the pool hook.
library VerifiedTermsCodec {
  function build(
    uint64 sourceChainSelector,
    address sourcePool,
    address destPool,
    address originalSender,
    uint256 sourceAmount,
    uint256 localAmount,
    address recipient,
    bytes4 finality,
    address localToken
  ) internal pure returns (IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms) {
    terms = IVerifiedTermsVerifier.ReleaseOrMintTerms({
      sourceChainSelector: sourceChainSelector,
      sourcePool: sourcePool,
      destPool: destPool,
      originalSender: originalSender,
      sourceAmount: sourceAmount,
      localAmount: localAmount,
      recipient: recipient,
      finality: finality,
      localToken: localToken
    });
  }

  function hash(
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms
  ) internal pure returns (bytes32) {
    return keccak256(abi.encode(terms));
  }
}
