// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Minimal CCIP Router mock for verifier tests.
contract MockRouter {
  mapping(uint64 chainSelector => mapping(address offRamp => bool allowed)) private s_offRamp;
  mapping(uint64 chainSelector => address onRamp) private s_onRamp;

  function setOffRamp(
    uint64 chainSelector,
    address offRamp,
    bool allowed
  ) external {
    s_offRamp[chainSelector][offRamp] = allowed;
  }

  function isOffRamp(
    uint64 chainSelector,
    address offRamp
  ) external view returns (bool) {
    return s_offRamp[chainSelector][offRamp];
  }

  function setOnRamp(
    uint64 chainSelector,
    address onRamp
  ) external {
    s_onRamp[chainSelector] = onRamp;
  }

  function getOnRamp(
    uint64 chainSelector
  ) external view returns (address) {
    return s_onRamp[chainSelector];
  }
}
