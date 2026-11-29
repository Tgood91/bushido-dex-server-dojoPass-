// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";

interface Vm {
    function envAddress(string calldata name) external view returns (address);
    function envAddress(string calldata name, string calldata delim) external view returns (address[] memory);
    function envBytes32(string calldata name) external view returns (bytes32);
    function envString(string calldata name) external view returns (string memory);
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploys DojoPassDNAEdition with CREATE2 through the deterministic deployer, to an
/// address mined for the 0x777999 prefix. One transaction does everything: owner, both URIs and
/// the backfill of HOLDERS. The account that pays never controls the edition.
///
/// Env: DOJO_PASS (registry), OWNER, SALT (bytes32), HOLDERS (comma-separated), CHAIN_KEY
/// (base | monad | base-sepolia | monad-testnet), EXPECT (the mined address).
/// Recompiling changes the init code, and the salt must then be mined again (see MAINNET.md).
contract DeployDojoPassDNAEdition {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant BASE_REGISTRY = 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c;
    address internal constant MONAD_REGISTRY = 0x2647faf3aaA708D0B9a110744790E1f637FCca53;
    string internal constant HOST = "https://dojo-pass-traits.onrender.com/api/dojo-pass/";

    function initCode(address registry, address owner_, string memory chainKey, address[] memory holders)
        public
        pure
        returns (bytes memory)
    {
        string memory base = string.concat(HOST, chainKey, "/edition/");
        return abi.encodePacked(
            type(DojoPassDNAEdition).creationCode,
            abi.encode(registry, owner_, base, string.concat(base, "contract.json"), holders)
        );
    }

    function run() external returns (DojoPassDNAEdition edition) {
        address registry = vm.envAddress("DOJO_PASS");
        address owner_ = vm.envAddress("OWNER");
        bytes32 salt = vm.envBytes32("SALT");
        address[] memory holders = vm.envAddress("HOLDERS", ",");
        string memory chainKey = vm.envString("CHAIN_KEY");
        address expect = vm.envAddress("EXPECT");

        // Mainnet: only the live registry. Testnets: any registry (TestDojoPass).
        if (block.chainid == 8453) require(registry == BASE_REGISTRY && _eq(chainKey, "base"), "not the Base registry");
        else if (block.chainid == 143) require(registry == MONAD_REGISTRY && _eq(chainKey, "monad"), "not the Monad registry");
        else if (block.chainid == 84532) require(_eq(chainKey, "base-sepolia"), "chain key");
        else if (block.chainid == 10143) require(_eq(chainKey, "monad-testnet"), "chain key");
        else revert("Base, Monad or their testnets only");
        require(CREATE2_DEPLOYER.code.length > 0, "no CREATE2 deployer on this chain");

        bytes memory init = initCode(registry, owner_, chainKey, holders);
        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, salt, keccak256(init)))))
        );
        require(predicted == expect, "salt does not give EXPECT: init code changed, mine again");
        require(predicted.code.length == 0, "already deployed");

        vm.startBroadcast();
        (bool ok, ) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, init));
        vm.stopBroadcast();
        require(ok && predicted.code.length > 0, "CREATE2 deploy failed");

        edition = DojoPassDNAEdition(payable(predicted));
        require(edition.owner() == owner_, "owner");
        require(address(edition.registry()) == registry, "registry mismatch");
        require(edition.totalSupply() == holders.length, "backfill");
        require(!edition.paused(), "configured, so unpaused");
    }

    function _eq(string memory a, string memory b) private pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
