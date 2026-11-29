// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/torii/DojoTorii.sol";
import "./mocks/MockRegistry.sol";

interface VmT {
    function prank(address) external;
    function etch(address, bytes calldata) external;
    function deal(address, uint256) external;
    function chainId(uint256) external;
    function addr(uint256) external returns (address);
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
}

/// @dev Sets up a Base-like chain: real ERC-6551 registry code, a mock Dojo Pass registry at the
/// live Base registry address, and DojoToriiAccount at its CREATE2 address.
abstract contract ToriiSetup {
    VmT internal constant vm = VmT(address(uint160(uint256(keccak256("hevm cheat code")))));
    address internal constant REG6551 = 0x000000006551c19487814612e58FE06813775758;
    address internal constant BASE_PASS = 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c;

    MockRegistry internal passes;
    DojoTorii internal torii;

    function _setUpChain(address owner_) internal {
        vm.chainId(8453);
        vm.etch(REG6551, ToriiFixtures.registry6551());
        vm.etch(BASE_PASS, address(new MockRegistry()).code);
        passes = MockRegistry(BASE_PASS);
        torii = new DojoTorii(owner_);
        vm.etch(torii.accountImplementation(), type(DojoToriiAccount).runtimeCode);
    }
}

/// @notice Fuzz tests for DOJO TORII and its ERC-6551 wallet. Run: forge test (7,777 runs, set in foundry.toml).
contract DojoToriiTest is ToriiSetup {
    function setUp() public {
        _setUpChain(address(this));
        torii.setClaimsOpen(true);
    }

    function _xy(uint256 a, uint256 b) internal pure returns (uint256, uint256) {
        return (a % 77, b % 77);
    }

    function _plain(address a) internal view returns (bool) {
        return a != address(0) && uint160(a) > 0x10000 && a.code.length == 0 && a != address(this);
    }

    // ---------------------------------------------------------------- chain config

    /// Each supported chain gets its own registry and URLs from the same init code; others revert.
    function testFuzz_chainConfig(uint256 id) public {
        (address r, string memory k) = torii.chainConfig(8453);
        require(r == BASE_PASS && keccak256(bytes(k)) == keccak256("base"), "base");
        (r, ) = torii.chainConfig(143);
        require(r == 0x2647faf3aaA708D0B9a110744790E1f637FCca53, "monad");
        require(keccak256(bytes(torii.contractURI())) == keccak256("https://dojo-pass-traits.onrender.com/api/dojo-pass/base/torii/contract.json"), "contractURI");
        if (id == 8453 || id == 143 || id == 84532 || id == 10143) return;
        (bool ok, ) = address(torii).staticcall(abi.encodeWithSelector(torii.chainConfig.selector, id));
        require(!ok, "unsupported chain");
    }

    /// The account implementation is the CREATE2 (salt 0) address of DojoToriiAccount: same everywhere.
    function test_accountImplementationIsDeterministic() public view {
        bytes32 h = keccak256(abi.encodePacked(bytes1(0xff), address(0x4e59b44847b379578588920cA78FbF26c0B4956C), bytes32(0), keccak256(type(DojoToriiAccount).creationCode)));
        require(torii.accountImplementation() == address(uint160(uint256(h))), "create2 address");
    }

    // ---------------------------------------------------------------- grid and claims

    function testFuzz_gridRoundTrip(uint256 a, uint256 b) public view {
        (uint256 x, uint256 y) = _xy(a, b);
        uint256 id = torii.toriiId(x, y);
        require(id >= 1 && id <= 5929, "range");
        (uint256 x2, uint256 y2) = torii.toriiOf(id);
        require(x2 == x && y2 == y, "round trip");
        if (a >= 77 || b >= 77) {
            (bool ok, ) = address(torii).staticcall(abi.encodeWithSelector(torii.toriiId.selector, a, b));
            require(!ok, "out of bounds");
        }
    }

    function testFuzz_claimGating(address who, bool pass, uint256 a, uint256 b) public {
        if (!_plain(who)) return;
        (uint256 x, uint256 y) = _xy(a, b);
        passes.setPass(who, pass);
        vm.prank(who);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.claim.selector, x, y));
        require(ok == pass, "pass gates the claim");
        if (!pass) return;
        require(torii.ownerOf(torii.toriiId(x, y)) == who && torii.hasClaimed(who) && torii.totalSupply() == 1, "claimed");
        vm.prank(who);
        (ok, ) = address(torii).call(abi.encodeWithSelector(torii.claim.selector, (x + 1) % 77, y));
        require(!ok, "one free Torii per holder");
    }

    function testFuzz_noDoubleClaim(address a1, address a2, uint256 a, uint256 b) public {
        if (!_plain(a1) || !_plain(a2) || a1 == a2) return;
        (uint256 x, uint256 y) = _xy(a, b);
        passes.setPass(a1, true);
        passes.setPass(a2, true);
        vm.prank(a1);
        torii.claim(x, y);
        vm.prank(a2);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.claim.selector, x, y));
        require(!ok && !torii.hasClaimed(a2), "taken, claim not consumed");
    }

    function testFuzz_closedClaimsAndGrants(address who, address stranger, uint256 a, uint256 b) public {
        if (!_plain(who) || stranger == address(this)) return;
        (uint256 x, uint256 y) = _xy(a, b);
        torii.setClaimsOpen(false);
        passes.setPass(who, true);
        vm.prank(who);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.claim.selector, x, y));
        require(!ok, "closed");
        vm.prank(stranger);
        (ok, ) = address(torii).call(abi.encodeWithSelector(torii.grant.selector, who, x, y));
        require(!ok, "grant owner only");
        uint256 id = torii.grant(who, x, y);
        require(torii.ownerOf(id) == who && !torii.hasClaimed(who), "granted, free claim kept");
    }

    function testFuzz_transferable(address who, address to, uint256 a, uint256 b) public {
        if (!_plain(who) || !_plain(to) || who == to) return;
        (uint256 x, uint256 y) = _xy(a, b);
        passes.setPass(who, true);
        vm.prank(who);
        uint256 id = torii.claim(x, y);
        vm.prank(who);
        torii.transferFrom(who, to, id);
        require(torii.ownerOf(id) == to && torii.hasClaimed(who) && !torii.hasClaimed(to), "moved");
    }

    // ---------------------------------------------------------------- ERC-6551 wallet

    /// The wallet address is fixed, matches the registry, and its control follows the deed.
    function testFuzz_walletFollowsDeed(address who, address to, uint256 a, uint256 b, uint96 amount) public {
        if (!_plain(who) || !_plain(to) || who == to) return;
        (uint256 x, uint256 y) = _xy(a, b);
        passes.setPass(who, true);
        vm.prank(who);
        uint256 id = torii.claim(x, y);
        address w = _checkWallet(id, who);
        _checkControlMoves(id, w, who, to, amount);
    }

    function _checkWallet(uint256 id, address who) internal returns (address w) {
        w = torii.accountOf(id);
        require(w == IERC6551Registry(REG6551).account(torii.accountImplementation(), bytes32(0), 8453, address(torii), id), "registry agrees");
        require(torii.createAccount(id) == w && w.code.length > 0 && torii.createAccount(id) == w, "created, idempotent");
        (uint256 cid, address tc, uint256 tid) = DojoToriiAccount(payable(w)).token();
        require(cid == 8453 && tc == address(torii) && tid == id, "bound to the deed");
        require(DojoToriiAccount(payable(w)).owner() == who, "holder controls");
    }

    function _checkControlMoves(uint256 id, address w, address who, address to, uint96 amount) internal {
        vm.deal(w, amount);
        vm.prank(to);
        (bool ok, ) = w.call(abi.encodeWithSelector(DojoToriiAccount.execute.selector, to, uint256(amount), "", uint8(0)));
        require(!ok, "non-holder cannot use the wallet");
        vm.prank(who);
        torii.transferFrom(who, to, id);
        DojoToriiAccount acct = DojoToriiAccount(payable(w));
        require(acct.owner() == to, "control moves with the deed");
        uint256 before = to.balance;
        uint256 st = acct.state();
        vm.prank(to);
        acct.execute(to, amount, "", 0);
        require(to.balance == before + amount && acct.state() == st + 1, "new holder spends; state ticks");
    }

    function testFuzz_walletOnlyCallOperation(uint8 op) public {
        if (op == 0) return;
        uint256 id = torii.grant(address(this), 3, 3);
        address w = torii.createAccount(id);
        (bool ok, ) = w.call(abi.encodeWithSelector(DojoToriiAccount.execute.selector, address(this), 0, "", op));
        require(!ok, "only CALL");
    }

    /// ERC-1271: signatures by the deed holder are valid, anyone else's are not.
    function testFuzz_walletSignatures(uint256 pk, uint256 otherPk, bytes32 digest) public {
        pk = pk % 1e70 + 1;
        otherPk = otherPk % 1e70 + 1;
        if (pk == otherPk) return;
        address holder = vm.addr(pk);
        if (holder.code.length > 0) return;
        uint256 id = torii.grant(holder, 5, 5);
        DojoToriiAccount acct = DojoToriiAccount(payable(torii.createAccount(id)));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        require(acct.isValidSignature(digest, abi.encodePacked(r, s, v)) == bytes4(0x1626ba7e), "holder signs");
        (v, r, s) = vm.sign(otherPk, digest);
        require(acct.isValidSignature(digest, abi.encodePacked(r, s, v)) == bytes4(0), "stranger does not");
        require(acct.isValidSigner(holder, "") == acct.isValidSigner.selector && acct.isValidSigner(vm.addr(otherPk), "") == bytes4(0), "isValidSigner");
    }

    /// The wallet refuses its own deed (that would lock the Torii forever) but takes other Torii.
    function testFuzz_walletRefusesOwnDeed(uint256 a, uint256 b) public {
        (uint256 x, uint256 y) = _xy(a, b);
        if (x == 0 && y == 0) return;
        uint256 id = torii.grant(address(this), x, y);
        uint256 other = torii.grant(address(this), 0, 0);
        address w = torii.createAccount(id);
        (bool ok, ) = address(torii).call(abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", address(this), w, id));
        require(!ok, "own deed refused");
        torii.safeTransferFrom(address(this), w, other);
        require(torii.ownerOf(other) == w, "a Torii can own another Torii");
    }

    /// Interface ids match the ERC-6551 spec values.
    function test_walletInterfaces() public {
        uint256 id = torii.grant(address(this), 9, 9);
        DojoToriiAccount acct = DojoToriiAccount(payable(torii.createAccount(id)));
        require(type(IERC6551Account).interfaceId == 0x6faff5f1, "IERC6551Account id");
        require(type(IERC6551Executable).interfaceId == 0x51945447, "IERC6551Executable id");
        require(acct.supportsInterface(0x6faff5f1) && acct.supportsInterface(0x51945447) && acct.supportsInterface(0x01ffc9a7), "advertised");
    }

    function testFuzz_noWalletForMissingTorii(uint256 id) public {
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.createAccount.selector, id));
        require(!ok, "missing");
    }

    // ---------------------------------------------------------------- lore (ERC-7496 + 4906)

    function testFuzz_traitsAndLore(address stranger, bytes32 k1, bytes32 v1, bytes32 k2, bytes32 v2, string memory lore) public {
        if (stranger == address(this) || k1 == k2) return;
        uint256 id = torii.grant(address(0xD0D0), 7, 7);
        torii.setTrait(id, k1, v1);
        bytes32[] memory ks = new bytes32[](2);
        bytes32[] memory vs = new bytes32[](2);
        ks[0] = k1; ks[1] = k2; vs[0] = v1; vs[1] = v2;
        torii.setTraits(id, ks, vs);
        torii.setLore(id, lore);
        bytes32[] memory got = torii.getTraitValues(id, ks);
        require(got[0] == v1 && got[1] == v2 && torii.getTraitValue(id, k2) == v2, "traits");
        require(keccak256(bytes(torii.loreOf(id))) == keccak256(bytes(lore)), "lore");
        vm.prank(stranger);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.setTrait.selector, id, k1, v2));
        require(!ok, "owner only");
        vm.prank(stranger);
        (ok, ) = address(torii).call(abi.encodeWithSelector(torii.setLore.selector, id, "x"));
        require(!ok, "owner only");
    }

    /// Sealed lore is canonical: nothing changes it, not even the owner.
    function testFuzz_sealIsFinal(bytes32 k, bytes32 v, bytes32 v2, string memory lore) public {
        uint256 id = torii.grant(address(0xBEEF), 1, 2);
        torii.setTrait(id, k, v);
        torii.setLore(id, lore);
        torii.sealLore(id);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.setTrait.selector, id, k, v2));
        require(!ok, "trait frozen");
        (ok, ) = address(torii).call(abi.encodeWithSelector(torii.setLore.selector, id, "rewrite"));
        require(!ok, "lore frozen");
        (ok, ) = address(torii).call(abi.encodeWithSelector(torii.sealLore.selector, id));
        require(!ok, "seal once");
        require(torii.isCanonical(id) && torii.getTraitValue(id, k) == v && keccak256(bytes(torii.loreOf(id))) == keccak256(bytes(lore)), "unchanged");
    }

    function testFuzz_noLoreForMissingTorii(uint256 id, bytes32 k) public {
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.setTrait.selector, id, k, k));
        require(!ok, "missing");
    }

    function testFuzz_interfacesAndURI(uint256 a, uint256 b) public {
        require(torii.supportsInterface(0x80ac58cd) && torii.supportsInterface(0x49064906) && torii.supportsInterface(type(IERC7496).interfaceId), "721, 4906, 7496");
        (uint256 x, uint256 y) = _xy(a, b);
        uint256 id = torii.grant(address(0xCAFE), x, y);
        require(bytes(torii.tokenURI(id)).length > 60, "tokenURI");
    }

    function testFuzz_adminOwnerOnly(address stranger, address next) public {
        if (stranger == address(this) || next == address(0) || next == address(this) || next == stranger) return;
        bytes[5] memory calls = [
            abi.encodeWithSelector(torii.setClaimsOpen.selector, false),
            abi.encodeWithSelector(torii.setBaseURI.selector, "x"),
            abi.encodeWithSelector(torii.setContractURI.selector, "x"),
            abi.encodeWithSelector(torii.setTraitMetadataURI.selector, "x"),
            abi.encodeWithSelector(torii.grant.selector, stranger, 0, 0)
        ];
        for (uint256 i; i < calls.length; i++) {
            vm.prank(stranger);
            (bool ok, ) = address(torii).call(calls[i]);
            require(!ok, "owner only");
        }
        torii.transferOwnership(next);
        require(torii.owner() == address(this), "pending");
        vm.prank(next);
        torii.acceptOwnership();
        require(torii.owner() == next, "accepted");
    }
}

/// @dev Random claims, grants and transfers by a fixed set of actors.
contract ToriiHandler {
    VmT internal constant vm = VmT(address(uint160(uint256(keccak256("hevm cheat code")))));
    DojoTorii public torii;
    address[5] public actors = [address(0xE1), address(0xE2), address(0xE3), address(0xE4), address(0xE5)];
    uint256 public minted;
    uint256[] public ids;

    constructor(DojoTorii t, MockRegistry p) {
        torii = t;
        for (uint256 i; i < 5; i++) p.setPass(actors[i], true);
    }

    function _free(uint256 id) internal view returns (bool) {
        try torii.ownerOf(id) returns (address) { return false; } catch { return true; }
    }

    function claim(uint256 who, uint256 x, uint256 y) external {
        address a = actors[who % 5];
        x %= 77; y %= 77;
        uint256 id = torii.toriiId(x, y);
        if (torii.hasClaimed(a) || !_free(id)) return;
        vm.prank(a);
        torii.claim(x, y);
        minted++; ids.push(id);
    }

    function grant(uint256 who, uint256 x, uint256 y) external {
        x %= 77; y %= 77;
        uint256 id = torii.toriiId(x, y);
        if (!_free(id)) return;
        torii.grant(actors[who % 5], x, y);
        minted++; ids.push(id);
    }

    function transfer(uint256 i, uint256 to) external {
        if (ids.length == 0) return;
        uint256 id = ids[i % ids.length];
        address from = torii.ownerOf(id);
        vm.prank(from);
        torii.transferFrom(from, actors[to % 5], id);
    }

    function wallet(uint256 i) external {
        if (ids.length == 0) return;
        torii.createAccount(ids[i % ids.length]);
    }

    function count() external view returns (uint256) { return ids.length; }
}

/// @notice Invariants for DOJO TORII under random claims, grants, transfers and wallet creation.
contract DojoToriiInvariant is ToriiSetup {
    ToriiHandler internal h;

    function setUp() public {
        _setUpChain(address(this));
        torii.setClaimsOpen(true);
        h = new ToriiHandler(torii, passes);
        torii.transferOwnership(address(h));
        vm.prank(address(h));
        torii.acceptOwnership();
    }

    function targetContracts() public view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(h);
    }

    function invariant_supply() public view {
        require(torii.totalSupply() == h.minted(), "supply == minted");
        uint256 sum;
        for (uint256 i; i < 5; i++) sum += torii.balanceOf(h.actors(i));
        require(sum == torii.totalSupply(), "balances add up");
    }

    /// Every Torii has one holder, a valid grid spot, and its wallet (if created) answers to that holder.
    function invariant_toriiAndWallets() public view {
        uint256 n = h.count();
        for (uint256 i; i < n; i++) {
            uint256 id = h.ids(i);
            address holder = torii.ownerOf(id);
            (uint256 x, uint256 y) = torii.toriiOf(id);
            require(torii.toriiId(x, y) == id, "grid");
            address w = torii.accountOf(id);
            if (w.code.length > 0) require(DojoToriiAccount(payable(w)).owner() == holder, "wallet follows deed");
        }
    }
}

library ToriiFixtures {
    /// @dev Runtime code of the canonical ERC-6551 registry, copied from Base (identical on Monad and both testnets).
    function registry6551() internal pure returns (bytes memory) {
        return hex"608060405234801561001057600080fd5b50600436106100365760003560e01c8063246a00211461003b5780638a54c52f1461006a575b600080fd5b61004e6100493660046101b7565b61007d565b6040516001600160a01b03909116815260200160405180910390f35b61004e6100783660046101b7565b6100e1565b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b60015284601552605560002060601b60601c60005260206000f35b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b600152846015526055600020803b61018b578560b760556000f580610157576320188a596000526004601cfd5b80606c52508284887f79f19b3655ee38b1ce526556b7731a20c8f218fbda4a3990b6cc4172fdf887226060606ca46020606cf35b8060601b60601c60005260206000f35b80356001600160a01b03811681146101b257600080fd5b919050565b600080600080600060a086880312156101cf57600080fd5b6101d88661019b565b945060208601359350604086013592506101f46060870161019b565b94979396509194608001359291505056fea2646970667358221220ea2fe53af507453c64dd7c1db05549fa47a298dfb825d6d11e1689856135f16764736f6c63430008110033";
    }
}
