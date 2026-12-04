// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPriceAdapter} from "./IPriceAdapter.sol";
import {BpsFeeConfig} from "../libraries/BpsFeeConfig.sol";

/// @notice Shared BPS fee surface implemented by both BPS verifier variants.
interface IBpsFeeVerifier {
  function setFeeConfig(
    uint64 destChainSelector,
    BpsFeeConfig calldata config
  ) external;

  function setRequireAllTokensPriced(
    bool required
  ) external;

  function setPriceAdapter(
    address token,
    IPriceAdapter adapter
  ) external;

  function setPriceAdapters(
    address[] calldata tokens,
    IPriceAdapter[] calldata adapters
  ) external;

  function getFeeConfig(
    uint64 destChainSelector
  ) external view returns (BpsFeeConfig memory);

  function getPriceAdapter(
    address token
  ) external view returns (IPriceAdapter);

  function requireAllTokensPriced() external view returns (bool);
}
