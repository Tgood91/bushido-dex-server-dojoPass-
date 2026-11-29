// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";
import "./mocks/MockRegistry.sol";

interface Vm {
    function prank(address) external;
}

/// @dev Stands in for the CREATE2 deterministic deployer: whoever deploys is NOT the owner.
contract Create2Factory {
    function deploy(bytes32 salt, bytes memory initCode) external returns (address a) {
        assembly { a := create2(0, add(initCode, 0x20), mload(initCode), salt) }
        require(a != address(0), "create2 failed");
    }
}

/// @notice Fuzz tests for DojoPassDNAEdition. This contract is the owner.
/// Run: forge test --match-path test/DojoPassDNAEdition.t.sol --fuzz-runs 777
contract DojoPassDNAEditionTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockRegistry internal registry;
    DojoPassDNAEdition internal edition;

    function setUp() public {
        registry = new MockRegistry();
        edition = new DojoPassDNAEdition(address(registry), address(this), "", "", new address[](0));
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

    /// The deploy backfills every listed holder with IDs 1..n, sets both URIs and the given owner.
    function testFuzz_constructorBackfill(uint8 count, uint256 seed) public {
        uint256 n = uint256(count) % 12;
        address[] memory hs = new address[](n);
        for (uint256 i; i < n; i++) {
            hs[i] = address(uint160(uint256(keccak256(abi.encode(seed, i))) | 1));
            registry.setPass(hs[i], true);
        }
        address owner_ = address(uint160(uint256(keccak256(abi.encode(seed, "owner"))) | 1));
        DojoPassDNAEdition ed = new DojoPassDNAEdition(address(registry), owner_, "https://x/", "https://x/c.json", hs);
        require(ed.owner() == owner_, "owner is the argument");
        require(ed.totalSupply() == n && ed.nextTokenId() == n + 1, "counters");
        require(!ed.paused(), "configured, so unpaused");
        require(keccak256(bytes(ed.contractURI())) == keccak256("https://x/c.json"), "contractURI");
        for (uint256 i; i < n; i++) {
            require(ed.badgeOf(hs[i]) == i + 1 && ed.ownerOf(i + 1) == hs[i], "backfill order");
        }
        if (n > 0) {
            require(keccak256(bytes(ed.tokenURI(1))) == keccak256("https://x/1"), "baseURI");
            (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.syncMint.selector, address(0xBEEF)));
            require(!ok, "deployer is not the owner");
        }
    }

    /// The deploy reverts if any listed holder has no pass, or appears twice.
    function testFuzz_constructorRejectsBadHolders(address h, bool dup) public {
        if (h == address(0)) return;
        address[] memory hs = new address[](dup ? 2 : 1);
        hs[0] = h;
        if (dup) { hs[1] = h; registry.setPass(h, true); }
        bytes memory init = abi.encodePacked(type(DojoPassDNAEdition).creationCode,
            abi.encode(address(registry), address(this), "", "", hs));
        Create2Factory f = new Create2Factory();
        (bool ok, ) = address(f).call(abi.encodeWithSelector(Create2Factory.deploy.selector, bytes32(0), init));
        require(!ok, "bad holder list must revert the deploy");
    }

    /// Through a CREATE2 factory the owner is the argument, never the factory, and the address
    /// is the standard CREATE2 address of (factory, salt, init code).
    function testFuzz_create2OwnerIsArgument(bytes32 salt, address owner_) public {
        if (owner_ == address(0)) return;
        Create2Factory f = new Create2Factory();
        bytes memory init = abi.encodePacked(type(DojoPassDNAEdition).creationCode,
            abi.encode(address(registry), owner_, "u/", "c", new address[](0)));
        address a = f.deploy(salt, init);
        address expect = address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(f), salt, keccak256(init))))));
        require(a == expect, "create2 address");
        require(DojoPassDNAEdition(payable(a)).owner() == owner_ && owner_ != address(f), "owner is the argument");
    }

    /// Zero registry or zero owner is refused.
    function test_constructorZeroAddress() public {
        Create2Factory f = new Create2Factory();
        bytes memory a = abi.encodePacked(type(DojoPassDNAEdition).creationCode, abi.encode(address(0), address(this), "", "", new address[](0)));
        bytes memory b = abi.encodePacked(type(DojoPassDNAEdition).creationCode, abi.encode(address(registry), address(0), "", "", new address[](0)));
        (bool okA, ) = address(f).call(abi.encodeWithSelector(Create2Factory.deploy.selector, bytes32(0), a));
        (bool okB, ) = address(f).call(abi.encodeWithSelector(Create2Factory.deploy.selector, bytes32(0), b));
        require(!okA && !okB, "zero address refused");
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
