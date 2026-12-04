// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 SmartContract Chainlink Limited SEZC with contributions from Demerzel Solutions Limited
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {BpsFeeBaseVerifier} from "../src/components/BpsFeeBaseVerifier.sol";
import {BpsFeeConfig} from "../src/libraries/BpsFeeConfig.sol";
import {IPriceAdapter} from "../src/interfaces/IPriceAdapter.sol";
import {VerifiedTermsMessageBinding} from "../../../src/verified-terms/components/VerifiedTermsMessageBinding.sol";
import {VerifiedTermsVerifier} from "../../../src/verified-terms/components/VerifiedTermsVerifier.sol";
import {IVerifiedTermsVerifier} from "../../../src/verified-terms/interfaces/IVerifiedTermsVerifier.sol";
import {VerifiedTermsCodec} from "../../../src/verified-terms/libraries/VerifiedTermsCodec.sol";
import {VerifiedTermsLaneValidation} from "../../../src/verified-terms/libraries/VerifiedTermsLaneValidation.sol";

import {BaseVerifier} from "@chainlink/contracts-ccip/contracts/ccvs/components/BaseVerifier.sol";
import {
  SignatureQuorumValidator
} from "@chainlink/contracts-ccip/contracts/ccvs/components/SignatureQuorumValidator.sol";
import {IRouter} from "@chainlink/contracts-ccip/contracts/interfaces/IRouter.sol";
import {Client} from "@chainlink/contracts-ccip/contracts/libraries/Client.sol";
import {FinalityCodec} from "@chainlink/contracts-ccip/contracts/libraries/FinalityCodec.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";

import {MockPriceAdapter} from "./mocks/MockPriceAdapter.sol";
import {MockRMN} from "./mocks/MockRMN.sol";
import {MockRouter} from "./mocks/MockRouter.sol";

/// @notice Unit tests for the bps + floor + cap fee override and its config
///         administration. Deploys the real verifier (dummy constructor args)
///         and configures the inherited RemoteChainConfig through the real
///         `applyRemoteChainConfigUpdates` admin path.
contract BpsFeeBaseVerifierTest is Test {
  BpsFeeBaseVerifier internal verifier;
  MockRouter internal router;

  address internal constant OFF_RAMP = address(0x0FF1);

  MockPriceAdapter internal adapterA; // 1 token == $1000 == 100_000 cents
  MockPriceAdapter internal adapterB; // 1 token == $500  ==  50_000 cents

  address internal tokenA = makeAddr("tokenA");
  address internal tokenB = makeAddr("tokenB");
  address internal tokenUnpriced = makeAddr("tokenUnpriced");
  address internal stranger = makeAddr("stranger");

  // Destination selectors
  uint64 internal constant DEST = 1; // bps fee enabled
  uint64 internal constant DEST_FLAT = 2; // only base config, bps disabled
  uint64 internal constant UNCONFIGURED = 999; // never given a base config (no router)

  // Base (inherited) RemoteChainConfig values
  uint16 internal constant FLAT_FEE = 25; // cents
  uint32 internal constant GAS = 90_000;
  uint16 internal constant PAYLOAD = 256;

  // bps policy for DEST
  uint16 internal constant FEE_BPS = 5; // 0.05%
  uint16 internal constant MIN_CENTS = 10; // $0.10 floor
  uint16 internal constant CAP_CENTS = 1000; // $10 cap

  // Verified-terms fixtures
  uint64 internal constant SOURCE_CHAIN = 5009297550715157269;
  uint256 internal constant SIGNER_KEY = 0xA11CE;
  bytes4 internal constant FINALITY = bytes4(uint32(100));
  uint256 internal constant AMOUNT = 1e8;

  address internal s_sourcePool = makeAddr("sourcePool");
  address internal s_destPool = makeAddr("destPool");
  address internal s_token = makeAddr("token");
  address internal s_sender = 0x3333333333333333333333333333333333333333;
  address internal s_recipient = makeAddr("recipient");
  address internal s_consumer = makeAddr("consumer");

  function setUp() public {
    BpsFeeBaseVerifier.DynamicConfig memory dc =
      BpsFeeBaseVerifier.DynamicConfig({feeAggregator: makeAddr("agg"), allowlistAdmin: makeAddr("allowlistAdmin")});

    verifier = new BpsFeeBaseVerifier(
      dc,
      new string[](0), // storageLocations (may be empty)
      address(new MockRMN()), // rmn must be nonzero and is called by verifyMessage
      bytes4(uint32(1)), // versionTag must be nonzero
      1 // localChainSelector
    );

    router = new MockRouter();

    // Configure inherited base config for both destinations (gasForVerification must be != 0).
    BaseVerifier.RemoteChainConfigArgs[] memory args = new BaseVerifier.RemoteChainConfigArgs[](3);
    args[0] = BaseVerifier.RemoteChainConfigArgs({
      router: IRouter(makeAddr("router")),
      remoteChainSelector: DEST,
      allowlistEnabled: false,
      feeUSDCents: FLAT_FEE,
      gasForVerification: GAS,
      payloadSizeBytes: PAYLOAD
    });
    args[1] = BaseVerifier.RemoteChainConfigArgs({
      router: IRouter(makeAddr("router")),
      remoteChainSelector: DEST_FLAT,
      allowlistEnabled: false,
      feeUSDCents: FLAT_FEE,
      gasForVerification: GAS,
      payloadSizeBytes: PAYLOAD
    });
    args[2] = BaseVerifier.RemoteChainConfigArgs({
      router: IRouter(address(router)),
      remoteChainSelector: SOURCE_CHAIN,
      allowlistEnabled: false,
      feeUSDCents: 0,
      gasForVerification: GAS,
      payloadSizeBytes: 0
    });
    verifier.applyRemoteChainConfigUpdates(args);
    router.setOffRamp(SOURCE_CHAIN, OFF_RAMP, true);

    // bps policy on DEST only.
    verifier.setFeeConfig(
      DEST, BpsFeeConfig({feeBps: FEE_BPS, minFeeUSDCents: MIN_CENTS, capUSDCents: CAP_CENTS, enabled: true})
    );

    // Per-token adapters.
    adapterA = new MockPriceAdapter(tokenA, 100_000); // $1000 / token
    adapterB = new MockPriceAdapter(tokenB, 50_000); // $500 / token
    verifier.setPriceAdapter(tokenA, IPriceAdapter(address(adapterA)));
    verifier.setPriceAdapter(tokenB, IPriceAdapter(address(adapterB)));

    // Verified-terms setup: a source-chain signer, a lane, and the consumer hook.
    SignatureQuorumValidator.SignatureConfig[] memory signatures = new SignatureQuorumValidator.SignatureConfig[](1);
    signatures[0] = SignatureQuorumValidator.SignatureConfig({
      sourceChainSelector: SOURCE_CHAIN, threshold: 1, signers: _single(vm.addr(SIGNER_KEY))
    });
    verifier.applySignatureConfigs(new uint64[](0), signatures);

    BpsFeeBaseVerifier.LaneConfigArgs[] memory lanes = new BpsFeeBaseVerifier.LaneConfigArgs[](1);
    lanes[0] = BpsFeeBaseVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      config: BpsFeeBaseVerifier.LaneConfig({
        enabled: true,
        sourcePool: s_sourcePool,
        destPool: s_destPool,
        token: s_token,
        tokenDecimals: 8,
        localTokenDecimals: 8,
        minAmount: 0,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);
    verifier.setConsumer(s_consumer);
  }

  // --- helpers ---------------------------------------------------------------

  function _emptyMsg() internal pure returns (Client.EVM2AnyMessage memory m) {
    m.receiver = "";
    m.data = "";
    m.tokenAmounts = new Client.EVMTokenAmount[](0);
    m.feeToken = address(0);
    m.extraArgs = "";
  }

  function _msg(
    address token,
    uint256 amount
  ) internal pure returns (Client.EVM2AnyMessage memory m) {
    m = _emptyMsg();
    m.tokenAmounts = new Client.EVMTokenAmount[](1);
    m.tokenAmounts[0] = Client.EVMTokenAmount({token: token, amount: amount});
  }

  function _msg2(
    address t0,
    uint256 a0,
    address t1,
    uint256 a1
  ) internal pure returns (Client.EVM2AnyMessage memory m) {
    m = _emptyMsg();
    m.tokenAmounts = new Client.EVMTokenAmount[](2);
    m.tokenAmounts[0] = Client.EVMTokenAmount({token: t0, amount: a0});
    m.tokenAmounts[1] = Client.EVMTokenAmount({token: t1, amount: a1});
  }

  function _fee(
    uint64 dest,
    Client.EVM2AnyMessage memory m
  ) internal view returns (uint16 feeUSDCents) {
    uint32 gasForVerification;
    uint32 payloadSizeBytes;
    (feeUSDCents, gasForVerification, payloadSizeBytes) = verifier.getFee(dest, m, "", bytes4(0));
    assertEq(gasForVerification, GAS);
    assertEq(payloadSizeBytes, PAYLOAD);
  }

  // --- fee math --------------------------------------------------------------

  function test_getFee_disabled_returnsFlatFee() public view {
    // DEST_FLAT has base config but no enabled bps policy.
    (uint16 fee, uint32 gas, uint32 payload) = verifier.getFee(DEST_FLAT, _msg(tokenA, 1e18), "", bytes4(0));
    assertEq(fee, FLAT_FEE, "flat fee");
    assertEq(gas, GAS, "gas passthrough");
    assertEq(payload, PAYLOAD, "payload passthrough");
  }

  function test_getFee_inRange_returnsBpsFee() public view {
    // 1 tokenA == $1000 == 100_000 cents; 100_000 * 5 / 10_000 = 50 cents.
    assertEq(_fee(DEST, _msg(tokenA, 1e18)), 50);
  }

  function test_getFee_belowFloor_returnsFloor() public view {
    // 0.01 tokenA == $10 == 1000 cents; 1000 * 5 / 10_000 = 0 -> floor 10.
    assertEq(_fee(DEST, _msg(tokenA, 1e16)), MIN_CENTS);
  }

  function test_getFee_aboveCap_returnsCap() public view {
    // 100 tokenA == $100k == 10_000_000 cents; *5/10_000 = 5000 -> cap 1000.
    assertEq(_fee(DEST, _msg(tokenA, 100e18)), CAP_CENTS);
  }

  function test_getFee_dataOnly_returnsFlatFee() public view {
    (uint16 fee, uint32 gas, uint32 payload) = verifier.getFee(DEST, _emptyMsg(), "", bytes4(0));
    assertEq(fee, FLAT_FEE, "data-only -> flat fee");
    assertEq(gas, GAS, "gas passthrough");
    assertEq(payload, PAYLOAD, "payload passthrough");
  }

  function test_getFee_zeroValuedToken_stillFloor() public view {
    // A message that DOES carry a token which prices to zero
    // still clamps to the floor
    assertEq(_fee(DEST, _msg(tokenUnpriced, 5e18)), MIN_CENTS);
  }

  function test_getFee_multipleTokens_sumsValues() public view {
    // tokenA 1e18 -> 100_000, tokenB 1e18 -> 50_000; sum 150_000; *5/10_000 = 75.
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenB, 1e18)), 75);
  }

  function test_getFee_unregisteredToken_contributesZero() public view {
    // tokenA priced (100_000) + unpriced token (ignored) -> value 100_000 -> 50.
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenUnpriced, 5e18)), 50);
  }

  function test_getFee_hugeTransfer_capsWithoutRevert() public view {
    // Enormous amount must clamp to cap and never overflow the uint16 cast.
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(DEST, _msg(tokenA, 1e30), "", bytes4(0));
    assertEq(fee, CAP_CENTS);
    assertEq(gasForVerification, GAS);
    assertEq(payloadSizeBytes, PAYLOAD);
  }

  function testFuzz_getFee_withinBounds(
    uint256 amount
  ) public view {
    amount = bound(amount, 0, 1e33);
    uint16 fee = _fee(DEST, _msg(tokenA, amount));
    assertLe(fee, CAP_CENTS, "never above cap");
    assertGe(fee, MIN_CENTS, "never below floor (enabled)");
  }

  // --- access control --------------------------------------------------------

  function test_setFeeConfig_onlyOwner() public {
    vm.prank(stranger);
    vm.expectRevert();
    verifier.setFeeConfig(DEST, BpsFeeConfig({feeBps: 1, minFeeUSDCents: 1, capUSDCents: 2, enabled: true}));
  }

  function test_setPriceAdapter_onlyOwner() public {
    vm.prank(stranger);
    vm.expectRevert();
    verifier.setPriceAdapter(tokenA, IPriceAdapter(address(adapterA)));
  }

  function test_setPriceAdapters_onlyOwner() public {
    address[] memory tokens = new address[](1);
    IPriceAdapter[] memory adapters = new IPriceAdapter[](1);
    tokens[0] = tokenA;
    adapters[0] = IPriceAdapter(address(adapterA));
    vm.prank(stranger);
    vm.expectRevert();
    verifier.setPriceAdapters(tokens, adapters);
  }

  // --- validation ------------------------------------------------------------

  function test_setFeeConfig_revertsWhenCapBelowFloor() public {
    vm.expectRevert(abi.encodeWithSelector(BpsFeeBaseVerifier.CapBelowFloor.selector, uint16(50), uint16(100)));
    verifier.setFeeConfig(DEST, BpsFeeConfig({feeBps: 5, minFeeUSDCents: 100, capUSDCents: 50, enabled: true}));
  }

  function test_setFeeConfig_revertsWhenFeeBpsTooHigh() public {
    vm.expectRevert(abi.encodeWithSelector(BpsFeeBaseVerifier.FeeBpsTooHigh.selector, uint16(10_001)));
    verifier.setFeeConfig(DEST, BpsFeeConfig({feeBps: 10_001, minFeeUSDCents: 1, capUSDCents: 2, enabled: true}));
  }

  function test_getFee_revertsForUnconfiguredChain() public {
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.RemoteChainNotSupported.selector, UNCONFIGURED));
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(UNCONFIGURED, _msg(tokenA, 1e18), "", bytes4(0));
    assertEq(fee, 0);
    assertEq(gasForVerification, 0);
    assertEq(payloadSizeBytes, 0);
  }

  function test_setFeeConfig_revertsWhenEnablingUnconfiguredLane() public {
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.RemoteChainNotSupported.selector, UNCONFIGURED));
    verifier.setFeeConfig(UNCONFIGURED, BpsFeeConfig({feeBps: 5, minFeeUSDCents: 10, capUSDCents: 1000, enabled: true}));
  }

  function test_setFeeConfig_allowsDisablingUnconfiguredLane() public {
    // Disabling a lane never needs a base config (the check is enabled-only).
    verifier.setFeeConfig(
      UNCONFIGURED, BpsFeeConfig({feeBps: 5, minFeeUSDCents: 10, capUSDCents: 1000, enabled: false})
    );
    assertFalse(verifier.getFeeConfig(UNCONFIGURED).enabled);
  }

  function test_getFee_revertsForDisallowedFinality() public {
    verifier.setAllowedFinalityConfig(bytes4(uint32(100))); // allow block depth >= 100
    vm.expectRevert(
      abi.encodeWithSelector(FinalityCodec.InvalidRequestedFinality.selector, bytes4(uint32(50)), bytes4(uint32(100)))
    );
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(DEST, _msg(tokenA, 1e18), "", bytes4(uint32(50))); // depth 50 < 100 -> disallowed
    assertEq(fee, 0);
    assertEq(gasForVerification, 0);
    assertEq(payloadSizeBytes, 0);
  }

  function test_getFee_allowsPermittedFinality() public {
    verifier.setAllowedFinalityConfig(bytes4(uint32(100)));
    // depth 150 >= 100 is allowed; getFee proceeds and returns the in-range bps fee.
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(DEST, _msg(tokenA, 1e18), "", bytes4(uint32(150)));
    assertEq(fee, 50);
    assertEq(gasForVerification, GAS);
    assertEq(payloadSizeBytes, PAYLOAD);
  }

  function test_setFeeConfig_revertsWhenEnabledWithZeroFloor() public {
    vm.expectRevert(BpsFeeBaseVerifier.MinFeeMustBeNonZero.selector);
    verifier.setFeeConfig(DEST, BpsFeeConfig({feeBps: 5, minFeeUSDCents: 0, capUSDCents: 1000, enabled: true}));
  }

  function test_setFeeConfig_allowsZeroFloorWhenDisabled() public {
    // Disabled lanes fall back to the inherited flat fee, so a zero floor is fine.
    verifier.setFeeConfig(DEST_FLAT, BpsFeeConfig({feeBps: 5, minFeeUSDCents: 0, capUSDCents: 1000, enabled: false}));
    assertFalse(verifier.getFeeConfig(DEST_FLAT).enabled);
    assertEq(verifier.getFeeConfig(DEST_FLAT).minFeeUSDCents, 0);
  }

  function test_setFeeConfig_allowsZeroBpsWithNonZeroFloor() public {
    // feeBps == 0 with a non-zero floor is a legitimate flat-fee-via-floor lane.
    verifier.setFeeConfig(DEST, BpsFeeConfig({feeBps: 0, minFeeUSDCents: 10, capUSDCents: 1000, enabled: true}));
    assertEq(verifier.getFeeConfig(DEST).feeBps, 0);
    assertTrue(verifier.getFeeConfig(DEST).enabled);
  }

  function test_setPriceAdapter_revertsOnZeroToken() public {
    vm.expectRevert(BpsFeeBaseVerifier.ZeroToken.selector);
    verifier.setPriceAdapter(address(0), IPriceAdapter(address(adapterA)));
  }

  function test_setPriceAdapters_revertsOnLengthMismatch() public {
    address[] memory tokens = new address[](2);
    IPriceAdapter[] memory adapters = new IPriceAdapter[](1);
    vm.expectRevert(BpsFeeBaseVerifier.LengthMismatch.selector);
    verifier.setPriceAdapters(tokens, adapters);
  }

  function test_setPriceAdapter_revertsOnTokenMismatch() public {
    // adapterA prices tokenA; registering it under tokenB must revert.
    vm.expectRevert(abi.encodeWithSelector(BpsFeeBaseVerifier.AdapterTokenMismatch.selector, tokenB, tokenA));
    verifier.setPriceAdapter(tokenB, IPriceAdapter(address(adapterA)));
  }

  function test_setPriceAdapter_revertsOnNonContractAdapter() public {
    // An EOA "adapter" has no code, so adapter.token() reverts and registration fails.
    vm.expectRevert();
    verifier.setPriceAdapter(tokenA, IPriceAdapter(makeAddr("notAnAdapter")));
  }

  function test_setPriceAdapter_allowsClearing() public {
    // Clearing (adapter == 0) skips the token() check.
    verifier.setPriceAdapter(tokenA, IPriceAdapter(address(0)));
    assertEq(address(verifier.getPriceAdapter(tokenA)), address(0));
  }

  // --- getters ---------------------------------------------------------------

  function test_getters_roundtrip() public view {
    BpsFeeConfig memory cfg = verifier.getFeeConfig(DEST);
    assertEq(cfg.feeBps, FEE_BPS);
    assertTrue(cfg.enabled);
    assertEq(address(verifier.getPriceAdapter(tokenA)), address(adapterA));
    assertEq(address(verifier.getPriceAdapter(tokenUnpriced)), address(0));
  }

  function test_getUnpricedTokens_flagsOnlyUnregistered() public view {
    // tokenA priced, tokenUnpriced not -> only tokenUnpriced returned.
    address[] memory unpriced = verifier.getUnpricedTokens(_msg2(tokenA, 1e18, tokenUnpriced, 5e18));
    assertEq(unpriced.length, 1, "one unpriced");
    assertEq(unpriced[0], tokenUnpriced, "the unregistered token");
  }

  function test_getUnpricedTokens_emptyWhenAllPriced() public view {
    address[] memory unpriced = verifier.getUnpricedTokens(_msg2(tokenA, 1e18, tokenB, 1e18));
    assertEq(unpriced.length, 0, "all priced -> none flagged");
  }

  function test_getUnpricedTokens_reportsAll() public {
    address[] memory unpriced = verifier.getUnpricedTokens(_msg2(tokenUnpriced, 1e18, makeAddr("tok2"), 1e18));
    assertEq(unpriced.length, 2, "both unpriced");
  }

  function test_requireAllTokensPriced_defaultsFalse_failsOpen() public view {
    // Default posture: an unregistered token still contributes zero (no revert),
    // so tokenA(100_000) + unpriced -> 50 cents, matching legacy behavior.
    assertFalse(verifier.requireAllTokensPriced(), "default fail-open");
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenUnpriced, 5e18)), 50);
  }

  function test_requireAllTokensPriced_strict_revertsOnUnpriced() public {
    verifier.setRequireAllTokensPriced(true);
    assertTrue(verifier.requireAllTokensPriced(), "strict posture set");
    // Now an unregistered token blocks the quote instead of pricing to zero.
    vm.expectRevert(abi.encodeWithSelector(BpsFeeBaseVerifier.UnpricedToken.selector, tokenUnpriced));
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(DEST, _msg2(tokenA, 1e18, tokenUnpriced, 5e18), "", bytes4(0));
    assertEq(fee, 0);
    assertEq(gasForVerification, 0);
    assertEq(payloadSizeBytes, 0);
  }

  function test_requireAllTokensPriced_strict_passesWhenAllPriced() public {
    verifier.setRequireAllTokensPriced(true);
    // Every token priced -> strict mode is a no-op; normal bps fee returned.
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenB, 1e18)), 75);
  }

  function test_setRequireAllTokensPriced_onlyOwner() public {
    vm.prank(stranger);
    vm.expectRevert();
    verifier.setRequireAllTokensPriced(true);
  }

  function test_getFee_brokenFeed_degradesToFloor() public {
    // adapterA is the only token; make its feed "stale" so the adapter reverts.
    adapterA.setShouldRevert(true);
    // Fail-open default: token degrades to zero value -> fee clamps to the floor,
    // and crucially getFee does NOT revert.
    assertEq(_fee(DEST, _msg(tokenA, 1e18)), MIN_CENTS);
  }

  function test_getFee_brokenFeed_stillPricesHealthyTokens() public {
    // tokenA healthy ($1000 -> 100_000), tokenB's feed broken (-> 0).
    adapterB.setShouldRevert(true);
    // Value = 100_000 (tokenA only); 100_000 * 5 / 10_000 = 50. No revert.
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenB, 1e18)), 50);
  }

  function test_getFee_allFeedsBroken_returnsFloor() public {
    adapterA.setShouldRevert(true);
    adapterB.setShouldRevert(true);
    // Both degrade to zero -> value 0 -> floor. Still no revert.
    assertEq(_fee(DEST, _msg2(tokenA, 1e18, tokenB, 1e18)), MIN_CENTS);
  }

  function test_getFee_brokenFeed_strictReverts_bubblesAdapterError() public {
    verifier.setRequireAllTokensPriced(true);
    adapterA.setShouldRevert(true);
    // Fail-closed: the adapter's own revert bubbles unwrapped,
    // rather than degrading to the floor.
    vm.expectRevert(MockPriceAdapter.MockAdapterReverted.selector);
    (uint16 fee, uint32 gasForVerification, uint32 payloadSizeBytes) =
      verifier.getFee(DEST, _msg(tokenA, 1e18), "", bytes4(0));
    assertEq(fee, 0);
    assertEq(gasForVerification, 0);
    assertEq(payloadSizeBytes, 0);
  }

  function test_getFee_healthyFeed_unaffectedByPolicy() public {
    // Sanity: with healthy feeds, flipping the posture doesn't change the fee.
    uint16 openFee = _fee(DEST, _msg(tokenA, 1e18));
    verifier.setRequireAllTokensPriced(true);
    assertEq(_fee(DEST, _msg(tokenA, 1e18)), openFee, "healthy feed: policy-agnostic");
  }

  // ---------------------------------------------------------------------------
  // Verified terms
  // ---------------------------------------------------------------------------

  function test_verifyMessage_TokenTransfer_StoresAndConsumesPending() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    _verify(message, messageId);

    VerifiedTermsVerifier.PendingReleaseOrMint memory pending = verifier.getPendingReleaseOrMint();
    assertTrue(pending.exists);
    assertEq(pending.messageId, messageId);
    assertEq(pending.termsHash, VerifiedTermsCodec.hash(_terms(message)));

    vm.prank(s_consumer);
    bytes32 consumedId = verifier.consumeReleaseOrMint(_terms(message));
    assertEq(consumedId, messageId);
    assertFalse(verifier.getPendingReleaseOrMint().exists);

    vm.prank(s_consumer);
    vm.expectRevert(VerifiedTermsVerifier.NoPendingReleaseOrMint.selector);
    bytes32 consumedAgain = verifier.consumeReleaseOrMint(_terms(message));
    assertEq(consumedAgain, bytes32(0));
  }

  function test_verifyMessage_DataOnly_NoPending() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildDataOnlyMessage();
    _verify(message, messageId);

    assertFalse(verifier.getPendingReleaseOrMint().exists);
  }

  function test_verifyMessage_RevertWhen_MessageHashMismatch() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    bytes32 wrongHash = bytes32(uint256(messageId) ^ 1);

    vm.expectRevert(
      abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidMessageHash.selector, messageId, wrongHash)
    );
    verifier.verifyMessage(message, wrongHash, "");
  }

  function test_verifyMessage_RevertWhen_WrongLocalChain() public {
    (MessageV1Codec.MessageV1 memory message,) = _buildTokenMessage();
    message.destChainSelector = 2;
    bytes32 messageId = keccak256(MessageV1Codec._encodeMessageV1(message));

    bytes memory results = _verifierResults(messageId);
    vm.expectRevert(abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidDestChain.selector, 1, 2));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_verifyMessage_RevertWhen_CallerIsNotOffRamp() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    bytes memory results = _verifierResults(messageId);

    address caller = makeAddr("caller");
    vm.prank(caller);
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.CallerIsNotARampOnRouter.selector, caller));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_applyLaneConfig_RevertWhen_MixedDecimals() public {
    BpsFeeBaseVerifier.LaneConfigArgs[] memory lanes = new BpsFeeBaseVerifier.LaneConfigArgs[](1);
    lanes[0] = BpsFeeBaseVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      config: BpsFeeBaseVerifier.LaneConfig({
        enabled: true,
        sourcePool: s_sourcePool,
        destPool: s_destPool,
        token: s_token,
        tokenDecimals: 8,
        localTokenDecimals: 6,
        minAmount: 0,
        maxAmount: 0
      })
    });

    vm.expectRevert(abi.encodeWithSelector(VerifiedTermsLaneValidation.MixedDecimalsNotSupported.selector, 8, 6));
    verifier.applyLaneConfigUpdates(lanes);
  }

  function test_verifyMessage_RevertWhen_LaneNotEnabled() public {
    BpsFeeBaseVerifier.LaneConfigArgs[] memory lanes = new BpsFeeBaseVerifier.LaneConfigArgs[](1);
    lanes[0] = BpsFeeBaseVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      config: BpsFeeBaseVerifier.LaneConfig({
        enabled: false,
        sourcePool: s_sourcePool,
        destPool: s_destPool,
        token: s_token,
        tokenDecimals: 8,
        localTokenDecimals: 8,
        minAmount: 0,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);

    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    bytes memory results = _verifierResults(messageId);
    vm.prank(OFF_RAMP);
    vm.expectRevert(abi.encodeWithSelector(BpsFeeBaseVerifier.LaneNotEnabled.selector, SOURCE_CHAIN));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_consumeReleaseOrMint_RevertWhen_CallerNotConsumer() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    _verify(message, messageId);

    address caller = makeAddr("caller");
    vm.prank(caller);
    vm.expectRevert(abi.encodeWithSelector(VerifiedTermsVerifier.CallerNotConsumer.selector, caller));
    bytes32 consumedAgain = verifier.consumeReleaseOrMint(_terms(message));
    assertEq(consumedAgain, bytes32(0));
  }

  function test_consumeReleaseOrMint_RevertWhen_WrongLocalAmount() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _buildTokenMessage();
    _verify(message, messageId);

    IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms = _terms(message);
    terms.localAmount = AMOUNT - 1;

    vm.prank(s_consumer);
    vm.expectRevert(VerifiedTermsVerifier.InvalidReleaseOrMintTerms.selector);
    bytes32 consumedAgain = verifier.consumeReleaseOrMint(terms);
    assertEq(consumedAgain, bytes32(0));
  }

  function test_setConsumer_RevertWhen_Zero() public {
    vm.expectRevert(VerifiedTermsVerifier.ZeroConsumer.selector);
    verifier.setConsumer(address(0));
  }

  function _buildTokenMessage() internal view returns (MessageV1Codec.MessageV1 memory message, bytes32 messageId) {
    message = _buildBaseMessage();
    message.tokenTransfer = new MessageV1Codec.TokenTransferV1[](1);
    message.tokenTransfer[0] = MessageV1Codec.TokenTransferV1({
      amount: AMOUNT,
      sourcePoolAddress: abi.encode(s_sourcePool),
      sourceTokenAddress: abi.encode(s_token),
      destTokenAddress: abi.encodePacked(s_token),
      tokenReceiver: abi.encodePacked(s_recipient),
      extraData: abi.encode(uint256(8))
    });

    messageId = keccak256(MessageV1Codec._encodeMessageV1(message));
  }

  function _buildDataOnlyMessage() internal view returns (MessageV1Codec.MessageV1 memory message, bytes32 messageId) {
    message = _buildBaseMessage();
    message.tokenTransfer = new MessageV1Codec.TokenTransferV1[](0);

    messageId = keccak256(MessageV1Codec._encodeMessageV1(message));
  }

  function _buildBaseMessage() internal view returns (MessageV1Codec.MessageV1 memory) {
    return MessageV1Codec.MessageV1({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: 1,
      messageNumber: 1,
      executionGasLimit: 200_000,
      ccipReceiveGasLimit: 0,
      finality: FINALITY,
      ccvAndExecutorHash: bytes32(0),
      onRampAddress: abi.encode(address(0x0A11)),
      offRampAddress: abi.encodePacked(address(0x0FF1)),
      sender: abi.encode(s_sender),
      receiver: abi.encodePacked(s_recipient),
      destBlob: "",
      tokenTransfer: new MessageV1Codec.TokenTransferV1[](0),
      data: ""
    });
  }

  function _terms(
    MessageV1Codec.MessageV1 memory message
  ) internal view returns (IVerifiedTermsVerifier.ReleaseOrMintTerms memory) {
    return IVerifiedTermsVerifier.ReleaseOrMintTerms({
      sourceChainSelector: message.sourceChainSelector,
      sourcePool: s_sourcePool,
      destPool: s_destPool,
      originalSender: s_sender,
      sourceAmount: AMOUNT,
      localAmount: AMOUNT,
      recipient: s_recipient,
      finality: message.finality,
      localToken: s_token
    });
  }

  function _setLane(
    uint8 localTokenDecimals
  ) internal {
    BpsFeeBaseVerifier.LaneConfigArgs[] memory lanes = new BpsFeeBaseVerifier.LaneConfigArgs[](1);
    lanes[0] = BpsFeeBaseVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      config: BpsFeeBaseVerifier.LaneConfig({
        enabled: true,
        sourcePool: s_sourcePool,
        destPool: s_destPool,
        token: s_token,
        tokenDecimals: 8,
        localTokenDecimals: localTokenDecimals,
        minAmount: 0,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);
  }

  function _verify(
    MessageV1Codec.MessageV1 memory message,
    bytes32 messageId
  ) internal {
    bytes memory results = _verifierResults(messageId);
    vm.prank(OFF_RAMP);
    verifier.verifyMessage(message, messageId, results);
  }

  function _verifierResults(
    bytes32 messageId
  ) internal view returns (bytes memory) {
    (bytes32 r, bytes32 s) = _signWithV27(SIGNER_KEY, keccak256(bytes.concat(verifier.versionTag(), messageId)));
    return abi.encodePacked(verifier.versionTag(), uint16(64), r, s);
  }

  function _signWithV27(
    uint256 privateKey,
    bytes32 hash
  ) internal pure returns (bytes32 r, bytes32 s) {
    (uint8 v, bytes32 _r, bytes32 _s) = vm.sign(privateKey, hash);
    if (v == 28) {
      uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
      _s = bytes32(n - uint256(_s));
    }
    return (_r, _s);
  }

  function _single(
    address value
  ) internal pure returns (address[] memory values) {
    values = new address[](1);
    values[0] = value;
  }
}
