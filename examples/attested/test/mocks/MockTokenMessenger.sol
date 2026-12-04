// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ITokenMessenger} from "../../../../src/delegated-minter/interfaces/ITokenMessenger.sol";
import {MockERC20} from "./MockERC20.sol";

/// @notice Minimal token messenger for the example tests. It owns the replay guard: each
///         message ID can burn and mint once.
contract MockTokenMessenger is ITokenMessenger {
  MockERC20 public immutable token;

  mapping(bytes32 messageId => bool consumed) public consumed;

  uint256 public burnCount;
  uint256 public mintCount;

  constructor(
    MockERC20 token_
  ) {
    token = token_;
  }

  function burn(uint64, uint256 amount, bytes32 messageId) external {
    require(!consumed[messageId], "already consumed");
    consumed[messageId] = true;
    ++burnCount;
    require(token.transferFrom(msg.sender, address(this), amount), "transfer failed");
  }

  function mint(uint64, address recipient, uint256 amount, bytes32 messageId) external {
    require(!consumed[messageId], "already consumed");
    consumed[messageId] = true;
    ++mintCount;
    token.mint(recipient, amount);
  }
}
