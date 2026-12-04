// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BpsFeeBaseVerifier} from "../../src/components/BpsFeeBaseVerifier.sol";
import {ConfigLib} from "../../../../src/lib/ConfigLib.sol";
import {Types} from "../../../../src/lib/Types.sol";
import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";

/// @title DeployBpsFeeBaseVerifier
/// @notice Deploys the BpsFeeBaseVerifier (plain CREATE, with constructor
///         args) and hands the owner + storageLocationsAdmin roles to their CONFIGURED
///         holders (config/operator/chains/<alias>.json). It is NOT deterministic and its address
///         may differ per chain: fine, it rotates behind the stable resolver.
///
/// @dev Role handover rule (each role independently):
///        - configured holder == deployer: keep it (the deployer owns/admins it and can
///          run the config scripts directly — EOA / testing path).
///        - configured holder is another EOA / a Safe: PROPOSE the 2-step transfer; that
///          holder accepts before configuring (script/ownership/AcceptOwnership /
///          AcceptStorageLocationsAdmin, or the b- handover batch).
///
/// @dev feeAggregator + allowlistAdmin come from roles and can be re-pointed later via
///      SetDynamicConfig; storageLocations via UpdateStorageLocations.
///
/// @dev The versionTag is an explicit argument: each deploy creates a
///      new verifier, appended to `verifiers` in the deployment record. A duplicate tag
///      reverts; ALLOW_TAG_REPLACE=true replaces that entry instead, for redoing a deploy
///      that went wrong before anything referenced it (never while it carries traffic).
///
/// Usage:
///   OUTPUT_MODE=EOA forge script script/deploy/DeployBpsFeeBaseVerifier.s.sol \
///     --sig "run(string,bytes4)" sepolia 0x00010001 --rpc-url $SEPOLIA_RPC_URL --broadcast --aws
contract DeployBpsFeeBaseVerifier is Script {
  function run(
    string calldata chainAlias,
    bytes4 versionTag
  ) external returns (BpsFeeBaseVerifier verifier) {
    // Validate the tag before any tag-keyed lookup, so a bad argument fails on
    // itself rather than inside a config read.
    require(versionTag != bytes4(0), "DeployBpsFeeBaseVerifier: versionTag must be non-zero");
    // The repo-wide catalog is the spelling authority for tags (they must match across
    // chains); an uncataloged tag is a typo or an undeclared verifier.
    ConfigLib.requireKnownTag(versionTag, "deploy argument");

    Types.ChainConfig memory chainConfig = ConfigLib.readChain(chainAlias);
    ConfigLib.assertChainMatches(chainConfig, chainAlias);
    Types.OperatorConfig memory operator = ConfigLib.readOperator(chainAlias);
    Types.Deployment memory deployment = ConfigLib.readDeploymentOrEmpty(chainAlias);
    // Everything this verifier is declared with is per tag and precedes the deploy:
    // reverts unless config/operator/chains/<alias>.json declares an entry for it.
    Types.VerifierConfig memory verifierConfig = ConfigLib.verifierConfigByTag(operator, versionTag);
    Types.VerifierRoles memory verifierRoles = verifierConfig.roles;

    require(chainConfig.rmn != address(0), "DeployBpsFeeBaseVerifier: rmn must be non-zero");
    require(verifierRoles.owner != address(0), "DeployBpsFeeBaseVerifier: verifier.owner role unset");
    require(
      verifierRoles.storageLocationsAdmin != address(0),
      "DeployBpsFeeBaseVerifier: verifier.storageLocationsAdmin role unset"
    );
    // Stricter than CommitteeVerifier on purpose: the contract accepts a zero
    // feeAggregator, which leaves fee withdrawals reverting until someone sets one.
    // Requiring it here means fees are never stranded. Do not loosen this to match
    // the contract.
    require(verifierRoles.feeAggregator != address(0), "DeployBpsFeeBaseVerifier: verifier.feeAggregator role unset");
    // allowlistAdmin is deliberately NOT required: zero is a legitimate "no allowlist
    // admin" state, in which only the owner manages the sender allowlists.

    address deployer = msg.sender;

    BpsFeeBaseVerifier.DynamicConfig memory dynamicConfig = BpsFeeBaseVerifier.DynamicConfig({
      feeAggregator: verifierRoles.feeAggregator, allowlistAdmin: verifierRoles.allowlistAdmin
    });

    vm.broadcast();
    verifier = new BpsFeeBaseVerifier(
      dynamicConfig, verifierConfig.storageLocations, chainConfig.rmn, versionTag, chainConfig.chainSelector
    );

    console2.log("[DeployBpsFeeBaseVerifier] chain:", chainAlias);
    console2.log("  implementation: BpsFeeBaseVerifier");
    console2.log("  verifier deployed:", address(verifier));
    console2.log("  versionTag:", ConfigLib.tagToString(versionTag));
    console2.log("  rmn:", chainConfig.rmn);

    // ---- owner handover ----
    if (verifierRoles.owner == deployer) {
      console2.log("  owner: deployer (configured verifier.owner == deployer)");
    } else {
      vm.broadcast();
      verifier.transferOwnership(verifierRoles.owner);
      console2.log("  owner PROPOSED to:", verifierRoles.owner);
      console2.log("  (must acceptOwnership() before running owner-gated config scripts)");
    }

    // ---- storageLocationsAdmin handover ----
    if (verifierRoles.storageLocationsAdmin == verifierRoles.owner) {
      console2.log("  NOTE owner and storageLocationsAdmin are the same address (no role segregation)");
    }
    if (verifierRoles.storageLocationsAdmin == deployer) {
      console2.log("  storageLocationsAdmin: deployer");
    } else {
      vm.broadcast();
      verifier.transferStorageLocationsAdmin(verifierRoles.storageLocationsAdmin);
      console2.log("  storageLocationsAdmin PROPOSED to:", verifierRoles.storageLocationsAdmin);
      console2.log("  (must acceptStorageLocationsAdmin() before running UpdateStorageLocations)");
    }

    // The recorded entry mirrors the constructor call above, field for field; encodedArgs
    // is the same values pre-encoded for source verification (script/deploy/verify.sh).
    Types.VerifierDeployment memory record = Types.VerifierDeployment({
      versionTag: versionTag,
      addr: address(verifier),
      contractName: "BpsFeeBaseVerifier",
      feeAggregator: dynamicConfig.feeAggregator,
      allowlistAdmin: dynamicConfig.allowlistAdmin,
      storageLocations: verifierConfig.storageLocations,
      rmn: chainConfig.rmn,
      encodedArgs: abi.encode(
        dynamicConfig, verifierConfig.storageLocations, chainConfig.rmn, versionTag, chainConfig.chainSelector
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

  /// @dev Appends the new verifier entry; a tag already on record means this run would
  ///      silently orphan the previous deploy, so it reverts unless explicitly waived.
  function _recordVerifier(
    Types.Deployment memory deployment,
    Types.VerifierDeployment memory record,
    bool allowReplace
  ) internal pure {
    if (ConfigLib.hasVerifierTag(deployment, record.versionTag)) {
      require(
        allowReplace,
        string.concat(
          "DeployBpsFeeBaseVerifier: versionTag ",
          ConfigLib.tagToString(record.versionTag),
          " already recorded for ",
          deployment.aliasName,
          " - pick a new tag, or set ALLOW_TAG_REPLACE=true to replace a deploy nothing references yet"
        )
      );
      console2.log(
        "  WARN replacing recorded verifier for tag (ALLOW_TAG_REPLACE):", ConfigLib.tagToString(record.versionTag)
      );
      console2.log(
        "  WARN previous address is dropped from the record:", ConfigLib.verifierByTag(deployment, record.versionTag)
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
