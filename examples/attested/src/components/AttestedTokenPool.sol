// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";

import {
  DelegatedMinterTokenPool
} from "../../../../src/delegated-minter/components/DelegatedMinterTokenPool.sol";

/// @notice Concrete pool for the attested example. The generic behavior is in
///         {DelegatedMinterTokenPool}; this contract only names the example deployment.
contract AttestedTokenPool is DelegatedMinterTokenPool {
  constructor(
    IERC20 token,
    uint8 localTokenDecimals,
    address verifier,
    address rmnProxy,
    address router
  ) DelegatedMinterTokenPool(token, localTokenDecimals, verifier, rmnProxy, router) {}

  function typeAndVersion() external pure virtual override returns (string memory) {
    return "AttestedTokenPool 1.0.0";
  }
}
