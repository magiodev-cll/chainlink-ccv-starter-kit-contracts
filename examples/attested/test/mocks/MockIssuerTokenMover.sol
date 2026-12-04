// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts@5.3.0/token/ERC20/IERC20.sol";

import {IIssuerTokenMover} from "../../src/interfaces/IIssuerTokenMover.sol";
import {MockERC20} from "./MockERC20.sol";

/// @notice Minimal issuer mover for the example tests. It owns the replay guard: each
///         message ID can burn and mint once.
contract MockIssuerTokenMover is IIssuerTokenMover {
  mapping(bytes32 messageId => bool consumed) public consumed;

  uint256 public burnCount;
  uint256 public mintCount;

  function burn(uint64, address token, uint256 amount, bytes32 messageId) external {
    require(!consumed[messageId], "already consumed");
    consumed[messageId] = true;
    ++burnCount;
    require(IERC20(token).transferFrom(msg.sender, address(this), amount), "transfer failed");
  }

  function mint(uint64, address token, address recipient, uint256 amount, bytes32 messageId) external {
    require(!consumed[messageId], "already consumed");
    consumed[messageId] = true;
    ++mintCount;
    MockERC20(token).mint(recipient, amount);
  }
}
