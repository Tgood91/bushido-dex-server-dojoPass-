// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/torii/DojoToriiV2.sol";

interface VmD2 {
    function envAddress(string calldata name) external view returns (address);
    function envBytes32(string calldata name) external view returns (bytes32);
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploys DOJO TORII v2 (self-serve sale) and, if missing, its ERC-6551 wallet implementation through the CREATE2
/// deterministic deployer. The init code is the same on every supported chain, so the addresses
/// are too: DojoToriiAccount at salt 0 (shared with v1), DojoToriiV2 at its mined 0x777999777… salt.
///
/// Env: OWNER, SALT (bytes32), EXPECT (the mined Torii address).
/// Mainnet only on the owner's explicit go (given 2026-11-29 for Base and Monad).
contract DeployDojoToriiV2 {
    VmD2 internal constant vm = VmD2(address(uint160(uint256(keccak256("hevm cheat code")))));
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant REG6551 = 0x000000006551c19487814612e58FE06813775758;

    function _predict(bytes32 salt, bytes memory init) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, salt, keccak256(init))))));
    }

    function run() external returns (DojoToriiV2 torii) {
        address owner_ = vm.envAddress("OWNER");
        bytes32 salt = vm.envBytes32("SALT");
        address expect = vm.envAddress("EXPECT");
        require(
            block.chainid == 8453 || block.chainid == 143 || block.chainid == 84532 || block.chainid == 10143,
            "Base, Monad or their testnets only"
        );
        require(CREATE2_DEPLOYER.code.length > 0 && REG6551.code.length > 0, "CREATE2 deployer and ERC-6551 registry required");

        bytes memory accInit = type(DojoToriiAccount).creationCode;
        address acc = _predict(bytes32(0), accInit);
        bytes memory toriiInit = abi.encodePacked(type(DojoToriiV2).creationCode, abi.encode(owner_));
        address predicted = _predict(salt, toriiInit);
        require(predicted == expect, "salt does not give EXPECT: init code changed, mine again");
        require(predicted.code.length == 0, "Torii already deployed");

        vm.startBroadcast();
        if (acc.code.length == 0) {
            (bool okA, ) = CREATE2_DEPLOYER.call(abi.encodePacked(bytes32(0), accInit));
            require(okA, "account implementation deploy failed");
        }
        (bool ok, ) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, toriiInit));
        vm.stopBroadcast();
        require(ok && predicted.code.length > 0, "Torii deploy failed");

        torii = DojoToriiV2(payable(predicted));
        require(acc.code.length > 0 && torii.accountImplementation() == acc, "account implementation");
        require(torii.owner() == owner_, "owner");
        (address reg, , uint256 startPrice) = torii.chainConfig(block.chainid);
        require(address(torii.registry()) == reg, "registry");
        require(!torii.claimsOpen() && !torii.salesOpen() && torii.totalSupply() == 0, "starts closed and empty");
        require(torii.priceWei() == startPrice, "starting price");
    }
}
