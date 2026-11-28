// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";
import "./mocks/MockRegistry.sol";

interface Vm {
    function prank(address) external;
}

/// @notice Fuzz tests for DojoPassDNAEdition. This contract is the owner.
/// Run: forge test --match-path test/DojoPassDNAEdition.t.sol --fuzz-runs 777
contract DojoPassDNAEditionTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockRegistry internal registry;
    DojoPassDNAEdition internal edition;

    function setUp() public {
        registry = new MockRegistry();
        edition = new DojoPassDNAEdition(address(registry));
        edition.unpause();
    }

    /// Mint succeeds only for a live registry pass, once per holder, and never for the zero address.
    function testFuzz_syncMintGatedByRegistry(address holder, bool hasPass) public {
        if (holder == address(0)) return;
        registry.setPass(holder, hasPass);

        if (!hasPass) {
            (bool ok, ) = address(edition).call(abi.encodeWithSelector(DojoPassDNAEdition.syncMint.selector, holder));
            require(!ok, "mint without a pass must revert");
            require(edition.badgeOf(holder) == 0, "no badge without a pass");
            return;
        }

        uint256 id = edition.syncMint(holder);
        require(id == 1, "first badge is id 1");
        require(edition.badgeOf(holder) == id, "badgeOf set");
        require(edition.ownerOf(id) == holder, "owner is holder");
        require(edition.balanceOf(holder) == 1, "one badge");
        require(edition.totalSupply() == 1, "supply 1");

        (bool dup, ) = address(edition).call(abi.encodeWithSelector(DojoPassDNAEdition.syncMint.selector, holder));
        require(!dup, "second badge must revert");
    }

    /// Holders cannot move their badge to anyone, and cannot approve it.
    function testFuzz_soulbound(address holder, address to) public {
        if (holder == address(0) || to == address(0) || to == holder) return;
        registry.setPass(holder, true);
        uint256 id = edition.syncMint(holder);

        vm.prank(holder);
        (bool moved, ) = address(edition).call(abi.encodeWithSignature("transferFrom(address,address,uint256)", holder, to, id));
        require(!moved, "transfer must revert");

        vm.prank(holder);
        (bool approved, ) = address(edition).call(abi.encodeWithSignature("approve(address,uint256)", to, id));
        require(!approved, "approve must revert");

        require(edition.ownerOf(id) == holder, "still held");
    }

    /// Revoke burns the badge only once the registry shows no pass.
    function testFuzz_syncRevokeGatedByRegistry(address holder, bool stillPass) public {
        if (holder == address(0)) return;
        registry.setPass(holder, true);
        edition.syncMint(holder);

        registry.setPass(holder, stillPass);
        (bool ok, ) = address(edition).call(abi.encodeWithSelector(DojoPassDNAEdition.syncRevoke.selector, holder));
        if (stillPass) {
            require(!ok, "revoke while pass live must revert");
            require(edition.badgeOf(holder) != 0, "badge kept while pass live");
        } else {
            require(ok, "revoke after pass ends must succeed");
            require(edition.badgeOf(holder) == 0, "badge cleared");
            require(edition.totalSupply() == 0, "supply back to 0");
        }
    }

    /// tokenURI is baseURI followed by the decimal token ID.
    function testFuzz_tokenURI(address holder, string memory base) public {
        if (holder == address(0) || bytes(base).length == 0) return;
        registry.setPass(holder, true);
        uint256 id = edition.syncMint(holder);
        edition.setBaseURI(base);
        require(
            keccak256(bytes(edition.tokenURI(id))) == keccak256(bytes(string.concat(base, _toString(id)))),
            "tokenURI = base + id"
        );
    }

    function _toString(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 n = v;
        uint256 len;
        while (n != 0) { len++; n /= 10; }
        bytes memory b = new bytes(len);
        while (v != 0) { b[--len] = bytes1(uint8(48 + (v % 10))); v /= 10; }
        return string(b);
    }
}
