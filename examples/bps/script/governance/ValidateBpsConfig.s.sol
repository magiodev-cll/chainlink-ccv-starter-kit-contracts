// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BpsConfigLib} from "../../src/libraries/BpsConfigLib.sol";
import {PriceAdapterLib} from "../../src/libraries/PriceAdapterLib.sol";
import {ConfigLib} from "../../../../src/lib/ConfigLib.sol";
import {Types} from "../../../../src/lib/Types.sol";
import {Script} from "forge-std/Script.sol";
import {Vm} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";

/// @dev The bps-only keys. Each call reverts with the reason a file fails.
contract BpsConfigLoader {
  /// @notice A lane's `bpsFeeConfig`: the setFeeConfig bounds (enforced by the loader),
  ///         and a declared policy must not target a verifier recorded as a stock one.
  function checkLane(
    string calldata path
  ) external view returns (bool declared) {
    BpsConfigLib.LaneBpsFee memory lane = BpsConfigLib.readLaneBpsFeeByPath(path);
    declared = BpsConfigLib.isDeclared(lane.fee);
    if (declared) {
      BpsConfigLib.requireBpsTargetIfDeclared(lane.sourceAlias, lane.versionTag, string.concat("lane ", lane.laneName));
    }
  }

  /// @notice Each verifier entry's `requireAllTokensPriced`, same target rule.
  function checkOperator(
    string calldata path,
    string calldata aliasName
  ) external view {
    BpsConfigLib.VerifierBpsPolicy[] memory policies = BpsConfigLib.readVerifierPoliciesByPath(path);
    for (uint256 i = 0; i < policies.length; ++i) {
      if (!policies[i].requireAllTokensPriced) continue;
      BpsConfigLib.requireBpsTargetIfDeclared(aliasName, policies[i].versionTag, "requireAllTokensPriced");
    }
  }

  /// @notice `priceAdapters[]` vs the adapters recorded in config/deployments/<alias>.json:
  ///         an adapter cannot change after deploy, so a declaration that no longer matches
  ///         its record has silently stopped describing the chain.
  function checkPriceAdapters(
    string calldata path,
    string calldata aliasName
  ) external view {
    Types.Deployment memory deployment = ConfigLib.readDeploymentOrEmpty(aliasName);
    if (deployment.priceAdapters.length == 0) return;
    string memory err =
      PriceAdapterLib.declaredVsRecordedError(ConfigLib.readOperatorByPath(path).priceAdapters, deployment);
    require(bytes(err).length == 0, err);
  }
}

/// @title ValidateBpsConfig
/// @notice Validates the BPS-only keys in the operator and lane files. The generic
///         `script/governance/ValidateConfig.s.sol` validates the rest.
contract ValidateBpsConfig is Script {
  error ValidationFailed(uint256 failures);

  BpsConfigLoader private s_loader;

  string private constant OPERATOR_DIR = "config/operator/chains/";
  uint256 private s_checked;
  uint256 private s_failures;

  function run() external {
    console2.log("[ValidateBpsConfig] parsing the BPS keys under config/");
    s_loader = new BpsConfigLoader();
    vm.allowCheatcodes(address(s_loader));

    string[] memory lanes = ConfigLib.listLanes();
    for (uint256 i = 0; i < lanes.length; ++i) {
      string memory rel = _relLane(lanes[i]);
      try s_loader.checkLane(lanes[i]) returns (bool) {
        _pass(rel, "");
      } catch Error(string memory reason) {
        _fail(rel, reason);
      } catch {
        _fail(rel, "bpsFeeConfig malformed");
      }
    }

    string[] memory operators = _realJsonFiles(OPERATOR_DIR);
    for (uint256 i = 0; i < operators.length; ++i) {
      string memory aliasName = _basename(operators[i]);
      string memory rel = string.concat(OPERATOR_DIR, aliasName, ".json");
      try s_loader.checkOperator(operators[i], aliasName) {}
      catch Error(string memory reason) {
        _fail(rel, reason);
        continue;
      } catch {
        _fail(rel, "requireAllTokensPriced malformed");
        continue;
      }
      try s_loader.checkPriceAdapters(operators[i], aliasName) {}
      catch Error(string memory reason) {
        _fail(rel, reason);
        continue;
      } catch {
        _fail(rel, "priceAdapters could not be compared with the deployment record");
        continue;
      }
      _pass(rel, "");
    }

    console2.log("[ValidateBpsConfig] checked:", s_checked);
    if (s_failures > 0) revert ValidationFailed(s_failures);
  }

  function _relLane(
    string memory path
  ) private pure returns (string memory) {
    return string.concat("config/operator/lanes/", _basename(path), ".json");
  }

  function _pass(
    string memory path,
    string memory note
  ) private {
    ++s_checked;
    console2.log(string.concat("  [PASS] ", path, bytes(note).length == 0 ? "" : string.concat(" (", note, ")")));
  }

  function _fail(
    string memory path,
    string memory reason
  ) private {
    ++s_checked;
    ++s_failures;
    console2.log(string.concat("  [FAIL] ", path, ": ", reason));
  }

  function _realJsonFiles(
    string memory dir
  ) private view returns (string[] memory paths) {
    if (!vm.exists(dir)) return new string[](0);
    Vm.DirEntry[] memory entries = vm.readDir(dir);
    string[] memory buf = new string[](entries.length);
    uint256 n = 0;
    for (uint256 i = 0; i < entries.length; ++i) {
      string memory p = entries[i].path;
      if (_hasSuffix(p, ".json") && !_contains(p, "_template") && !_contains(p, ".example.")) {
        buf[n++] = p;
      }
    }
    paths = new string[](n);
    for (uint256 i = 0; i < n; ++i) {
      paths[i] = buf[i];
    }
  }

  function _basename(
    string memory path
  ) private pure returns (string memory) {
    bytes memory p = bytes(path);
    uint256 start = 0;
    for (uint256 i = 0; i < p.length; ++i) {
      if (p[i] == "/") start = i + 1;
    }
    bytes memory out = new bytes(p.length - start - 5);
    for (uint256 i = 0; i < out.length; ++i) {
      out[i] = p[start + i];
    }
    return string(out);
  }

  function _hasSuffix(
    string memory s,
    string memory suffix
  ) private pure returns (bool) {
    bytes memory b = bytes(s);
    bytes memory suf = bytes(suffix);
    if (suf.length > b.length) return false;
    for (uint256 i = 0; i < suf.length; ++i) {
      if (b[b.length - suf.length + i] != suf[i]) return false;
    }
    return true;
  }

  function _contains(
    string memory s,
    string memory needle
  ) private pure returns (bool) {
    bytes memory b = bytes(s);
    bytes memory n = bytes(needle);
    if (n.length == 0 || n.length > b.length) return false;
    for (uint256 i = 0; i + n.length <= b.length; ++i) {
      bool hit = true;
      for (uint256 j = 0; j < n.length; ++j) {
        if (b[i + j] != n[j]) {
          hit = false;
          break;
        }
      }
      if (hit) return true;
    }
    return false;
  }
}
