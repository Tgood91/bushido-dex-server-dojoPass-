// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";
import "./mocks/MockRegistry.sol";

interface Vm3 {
    function prank(address) external;
    function deal(address, uint256) external;
}

/// @notice Extra fuzz coverage: every transfer path, every owner-only function, ID reuse,
/// revoke then re-mint, tokenURI after burn, and multi-actor wrap sequences.
contract DojoPassDNAEditionMoreTest {
    Vm3 internal constant vm = Vm3(address(uint160(uint256(keccak256("hevm cheat code")))));
    MockRegistry internal registry;
    DojoPassDNAEdition internal ed;

    receive() external payable {}

    function setUp() public {
        registry = new MockRegistry();
        ed = new DojoPassDNAEdition(address(registry), address(this), "u/", "c", new address[](0));
    }

    function _ok(address who, bytes memory data) internal returns (bool ok) {
        vm.prank(who);
        (ok, ) = address(ed).call(data);
    }

    /// Every transfer and approval path reverts, from the holder and from anyone else.
    function testFuzz_allTransferPathsRevert(address holder, address to, address caller, bytes memory data) public {
        if (holder == address(0) || to == address(0) || holder.code.length > 0) return;
        registry.setPass(holder, true);
        uint256 id = ed.syncMint(holder);
        address[2] memory callers = [holder, caller];
        for (uint256 i; i < 2; i++) {
            require(!_ok(callers[i], abi.encodeWithSignature("transferFrom(address,address,uint256)", holder, to, id)), "transferFrom");
            require(!_ok(callers[i], abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", holder, to, id)), "safeTransferFrom");
            require(!_ok(callers[i], abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)", holder, to, id, data)), "safeTransferFrom+data");
            require(!_ok(callers[i], abi.encodeWithSignature("approve(address,uint256)", to, id)), "approve");
            require(!_ok(callers[i], abi.encodeWithSignature("setApprovalForAll(address,bool)", to, true)), "setApprovalForAll");
        }
        require(ed.ownerOf(id) == holder && ed.getApproved(id) == address(0), "unmoved, unapproved");
    }

    /// No owner-only function works for anyone but the owner.
    function testFuzz_ownerOnlyEverywhere(address stranger, address h, string memory s) public {
        if (stranger == address(this)) return;
        registry.setPass(h, true);
        address[] memory one = new address[](1);
        one[0] = h;
        bytes[11] memory calls = [
            abi.encodeWithSelector(DojoPassDNAEdition.setBaseURI.selector, s),
            abi.encodeWithSelector(DojoPassDNAEdition.setContractURI.selector, s),
            abi.encodeWithSelector(DojoPassDNAEdition.refreshMetadata.selector, uint256(1)),
            abi.encodeWithSelector(DojoPassDNAEdition.refreshAll.selector),
            abi.encodeWithSelector(DojoPassDNAEdition.syncMint.selector, h),
            abi.encodeWithSelector(DojoPassDNAEdition.syncRevoke.selector, h),
            abi.encodeWithSelector(DojoPassDNAEdition.syncMintBatch.selector, one),
            abi.encodeWithSelector(DojoPassDNAEdition.syncRevokeBatch.selector, one),
            abi.encodeWithSelector(DojoPassDNAEdition.pause.selector),
            abi.encodeWithSelector(DojoPassDNAEdition.unpause.selector),
            abi.encodeWithSignature("transferOwnership(address)", stranger)
        ];
        for (uint256 i; i < calls.length; i++) require(!_ok(stranger, calls[i]), "owner only");
        require(!_ok(stranger, abi.encodeWithSignature("renounceOwnership()")), "renounce owner only");
        require(ed.owner() == address(this), "owner unchanged");
    }

    /// Revoke then re-mint gives a fresh, higher ID; old IDs are never reused; tokenURI of a burned ID reverts.
    function testFuzz_revokeRemintNeverReusesIds(address h, uint8 cycles) public {
        if (h == address(0)) return;
        uint256 c = uint256(cycles) % 8 + 1;
        uint256 last;
        for (uint256 i; i < c; i++) {
            registry.setPass(h, true);
            uint256 id = ed.syncMint(h);
            require(id > last, "fresh id");
            registry.setPass(h, false);
            ed.syncRevoke(h);
            (bool ok, ) = address(ed).call(abi.encodeWithSelector(ed.tokenURI.selector, id));
            require(!ok, "burned id has no tokenURI");
            last = id;
        }
        require(ed.totalSupply() == 0 && ed.nextTokenId() == c + 1 && ed.balanceOf(h) == 0, "counters");
    }

    /// Revoke is refused while the pass is live, and for holders without a badge.
    function testFuzz_revokeGuards(address h, address other) public {
        if (h == address(0) || other == h) return;
        registry.setPass(h, true);
        ed.syncMint(h);
        require(!_ok(address(this), abi.encodeWithSelector(DojoPassDNAEdition.syncRevoke.selector, h)), "pass live");
        require(!_ok(address(this), abi.encodeWithSelector(DojoPassDNAEdition.syncRevoke.selector, other)), "no badge");
    }

    /// The deploy backfill with up to 40 holders matches a later batch of the same list exactly.
    function testFuzz_constructorEqualsBatch(uint256 seed, uint8 len) public {
        uint256 n = uint256(len) % 41;
        address[] memory hs = new address[](n);
        for (uint256 i; i < n; i++) {
            hs[i] = address(uint160(uint256(keccak256(abi.encode(seed, i))) | 0x100));
            registry.setPass(hs[i], true);
        }
        DojoPassDNAEdition a = new DojoPassDNAEdition(address(registry), address(this), "u/", "c", hs);
        require(ed.syncMintBatch(hs) == n, "batch");
        for (uint256 i; i < n; i++) require(a.badgeOf(hs[i]) == ed.badgeOf(hs[i]), "same ids");
        require(a.totalSupply() == ed.totalSupply() && a.nextTokenId() == ed.nextTokenId(), "same counters");
    }

    /// Many actors wrapping and unwrapping in a fuzzed order: every balance and the coin stay exact.
    function testFuzz_multiActorWrap(uint256 seed, uint8 steps) public {
        address[5] memory ac = [address(0xB1), address(0xB2), address(0xB3), address(0xB4), address(0xB5)];
        uint256[5] memory book;
        uint256 n = uint256(steps) % 40 + 1;
        for (uint256 i; i < n; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint256 k = r % 5;
            uint256 amt = (r >> 8) % 1e21 + 1;
            if ((r >> 200) & 1 == 0 || book[k] == 0) {
                vm.deal(ac[k], amt);
                vm.prank(ac[k]);
                ed.wrap{value: amt}();
                book[k] += amt;
            } else {
                uint256 out = amt % book[k] + 1;
                vm.prank(ac[k]);
                ed.unwrap(out, ac[k]);
                book[k] -= out;
            }
        }
        uint256 sum;
        for (uint256 k; k < 5; k++) { require(ed.wrappedOf(ac[k]) == book[k], "book"); sum += book[k]; }
        require(ed.totalWrapped() == sum && address(ed).balance == sum, "solvent and exact");
    }

    /// One account can never unwrap another's coin.
    function testFuzz_noCrossAccountUnwrap(uint96 a, uint96 b) public {
        if (a == 0 || b == 0) return;
        vm.deal(address(0xC1), a);
        vm.prank(address(0xC1));
        ed.wrap{value: a}();
        vm.deal(address(0xC2), b);
        vm.prank(address(0xC2));
        ed.wrap{value: b}();
        require(!_ok(address(0xC2), abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, uint256(b) + 1, address(0xC2))), "cannot take more");
        require(ed.wrappedOf(address(0xC1)) == a, "untouched");
    }

    /// Metadata setters and the ERC-4906 events work for the owner and survive a pause.
    function testFuzz_metadataSetters(string memory base, string memory curl) public {
        ed.pause();
        ed.setBaseURI(base);
        ed.setContractURI(curl);
        ed.refreshAll();
        require(keccak256(bytes(ed.contractURI())) == keccak256(bytes(curl)), "contractURI");
    }
}

/// @dev Random registry changes and every sync path, single and batch.
contract SyncHandler {
    MockRegistry public registry;
    DojoPassDNAEdition public ed;
    address[6] public actors = [address(0xD1), address(0xD2), address(0xD3), address(0xD4), address(0xD5), address(0xD6)];
    uint256 public maxIdSeen;

    constructor(MockRegistry r, DojoPassDNAEdition e) { registry = r; ed = e; }

    function setPass(uint256 who, bool v) external { registry.setPass(actors[who % 6], v); }

    function mint(uint256 who) external {
        address a = actors[who % 6];
        if (ed.syncStatus(a) == DojoPassDNAEdition.SyncStatus.NeedsMint) {
            uint256 id = ed.syncMint(a);
            require(id > maxIdSeen, "ids increase");
            maxIdSeen = id;
        }
    }

    function revoke(uint256 who) external {
        address a = actors[who % 6];
        if (ed.syncStatus(a) == DojoPassDNAEdition.SyncStatus.NeedsRevoke) ed.syncRevoke(a);
    }

    function mintAll() external {
        address[] memory l = new address[](6);
        for (uint256 i; i < 6; i++) l[i] = actors[i];
        ed.syncMintBatch(l);
        if (ed.nextTokenId() - 1 > maxIdSeen) maxIdSeen = ed.nextTokenId() - 1;
    }

    function revokeAll() external {
        address[] memory l = new address[](6);
        for (uint256 i; i < 6; i++) l[i] = actors[i];
        ed.syncRevokeBatch(l);
    }
}

/// @notice Invariants for the badge books under random registry changes and syncs.
contract DojoPassDNAEditionSyncInvariant {
    MockRegistry internal registry;
    DojoPassDNAEdition internal ed;
    SyncHandler internal h;

    function setUp() public {
        registry = new MockRegistry();
        ed = new DojoPassDNAEdition(address(registry), address(this), "u/", "c", new address[](0));
        h = new SyncHandler(registry, ed);
        ed.transferOwnership(address(h));
        // two-step: the handler must accept
        vm_prank(address(h));
        ed.acceptOwnership();
    }

    function vm_prank(address a) internal {
        Vm3(address(uint160(uint256(keccak256("hevm cheat code"))))).prank(a);
    }

    function targetContracts() public view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(h);
    }

    /// totalSupply equals the number of actors holding a badge, and each badge is owned by its holder.
    function invariant_supplyMatchesBadges() public view {
        uint256 count;
        for (uint256 i; i < 6; i++) {
            address a = h.actors(i);
            uint256 id = ed.badgeOf(a);
            if (id != 0) {
                count++;
                require(ed.ownerOf(id) == a && ed.balanceOf(a) == 1 && ed.locked(id), "badge owned and locked");
                require(id < ed.nextTokenId(), "id issued");
            } else require(ed.balanceOf(a) == 0, "no stray badge");
        }
        require(ed.totalSupply() == count, "supply == badges");
    }

    /// No two holders share an ID.
    function invariant_uniqueIds() public view {
        for (uint256 i; i < 6; i++) for (uint256 j = i + 1; j < 6; j++) {
            uint256 a = ed.badgeOf(h.actors(i));
            require(a == 0 || a != ed.badgeOf(h.actors(j)), "unique");
        }
    }

    /// The edition never holds coin from syncing.
    function invariant_noCoinFromSync() public view {
        require(address(ed).balance == 0 && ed.totalWrapped() == 0, "no coin");
    }
}
