// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";

interface Vm {
    function envAddress(string calldata name) external view returns (address);
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploys DojoPassDNAEdition against the live Dojo Pass registry of the current chain.
/// The edition starts paused and owned by the broadcasting account. Nothing else happens here:
/// setBaseURI, setContractURI, unpause and the backfill are separate, reviewed steps (see MAINNET.md).
///
/// Run (Base):  DOJO_PASS=0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c \
///   forge script script/DeployDojoPassDNAEdition.s.sol --rpc-url https://mainnet.base.org --ledger --broadcast
/// Sign with --ledger or --account <keystore>; never put a raw private key on the command line.
contract DeployDojoPassDNAEdition {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address internal constant BASE_REGISTRY = 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c;
    address internal constant MONAD_REGISTRY = 0x2647faf3aaA708D0B9a110744790E1f637FCca53;

    function run() external returns (DojoPassDNAEdition edition) {
        address registry = vm.envAddress("DOJO_PASS");
        // Refuse to deploy against anything but the live registry on Base or Monad mainnet.
        if (block.chainid == 8453) require(registry == BASE_REGISTRY, "DOJO_PASS is not the Base registry");
        else if (block.chainid == 143) require(registry == MONAD_REGISTRY, "DOJO_PASS is not the Monad registry");
        else revert("mainnet package: Base (8453) or Monad (143) only");

        vm.startBroadcast();
        edition = new DojoPassDNAEdition(registry);
        vm.stopBroadcast();

        require(edition.paused(), "edition must start paused");
        require(address(edition.registry()) == registry, "registry mismatch");
    }
}
