// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AttestedVerifier} from "../../src/components/AttestedVerifier.sol";
import {ITokenMessenger} from "../../../../src/delegated-minter/interfaces/ITokenMessenger.sol";
import {ConfigLib} from "../../../../src/lib/ConfigLib.sol";
import {Types} from "../../../../src/lib/Types.sol";
import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";

/// @title DeployAttestedVerifier
/// @notice Deploys the example attested verifier and records it. The issuer messenger is an
///         explicit environment input; the lane config and signer quorum are applied by
///         the owner after the deploy.
///
/// Usage:
///   MESSENGER=0x... OUTPUT_MODE=EOA forge script examples/attested/script/deploy/DeployAttestedVerifier.s.sol \
///     --sig "run(string,bytes4)" sepolia 0x00030001 --rpc-url $SEPOLIA_RPC_URL --broadcast --aws
contract DeployAttestedVerifier is Script {
  function run(
    string calldata chainAlias,
    bytes4 versionTag
  ) external returns (AttestedVerifier verifier) {
    require(versionTag != bytes4(0), "DeployAttestedVerifier: versionTag must be non-zero");
    ConfigLib.requireKnownTag(versionTag, "deploy argument");

    Types.ChainConfig memory chainConfig = ConfigLib.readChain(chainAlias);
    ConfigLib.assertChainMatches(chainConfig, chainAlias);
    Types.OperatorConfig memory operator = ConfigLib.readOperator(chainAlias);
    Types.Deployment memory deployment = ConfigLib.readDeploymentOrEmpty(chainAlias);
    Types.VerifierConfig memory verifierConfig = ConfigLib.verifierConfigByTag(operator, versionTag);
    Types.VerifierRoles memory verifierRoles = verifierConfig.roles;

    address messenger = vm.envAddress("MESSENGER");
    require(messenger != address(0) && messenger.code.length != 0, "DeployAttestedVerifier: MESSENGER must be a contract");
    require(chainConfig.rmn != address(0), "DeployAttestedVerifier: rmn must be non-zero");
    require(verifierRoles.owner != address(0), "DeployAttestedVerifier: verifier.owner role unset");

    address deployer = msg.sender;

    vm.broadcast();
    verifier = new AttestedVerifier(
      verifierConfig.storageLocations,
      chainConfig.rmn,
      versionTag,
      chainConfig.chainSelector,
      ITokenMessenger(messenger)
    );

    console2.log("[DeployAttestedVerifier] chain:", chainAlias);
    console2.log("  implementation: AttestedVerifier");
    console2.log("  verifier deployed:", address(verifier));
    console2.log("  versionTag:", ConfigLib.tagToString(versionTag));
    console2.log("  messenger:", messenger);

    if (verifierRoles.owner == deployer) {
      console2.log("  owner: deployer");
    } else {
      vm.broadcast();
      verifier.transferOwnership(verifierRoles.owner);
      console2.log("  owner PROPOSED to:", verifierRoles.owner);
    }

    Types.VerifierDeployment memory record = Types.VerifierDeployment({
      versionTag: versionTag,
      addr: address(verifier),
      contractName: "AttestedVerifier",
      feeAggregator: address(0),
      allowlistAdmin: address(0),
      storageLocations: verifierConfig.storageLocations,
      rmn: chainConfig.rmn,
      encodedArgs: abi.encode(
        verifierConfig.storageLocations, chainConfig.rmn, versionTag, chainConfig.chainSelector, messenger
      )
    });
    _recordVerifier(deployment, record, vm.envOr("ALLOW_TAG_REPLACE", false));
    if (ConfigLib.isDryRun()) {
      console2.log("  DRY RUN: nothing deployed, record NOT written - re-run with --broadcast");
      return verifier;
    }
    ConfigLib.writeDeployment(deployment);
    console2.log("  recorded ->", ConfigLib.deploymentPath(chainAlias));
  }

  function _recordVerifier(
    Types.Deployment memory deployment,
    Types.VerifierDeployment memory record,
    bool allowReplace
  ) internal pure {
    if (ConfigLib.hasVerifierTag(deployment, record.versionTag)) {
      require(
        allowReplace,
        string.concat(
          "DeployAttestedVerifier: versionTag ",
          ConfigLib.tagToString(record.versionTag),
          " already recorded for ",
          deployment.aliasName,
          " - pick a new tag, or set ALLOW_TAG_REPLACE=true to replace a deploy nothing references yet"
        )
      );
      for (uint256 i = 0; i < deployment.verifiers.length; ++i) {
        if (deployment.verifiers[i].versionTag == record.versionTag) deployment.verifiers[i] = record;
      }
      return;
    }

    Types.VerifierDeployment[] memory extended = new Types.VerifierDeployment[](deployment.verifiers.length + 1);
    for (uint256 i = 0; i < deployment.verifiers.length; ++i) {
      extended[i] = deployment.verifiers[i];
    }
    extended[deployment.verifiers.length] = record;
    deployment.verifiers = extended;
  }
}
