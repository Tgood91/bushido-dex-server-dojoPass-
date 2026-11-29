// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/dna/DojoPassDNAEdition.sol";
import "./mocks/MockRegistry.sol";

interface Vm2 {
    function prank(address) external;
    function deal(address, uint256) external;
}

/// @dev Tries to re-enter unwrap from its receive hook.
contract Reenterer {
    DojoPassDNAEdition internal ed;
    bool internal armed;
    bool public reentered;
    constructor(DojoPassDNAEdition e) { ed = e; }
    function go() external payable {
        ed.wrap{value: msg.value}();
        armed = true;
        ed.unwrap(msg.value, address(this));
    }
    receive() external payable {
        if (armed) {
            armed = false;
            (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, 1, address(this)));
            reentered = ok;
        }
    }
}

contract Refuser {
    receive() external payable { revert("no"); }
}

/// @notice Fuzz tests for the v2 functions: batch sync, sync status, refreshAll, ERC-5192,
/// two-step ownership and native-coin wrap / unwrap. This contract is the owner.
/// Run: forge test --fuzz-runs 777
contract DojoPassDNAEditionV2Test {
    Vm2 internal constant vm = Vm2(address(uint160(uint256(keccak256("hevm cheat code")))));
    MockRegistry internal registry;
    DojoPassDNAEdition internal ed;

    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);

    receive() external payable {}

    function setUp() public {
        registry = new MockRegistry();
        ed = new DojoPassDNAEdition(address(registry), address(this), "u/", "c", new address[](0));
    }

    function _addr(uint256 seed, uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode(seed, i))) | 0x100));
    }

    // ---------------------------------------------------------------- batch sync

    /// Batch mint mints exactly the unique holders with a pass and no badge, in list order; skips the rest.
    function testFuzz_syncMintBatch(uint256 seed, uint8 len, uint256 passMask) public {
        uint256 n = uint256(len) % 24;
        address[] memory hs = new address[](n);
        uint256 expected;
        for (uint256 i; i < n; i++) {
            // every 5th entry repeats an earlier one; entry 7 is the zero address
            hs[i] = (i > 0 && i % 5 == 0) ? hs[i - 1] : (i == 7 ? address(0) : _addr(seed, i));
            if (hs[i] != address(0) && (passMask >> i) & 1 == 1) registry.setPass(hs[i], true);
        }
        for (uint256 i; i < n; i++) {
            bool dupEarlier;
            for (uint256 j; j < i; j++) if (hs[j] == hs[i]) dupEarlier = true;
            if (!dupEarlier && hs[i] != address(0) && registry.hasDojoPass(hs[i])) expected++;
        }
        uint256 minted = ed.syncMintBatch(hs);
        require(minted == expected, "minted count");
        require(ed.totalSupply() == expected && ed.nextTokenId() == expected + 1, "counters");
        uint256 nextId = 1;
        for (uint256 i; i < n; i++) {
            if (hs[i] == address(0)) continue;
            uint256 b = ed.badgeOf(hs[i]);
            if (registry.hasDojoPass(hs[i])) {
                require(b != 0 && ed.ownerOf(b) == hs[i], "holder minted");
                if (b == nextId) nextId++;
            } else require(b == 0, "no pass, no badge");
        }
        require(nextId == expected + 1, "ids sequential in list order");
        require(ed.syncMintBatch(hs) == 0, "second batch is a no-op");
    }

    /// Batch revoke burns exactly the badges whose pass ended.
    function testFuzz_syncRevokeBatch(uint256 seed, uint8 len, uint256 endMask) public {
        uint256 n = uint256(len) % 24;
        address[] memory hs = new address[](n);
        for (uint256 i; i < n; i++) { hs[i] = _addr(seed, i); registry.setPass(hs[i], true); }
        ed.syncMintBatch(hs);
        uint256 ended;
        for (uint256 i; i < n; i++) if ((endMask >> i) & 1 == 1) { registry.setPass(hs[i], false); ended++; }
        require(ed.syncRevokeBatch(hs) == ended, "revoked count");
        require(ed.totalSupply() == n - ended, "supply");
        for (uint256 i; i < n; i++) require((ed.badgeOf(hs[i]) == 0) == ((endMask >> i) & 1 == 1), "right ones burned");
        require(ed.syncRevokeBatch(hs) == 0, "second batch is a no-op");
    }

    /// Batch functions are owner-only and stop while paused.
    function testFuzz_batchGuards(address stranger) public {
        if (stranger == address(this) || stranger == address(0)) return;
        address[] memory hs = new address[](1);
        hs[0] = address(0xA11CE);
        registry.setPass(hs[0], true);
        vm.prank(stranger);
        (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.syncMintBatch.selector, hs));
        require(!ok, "stranger cannot batch");
        ed.pause();
        (ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.syncMintBatch.selector, hs));
        require(!ok, "paused");
        ed.unpause();
        require(ed.syncMintBatch(hs) == 1, "works again");
    }

    // ---------------------------------------------------------------- sync status

    /// syncStatus says NeedsMint / NeedsRevoke / InSync exactly from (pass, badge).
    function testFuzz_syncStatus(address h, bool passAtMint, bool passNow, bool doMint) public {
        if (h == address(0)) { require(ed.syncStatus(h) == DojoPassDNAEdition.SyncStatus.InSync, "zero"); return; }
        registry.setPass(h, passAtMint);
        if (doMint && passAtMint) ed.syncMint(h);
        registry.setPass(h, passNow);
        bool badge = ed.badgeOf(h) != 0;
        DojoPassDNAEdition.SyncStatus s = ed.syncStatus(h);
        if (passNow && !badge) require(s == DojoPassDNAEdition.SyncStatus.NeedsMint, "needs mint");
        else if (!passNow && badge) require(s == DojoPassDNAEdition.SyncStatus.NeedsRevoke, "needs revoke");
        else require(s == DojoPassDNAEdition.SyncStatus.InSync, "in sync");
        address[] memory one = new address[](1);
        one[0] = h;
        require(ed.syncStatusBatch(one)[0] == s, "batch view agrees");
    }

    // ---------------------------------------------------------------- refreshAll

    function testFuzz_refreshAllOwnerOnly(address stranger) public {
        ed.refreshAll();
        if (stranger == address(this)) return;
        vm.prank(stranger);
        (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.refreshAll.selector));
        require(!ok, "owner only");
    }

    // ---------------------------------------------------------------- ERC-5192

    /// Every minted badge is locked; a missing token reverts; the interface is advertised.
    function testFuzz_erc5192(address h, uint256 missing) public {
        require(ed.supportsInterface(0xb45a3c0e), "ERC-5192 id");
        require(ed.supportsInterface(0x49064906) && ed.supportsInterface(0x80ac58cd), "ERC-4906 and ERC-721");
        if (h == address(0)) return;
        registry.setPass(h, true);
        uint256 id = ed.syncMint(h);
        require(ed.locked(id), "locked");
        if (missing == id) return;
        (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.locked.selector, missing));
        require(!ok, "missing token reverts");
    }

    // ---------------------------------------------------------------- two-step ownership

    /// Ownership moves only when the pending owner accepts; nobody else can accept.
    function testFuzz_twoStepOwnership(address next, address stranger) public {
        if (next == address(0) || next == address(this) || stranger == next) return;
        ed.transferOwnership(next);
        require(ed.owner() == address(this) && ed.pendingOwner() == next, "pending only");
        vm.prank(stranger);
        (bool ok, ) = address(ed).call(abi.encodeWithSignature("acceptOwnership()"));
        require(!ok, "stranger cannot accept");
        vm.prank(next);
        ed.acceptOwnership();
        require(ed.owner() == next && ed.pendingOwner() == address(0), "accepted");
    }

    // ---------------------------------------------------------------- wrap / unwrap

    /// Wrap then partial unwrap: balances, totals and coin all line up; overdraw reverts.
    function testFuzz_wrapUnwrap(address who, uint96 amount, uint96 back, address to) public {
        if (who == address(0) || uint160(who) < 0x10000 || who == address(ed) || amount == 0) return;
        if (to == address(0) || uint160(to) < 0x10000 || to == address(ed) || to.code.length > 0) return;
        vm.deal(who, amount);
        vm.prank(who);
        ed.wrap{value: amount}();
        require(ed.wrappedOf(who) == amount && ed.totalWrapped() == amount, "credited");
        require(address(ed).balance == amount, "coin held");

        uint256 b = uint256(back) % (uint256(amount) + 1);
        if (b == 0) b = 1;
        uint256 before = to.balance;
        vm.prank(who);
        ed.unwrap(b, to);
        require(ed.wrappedOf(who) == amount - b && ed.totalWrapped() == amount - b, "debited");
        require(to.balance == before + b && address(ed).balance == amount - b, "paid out");

        vm.prank(who);
        (bool ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, uint256(amount) - b + 1, to));
        require(!ok, "overdraw reverts");
    }

    /// Plain transfers wrap for the sender; unwrapAll returns everything.
    function testFuzz_receiveAndUnwrapAll(address who, uint96 amount) public {
        if (who == address(0) || uint160(who) < 0x10000 || who == address(ed) || who.code.length > 0 || amount == 0) return;
        vm.deal(who, amount);
        vm.prank(who);
        (bool ok, ) = address(ed).call{value: amount}("");
        require(ok && ed.wrappedOf(who) == amount, "receive wraps");
        vm.prank(who);
        ed.unwrapAll();
        require(ed.wrappedOf(who) == 0 && who.balance == amount && ed.totalWrapped() == 0, "all back");
    }

    /// Pause stops new wraps but never unwraps. The owner cannot take anyone's coin.
    function testFuzz_pauseAndOwnerHasNoAccess(address who, uint96 amount) public {
        if (who == address(0) || uint160(who) < 0x10000 || who == address(ed) || who == address(this) || who.code.length > 0 || amount < 2) return;
        vm.deal(who, amount);
        vm.prank(who);
        ed.wrap{value: amount}();
        ed.pause();
        vm.deal(who, 1);
        vm.prank(who);
        (bool ok, ) = address(ed).call{value: 1}(abi.encodeWithSelector(DojoPassDNAEdition.wrap.selector));
        require(!ok, "wrap paused");
        (ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, 1, address(this)));
        require(!ok, "owner has no wrapped balance to take");
        vm.prank(who);
        ed.unwrap(amount, who);
        require(who.balance == uint256(amount) + 1 && ed.totalWrapped() == 0, "unwrap works while paused");
    }

    /// Zero amounts, zero recipients, a refusing recipient and re-entrancy all fail safely.
    function testFuzz_unwrapEdgeCases(uint96 amount) public {
        if (amount < 2) return;
        (bool ok, ) = address(ed).call{value: 0}(abi.encodeWithSelector(DojoPassDNAEdition.wrap.selector));
        require(!ok, "zero wrap");
        vm.deal(address(this), amount);
        ed.wrap{value: amount}();
        (ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, 0, address(this)));
        require(!ok, "zero unwrap");
        (ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, 1, address(0)));
        require(!ok, "zero recipient");
        Refuser r = new Refuser();
        (ok, ) = address(ed).call(abi.encodeWithSelector(DojoPassDNAEdition.unwrap.selector, 1, address(r)));
        require(!ok && ed.wrappedOf(address(this)) == amount, "refused payout reverts and keeps balance");

        Reenterer a = new Reenterer(ed);
        vm.deal(address(this), amount);
        a.go{value: amount}();
        require(!a.reentered(), "re-entry blocked");
        require(ed.wrappedOf(address(a)) == 0 && address(ed).balance == ed.totalWrapped(), "books balanced");
    }
}

/// @dev Random wrap / unwrap / plain-transfer calls from a fixed set of actors.
contract WrapHandler {
    Vm2 internal constant vm = Vm2(address(uint160(uint256(keccak256("hevm cheat code")))));
    DojoPassDNAEdition public ed;
    address[4] internal actors = [address(0xA1), address(0xA2), address(0xA3), address(0xA4)];
    uint256 public ghostIn;
    uint256 public ghostOut;
    constructor(DojoPassDNAEdition e) { ed = e; }
    function wrap(uint256 who, uint96 amount) external {
        if (amount == 0) return;
        address a = actors[who % 4];
        vm.deal(a, amount);
        vm.prank(a);
        ed.wrap{value: amount}();
        ghostIn += amount;
    }
    function send(uint256 who, uint96 amount) external {
        if (amount == 0) return;
        address a = actors[who % 4];
        vm.deal(a, amount);
        vm.prank(a);
        (bool ok, ) = address(ed).call{value: amount}("");
        require(ok);
        ghostIn += amount;
    }
    function unwrap(uint256 who, uint256 amount) external {
        address a = actors[who % 4];
        uint256 bal = ed.wrappedOf(a);
        if (bal == 0) return;
        amount = amount % bal + 1;
        vm.prank(a);
        ed.unwrap(amount, a);
        ghostOut += amount;
    }
    function sumWrapped() external view returns (uint256 s) {
        for (uint256 i; i < 4; i++) s += ed.wrappedOf(actors[i]);
    }
}

/// @notice Invariants for wrap / unwrap. Run: forge test --fuzz-runs 777
contract DojoPassDNAEditionWrapInvariant {
    MockRegistry internal registry;
    DojoPassDNAEdition internal ed;
    WrapHandler internal h;

    function setUp() public {
        registry = new MockRegistry();
        ed = new DojoPassDNAEdition(address(registry), address(this), "u/", "c", new address[](0));
        h = new WrapHandler(ed);
    }

    function targetContracts() public view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(h);
    }

    /// The coin held always covers every wrapped balance (and equals it: nothing else adds coin).
    function invariant_solvent() public view {
        require(address(ed).balance == ed.totalWrapped(), "balance == totalWrapped");
    }

    /// totalWrapped is the sum of balances and equals coin in minus coin out.
    function invariant_accounting() public view {
        require(ed.totalWrapped() == h.sumWrapped(), "sum of balances");
        require(ed.totalWrapped() == h.ghostIn() - h.ghostOut(), "in - out");
    }
}
