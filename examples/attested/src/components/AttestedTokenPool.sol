// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";

import {VerifierOwnedTokenPool} from "../../../../src/delegated-minter/components/VerifierOwnedTokenPool.sol";

/// @notice Example pool for a verifier that owns the token movement. It extends the kit's
///         thin pool and only names the implementation.
contract AttestedTokenPool is VerifierOwnedTokenPool {
  constructor(
    IERC20 token,
    uint8 localTokenDecimals,
    address verifier,
    address rmnProxy,
    address router
  ) VerifierOwnedTokenPool(token, localTokenDecimals, verifier, rmnProxy, router) {}

  function typeAndVersion() external pure override returns (string memory) {
    return "AttestedTokenPool 1.0.0";
  }
}
