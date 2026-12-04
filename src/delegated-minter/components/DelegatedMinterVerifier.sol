// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {BaseVerifier} from "@chainlink/contracts-ccip/contracts/ccvs/components/BaseVerifier.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";
import {Ownable2StepMsgSender} from "@chainlink/contracts/src/v0.8/shared/access/Ownable2StepMsgSender.sol";

import {VerifiedTermsMessageBinding} from "../../../src/verified-terms/components/VerifiedTermsMessageBinding.sol";

/// @notice Shared CCV gate for issuer-delegated token verifiers.
/// @dev Standardizes the caller gates, the full-message binding, and the version prefix. The issuer keeps its own
/// verifier-results payload and token movement, whether the source locks or burns and the destination releases or mints.
abstract contract DelegatedMinterVerifier is BaseVerifier, VerifiedTermsMessageBinding, Ownable2StepMsgSender {
  uint256 internal constant VERSION_TAG_SIZE = 4;

  error InvalidVerifierResults();
  error InvalidCCVVersion(bytes4 expected, bytes4 actual);

  constructor(
    string[] memory storageLocations,
    address rmn,
    bytes4 versionTag,
    uint64 localChainSelector
  ) BaseVerifier(storageLocations, rmn, versionTag) VerifiedTermsMessageBinding(localChainSelector) {}

  function forwardToVerifier(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    address feeToken,
    uint256 feeTokenAmount,
    bytes calldata verifierArgs
  ) external virtual returns (bytes memory) {
    _assertNotCursedByRMN(message.destChainSelector);
    _assertSenderIsAllowed(message.destChainSelector, abi.decode(message.sender, (address)));

    return _lockOrBurn(message, messageId, feeToken, feeTokenAmount, verifierArgs);
  }

  function verifyMessage(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    bytes calldata verifierResults
  ) external virtual {
    _assertNotCursedByRMN(message.sourceChainSelector);
    _onlyOffRamp(message.sourceChainSelector);
    _validateMessageBinding(message, messageId);

    if (verifierResults.length < VERSION_TAG_SIZE) revert InvalidVerifierResults();
    bytes4 versionPrefix = bytes4(verifierResults[:VERSION_TAG_SIZE]);
    if (versionPrefix != versionTag()) revert InvalidCCVVersion(versionTag(), versionPrefix);

    _releaseOrMint(message, messageId, verifierResults);
  }

  function applyRemoteChainConfigUpdates(
    RemoteChainConfigArgs[] calldata remoteChainConfigArgs
  ) external virtual onlyOwner {
    _applyRemoteChainConfigUpdates(remoteChainConfigArgs);
  }

  function _lockOrBurn(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    address feeToken,
    uint256 feeTokenAmount,
    bytes calldata verifierArgs
  ) internal virtual returns (bytes memory);

  function _releaseOrMint(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    bytes calldata verifierResults
  ) internal virtual;
}
