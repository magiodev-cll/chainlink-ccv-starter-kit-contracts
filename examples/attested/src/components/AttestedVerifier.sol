// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity 0.8.26;

import {
  SignatureQuorumValidator
} from "@chainlink/contracts-ccip/contracts/ccvs/components/SignatureQuorumValidator.sol";
import {IRouter} from "@chainlink/contracts-ccip/contracts/interfaces/IRouter.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";
import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/utils/SafeERC20.sol";

import {IVerifiedTermsVerifier} from "../../../../src/verified-terms/interfaces/IVerifiedTermsVerifier.sol";
import {VerifiedTermsLaneValidation} from "../../../../src/verified-terms/libraries/VerifiedTermsLaneValidation.sol";
import {ITokenMessenger} from "../../../../src/delegated-minter/interfaces/ITokenMessenger.sol";
import {DelegatedMinterVerifier} from "../../../../src/delegated-minter/components/DelegatedMinterVerifier.sol";

/// @title Attested verifier
/// @notice Generic issuer-attested CCV for token lanes. The issuer signs the message
///         attestation; the verifier checks it and delegates the token movement to an
///         issuer-provided {ITokenMessenger}.
/// @dev On source the verifier burns through the messenger. On destination it checks the
///      attestation quorum, validates the token transfer against the lane, then mints
///      through the messenger. The messenger owns the durable replay guard.
contract AttestedVerifier is DelegatedMinterVerifier, SignatureQuorumValidator {
  using SafeERC20 for IERC20;

  /// @notice The issuer attestation for a token transfer.
  /// @dev The nonce is informational; the message ID in the attestation is the binding
  ///      value and the messenger's replay map is the guard.
  struct Attestation {
    uint64 sourceChainSelector;
    uint64 destChainSelector;
    bytes32 messageId;
    address sourcePool;
    address destPool;
    address token;
    address sender;
    address recipient;
    uint256 amount;
    bytes32 sourceHash;
    uint64 sourceBlockNumber;
    uint64 nonce;
  }

  struct LaneConfig {
    bool enabled;
    address sourcePool;
    address destPool;
    address token;
    uint8 tokenDecimals;
    uint8 localTokenDecimals;
    uint256 minAmount;
    uint256 maxAmount;
  }

  struct LaneConfigArgs {
    uint64 sourceChainSelector;
    uint64 destChainSelector;
    LaneConfig config;
  }

  uint256 internal constant LENGTH_PREFIX_BYTES = 2;

  mapping(uint64 sourceChainSelector => mapping(uint64 destChainSelector => LaneConfig config)) private s_lanes;

  /// @notice The issuer token messenger used to burn on source and mint on destination.
  ITokenMessenger public immutable i_messenger;

  event LaneConfigSet(
    uint64 indexed sourceChainSelector,
    uint64 indexed destChainSelector,
    bool enabled,
    address sourcePool,
    address destPool,
    address token,
    uint8 tokenDecimals,
    uint8 localTokenDecimals,
    uint256 minAmount,
    uint256 maxAmount
  );

  error ZeroMessenger();
  error LaneNotEnabled(uint64 sourceChainSelector, uint64 destChainSelector);
  error InvalidAttestation(string reason);
  error AmountOutOfBounds(uint256 amount, uint256 minAmount, uint256 maxAmount);
  error InvalidRecipient();
  error InvalidToken();

  constructor(
    string[] memory storageLocations,
    address rmn,
    bytes4 versionTag,
    uint64 localChainSelector,
    ITokenMessenger messenger
  ) DelegatedMinterVerifier(storageLocations, rmn, versionTag, localChainSelector) {
    if (address(messenger) == address(0) || address(messenger).code.length == 0) revert ZeroMessenger();
    i_messenger = messenger;
  }

  function typeAndVersion() external pure virtual returns (string memory) {
    return "AttestedVerifier 1.0.0";
  }

  function _lockOrBurn(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    address,
    uint256,
    bytes calldata
  ) internal virtual override returns (bytes memory) {
    _onlyOnRamp(message.destChainSelector);

    LaneConfig storage lane = s_lanes[message.sourceChainSelector][message.destChainSelector];
    _validateSourceTokenTransfer(message, lane);

    uint256 amount = message.tokenTransfer[0].amount;
    IERC20(lane.token).forceApprove(address(i_messenger), amount);
    i_messenger.burn(message.destChainSelector, amount, messageId);

    return abi.encodePacked(versionTag());
  }

  /// @dev Wire format:
  ///      [versionTag (4)][attestationLength (2)][attestation][signatureLength (2)][signature]
  function _releaseOrMint(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    bytes calldata verifierResults
  ) internal virtual override {
    (Attestation memory attestation, bytes calldata signatures) = _decodeVerifierResults(verifierResults);

    LaneConfig storage lane = s_lanes[attestation.sourceChainSelector][attestation.destChainSelector];
    _validateAttestation(message, messageId, attestation, lane);

    bytes32 digest = keccak256(abi.encode(versionTag(), attestation));
    _validateSignatures(message.sourceChainSelector, digest, signatures);

    _validateTokenTransfer(message, attestation, lane);
    i_messenger.mint(message.sourceChainSelector, attestation.recipient, attestation.amount, messageId);
  }

  function _decodeVerifierResults(
    bytes calldata verifierResults
  ) internal pure returns (Attestation memory attestation, bytes calldata signatures) {
    if (verifierResults.length < VERSION_TAG_SIZE + LENGTH_PREFIX_BYTES + LENGTH_PREFIX_BYTES) {
      revert InvalidVerifierResults();
    }

    uint256 attestationLength = uint16(bytes2(verifierResults[VERSION_TAG_SIZE:VERSION_TAG_SIZE + LENGTH_PREFIX_BYTES]));
    uint256 attestationStart = VERSION_TAG_SIZE + LENGTH_PREFIX_BYTES;
    uint256 attestationEnd = attestationStart + attestationLength;
    if (verifierResults.length < attestationEnd + LENGTH_PREFIX_BYTES) {
      revert InvalidVerifierResults();
    }

    uint256 signatureLength = uint16(bytes2(verifierResults[attestationEnd:attestationEnd + LENGTH_PREFIX_BYTES]));
    uint256 signatureStart = attestationEnd + LENGTH_PREFIX_BYTES;
    uint256 signatureEnd = signatureStart + signatureLength;
    if (verifierResults.length < signatureEnd) {
      revert InvalidVerifierResults();
    }

    attestation = abi.decode(verifierResults[attestationStart:attestationEnd], (Attestation));
    signatures = verifierResults[signatureStart:signatureEnd];
  }

  function applyLaneConfigUpdates(
    LaneConfigArgs[] calldata updates
  ) external onlyOwner {
    _applyLaneConfigUpdates(updates);
  }

  function _applyLaneConfigUpdates(
    LaneConfigArgs[] calldata updates
  ) internal {
    for (uint256 i; i < updates.length; ++i) {
      LaneConfigArgs calldata update = updates[i];
      if (update.sourceChainSelector == 0 || update.destChainSelector == 0) {
        revert VerifiedTermsLaneValidation.InvalidLaneConfig();
      }
      if (update.sourceChainSelector != i_localChainSelector && update.destChainSelector != i_localChainSelector) {
        revert VerifiedTermsLaneValidation.InvalidLaneConfig();
      }

      VerifiedTermsLaneValidation.validate(
        update.config.enabled,
        update.config.sourcePool,
        update.config.destPool,
        update.config.token,
        update.config.tokenDecimals,
        update.config.localTokenDecimals,
        update.config.minAmount,
        update.config.maxAmount
      );

      s_lanes[update.sourceChainSelector][update.destChainSelector] = update.config;

      emit LaneConfigSet(
        update.sourceChainSelector,
        update.destChainSelector,
        update.config.enabled,
        update.config.sourcePool,
        update.config.destPool,
        update.config.token,
        update.config.tokenDecimals,
        update.config.localTokenDecimals,
        update.config.minAmount,
        update.config.maxAmount
      );
    }
  }

  function getLaneConfig(
    uint64 sourceChainSelector,
    uint64 destChainSelector
  ) external view returns (LaneConfig memory) {
    return s_lanes[sourceChainSelector][destChainSelector];
  }

  /// @notice Returns the release terms this verifier expects for a token message.
  /// @dev The pool-hook flow builds the same terms from the destination payload, so both
  ///      paths share one encoding.
  function getReleaseTerms(
    MessageV1Codec.MessageV1 calldata message
  ) external view returns (IVerifiedTermsVerifier.ReleaseOrMintTerms memory) {
    LaneConfig storage lane = s_lanes[message.sourceChainSelector][message.destChainSelector];
    if (!lane.enabled) revert LaneNotEnabled(message.sourceChainSelector, message.destChainSelector);
    return _buildReleaseTerms(message, lane);
  }

  /// @dev The source verifier burns through the messenger, so only the configured OnRamp may
  ///      call it.
  function _onlyOnRamp(
    uint64 destChainSelector
  ) internal view {
    IRouter router = _getRemoteChainConfig(destChainSelector).router;
    if (address(router) == address(0)) revert RemoteChainNotSupported(destChainSelector);
    if (router.getOnRamp(destChainSelector) != msg.sender) revert CallerIsNotARampOnRouter(msg.sender);
  }

  /// @dev Binds the source burn to the lane before it can touch the messenger.
  function _validateSourceTokenTransfer(
    MessageV1Codec.MessageV1 calldata message,
    LaneConfig storage lane
  ) internal view {
    if (!lane.enabled) revert LaneNotEnabled(message.sourceChainSelector, message.destChainSelector);
    if (message.tokenTransfer.length != 1) revert InvalidAttestation("token transfer length");

    if (message.tokenTransfer[0].sourcePoolAddress.length != 32) revert InvalidAttestation("source pool");
    if (abi.decode(message.tokenTransfer[0].sourcePoolAddress, (address)) != lane.sourcePool) {
      revert InvalidAttestation("source pool");
    }
    if (message.tokenTransfer[0].sourceTokenAddress.length != 32) revert InvalidAttestation("source token");
    if (abi.decode(message.tokenTransfer[0].sourceTokenAddress, (address)) != lane.token) {
      revert InvalidAttestation("source token");
    }
    if (message.tokenTransfer[0].destTokenAddress.length != 20) revert InvalidToken();

    uint256 amount = message.tokenTransfer[0].amount;
    if (amount == 0) revert InvalidAttestation("amount");
    if (amount < lane.minAmount) revert AmountOutOfBounds(amount, lane.minAmount, lane.maxAmount);
    if (lane.maxAmount != 0 && amount > lane.maxAmount) {
      revert AmountOutOfBounds(amount, lane.minAmount, lane.maxAmount);
    }
  }

  function _validateAttestation(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId,
    Attestation memory attestation,
    LaneConfig storage lane
  ) internal view {
    if (!lane.enabled) {
      revert LaneNotEnabled(attestation.sourceChainSelector, attestation.destChainSelector);
    }

    if (attestation.messageId != messageId) revert InvalidAttestation("messageId");
    if (message.sourceChainSelector != attestation.sourceChainSelector) {
      revert InvalidAttestation("source chain");
    }
    if (message.destChainSelector != attestation.destChainSelector) {
      revert InvalidAttestation("dest chain");
    }
    if (attestation.sourcePool != lane.sourcePool) revert InvalidAttestation("source pool");
    if (attestation.destPool != lane.destPool) revert InvalidAttestation("dest pool");
    if (attestation.token != lane.token) revert InvalidAttestation("token");
  }

  /// @dev The lane requires equal source and local decimals, so the local amount is the
  ///      source amount.
  function _buildReleaseTerms(
    MessageV1Codec.MessageV1 calldata message,
    LaneConfig storage lane
  ) internal view returns (IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms) {
    if (message.tokenTransfer.length != 1) revert InvalidAttestation("token transfer length");
    MessageV1Codec.TokenTransferV1 calldata transfer = message.tokenTransfer[0];

    if (transfer.sourcePoolAddress.length != 32) revert InvalidAttestation("source pool");
    if (abi.decode(transfer.sourcePoolAddress, (address)) != lane.sourcePool) {
      revert InvalidAttestation("source pool");
    }
    if (transfer.extraData.length != 0) {
      if (transfer.extraData.length != 32) revert InvalidAttestation("source decimals");
      uint256 sourceDecimals = abi.decode(transfer.extraData, (uint256));
      if (sourceDecimals != lane.tokenDecimals) revert InvalidAttestation("source decimals");
    }
    if (transfer.destTokenAddress.length != 20) revert InvalidToken();
    if (address(bytes20(transfer.destTokenAddress)) != lane.token) revert InvalidToken();
    if (transfer.tokenReceiver.length != 20) revert InvalidRecipient();
    address recipient = address(bytes20(transfer.tokenReceiver));

    if (message.sender.length != 32) revert InvalidAttestation("sender");
    address sender = abi.decode(message.sender, (address));

    if (transfer.amount < lane.minAmount) {
      revert AmountOutOfBounds(transfer.amount, lane.minAmount, lane.maxAmount);
    }
    if (lane.maxAmount != 0 && transfer.amount > lane.maxAmount) {
      revert AmountOutOfBounds(transfer.amount, lane.minAmount, lane.maxAmount);
    }

    terms = IVerifiedTermsVerifier.ReleaseOrMintTerms({
      sourceChainSelector: message.sourceChainSelector,
      sourcePool: lane.sourcePool,
      destPool: lane.destPool,
      originalSender: sender,
      sourceAmount: transfer.amount,
      localAmount: transfer.amount,
      recipient: recipient,
      finality: message.finality,
      localToken: lane.token
    });
  }

  function _validateTokenTransfer(
    MessageV1Codec.MessageV1 calldata message,
    Attestation memory attestation,
    LaneConfig storage lane
  ) internal view {
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms = _buildReleaseTerms(message, lane);

    if (attestation.sourcePool != terms.sourcePool) revert InvalidAttestation("source pool");
    if (attestation.destPool != terms.destPool) revert InvalidAttestation("dest pool");
    if (attestation.token != terms.localToken) revert InvalidAttestation("token");
    if (attestation.sender != terms.originalSender) revert InvalidAttestation("sender");
    if (attestation.recipient != terms.recipient) revert InvalidRecipient();
    if (attestation.amount != terms.sourceAmount) revert InvalidAttestation("amount");
  }
}
