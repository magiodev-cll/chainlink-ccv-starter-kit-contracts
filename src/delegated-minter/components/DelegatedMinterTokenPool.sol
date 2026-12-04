// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {
  ICrossChainVerifierResolver
} from "@chainlink/contracts-ccip/contracts/interfaces/ICrossChainVerifierResolver.sol";
import {IPoolV1} from "@chainlink/contracts-ccip/contracts/interfaces/IPool.sol";
import {IPoolV2} from "@chainlink/contracts-ccip/contracts/interfaces/IPoolV2.sol";
import {Pool} from "@chainlink/contracts-ccip/contracts/libraries/Pool.sol";
import {TokenPool} from "@chainlink/contracts-ccip/contracts/pools/TokenPool.sol";
import {ITypeAndVersion} from "@chainlink/contracts/src/v0.8/shared/interfaces/ITypeAndVersion.sol";

import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/utils/SafeERC20.sol";

/// @notice Thin CCIP pool for verifier-owned token movement.
/// @dev Upstream `TokenPool` owns validation, rate limits, allowlist, and events. This pool only forwards outbound
/// tokens to the verifier. Inbound token movement is a no-op because the verifier mints.
abstract contract DelegatedMinterTokenPool is TokenPool, ITypeAndVersion {
  using SafeERC20 for IERC20;

  error IPoolV1NotSupported();
  error CCVNotSetOnResolver(address resolver);

  /// @notice Resolver for the outbound token verifier.
  ICrossChainVerifierResolver public immutable i_verifier;

  constructor(
    IERC20 token,
    uint8 localTokenDecimals,
    address verifier,
    address rmnProxy,
    address router
  ) TokenPool(token, localTokenDecimals, address(0), rmnProxy, router) {
    if (verifier == address(0)) revert ZeroAddressInvalid();
    i_verifier = ICrossChainVerifierResolver(verifier);
  }

  function typeAndVersion() external pure virtual override returns (string memory);

  /// @inheritdoc IPoolV1
  function lockOrBurn(
    Pool.LockOrBurnInV1 calldata
  ) public pure virtual override returns (Pool.LockOrBurnOutV1 memory) {
    revert IPoolV1NotSupported();
  }

  /// @inheritdoc IPoolV1
  function releaseOrMint(
    Pool.ReleaseOrMintInV1 calldata
  ) public pure virtual override returns (Pool.ReleaseOrMintOutV1 memory) {
    revert IPoolV1NotSupported();
  }

  /// @inheritdoc IPoolV2
  function getRequiredCCVs(
    address,
    uint64,
    uint256,
    bytes4,
    bytes calldata,
    IPoolV2.MessageDirection
  ) public view virtual override returns (address[] memory requiredCCVs) {
    requiredCCVs = new address[](2);
    requiredCCVs[0] = address(i_verifier);
    requiredCCVs[1] = address(0);
  }

  /// @dev The verifier burns the forwarded token.
  function _lockOrBurn(
    uint64 remoteChainSelector,
    uint256 amount
  ) internal virtual override {
    address verifierImpl = i_verifier.getOutboundImplementation(remoteChainSelector, "");
    if (verifierImpl == address(0) || verifierImpl.code.length == 0) revert CCVNotSetOnResolver(address(i_verifier));

    i_token.safeTransfer(verifierImpl, amount);
  }
}
