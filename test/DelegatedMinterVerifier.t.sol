// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {BaseVerifier} from "@chainlink/contracts-ccip/contracts/ccvs/components/BaseVerifier.sol";
import {IPoolV2} from "@chainlink/contracts-ccip/contracts/interfaces/IPoolV2.sol";
import {IRouter} from "@chainlink/contracts-ccip/contracts/interfaces/IRouter.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";
import {Pool} from "@chainlink/contracts-ccip/contracts/libraries/Pool.sol";
import {TokenPool} from "@chainlink/contracts-ccip/contracts/pools/TokenPool.sol";

import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";

import {DelegatedMinterVerifier} from "../src/delegated-minter/components/DelegatedMinterVerifier.sol";
import {DelegatedMinterTokenPool} from "../src/delegated-minter/components/DelegatedMinterTokenPool.sol";
import {VerifiedTermsMessageBinding} from "../src/verified-terms/components/VerifiedTermsMessageBinding.sol";
import {VerifiedTermsVerifier} from "../src/verified-terms/components/VerifiedTermsVerifier.sol";
import {IVerifiedTermsVerifier} from "../src/verified-terms/interfaces/IVerifiedTermsVerifier.sol";
import {VerifiedTermsCodec} from "../src/verified-terms/libraries/VerifiedTermsCodec.sol";

import {MockERC20} from "./mocks/MockERC20.sol";
import {MockRMN} from "./mocks/MockRMN.sol";
import {MockRouter} from "./mocks/MockRouter.sol";

contract DelegatedMinterHarness is DelegatedMinterVerifier {
  bool public lockOrBurnCalled;
  bool public releaseOrMintCalled;
  bytes32 public lockOrBurnMessageId;
  bytes32 public releaseOrMintMessageId;

  constructor(
    string[] memory storageLocations,
    address rmn,
    bytes4 versionTag,
    uint64 localChainSelector
  ) DelegatedMinterVerifier(storageLocations, rmn, versionTag, localChainSelector) {}

  function typeAndVersion() external pure override returns (string memory) {
    return "DelegatedMinterHarness 1.0.0";
  }

  function _lockOrBurn(
    MessageV1Codec.MessageV1 calldata,
    bytes32 messageId,
    address,
    uint256,
    bytes calldata
  ) internal override returns (bytes memory) {
    lockOrBurnCalled = true;
    lockOrBurnMessageId = messageId;
    return "";
  }

  function _releaseOrMint(
    MessageV1Codec.MessageV1 calldata,
    bytes32 messageId,
    bytes calldata
  ) internal override {
    releaseOrMintCalled = true;
    releaseOrMintMessageId = messageId;
  }
}

contract VerifiedTermsHarness is VerifiedTermsVerifier {
  constructor(
    uint64 localChainSelector
  ) VerifiedTermsVerifier(localChainSelector) {}

  function setConsumerExposed(
    address newConsumer
  ) external {
    _setConsumer(newConsumer);
  }

  function record(
    IVerifiedTermsVerifier.ReleaseOrMintTerms calldata terms,
    bytes32 messageId
  ) external {
    _recordPendingReleaseOrMint(terms, messageId);
  }

  function validate(
    MessageV1Codec.MessageV1 calldata message,
    bytes32 messageId
  ) external view {
    _validateMessageBinding(message, messageId);
  }
}

contract DelegatedMinterTokenPoolHarness is DelegatedMinterTokenPool {
  constructor(
    IERC20 token,
    uint8 localTokenDecimals,
    address verifier,
    address rmnProxy,
    address router
  ) DelegatedMinterTokenPool(token, localTokenDecimals, verifier, rmnProxy, router) {}

  function typeAndVersion() external pure override returns (string memory) {
    return "DelegatedMinterTokenPoolHarness 1.0.0";
  }
}

contract DelegatedMinterVerifierTest is Test {
  uint64 internal constant SOURCE_CHAIN = 1;
  uint64 internal constant DEST_CHAIN = 2;
  bytes4 internal constant VERSION_TAG = 0x00020001;
  bytes4 internal constant FINALITY = bytes4(uint32(100));
  address internal constant OFF_RAMP = address(0x0FF1);
  address internal constant ON_RAMP = address(0x0A11);
  address internal constant SENDER = address(0x5E4D);
  address internal constant RECIPIENT = address(0xCAFE);
  address internal constant CONSUMER = address(0xC0DE);
  address internal constant RESOLVER = address(0x1234);
  uint256 internal constant AMOUNT = 1e18;

  MockRMN internal rmn;
  MockRouter internal router;
  MockERC20 internal token;
  DelegatedMinterHarness internal verifier;
  VerifiedTermsHarness internal terms;
  DelegatedMinterTokenPoolHarness internal pool;

  function setUp() public {
    rmn = new MockRMN();
    router = new MockRouter();
    token = new MockERC20("Token", "TKN");

    verifier = new DelegatedMinterHarness(new string[](0), address(rmn), VERSION_TAG, DEST_CHAIN);
    terms = new VerifiedTermsHarness(DEST_CHAIN);
    pool = new DelegatedMinterTokenPoolHarness(IERC20(address(token)), 18, RESOLVER, address(rmn), address(router));

    BaseVerifier.RemoteChainConfigArgs[] memory configs = new BaseVerifier.RemoteChainConfigArgs[](2);
    configs[0] = BaseVerifier.RemoteChainConfigArgs({
      router: IRouter(address(router)),
      remoteChainSelector: SOURCE_CHAIN,
      allowlistEnabled: false,
      feeUSDCents: 0,
      gasForVerification: 200_000,
      payloadSizeBytes: 0
    });
    configs[1] = BaseVerifier.RemoteChainConfigArgs({
      router: IRouter(address(router)),
      remoteChainSelector: DEST_CHAIN,
      allowlistEnabled: false,
      feeUSDCents: 0,
      gasForVerification: 200_000,
      payloadSizeBytes: 0
    });
    verifier.applyRemoteChainConfigUpdates(configs);

    router.setOffRamp(SOURCE_CHAIN, OFF_RAMP, true);
    router.setOnRamp(DEST_CHAIN, ON_RAMP);
  }

  function test_forwardToVerifier_callsLockOrBurn() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();

    vm.prank(ON_RAMP);
    verifier.forwardToVerifier(message, messageId, address(0), 0, "");

    assertTrue(verifier.lockOrBurnCalled());
    assertEq(verifier.lockOrBurnMessageId(), messageId);
  }

  function test_forwardToVerifier_rejectsWrongOnRamp() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();

    vm.prank(address(0xBAD));
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.CallerIsNotARampOnRouter.selector, address(0xBAD)));
    verifier.forwardToVerifier(message, messageId, address(0), 0, "");
  }

  function test_verifyMessage_callsReleaseOrMint() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = abi.encodePacked(VERSION_TAG);

    vm.prank(OFF_RAMP);
    verifier.verifyMessage(message, messageId, results);

    assertTrue(verifier.releaseOrMintCalled());
    assertEq(verifier.releaseOrMintMessageId(), messageId);
  }

  function test_verifyMessage_rejectsWrongVersion() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = abi.encodePacked(bytes4(0x01020304));

    vm.prank(OFF_RAMP);
    vm.expectRevert(
      abi.encodeWithSelector(DelegatedMinterVerifier.InvalidCCVVersion.selector, VERSION_TAG, bytes4(0x01020304))
    );
    verifier.verifyMessage(message, messageId, results);
  }

  function test_verifyMessage_rejectsWrongOffRamp() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();

    vm.prank(address(0xBAD));
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.CallerIsNotARampOnRouter.selector, address(0xBAD)));
    verifier.verifyMessage(message, messageId, abi.encodePacked(VERSION_TAG));
  }

  function test_verifyMessage_rejectsWrongMessageHash() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes32 wrongHash = bytes32(uint256(messageId) ^ 1);

    vm.prank(OFF_RAMP);
    vm.expectRevert(
      abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidMessageHash.selector, messageId, wrongHash)
    );
    verifier.verifyMessage(message, wrongHash, abi.encodePacked(VERSION_TAG));
  }

  function test_verifyMessage_rejectsWrongDestChain() public {
    (MessageV1Codec.MessageV1 memory message,) = _message();
    message.destChainSelector = DEST_CHAIN + 1;
    bytes32 messageId = _messageId(message);

    vm.prank(OFF_RAMP);
    vm.expectRevert(
      abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidDestChain.selector, DEST_CHAIN, DEST_CHAIN + 1)
    );
    verifier.verifyMessage(message, messageId, abi.encodePacked(VERSION_TAG));
  }

  function test_terms_roundTrip() public {
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory releaseTerms = _terms();
    bytes32 messageId = keccak256("message");

    terms.setConsumerExposed(CONSUMER);
    terms.record(releaseTerms, messageId);

    VerifiedTermsVerifier.PendingReleaseOrMint memory pending = terms.getPendingReleaseOrMint();
    assertTrue(pending.exists);
    assertEq(pending.messageId, messageId);
    assertEq(pending.termsHash, VerifiedTermsCodec.hash(releaseTerms));

    vm.prank(CONSUMER);
    assertEq(terms.consumeReleaseOrMint(releaseTerms), messageId);

    assertFalse(terms.getPendingReleaseOrMint().exists);
  }

  function test_terms_rejectsWrongConsumer() public {
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory releaseTerms = _terms();
    bytes32 messageId = keccak256("message");

    terms.setConsumerExposed(CONSUMER);
    terms.record(releaseTerms, messageId);

    vm.prank(address(0xBAD));
    vm.expectRevert(abi.encodeWithSelector(VerifiedTermsVerifier.CallerNotConsumer.selector, address(0xBAD)));
    terms.consumeReleaseOrMint(releaseTerms);
  }

  function test_terms_rejectsNoPending() public {
    terms.setConsumerExposed(CONSUMER);

    vm.prank(CONSUMER);
    vm.expectRevert(VerifiedTermsVerifier.NoPendingReleaseOrMint.selector);
    terms.consumeReleaseOrMint(_terms());
  }

  function test_terms_rejectsWrongTerms() public {
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory releaseTerms = _terms();
    bytes32 messageId = keccak256("message");

    terms.setConsumerExposed(CONSUMER);
    terms.record(releaseTerms, messageId);

    releaseTerms.localAmount += 1;

    vm.prank(CONSUMER);
    vm.expectRevert(VerifiedTermsVerifier.InvalidReleaseOrMintTerms.selector);
    terms.consumeReleaseOrMint(releaseTerms);
  }

  function test_binding_rejectsWrongHash() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes32 wrongHash = bytes32(uint256(messageId) ^ 1);

    vm.expectRevert(
      abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidMessageHash.selector, messageId, wrongHash)
    );
    terms.validate(message, wrongHash);
  }

  function test_binding_rejectsWrongDestChain() public {
    (MessageV1Codec.MessageV1 memory message,) = _message();
    message.destChainSelector = DEST_CHAIN + 1;
    bytes32 messageId = _messageId(message);

    vm.expectRevert(
      abi.encodeWithSelector(VerifiedTermsMessageBinding.InvalidDestChain.selector, DEST_CHAIN, DEST_CHAIN + 1)
    );
    terms.validate(message, messageId);
  }

  function test_pool_getRequiredCCVs() public view {
    address[] memory ccvs =
      pool.getRequiredCCVs(address(token), DEST_CHAIN, 1, bytes4(0), "", IPoolV2.MessageDirection.Outbound);

    assertEq(ccvs.length, 2);
    assertEq(ccvs[0], RESOLVER);
    assertEq(ccvs[1], address(0));
  }

  function test_pool_rejectsIPoolV1() public {
    Pool.LockOrBurnInV1 memory lock;
    vm.expectRevert(DelegatedMinterTokenPool.IPoolV1NotSupported.selector);
    pool.lockOrBurn(lock);

    Pool.ReleaseOrMintInV1 memory release;
    vm.expectRevert(DelegatedMinterTokenPool.IPoolV1NotSupported.selector);
    pool.releaseOrMint(release);
  }

  function test_pool_constructor_rejectsZeroVerifier() public {
    vm.expectRevert(TokenPool.ZeroAddressInvalid.selector);
    new DelegatedMinterTokenPoolHarness(IERC20(address(token)), 18, address(0), address(rmn), address(router));
  }

  function _message() internal pure returns (MessageV1Codec.MessageV1 memory message, bytes32 messageId) {
    message = MessageV1Codec.MessageV1({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: DEST_CHAIN,
      messageNumber: 1,
      executionGasLimit: 200_000,
      ccipReceiveGasLimit: 0,
      finality: FINALITY,
      ccvAndExecutorHash: bytes32(0),
      onRampAddress: abi.encode(ON_RAMP),
      offRampAddress: abi.encodePacked(OFF_RAMP),
      sender: abi.encode(SENDER),
      receiver: abi.encodePacked(RECIPIENT),
      destBlob: "",
      tokenTransfer: new MessageV1Codec.TokenTransferV1[](0),
      data: ""
    });

    messageId = _messageId(message);
  }

  function _messageId(
    MessageV1Codec.MessageV1 memory message
  ) internal pure returns (bytes32) {
    return keccak256(MessageV1Codec._encodeMessageV1(message));
  }

  function _terms() internal pure returns (IVerifiedTermsVerifier.ReleaseOrMintTerms memory) {
    return IVerifiedTermsVerifier.ReleaseOrMintTerms({
      sourceChainSelector: SOURCE_CHAIN,
      sourcePool: address(0x5100),
      destPool: address(0x0DE5),
      originalSender: SENDER,
      sourceAmount: AMOUNT,
      localAmount: AMOUNT,
      recipient: RECIPIENT,
      finality: FINALITY,
      localToken: address(0x7000)
    });
  }
}
