// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SnapshotOperator} from "../../../../script/governance/SnapshotOperator.s.sol";
import {IBpsFeeVerifier} from "../../src/interfaces/IBpsFeeVerifier.sol";
import {BpsConfigLib} from "../../src/libraries/BpsConfigLib.sol";
import {PriceAdapterLib} from "../../src/libraries/PriceAdapterLib.sol";
import {ConfigLib} from "../../../../src/lib/ConfigLib.sol";
import {Types} from "../../../../src/lib/Types.sol";
import {console2} from "forge-std/console2.sol";

/// @title SnapshotOperatorBps
/// @notice The BPS extras on top of the generic {SnapshotOperator}: each BPS verifier's
///         `requireAllTokensPriced`, and `priceAdapters[]` rebuilt from chain.
contract SnapshotOperatorBps is SnapshotOperator {
  BpsConfigLib.VerifierBpsPolicy[] private _policies;
  Types.PriceAdapterConfig[] private _adapters;

  function prepareSnapshot(
    Types.Deployment memory deployment,
    Types.OperatorConfig memory operator
  ) public override returns (Types.OperatorConfig memory) {
    Types.OperatorConfig memory declared = ConfigLib.readOperatorOrEmpty(deployment.aliasName);
    operator.priceAdapters = snapshotPriceAdapters(deployment, declared.priceAdapters);
    _policies = snapshotBpsPolicies(deployment);
    _adapters = operator.priceAdapters;
    return operator;
  }

  function _extraVerifierFields(
    bytes4 tag
  ) internal view override returns (string memory) {
    return _policyJson(_policies, tag);
  }

  function _extraOperatorFields() internal view override returns (string memory) {
    return string.concat(",\"priceAdapters\":", _priceAdaptersJson(_adapters));
  }

  function snapshot(
    Types.Deployment memory deployment
  ) public view override returns (Types.OperatorConfig memory operator) {
    return snapshot(deployment, new Types.PriceAdapterConfig[](0));
  }

  /// @notice As the generic `snapshot`, with the operator file's current `priceAdapters[]`
  ///         supplying the tokens the record does not.
  function snapshot(
    Types.Deployment memory deployment,
    Types.PriceAdapterConfig[] memory declaredAdapters
  ) public view returns (Types.OperatorConfig memory operator) {
    operator = super.snapshot(deployment);
    operator.priceAdapters = snapshotPriceAdapters(deployment, declaredAdapters);
  }

  /// @notice Test seam: as the generic writer, with the BPS policies and adapters supplied.
  function writeSnapshot(
    string memory chainAlias,
    Types.OperatorConfig memory operator,
    BpsConfigLib.VerifierBpsPolicy[] memory policies
  ) public returns (string memory) {
    _policies = policies;
    _adapters = operator.priceAdapters;
    return writeSnapshot(chainAlias, operator);
  }

  /// @notice `requireAllTokensPriced` of every recorded bps verifier; stock verifiers have
  ///         no such setting and get no entry.
  function snapshotBpsPolicies(
    Types.Deployment memory deployment
  ) public view returns (BpsConfigLib.VerifierBpsPolicy[] memory policies) {
    policies = new BpsConfigLib.VerifierBpsPolicy[](deployment.verifiers.length);
    uint256 n = 0;
    for (uint256 i = 0; i < deployment.verifiers.length; ++i) {
      if (!BpsConfigLib.isBpsVerifier(deployment.verifiers[i])) continue;
      policies[n++] = BpsConfigLib.VerifierBpsPolicy({
        versionTag: deployment.verifiers[i].versionTag,
        requireAllTokensPriced: IBpsFeeVerifier(deployment.verifiers[i].addr).requireAllTokensPriced()
      });
    }
    assembly {
      mstore(policies, n)
    }
  }

  /// @notice The `priceAdapters[]` section, rebuilt from chain for every token the record
  ///         or `declared` names (declared order first, then recorded-only tokens).
  function snapshotPriceAdapters(
    Types.Deployment memory deployment,
    Types.PriceAdapterConfig[] memory declared
  ) public view returns (Types.PriceAdapterConfig[] memory adapters) {
    address[] memory tokens = _adapterTokens(deployment, declared);
    adapters = new Types.PriceAdapterConfig[](tokens.length);
    uint256 n = 0;
    for (uint256 i = 0; i < tokens.length; ++i) {
      (bool keep, Types.PriceAdapterConfig memory entry) = _snapshotAdapter(deployment, declared, tokens[i]);
      if (keep) adapters[n++] = entry;
    }
    assembly {
      mstore(adapters, n)
    }
  }

  function describeAdapter(
    address adapter
  ) public view returns (bool known, Types.PriceAdapterConfig memory c) {
    return PriceAdapterLib.describe(adapter);
  }

  function _snapshotAdapter(
    Types.Deployment memory deployment,
    Types.PriceAdapterConfig[] memory declared,
    address token
  ) private view returns (bool keep, Types.PriceAdapterConfig memory entry) {
    string memory label = vm.toString(token);
    (bool isDeclared, Types.PriceAdapterConfig memory declaredEntry) = _declaredFor(declared, token);
    address live = _registeredAdapter(deployment, token);
    address recorded = ConfigLib.priceAdapterByToken(deployment, token);
    address source = live != address(0) ? live : recorded;

    if (source == address(0)) {
      console2.log(string.concat("  NOTE priceAdapter for ", label, " is declared but not deployed: carried over"));
      return (isDeclared, declaredEntry);
    }
    if (live == address(0)) {
      console2.log(
        string.concat("  NOTE recorded priceAdapter for ", label, " is not registered on any bps verifier yet")
      );
    } else if (recorded != address(0) && recorded != live) {
      console2.log(
        string.concat(
          "  NOTE bps verifier prices ",
          label,
          " with ",
          vm.toString(live),
          ", not the recorded ",
          vm.toString(recorded),
          ": the registered one is described"
        )
      );
    }

    (bool known, Types.PriceAdapterConfig memory described) = describeAdapter(source);
    if (known && described.token == token) return (known, described);
    console2.log(
      string.concat(
        "  NOTE priceAdapter ",
        vm.toString(source),
        " for ",
        label,
        " cannot be described from chain: ",
        isDeclared ? "declared entry carried over" : "left out"
      )
    );
    return (isDeclared, declaredEntry);
  }

  function _registeredAdapter(
    Types.Deployment memory deployment,
    address token
  ) private view returns (address found) {
    for (uint256 i = 0; i < deployment.verifiers.length; ++i) {
      if (!BpsConfigLib.isBpsVerifier(deployment.verifiers[i])) continue;
      address a = address(IBpsFeeVerifier(deployment.verifiers[i].addr).getPriceAdapter(token));
      if (a == address(0)) continue;
      if (found == address(0)) {
        found = a;
      } else if (a != found) {
        console2.log(
          string.concat(
            "  NOTE bps verifiers disagree on the adapter for ",
            vm.toString(token),
            ": ",
            vm.toString(found),
            " kept, ",
            vm.toString(a),
            " (verifier ",
            ConfigLib.tagToString(deployment.verifiers[i].versionTag),
            ") not captured"
          )
        );
      }
    }
  }

  function _adapterTokens(
    Types.Deployment memory deployment,
    Types.PriceAdapterConfig[] memory declared
  ) private pure returns (address[] memory tokens) {
    tokens = new address[](declared.length + deployment.priceAdapters.length);
    uint256 n = 0;
    for (uint256 i = 0; i < declared.length; ++i) {
      tokens[n++] = declared[i].token;
    }
    for (uint256 i = 0; i < deployment.priceAdapters.length; ++i) {
      (bool seen,) = _declaredFor(declared, deployment.priceAdapters[i].args.token);
      if (!seen) tokens[n++] = deployment.priceAdapters[i].args.token;
    }
    assembly {
      mstore(tokens, n)
    }
  }

  function _declaredFor(
    Types.PriceAdapterConfig[] memory declared,
    address token
  ) private pure returns (bool found, Types.PriceAdapterConfig memory entry) {
    for (uint256 i = 0; i < declared.length; ++i) {
      found = declared[i].token == token;
      if (found) return (found, declared[i]);
    }
  }

  /// @dev `,"requireAllTokensPriced":<bool>` for a bps verifier's tag, else nothing.
  function _policyJson(
    BpsConfigLib.VerifierBpsPolicy[] memory policies,
    bytes4 tag
  ) private pure returns (string memory) {
    for (uint256 i = 0; i < policies.length; ++i) {
      if (policies[i].versionTag != tag) continue;
      return string.concat(",\"requireAllTokensPriced\":", policies[i].requireAllTokensPriced ? "true" : "false");
    }
    return "";
  }

  /// @dev Only the keys the entry's contract takes: the loader rejects any other.
  function _priceAdaptersJson(
    Types.PriceAdapterConfig[] memory adapters
  ) private view returns (string memory json) {
    json = "[";
    for (uint256 i = 0; i < adapters.length; ++i) {
      Types.PriceAdapterConfig memory a = adapters[i];
      string memory entry =
        string.concat("{\"contract\":", _quoted(a.contractName), ",\"token\":\"", vm.toString(a.token), "\"");
      if (keccak256(bytes(a.contractName)) == keccak256(bytes(ConfigLib.L2_PRICE_ADAPTER))) {
        entry = string.concat(
          entry,
          ",\"rateFeed\":\"",
          vm.toString(a.rateFeed),
          "\",\"rateMaxStaleness\":",
          vm.toString(a.rateMaxStaleness)
        );
      }
      entry = string.concat(
        entry, ",\"usdFeed\":\"", vm.toString(a.usdFeed), "\",\"usdMaxStaleness\":", vm.toString(a.usdMaxStaleness)
      );
      if (keccak256(bytes(a.contractName)) == keccak256(bytes(ConfigLib.L2_PRICE_ADAPTER))) {
        entry = string.concat(
          entry,
          ",\"sequencerUptimeFeed\":\"",
          vm.toString(a.sequencerUptimeFeed),
          "\",\"gracePeriod\":",
          vm.toString(a.gracePeriod)
        );
      }
      json = string.concat(json, i == 0 ? "" : ",", entry, "}");
    }
    json = string.concat(json, "]");
  }
}
