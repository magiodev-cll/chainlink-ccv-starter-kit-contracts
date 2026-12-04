// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {BaseVerifier} from "@chainlink/contracts-ccip/contracts/ccvs/components/BaseVerifier.sol";
import {
  SignatureQuorumValidator
} from "@chainlink/contracts-ccip/contracts/ccvs/components/SignatureQuorumValidator.sol";
import {ICrossChainVerifierV1} from "@chainlink/contracts-ccip/contracts/interfaces/ICrossChainVerifierV1.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {FeeTokenHandler} from "@chainlink/contracts-ccip/contracts/libraries/FeeTokenHandler.sol";
import {FinalityCodec} from "@chainlink/contracts-ccip/contracts/libraries/FinalityCodec.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";

import {BpsFeeConfig} from "../libraries/BpsFeeConfig.sol";
import {IPriceAdapter} from "../interfaces/IPriceAdapter.sol";
import {VerifiedTermsVerifier} from "../../../../src/verified-terms/components/VerifiedTermsVerifier.sol";
import {VerifiedTermsCodec} from "../../../../src/verified-terms/libraries/VerifiedTermsCodec.sol";
import {VerifiedTermsLaneValidation} from "../../../../src/verified-terms/libraries/VerifiedTermsLaneValidation.sol";

/// @title BpsFeeBaseVerifier
/// @notice A committee verifier that charges the CCV operator a value-based fee:
///         `fee = transferValueUSD * feeBps`, clamped to a `[minFeeUSDCents, capUSDCents]` range.
///         The committee surface — signature verification (`verifyMessage`), forwarding
///         (`forwardToVerifier`) and fee withdrawal (`withdrawFeeTokens`) — is kept here unchanged
///         so the fee path stays cleanly isolated from the verification path.
/// @dev    Token-agnostic by design. Transfer value is computed by pricing each
///         transferred token with a token-specific {IPriceAdapter} and summing
///         the USD-cent results, so a single deployment supports messages that
///         carry multiple, differently-denominated tokens. wstETH is just one
///         adapter you can register; nothing here is asset-specific.
///
///         Two independent config surfaces:
///           - fee policy   : per destination chain ({BpsFeeConfig})
///           - price adapter : per token, global (a token's USD value does not
///                             depend on the destination)
///
///         Deployment: register the deployed instance as the `implementation`
///         behind the `VersionedVerifierResolver` (outbound per dest chain,
///         inbound per version tag) using a distinct `versionTag` and a
///         non-overlapping signer set.
/// @dev    Verified terms: the full MessageV1 is bound to the signed hash and the local chain selector
///         before the signature, one pending release-or-mint is stored, and the configured pool hook consumes the
///         exact release payload. Data-only messages skip the pending.
contract BpsFeeBaseVerifier is BaseVerifier, SignatureQuorumValidator, VerifiedTermsVerifier {
  error InvalidVerifierResults();
  error InvalidCCVVersion(bytes4 verifierVersion);
  error OnlyCallableByOwnerOrAllowlistAdmin();
  error MustBeProposedStorageLocationsAdmin();
  error OnlyCallableByStorageLocationsAdmin();

  error LaneNotEnabled(uint64 sourceChainSelector);
  error InvalidTokenTransferCount(uint256 length);
  error InvalidSourcePool();
  error InvalidLocalToken();
  error InvalidTokenRecipient();
  error InvalidOriginalSender();
  error InvalidSourceDecimals(uint256 sourceDecimals, uint8 expectedDecimals);
  error AmountOutOfBounds(uint256 amount, uint256 minAmount, uint256 maxAmount);

  error CapBelowFloor(uint16 capUSDCents, uint16 minFeeUSDCents);
  error FeeBpsTooHigh(uint16 feeBps);
  error ZeroToken();
  error LengthMismatch();
  error MinFeeMustBeNonZero();
  error AdapterTokenMismatch(address token, address adapterToken);
  error UnpricedToken(address token);

  event ConfigSet(DynamicConfig sDynamicConfig);
  event StorageLocationsAdminTransferRequested(address indexed from, address indexed to);
  event StorageLocationsAdminTransferred(address indexed from, address indexed to);

  /// @dev Defines upgradeable configuration parameters.
  struct DynamicConfig {
    address feeAggregator; // The entity receiving the withdrawn fees.
    address allowlistAdmin; // Entity capable adding or removing allowed senders.
  }

  event LaneConfigSet(uint64 indexed sourceChainSelector, LaneConfig config);
  event BpsFeeConfigSet(uint64 indexed destChainSelector, BpsFeeConfig config);
  event PriceAdapterSet(address indexed token, address indexed adapter);
  event RequireAllTokensPricedSet(bool required);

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
    LaneConfig config;
  }

  // STATIC CONFIG
  string public constant override typeAndVersion = "BpsFeeBaseVerifier 1.0.0";

  /// @dev The number of bytes allocated to encoding the verifier version.
  uint256 internal constant VERIFIER_VERSION_BYTES = 4;
  /// @dev The number of bytes allocated to encoding the signature length within the verifierResults.
  uint256 internal constant SIGNATURE_LENGTH_BYTES = 2;

  // DYNAMIC CONFIG
  DynamicConfig private s_dynamicConfig;

  /// @dev Account capable of changing the storage location, and transferring admin.
  address private s_storageLocationsAdmin;
  /// @dev Pending storage locations admin.
  address private s_pendingStorageLocationsAdmin;

  mapping(uint64 sourceChainSelector => LaneConfig config) internal s_lanes;

  /// @notice Per-destination-chain bps fee policy.
  mapping(uint64 destChainSelector => BpsFeeConfig config) internal s_feeConfig;

  /// @notice Per-token price adapter registry (token address on this chain ->
  ///         adapter that prices it in USD cents). Unset (address(0)) means the
  ///         token is unpriced and contributes zero value (see {getFee}).
  mapping(address token => IPriceAdapter adapter) internal s_priceAdapter;

  /// @notice When true, {getFee} reverts {UnpricedToken} for any transferred
  ///         token that has no registered adapter, instead of silently pricing
  ///         it as zero.
  bool internal s_requireAllTokensPriced;

  /// @param dynamicConfig     committee dynamic config (incl. feeAggregator)
  /// @param storageLocations  BaseVerifier storage locations
  /// @param rmn               RMN address
  /// @param versionTag        distinct version tag for resolver registration (Section 3)
  /// @param localChainSelector CCIP selector of the chain where this verifier is deployed
  constructor(
    DynamicConfig memory dynamicConfig,
    string[] memory storageLocations,
    address rmn,
    bytes4 versionTag,
    uint64 localChainSelector
  ) BaseVerifier(storageLocations, rmn, versionTag) VerifiedTermsVerifier(localChainSelector) {
    _setDynamicConfig(dynamicConfig);
    s_storageLocationsAdmin = msg.sender;
  }

  /// @inheritdoc ICrossChainVerifierV1
  function forwardToVerifier(
    MessageV1Codec.MessageV1 calldata message,
    bytes32, // messageId
    address, // feeToken
    uint256, // feeTokenAmount
    bytes calldata // verifierArgs
  ) external view returns (bytes memory verifierReturnData) {
    _assertNotCursedByRMN(message.destChainSelector);

    // For EVM, sender is abi encoded.
    address senderAddress = abi.decode(message.sender, (address));
    _assertSenderIsAllowed(message.destChainSelector, senderAddress);

    return abi.encodePacked(versionTag());
  }

  /// @inheritdoc ICrossChainVerifierV1
  /// @dev Non-view: after the signature quorum it stores the pending release terms. `_validateMessageBinding`
  /// recomputes the full MessageV1 hash before any signature is accepted; the lane binds the destination chain.
  function verifyMessage(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageHash,
    bytes calldata verifierResults
  ) external virtual {
    _assertNotCursedByRMN(message.sourceChainSelector);
    _validateMessageBinding(message, messageHash);
    if (verifierResults.length < VERIFIER_VERSION_BYTES + SIGNATURE_LENGTH_BYTES) {
      revert InvalidVerifierResults();
    }

    // Any verifierResults submitted to this verifier should have the expected version.
    bytes4 verifierVersion = bytes4(verifierResults[:VERIFIER_VERSION_BYTES]);
    if (verifierVersion != versionTag()) {
      revert InvalidCCVVersion(verifierVersion);
    }

    uint256 signatureLength =
      uint16(bytes2(verifierResults[VERIFIER_VERSION_BYTES:VERIFIER_VERSION_BYTES + SIGNATURE_LENGTH_BYTES]));
    if (verifierResults.length < VERIFIER_VERSION_BYTES + SIGNATURE_LENGTH_BYTES + signatureLength) {
      revert InvalidVerifierResults();
    }

    // Even though the current version of this contract only expects verifier version and signatures to be included in the verifierResults,
    // bounding it to the given length allows potential forward compatibility with future formats that supply more data.
    _validateSignatures(
      message.sourceChainSelector,
      // Verifiers sign a concatenation of the verifier version and the message hash.
      // The version is included so that a resolver can return the correct verifier implementation on destination.
      // The version must be signed, otherwise any version could be inserted post-signatures.
      keccak256(bytes.concat(verifierVersion, messageHash)),
      verifierResults[VERIFIER_VERSION_BYTES
          + SIGNATURE_LENGTH_BYTES:VERIFIER_VERSION_BYTES + SIGNATURE_LENGTH_BYTES + signatureLength
      ]
    );

    _onlyOffRamp(message.sourceChainSelector);

    if (message.tokenTransfer.length == 0) return;

    ReleaseOrMintTerms memory terms = _validateTokenTransfer(message);
    _recordPendingReleaseOrMint(terms, messageHash);
  }

  // ---------------------------------------------------------------------------
  // Committee config
  // ---------------------------------------------------------------------------

  /// @notice Returns the dynamic config.
  /// @return dynamicConfig the dynamic configuration.
  function getDynamicConfig() external view returns (DynamicConfig memory dynamicConfig) {
    return s_dynamicConfig;
  }

  /// @notice Sets the dynamic configuration.
  /// @param dynamicConfig The configuration.
  /// @dev FeeTokenHandler will revert if feeAggregator is zero when withdrawing fees.
  /// @dev A zero address fee aggregator is valid, and intentionally reverts calls to withdraw fee tokens.
  function setDynamicConfig(
    DynamicConfig memory dynamicConfig
  ) external onlyOwner {
    _setDynamicConfig(dynamicConfig);
  }

  /// @notice Internal version of setDynamicConfig to allow for reuse in the constructor.
  function _setDynamicConfig(
    DynamicConfig memory dynamicConfig
  ) internal {
    s_dynamicConfig = dynamicConfig;

    emit ConfigSet(dynamicConfig);
  }

  /// @notice Updates remote chains specific configs.
  /// @param remoteChainConfigArgs Array of remote chain specific configs.
  function applyRemoteChainConfigUpdates(
    RemoteChainConfigArgs[] calldata remoteChainConfigArgs
  ) external onlyOwner {
    _applyRemoteChainConfigUpdates(remoteChainConfigArgs);
  }

  /// @notice Updates allowlistConfig for Senders.
  /// @dev configuration used to set the list of senders who are authorized to send messages.
  /// @param allowlistConfigArgsItems Array of AllowlistConfigArguments where each item is for a destChainSelector.
  function applyAllowlistUpdates(
    AllowlistConfigArgs[] calldata allowlistConfigArgsItems
  ) external {
    if (msg.sender != owner()) {
      if (msg.sender != s_dynamicConfig.allowlistAdmin) {
        revert OnlyCallableByOwnerOrAllowlistAdmin();
      }
    }

    _applyAllowlistUpdates(allowlistConfigArgsItems);
  }

  /// @notice Sets the finality config according to the FinalityCodec library encoding.
  /// @param allowedFinality The finality settings allowed by this verifier.
  function setAllowedFinalityConfig(
    bytes4 allowedFinality
  ) external onlyOwner {
    _setAllowedFinalityConfig(allowedFinality);
  }

  /// @notice Returns the account currently authorized to manage the storage location.
  /// @return storageLocationsAdmin The active storage locations admin.
  function getStorageLocationsAdmin() external view returns (address storageLocationsAdmin) {
    return s_storageLocationsAdmin;
  }

  /// @notice Returns the account that has been nominated as the next storage locations admin.
  /// @return pendingStorageLocationsAdmin The address that must call acceptStorageLocationsAdmin.
  function getPendingStorageLocationsAdmin() external view returns (address pendingStorageLocationsAdmin) {
    return s_pendingStorageLocationsAdmin;
  }

  /// @notice Initiates the two-step transfer for the storage locations admin role.
  /// @param to The address proposed to become the next admin.
  function transferStorageLocationsAdmin(
    address to
  ) external {
    address currentAdmin = s_storageLocationsAdmin;
    if (msg.sender != currentAdmin) revert OnlyCallableByStorageLocationsAdmin();
    if (to == msg.sender) revert CannotTransferToSelf();

    s_pendingStorageLocationsAdmin = to;

    emit StorageLocationsAdminTransferRequested(currentAdmin, to);
  }

  /// @notice Completes the transfer of the storage locations admin role.
  /// @dev Only the nominated pending admin can call this function.
  function acceptStorageLocationsAdmin() external {
    if (msg.sender != s_pendingStorageLocationsAdmin) revert MustBeProposedStorageLocationsAdmin();

    address oldAdmin = s_storageLocationsAdmin;
    s_storageLocationsAdmin = msg.sender;
    s_pendingStorageLocationsAdmin = address(0);

    emit StorageLocationsAdminTransferred(oldAdmin, msg.sender);
  }

  /// @notice Updates the storage locations identifiers.
  /// @dev Caller must be the storage locations admin.
  /// @param newLocations The new storage locations identifiers.
  function updateStorageLocations(
    string[] memory newLocations
  ) external {
    if (msg.sender != s_storageLocationsAdmin) revert OnlyCallableByStorageLocationsAdmin();

    _setStorageLocations(newLocations);
  }

  /// @notice Withdraws the outstanding fee token balances to the fee aggregator.
  /// @param feeTokens The fee tokens to withdraw.
  /// @dev This function can be permissionless as it only transfers tokens to the fee aggregator which is a trusted address.
  function withdrawFeeTokens(
    address[] calldata feeTokens
  ) external {
    FeeTokenHandler._withdrawFeeTokens(feeTokens, s_dynamicConfig.feeAggregator);
  }

  // ---------------------------------------------------------------------------
  // Verified terms
  // ---------------------------------------------------------------------------

  /// @notice Sets the consumer (the destination pool hook) that can consume the pending terms.
  function setConsumer(
    address newConsumer
  ) external onlyOwner {
    _setConsumer(newConsumer);
  }

  /// @notice Applies verified-terms lane configuration.
  function applyLaneConfigUpdates(
    LaneConfigArgs[] calldata args
  ) external onlyOwner {
    _applyLaneConfigUpdates(args);
  }

  /// @notice Returns the lane configuration for a source chain.
  function getLaneConfig(
    uint64 sourceChainSelector
  ) external view returns (LaneConfig memory) {
    return s_lanes[sourceChainSelector];
  }

  function _applyLaneConfigUpdates(
    LaneConfigArgs[] calldata args
  ) internal {
    for (uint256 i = 0; i < args.length; ++i) {
      LaneConfigArgs calldata arg = args[i];
      LaneConfig calldata config = arg.config;

      if (arg.sourceChainSelector == 0) revert VerifiedTermsLaneValidation.InvalidLaneConfig();
      VerifiedTermsLaneValidation.validate(
        config.enabled,
        config.sourcePool,
        config.destPool,
        config.token,
        config.tokenDecimals,
        config.localTokenDecimals,
        config.minAmount,
        config.maxAmount
      );

      s_lanes[arg.sourceChainSelector] = config;
      emit LaneConfigSet(arg.sourceChainSelector, config);
    }
  }

  /// @notice Validates the token transfer in a verified message and returns the release terms.
  /// @dev Requires exactly one token transfer and a configured lane.
  function _validateTokenTransfer(
    MessageV1Codec.MessageV1 calldata message
  ) internal view returns (ReleaseOrMintTerms memory terms) {
    uint256 tokenTransferLength = message.tokenTransfer.length;
    if (tokenTransferLength != 1) revert InvalidTokenTransferCount(tokenTransferLength);

    LaneConfig storage lane = s_lanes[message.sourceChainSelector];
    if (!lane.enabled) revert LaneNotEnabled(message.sourceChainSelector);

    MessageV1Codec.TokenTransferV1 calldata transfer = message.tokenTransfer[0];

    if (transfer.sourcePoolAddress.length != 32) revert InvalidSourcePool();
    address sourcePool = abi.decode(transfer.sourcePoolAddress, (address));
    if (sourcePool != lane.sourcePool) revert InvalidSourcePool();

    if (transfer.destTokenAddress.length != 20) revert InvalidLocalToken();
    if (address(bytes20(transfer.destTokenAddress)) != lane.token) {
      revert InvalidLocalToken();
    }

    if (transfer.tokenReceiver.length != 20) revert InvalidTokenRecipient();
    address recipient = address(bytes20(transfer.tokenReceiver));

    if (message.sender.length != 32) revert InvalidOriginalSender();
    address sender = abi.decode(message.sender, (address));

    if (transfer.extraData.length != 0) {
      if (transfer.extraData.length != 32) revert InvalidSourceDecimals(0, lane.tokenDecimals);
      uint256 sourceDecimals = abi.decode(transfer.extraData, (uint256));
      if (sourceDecimals != uint256(lane.tokenDecimals)) {
        revert InvalidSourceDecimals(sourceDecimals, lane.tokenDecimals);
      }
    }

    if (transfer.amount < lane.minAmount) {
      revert AmountOutOfBounds(transfer.amount, lane.minAmount, lane.maxAmount);
    }
    if (lane.maxAmount != 0 && transfer.amount > lane.maxAmount) {
      revert AmountOutOfBounds(transfer.amount, lane.minAmount, lane.maxAmount);
    }

    terms = VerifiedTermsCodec.build(
      message.sourceChainSelector,
      lane.sourcePool,
      lane.destPool,
      sender,
      transfer.amount,
      _toLocalAmount(transfer.amount, lane.tokenDecimals, lane.localTokenDecimals),
      recipient,
      message.finality,
      lane.token
    );
  }

  // ---------------------------------------------------------------------------
  // Fee override — the single point of change
  // ---------------------------------------------------------------------------

  /// @notice Overrides BaseVerifier.getFee. Returns a value-based fee for token
  ///         transfers, clamped to `[minFeeUSDCents, capUSDCents]`; falls back
  ///         to the inherited flat fee when no bps policy is enabled for
  ///         `destChainSelector`.
  function getFee(
    uint64 destChainSelector,
    Client.EVM2AnyMessage memory message,
    bytes memory, // extraArgs
    bytes4 requestedFinality
  )
    external
    view
    override(BaseVerifier)
    returns (uint16 feeUSDCents, uint32 gasForVerification, uint32 payloadSizeBytes)
  {
    // The inherited base config always supplies gasForVerification /
    // payloadSizeBytes, and the flat feeUSDCents used as the fallback.
    RemoteChainConfig storage baseCfg = _getRemoteChainConfig(destChainSelector);

    if (address(baseCfg.router) == address(0)) revert RemoteChainNotSupported(destChainSelector);

    FinalityCodec._ensureRequestedFinalityAllowed(requestedFinality, getAllowedFinalityConfig());

    BpsFeeConfig storage cfg = s_feeConfig[destChainSelector];

    // No bps config -> stock flat-fee behavior.
    if (!cfg.enabled) {
      return (baseCfg.feeUSDCents, baseCfg.gasForVerification, baseCfg.payloadSizeBytes);
    }

    // Data-only messages fall back to the inherited flat fee
    if (message.tokenAmounts.length == 0) {
      return (baseCfg.feeUSDCents, baseCfg.gasForVerification, baseCfg.payloadSizeBytes);
    }

    // Value the transfer by pricing each token with its own adapter and summing
    // the USD-cent results. This supports multi-token and mixed-token messages.
    // A message with no (priced) token transfer has zero value and falls to the
    // floor.
    uint256 valueUSDCents = 0;
    uint256 nTokens = message.tokenAmounts.length;
    bool requireAllPriced = s_requireAllTokensPriced;
    for (uint256 i = 0; i < nTokens; ++i) {
      address token = message.tokenAmounts[i].token;
      IPriceAdapter adapter = s_priceAdapter[token];

      // Unpriced token allowed -> contributes zero value
      // Unpriced token not allowed -> reverts
      if (address(adapter) == address(0)) {
        if (requireAllPriced) revert UnpricedToken(token);
        continue; // fail-open: contributes zero value
      }
      // Broken price feeds revert or get skipped depending on the configuration
      if (requireAllPriced) {
        valueUSDCents += adapter.getValueInUSDCents(message.tokenAmounts[i].amount);
      } else {
        try adapter.getValueInUSDCents(message.tokenAmounts[i].amount) returns (uint256 v) {
          valueUSDCents += v;
        } catch {
          // token contributes zero value
        }
      }
    }

    uint256 fee = (valueUSDCents * uint256(cfg.feeBps)) / 10_000; // feeBps 5 -> 0.05%
    if (fee < cfg.minFeeUSDCents) fee = cfg.minFeeUSDCents; // floor
    if (fee > cfg.capUSDCents) fee = cfg.capUSDCents; // cap (<= 65_535)

    // `fee` is clamped to the uint16 `capUSDCents` above
    return (uint16(fee & 0xffff), baseCfg.gasForVerification, baseCfg.payloadSizeBytes);
  }

  // ---------------------------------------------------------------------------
  // Config administration
  // ---------------------------------------------------------------------------

  /// @notice Set (or update) the bps fee policy for a destination chain.
  function setFeeConfig(
    uint64 destChainSelector,
    BpsFeeConfig calldata config
  ) external onlyOwner {
    if (config.enabled && config.minFeeUSDCents == 0) revert MinFeeMustBeNonZero();
    if (config.feeBps > 10_000) revert FeeBpsTooHigh(config.feeBps);
    if (config.capUSDCents < config.minFeeUSDCents) revert CapBelowFloor(config.capUSDCents, config.minFeeUSDCents);
    if (config.enabled && address(_getRemoteChainConfig(destChainSelector).router) == address(0)) {
      revert RemoteChainNotSupported(destChainSelector);
    }
    s_feeConfig[destChainSelector] = config;
    emit BpsFeeConfigSet(destChainSelector, config);
  }

  /// @notice Set the fail-open/fail-closed posture for unpriced tokens.
  function setRequireAllTokensPriced(
    bool required
  ) external onlyOwner {
    s_requireAllTokensPriced = required;
    emit RequireAllTokensPricedSet(required);
  }

  /// @notice Register (or clear) the price adapter for a token. Pass
  ///         `adapter == address(0)` to unregister.
  function setPriceAdapter(
    address token,
    IPriceAdapter adapter
  ) external onlyOwner {
    _setPriceAdapter(token, adapter);
  }

  /// @notice Batch variant of setPriceAdapter.
  function setPriceAdapters(
    address[] calldata tokens,
    IPriceAdapter[] calldata adapters
  ) external onlyOwner {
    if (tokens.length != adapters.length) revert LengthMismatch();
    for (uint256 i = 0; i < tokens.length; ++i) {
      _setPriceAdapter(tokens[i], adapters[i]);
    }
  }

  function _setPriceAdapter(
    address token,
    IPriceAdapter adapter
  ) internal {
    if (token == address(0)) revert ZeroToken();
    // When registering (not clearing), the adapter must price exactly this token.
    if (address(adapter) != address(0)) {
      address adapterToken = adapter.token();
      if (adapterToken != token) revert AdapterTokenMismatch(token, adapterToken);
    }
    s_priceAdapter[token] = adapter;
    emit PriceAdapterSet(token, address(adapter));
  }

  /// @notice Read the bps fee policy for a destination chain.
  function getFeeConfig(
    uint64 destChainSelector
  ) external view returns (BpsFeeConfig memory) {
    return s_feeConfig[destChainSelector];
  }

  /// @notice Read the price adapter registered for a token (address(0) if none).
  function getPriceAdapter(
    address token
  ) external view returns (IPriceAdapter) {
    return s_priceAdapter[token];
  }

  /// @notice Read the current require-all-tokens-priced posture.
  function requireAllTokensPriced() external view returns (bool) {
    return s_requireAllTokensPriced;
  }

  /// @notice Off-chain monitoring aid: return the transferred tokens in
  ///         `message` that have NO registered price adapter and would
  ///         therefore contribute zero value under the fail-open policy.
  function getUnpricedTokens(
    Client.EVM2AnyMessage memory message
  ) external view returns (address[] memory unpriced) {
    uint256 nTokens = message.tokenAmounts.length;
    uint256 count = 0;
    for (uint256 i = 0; i < nTokens; ++i) {
      if (address(s_priceAdapter[message.tokenAmounts[i].token]) == address(0)) ++count;
    }
    unpriced = new address[](count);
    uint256 j = 0;
    for (uint256 i = 0; i < nTokens; ++i) {
      address token = message.tokenAmounts[i].token;
      if (address(s_priceAdapter[token]) == address(0)) unpriced[j++] = token;
    }
  }
}
