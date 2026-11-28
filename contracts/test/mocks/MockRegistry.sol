// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only stand-in for the Dojo Pass registry. Same read selector as the live registry.
contract MockRegistry {
    mapping(address => bool) public hasDojoPass;

    function setPass(address account, bool value) external {
        hasDojoPass[account] = value;
    }
}
