// SPDX-License-Identifier: BUSL-1.1
// SPDX-FileCopyrightText: 2026 Chainlink Labs Inc. and its affiliates with contributions from Demerzel Solutions Limited
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {BaseVerifier} from "@chainlink/contracts-ccip/contracts/ccvs/components/BaseVerifier.sol";
import {SignatureQuorumValidator} from "@chainlink/contracts-ccip/contracts/ccvs/components/SignatureQuorumValidator.sol";
import {IPoolV2} from "@chainlink/contracts-ccip/contracts/interfaces/IPoolV2.sol";
import {IRouter} from "@chainlink/contracts-ccip/contracts/interfaces/IRouter.sol";
import {MessageV1Codec} from "@chainlink/contracts-ccip/contracts/libraries/MessageV1Codec.sol";
import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";

import {AttestedVerifier} from "../src/components/AttestedVerifier.sol";
import {AttestedTokenPool} from "../src/components/AttestedTokenPool.sol";
import {IVerifiedTermsVerifier} from "../../../src/verified-terms/interfaces/IVerifiedTermsVerifier.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockTokenMessenger} from "./mocks/MockTokenMessenger.sol";
import {MockRMN} from "./mocks/MockRMN.sol";
import {MockRouter} from "./mocks/MockRouter.sol";

contract AttestedVerifierTest is Test {
  uint64 internal constant SOURCE_CHAIN = 1;
  uint64 internal constant DEST_CHAIN = 2;
  bytes4 internal constant VERSION_TAG = 0x00030001;
  bytes4 internal constant FINALITY = bytes4(uint32(100));
  bytes32 internal constant MESSAGE_ID = keccak256("message");
  address internal constant OFF_RAMP = address(0x0FF1);
  address internal constant ON_RAMP = address(0x0A11);
  address internal constant SENDER = address(0x5E4D);
  address internal constant RECIPIENT = address(0xCAFE);
  address internal constant SOURCE_POOL = address(0x5100);
  address internal constant DEST_POOL = address(0x0DE5);
  uint256 internal constant AMOUNT = 1e18;

  uint256 internal constant SIGNER_KEY = 0xA11CE;
  address internal signer;

  MockRMN internal rmn;
  MockRouter internal router;
  MockERC20 internal token;
  MockTokenMessenger internal messenger;
  AttestedVerifier internal verifier;

  function setUp() public {
    signer = vm.addr(SIGNER_KEY);
    rmn = new MockRMN();
    router = new MockRouter();
    token = new MockERC20("Token", "TKN");
    messenger = new MockTokenMessenger(token);
    verifier = new AttestedVerifier(new string[](0), address(rmn), VERSION_TAG, DEST_CHAIN, messenger);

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

    address[] memory signers = new address[](1);
    signers[0] = signer;
    SignatureQuorumValidator.SignatureConfig[] memory signatureConfigs =
      new SignatureQuorumValidator.SignatureConfig[](1);
    signatureConfigs[0] =
      SignatureQuorumValidator.SignatureConfig({sourceChainSelector: SOURCE_CHAIN, threshold: 1, signers: signers});
    verifier.applySignatureConfigs(new uint64[](0), signatureConfigs);

    AttestedVerifier.LaneConfigArgs[] memory lanes = new AttestedVerifier.LaneConfigArgs[](1);
    lanes[0] = AttestedVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: DEST_CHAIN,
      config: AttestedVerifier.LaneConfig({
        enabled: true,
        sourcePool: SOURCE_POOL,
        destPool: DEST_POOL,
        token: address(token),
        tokenDecimals: 18,
        localTokenDecimals: 18,
        minAmount: 1,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);

    token.mint(address(verifier), AMOUNT);
  }

  function test_forwardToVerifier_burnsThroughTheMover() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();

    vm.prank(ON_RAMP);
    bytes memory results = verifier.forwardToVerifier(message, messageId, address(0), 0, "");

    assertEq(results, abi.encodePacked(VERSION_TAG));
    assertEq(messenger.burnCount(), 1);
    assertEq(token.balanceOf(address(messenger)), AMOUNT);
    assertEq(token.balanceOf(address(verifier)), 0);
    assertTrue(messenger.consumed(messageId));
  }

  function test_forwardToVerifier_rejectsWrongOnRamp() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();

    vm.prank(address(0xBAD));
    vm.expectRevert(abi.encodeWithSelector(BaseVerifier.CallerIsNotARampOnRouter.selector, address(0xBAD)));
    verifier.forwardToVerifier(message, messageId, address(0), 0, "");
  }

  function test_verifyMessage_mintsThroughTheMover() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = _signedResults(_attestation(messageId), SIGNER_KEY);

    vm.prank(OFF_RAMP);
    verifier.verifyMessage(message, messageId, results);

    assertEq(messenger.mintCount(), 1);
    assertEq(token.balanceOf(RECIPIENT), AMOUNT);
    assertTrue(messenger.consumed(messageId));
  }

  function test_verifyMessage_rejectsWrongSigner() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = _signedResults(_attestation(messageId), 0xB0B);

    vm.prank(OFF_RAMP);
    vm.expectRevert(SignatureQuorumValidator.UnauthorizedSigner.selector);
    verifier.verifyMessage(message, messageId, results);
  }

  function test_verifyMessage_rejectsWrongMessageId() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    AttestedVerifier.Attestation memory attestation = _attestation(messageId);
    attestation.messageId = keccak256("other");
    bytes memory results = _signedResults(attestation, SIGNER_KEY);

    vm.prank(OFF_RAMP);
    vm.expectRevert(abi.encodeWithSelector(AttestedVerifier.InvalidAttestation.selector, "messageId"));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_verifyMessage_rejectsDisabledLane() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = _signedResults(_attestation(messageId), SIGNER_KEY);

    AttestedVerifier.LaneConfigArgs[] memory lanes = new AttestedVerifier.LaneConfigArgs[](1);
    lanes[0] = AttestedVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: DEST_CHAIN,
      config: AttestedVerifier.LaneConfig({
        enabled: false,
        sourcePool: address(0),
        destPool: address(0),
        token: address(0),
        tokenDecimals: 18,
        localTokenDecimals: 18,
        minAmount: 0,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);

    vm.prank(OFF_RAMP);
    vm.expectRevert(abi.encodeWithSelector(AttestedVerifier.LaneNotEnabled.selector, SOURCE_CHAIN, DEST_CHAIN));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_verifyMessage_rejectsAmountBelowMin() public {
    (MessageV1Codec.MessageV1 memory message, bytes32 messageId) = _message();
    bytes memory results = _signedResults(_attestation(messageId), SIGNER_KEY);

    AttestedVerifier.LaneConfigArgs[] memory lanes = new AttestedVerifier.LaneConfigArgs[](1);
    lanes[0] = AttestedVerifier.LaneConfigArgs({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: DEST_CHAIN,
      config: AttestedVerifier.LaneConfig({
        enabled: true,
        sourcePool: SOURCE_POOL,
        destPool: DEST_POOL,
        token: address(token),
        tokenDecimals: 18,
        localTokenDecimals: 18,
        minAmount: AMOUNT + 1,
        maxAmount: 0
      })
    });
    verifier.applyLaneConfigUpdates(lanes);

    vm.prank(OFF_RAMP);
    vm.expectRevert(abi.encodeWithSelector(AttestedVerifier.AmountOutOfBounds.selector, AMOUNT, AMOUNT + 1, 0));
    verifier.verifyMessage(message, messageId, results);
  }

  function test_getReleaseTerms_matchesTheMessage() public view {
    (MessageV1Codec.MessageV1 memory message,) = _message();
    IVerifiedTermsVerifier.ReleaseOrMintTerms memory terms = verifier.getReleaseTerms(message);

    assertEq(terms.sourceChainSelector, SOURCE_CHAIN);
    assertEq(terms.sourcePool, SOURCE_POOL);
    assertEq(terms.destPool, DEST_POOL);
    assertEq(terms.originalSender, SENDER);
    assertEq(terms.sourceAmount, AMOUNT);
    assertEq(terms.localAmount, AMOUNT);
    assertEq(terms.recipient, RECIPIENT);
    assertEq(terms.finality, FINALITY);
    assertEq(terms.localToken, address(token));
  }

  function test_tokenPool_reportsTheVerifier() public {
    AttestedTokenPool pool =
      new AttestedTokenPool(IERC20(address(token)), 18, address(verifier), address(rmn), address(router));
    address[] memory ccvs =
      pool.getRequiredCCVs(address(token), DEST_CHAIN, 1, bytes4(0), "", IPoolV2.MessageDirection.Outbound);

    assertEq(ccvs.length, 2);
    assertEq(ccvs[0], address(verifier));
    assertEq(ccvs[1], address(0));
    assertEq(pool.typeAndVersion(), "AttestedTokenPool 1.0.0");
  }

  function _message() internal view returns (MessageV1Codec.MessageV1 memory message, bytes32 messageId) {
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
      tokenTransfer: new MessageV1Codec.TokenTransferV1[](1),
      data: ""
    });
    message.tokenTransfer[0] = MessageV1Codec.TokenTransferV1({
      amount: AMOUNT,
      sourcePoolAddress: abi.encode(SOURCE_POOL),
      sourceTokenAddress: abi.encode(address(token)),
      destTokenAddress: abi.encodePacked(address(token)),
      tokenReceiver: abi.encodePacked(RECIPIENT),
      extraData: abi.encode(uint256(18))
    });

    messageId = keccak256(MessageV1Codec._encodeMessageV1(message));
  }

  function _attestation(
    bytes32 messageId
  ) internal view returns (AttestedVerifier.Attestation memory) {
    return AttestedVerifier.Attestation({
      sourceChainSelector: SOURCE_CHAIN,
      destChainSelector: DEST_CHAIN,
      messageId: messageId,
      sourcePool: SOURCE_POOL,
      destPool: DEST_POOL,
      token: address(token),
      sender: SENDER,
      recipient: RECIPIENT,
      amount: AMOUNT,
      sourceHash: keccak256("source-burn"),
      sourceBlockNumber: 1,
      nonce: 1
    });
  }

  function _signedResults(
    AttestedVerifier.Attestation memory attestation,
    uint256 privateKey
  ) internal pure returns (bytes memory) {
    bytes32 digest = keccak256(abi.encode(VERSION_TAG, attestation));
    (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);

    if (v == 28) {
      uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
      s = bytes32(n - uint256(s));
    }

    bytes memory attestationData = abi.encode(attestation);
    return abi.encodePacked(VERSION_TAG, uint16(attestationData.length), attestationData, uint16(64), r, s);
  }
}
