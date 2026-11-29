// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/torii/DojoToriiV2.sol";
import "./mocks/MockRegistry.sol";

interface VmV {
    function prank(address) external;
    function etch(address, bytes calldata) external;
    function deal(address, uint256) external;
    function chainId(uint256) external;
    function warp(uint256) external;
}

contract Refuser {
    receive() external payable { revert("no"); }
    function buy(DojoToriiV2 t, uint256 x, uint256 y) external payable { t.buy{value: msg.value}(x, y); }
}

/// @dev Re-enters buy() from the refund.
contract ReBuyer {
    DojoToriiV2 internal t;
    bool internal armed;
    constructor(DojoToriiV2 t_) { t = t_; }
    function go(uint256 x, uint256 y) external payable { armed = true; t.buy{value: msg.value}(x, y); }
    receive() external payable {
        if (armed) { armed = false; t.buy{value: 0}(5, 5); }
    }
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) { return this.onERC721Received.selector; }
}

abstract contract V2Setup {
    VmV internal constant vm = VmV(address(uint160(uint256(keccak256("hevm cheat code")))));
    address internal constant REG6551 = 0x000000006551c19487814612e58FE06813775758;
    address internal constant BASE_PASS = 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c;
    address internal constant MONAD_PASS = 0x2647faf3aaA708D0B9a110744790E1f637FCca53;
    uint256 internal constant T0 = 1_800_000_000;

    MockRegistry internal passes;
    DojoToriiV2 internal torii;

    function _base(address owner_) internal {
        vm.chainId(8453);
        vm.warp(T0);
        vm.etch(REG6551, V2Fixtures.registry6551());
        vm.etch(BASE_PASS, address(new MockRegistry()).code);
        passes = MockRegistry(BASE_PASS);
        torii = new DojoToriiV2(owner_);
        vm.etch(torii.accountImplementation(), type(DojoToriiAccount).runtimeCode);
    }
}

/// @notice Fuzz tests for the DOJO TORII v2 sale. Run: forge test (7,777 runs).
contract DojoToriiV2Test is V2Setup {
    receive() external payable {}

    function setUp() public {
        _base(address(this));
        torii.setSalesOpen(true);
    }

    function _plain(address a) internal view returns (bool) {
        return a != address(0) && uint160(a) > 0x10000 && a.code.length == 0 && a != address(this) && a != address(torii);
    }

    /// Starting price is 0.0005 ETH on Base; the owner can change it; zero stops sales.
    function testFuzz_price(uint256 newPrice, address buyer) public {
        require(torii.quote() == 0.0005 ether && torii.priceWei() == 0.0005 ether, "0.0005 ETH on Base");
        torii.setPriceWei(newPrice);
        if (newPrice == 0) {
            (bool ok, ) = address(torii).staticcall(abi.encodeWithSelector(torii.quote.selector));
            require(!ok, "zero price stops sales");
            if (!_plain(buyer)) return;
            vm.prank(buyer);
            (ok, ) = address(torii).call(abi.encodeWithSelector(torii.buy.selector, 1, 1));
            require(!ok, "no free buys");
            return;
        }
        require(torii.quote() == newPrice, "owner price");
    }

    /// Paying the price or more mints; excess comes back exactly; the contract keeps exactly the price.
    function testFuzz_buyAndRefund(address buyer, uint256 a, uint256 b, uint96 extra) public {
        if (!_plain(buyer)) return;
        (uint256 x, uint256 y) = (a % 77, b % 77);
        uint256 price = torii.quote();
        uint256 pay = price + uint256(extra);
        vm.deal(buyer, pay);
        vm.prank(buyer);
        uint256 id = torii.buy{value: pay}(x, y);
        require(torii.ownerOf(id) == buyer && id == torii.toriiId(x, y), "minted");
        require(buyer.balance == uint256(extra) && address(torii).balance == price, "refund exact, price kept");
        require(!torii.hasClaimed(buyer), "buying does not use the free claim");
    }

    function testFuzz_underpayReverts(address buyer, uint256 short) public {
        if (!_plain(buyer)) return;
        uint256 price = torii.quote();
        short = short % price + 1;
        vm.deal(buyer, price);
        vm.prank(buyer);
        (bool ok, ) = address(torii).call{value: price - short}(abi.encodeWithSelector(torii.buy.selector, 1, 1));
        require(!ok && torii.totalSupply() == 0 && buyer.balance == price, "nothing taken");
    }

    function testFuzz_salesClosedAndTaken(address b1, address b2, uint256 a) public {
        if (!_plain(b1) || !_plain(b2) || b1 == b2) return;
        uint256 x = a % 77;
        uint256 price = torii.quote();
        vm.deal(b1, price);
        vm.prank(b1);
        torii.buy{value: price}(x, 3);
        vm.deal(b2, price * 2);
        vm.prank(b2);
        (bool ok, ) = address(torii).call{value: price}(abi.encodeWithSelector(torii.buy.selector, x, 3));
        require(!ok, "taken");
        torii.setSalesOpen(false);
        vm.prank(b2);
        (ok, ) = address(torii).call{value: price}(abi.encodeWithSelector(torii.buy.selector, (x + 1) % 77, 3));
        require(!ok, "closed");
        require(b2.balance == price * 2, "b2 kept everything");
    }

    /// A buyer that refuses its refund cannot buy with excess (whole tx reverts); exact payment works.
    function test_refuserNeedsExactPayment() public {
        Refuser r = new Refuser();
        uint256 price = torii.quote();
        vm.deal(address(this), price * 3);
        (bool ok, ) = address(r).call{value: price + 1}(abi.encodeWithSelector(Refuser.buy.selector, torii, 2, 2));
        require(!ok && torii.totalSupply() == 0, "refund failure reverts");
        r.buy{value: price}(torii, 2, 2);
        require(torii.ownerOf(torii.toriiId(2, 2)) == address(r), "exact payment ok");
    }

    /// Re-entering buy from the refund is blocked: one Torii, or the whole call reverts.
    function test_noReentrantBuy() public {
        ReBuyer r = new ReBuyer(torii);
        uint256 price = torii.quote();
        vm.deal(address(this), price * 2);
        (bool ok, ) = address(r).call{value: price * 2}(abi.encodeWithSelector(ReBuyer.go.selector, 1, 1));
        require(!ok && torii.totalSupply() == 0, "re-entry reverts everything");
    }

    /// Only the owner withdraws, and gets exactly the sales total.
    function testFuzz_withdraw(address stranger, uint8 n) public {
        if (stranger == address(this)) return;
        uint256 count = uint256(n) % 10 + 1;
        uint256 price = torii.quote();
        for (uint256 i; i < count; i++) {
            address b = address(uint160(0xB000 + i));
            vm.deal(b, price);
            vm.prank(b);
            torii.buy{value: price}(i, 9);
        }
        vm.prank(stranger);
        (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.withdraw.selector, stranger));
        require(!ok, "owner only");
        address payable to = payable(address(0xFEE));
        torii.withdraw(to);
        require(to.balance == price * count && address(torii).balance == 0, "all proceeds");
    }

    /// Royalties: 5% to the owner by default, settable up to 10%, advertised via ERC-2981.
    function testFuzz_royalties(uint96 bps, uint256 salePrice, address receiver, address stranger) public {
        salePrice = salePrice % 1e30;
        require(torii.supportsInterface(0x2a55205a) && torii.supportsInterface(0x80ac58cd) && torii.supportsInterface(0x49064906), "2981, 721, 4906");
        (address r0, uint256 amt0) = torii.royaltyInfo(1, salePrice);
        require(r0 == address(this) && amt0 == salePrice * 500 / 10000, "default 5%");
        if (receiver == address(0)) return;
        if (bps > 1000) {
            (bool ok, ) = address(torii).call(abi.encodeWithSelector(torii.setRoyalty.selector, receiver, bps));
            require(!ok, "capped at 10%");
            return;
        }
        torii.setRoyalty(receiver, bps);
        (address r1, uint256 amt1) = torii.royaltyInfo(1, salePrice);
        require(r1 == receiver && amt1 == salePrice * bps / 10000, "set");
        if (stranger == address(this)) return;
        vm.prank(stranger);
        (bool ok2, ) = address(torii).call(abi.encodeWithSelector(torii.setRoyalty.selector, stranger, uint96(100)));
        require(!ok2, "owner only");
    }

    /// Sale admin is owner-only.
    function testFuzz_saleAdminOwnerOnly(address stranger, uint256 v) public {
        if (stranger == address(this)) return;
        bytes[2] memory calls = [
            abi.encodeWithSelector(torii.setSalesOpen.selector, false),
            abi.encodeWithSelector(torii.setPriceWei.selector, v)
        ];
        for (uint256 i; i < 2; i++) {
            vm.prank(stranger);
            (bool ok, ) = address(torii).call(calls[i]);
            require(!ok, "owner only");
        }
    }

    /// Free pass-holder claims still work alongside the sale.
    function testFuzz_claimStillFree(address who, uint256 a) public {
        if (!_plain(who)) return;
        torii.setClaimsOpen(true);
        passes.setPass(who, true);
        vm.prank(who);
        uint256 id = torii.claim(a % 77, 0);
        require(torii.ownerOf(id) == who && address(torii).balance == 0, "free");
    }
}

/// @notice Monad: starts at 10 MON per Torii; the owner can change it.
contract DojoToriiV2MonadTest is V2Setup {
    function setUp() public {
        vm.chainId(143);
        vm.warp(T0);
        vm.etch(REG6551, V2Fixtures.registry6551());
        vm.etch(MONAD_PASS, address(new MockRegistry()).code);
        torii = new DojoToriiV2(address(this));
        torii.setSalesOpen(true);
    }

    function testFuzz_monadOwnerPrice(uint128 priceWei, address buyer) public {
        if (buyer == address(0) || uint160(buyer) < 0x10000 || buyer.code.length > 0 || buyer == address(torii)) return;
        require(torii.quote() == 10 ether, "10 MON on Monad");
        if (priceWei == 0) return;
        torii.setPriceWei(priceWei);
        require(torii.quote() == priceWei, "owner price");
        vm.deal(buyer, priceWei);
        vm.prank(buyer);
        torii.buy{value: priceWei}(4, 4);
        require(address(torii).balance == priceWei, "paid");
    }
}

/// @dev Random buys, claims and withdrawals.
contract SaleHandler {
    VmV internal constant vm = VmV(address(uint160(uint256(keccak256("hevm cheat code")))));
    DojoToriiV2 public torii;
    uint256 public paidIn;
    uint256 public paidOut;
    uint256 public minted;

    constructor(DojoToriiV2 t, MockRegistry p) {
        torii = t;
        for (uint160 i = 1; i <= 5; i++) p.setPass(address(0xC000 + i), true);
    }

    function _free(uint256 id) internal view returns (bool) {
        try torii.ownerOf(id) returns (address) { return false; } catch { return true; }
    }

    function buy(uint256 who, uint256 x, uint256 y, uint96 extra) external {
        x %= 77; y %= 77;
        if (!_free(torii.toriiId(x, y))) return;
        address b = address(uint160(0xD000 + who % 5));
        uint256 price = torii.quote();
        vm.deal(b, price + extra);
        vm.prank(b);
        torii.buy{value: price + extra}(x, y);
        paidIn += price; minted++;
    }

    function claim(uint256 who, uint256 x, uint256 y) external {
        x %= 77; y %= 77;
        address c = address(uint160(0xC001 + who % 5));
        if (torii.hasClaimed(c) || !_free(torii.toriiId(x, y))) return;
        vm.prank(c);
        torii.claim(x, y);
        minted++;
    }

    function withdraw() external {
        uint256 bal = address(torii).balance;
        torii.withdraw(payable(address(0xFEE)));
        paidOut += bal;
    }
}

/// @notice Sale invariants: the contract holds exactly sales minus withdrawals; supply == mints.
contract DojoToriiV2SaleInvariant is V2Setup {
    SaleHandler internal h;

    function setUp() public {
        _base(address(this));
        h = new SaleHandler(torii, passes);
        torii.setSalesOpen(true);
        torii.setClaimsOpen(true);
        torii.transferOwnership(address(h));
        vm.prank(address(h));
        torii.acceptOwnership();
    }

    function targetContracts() public view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(h);
    }

    function invariant_proceedsExact() public view {
        require(address(torii).balance == h.paidIn() - h.paidOut(), "balance == sales - withdrawals");
        require(address(0xFEE).balance == h.paidOut(), "withdrawn to owner's address");
    }

    function invariant_supply() public view {
        require(torii.totalSupply() == h.minted(), "supply == mints");
    }
}

library V2Fixtures {
    function registry6551() internal pure returns (bytes memory) {
        return hex"608060405234801561001057600080fd5b50600436106100365760003560e01c8063246a00211461003b5780638a54c52f1461006a575b600080fd5b61004e6100493660046101b7565b61007d565b6040516001600160a01b03909116815260200160405180910390f35b61004e6100783660046101b7565b6100e1565b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b60015284601552605560002060601b60601c60005260206000f35b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b600152846015526055600020803b61018b578560b760556000f580610157576320188a596000526004601cfd5b80606c52508284887f79f19b3655ee38b1ce526556b7731a20c8f218fbda4a3990b6cc4172fdf887226060606ca46020606cf35b8060601b60601c60005260206000f35b80356001600160a01b03811681146101b257600080fd5b919050565b600080600080600060a086880312156101cf57600080fd5b6101d88661019b565b945060208601359350604086013592506101f46060870161019b565b94979396509194608001359291505056fea2646970667358221220ea2fe53af507453c64dd7c1db05549fa47a298dfb825d6d11e1689856135f16764736f6c63430008110033";
    }
}
