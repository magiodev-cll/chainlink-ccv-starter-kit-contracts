// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

/// @notice Shared lane-config validation for verified-terms verifiers.
library VerifiedTermsLaneValidation {
  error InvalidLaneConfig();
  error MixedDecimalsNotSupported(uint8 sourceDecimals, uint8 localDecimals);

  function validate(
    bool enabled,
    address sourcePool,
    address destPool,
    address token,
    uint8 tokenDecimals,
    uint8 localTokenDecimals,
    uint256 minAmount,
    uint256 maxAmount
  ) internal pure {
    if (tokenDecimals > 77 || localTokenDecimals > 77) revert InvalidLaneConfig();
    if (localTokenDecimals != tokenDecimals) {
      revert MixedDecimalsNotSupported(tokenDecimals, localTokenDecimals);
    }
    if (enabled) {
      if (sourcePool == address(0) || destPool == address(0) || token == address(0)) {
        revert InvalidLaneConfig();
      }
      if (maxAmount != 0 && maxAmount < minAmount) revert InvalidLaneConfig();
    }
  }
}
