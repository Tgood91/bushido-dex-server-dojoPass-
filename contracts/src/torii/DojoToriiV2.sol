// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "@openzeppelin/contracts/token/common/ERC2981.sol";
import {IDojoPassRegistryTorii, IERC6551Registry, IERC7496} from "./DojoTorii.sol";
import {DojoToriiAccount} from "./DojoToriiAccount.sol";

/// @title DOJO TORII v2: land deeds of the Dojo, with a self-serve mint
/// @notice Everything in v1, plus a public sale:
///  - `buy(x, y)`: anyone mints an open Torii at a fixed native price: 0.0005 ETH on Base and
///    Base Sepolia, 10 MON on Monad and Monad testnet (owner-settable). Overpayment is refunded in
///    the same transaction.
///  - Dojo Pass holders keep their one free claim.
///  - ERC-2981 royalties (default 5% to the owner, capped at 10%).
///  - Sale proceeds stay in the contract until the owner withdraws them.
/// Unchanged from v1: 77 × 77 grid, ERC-4906, ERC-7496 lore (sealable), and one ERC-6551 wallet per
/// Torii through the same DojoToriiAccount implementation (already deployed at its CREATE2 address).
/// @dev Same init code on every supported chain: registry, URLs and the starting price come from block.chainid.
contract DojoToriiV2 is ERC721, ERC2981, Ownable2Step, ReentrancyGuard, IERC7496 {
    uint256 public constant GRID = 77;
    uint256 public constant MAX_TORII = GRID * GRID;
    /// @notice Royalty ceiling: 10%.
    uint96 public constant MAX_ROYALTY_BPS = 1000;

    address public constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IERC6551Registry public constant ERC6551_REGISTRY = IERC6551Registry(0x000000006551c19487814612e58FE06813775758);
    bytes32 public constant ACCOUNT_SALT = bytes32(0);
    string internal constant HOST = "https://dojo-pass-traits.onrender.com/api/dojo-pass/";

    IDojoPassRegistryTorii public immutable registry;
    address public immutable accountImplementation;

    uint256 public totalSupply;
    mapping(address => bool) public hasClaimed;
    bool public claimsOpen;
    bool public salesOpen;
    /// @notice Price of one Torii in wei of the native coin. Zero = sales revert.
    uint256 public priceWei;

    string public contractURI;
    string private _baseTokenURI;
    string private _traitMetadataURI;

    mapping(uint256 => mapping(bytes32 => bytes32)) private _traits;
    mapping(uint256 => string) public loreOf;
    mapping(uint256 => bool) public isCanonical;

    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);
    event ToriiClaimed(address indexed holder, uint256 indexed tokenId, uint256 x, uint256 y);
    event ToriiGranted(address indexed to, uint256 indexed tokenId, uint256 x, uint256 y);
    event ToriiBought(address indexed buyer, uint256 indexed tokenId, uint256 x, uint256 y, uint256 paidWei);
    event LoreSet(uint256 indexed tokenId, string lore);
    event LoreSealed(uint256 indexed tokenId);
    event ClaimsOpen(bool open);
    event SalesOpen(bool open);
    event PriceWeiSet(uint256 priceWei);
    event Withdrawn(address indexed to, uint256 amount);

    error ZeroAddress();
    error UnsupportedChain(uint256 chainId);
    error ClaimsClosed();
    error SalesClosed();
    error NoDojoPass(address account);
    error AlreadyClaimed(address account);
    error OutOfBounds(uint256 x, uint256 y);
    error ToriiTaken(uint256 tokenId);
    error NoSuchTorii(uint256 tokenId);
    error LoreIsCanonical(uint256 tokenId);
    error PriceUnavailable();
    error Underpaid(uint256 sent, uint256 price);
    error RefundFailed();
    error WithdrawFailed();
    error RoyaltyTooHigh(uint96 bps);

    constructor(address owner_) ERC721("Dojo Torii", "TORII") {
        if (owner_ == address(0)) revert ZeroAddress();
        (address reg, string memory key, uint256 startPrice) = chainConfig(block.chainid);
        registry = IDojoPassRegistryTorii(reg);
        priceWei = startPrice;
        accountImplementation = predictAccountImplementation();
        _transferOwnership(owner_);
        _setDefaultRoyalty(owner_, 500);
        string memory root = string.concat(HOST, key, "/torii/");
        _baseTokenURI = root;
        contractURI = string.concat(root, "contract.json");
        _traitMetadataURI = string.concat(root, "traits.json");
    }

    /// @notice Dojo Pass registry, URL key and starting price per chain: 0.0005 ETH on Base, 10 MON on Monad.
    function chainConfig(uint256 chainId) public pure returns (address reg, string memory key, uint256 startPriceWei) {
        if (chainId == 8453) return (0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c, "base", 0.0005 ether);
        if (chainId == 143) return (0x2647faf3aaA708D0B9a110744790E1f637FCca53, "monad", 10 ether);
        if (chainId == 84532) return (0x3fb4a166f765c9dA4EfbeCFF7163b3286abFA3Ea, "base-sepolia", 0.0005 ether);
        if (chainId == 10143) return (0x7F15F8e1c02a42c94cF8D88b043F7DA150CaFc3a, "monad-testnet", 10 ether);
        revert UnsupportedChain(chainId);
    }

    function predictAccountImplementation() public pure returns (address) {
        bytes32 h = keccak256(
            abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, bytes32(0), keccak256(type(DojoToriiAccount).creationCode))
        );
        return address(uint160(uint256(h)));
    }

    // ------------------------------------------------------------------ grid

    function toriiId(uint256 x, uint256 y) public pure returns (uint256) {
        if (x >= GRID || y >= GRID) revert OutOfBounds(x, y);
        return y * GRID + x + 1;
    }

    function toriiOf(uint256 tokenId) public pure returns (uint256 x, uint256 y) {
        if (tokenId == 0 || tokenId > MAX_TORII) revert NoSuchTorii(tokenId);
        uint256 i = tokenId - 1;
        return (i % GRID, i / GRID);
    }

    // ------------------------------------------------------------------ claim, grant, buy

    function claim(uint256 x, uint256 y) external returns (uint256 tokenId) {
        if (!claimsOpen) revert ClaimsClosed();
        if (hasClaimed[msg.sender]) revert AlreadyClaimed(msg.sender);
        if (!registry.hasDojoPass(msg.sender)) revert NoDojoPass(msg.sender);
        tokenId = toriiId(x, y);
        hasClaimed[msg.sender] = true;
        _place(msg.sender, tokenId);
        emit ToriiClaimed(msg.sender, tokenId, x, y);
    }

    function grant(address to, uint256 x, uint256 y) external onlyOwner returns (uint256 tokenId) {
        if (to == address(0)) revert ZeroAddress();
        tokenId = toriiId(x, y);
        _place(to, tokenId);
        emit ToriiGranted(to, tokenId, x, y);
    }

    /// @notice Current price of one Torii in wei.
    function quote() public view returns (uint256) {
        if (priceWei == 0) revert PriceUnavailable();
        return priceWei;
    }

    /// @notice Buy the open Torii at (x, y) for the current price. Excess payment is refunded.
    function buy(uint256 x, uint256 y) external payable nonReentrant returns (uint256 tokenId) {
        if (!salesOpen) revert SalesClosed();
        uint256 price = quote();
        if (msg.value < price) revert Underpaid(msg.value, price);
        tokenId = toriiId(x, y);
        _place(msg.sender, tokenId);
        emit ToriiBought(msg.sender, tokenId, x, y, price);
        uint256 excess = msg.value - price;
        if (excess != 0) {
            (bool ok, ) = msg.sender.call{value: excess}("");
            if (!ok) revert RefundFailed();
        }
    }

    function _place(address to, uint256 tokenId) private {
        if (_exists(tokenId)) revert ToriiTaken(tokenId);
        unchecked {
            ++totalSupply;
        }
        // Plain _mint: no receiver callback, so no re-entrancy and EIP-7702 wallets always work.
        _mint(to, tokenId);
    }

    // ------------------------------------------------------------------ owner: sale and royalties

    function setClaimsOpen(bool open) external onlyOwner {
        claimsOpen = open;
        emit ClaimsOpen(open);
    }

    function setSalesOpen(bool open) external onlyOwner {
        salesOpen = open;
        emit SalesOpen(open);
    }

    /// @notice Set the price of one Torii in wei of the native coin (zero pauses sales).
    function setPriceWei(uint256 newPriceWei) external onlyOwner {
        priceWei = newPriceWei;
        emit PriceWeiSet(newPriceWei);
    }

    function setRoyalty(address receiver, uint96 bps) external onlyOwner {
        if (bps > MAX_ROYALTY_BPS) revert RoyaltyTooHigh(bps);
        _setDefaultRoyalty(receiver, bps);
    }

    /// @notice Send all sale proceeds to `to`.
    function withdraw(address payable to) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        uint256 amount = address(this).balance;
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert WithdrawFailed();
        emit Withdrawn(to, amount);
    }

    // ------------------------------------------------------------------ ERC-6551 wallets

    function accountOf(uint256 tokenId) public view returns (address) {
        return ERC6551_REGISTRY.account(accountImplementation, ACCOUNT_SALT, block.chainid, address(this), tokenId);
    }

    function createAccount(uint256 tokenId) external returns (address) {
        _requireMinted(tokenId);
        return ERC6551_REGISTRY.createAccount(accountImplementation, ACCOUNT_SALT, block.chainid, address(this), tokenId);
    }

    // ------------------------------------------------------------------ lore (ERC-7496)

    function getTraitValue(uint256 tokenId, bytes32 traitKey) external view returns (bytes32) {
        return _traits[tokenId][traitKey];
    }

    function getTraitValues(uint256 tokenId, bytes32[] calldata traitKeys) external view returns (bytes32[] memory out) {
        uint256 n = traitKeys.length;
        out = new bytes32[](n);
        for (uint256 i; i < n; ) {
            out[i] = _traits[tokenId][traitKeys[i]];
            unchecked {
                ++i;
            }
        }
    }

    function getTraitMetadataURI() external view returns (string memory) {
        return _traitMetadataURI;
    }

    function setTrait(uint256 tokenId, bytes32 traitKey, bytes32 newValue) external onlyOwner {
        _requireWritable(tokenId);
        _traits[tokenId][traitKey] = newValue;
        emit TraitUpdated(traitKey, tokenId, newValue);
        emit MetadataUpdate(tokenId);
    }

    function setTraits(uint256 tokenId, bytes32[] calldata keys, bytes32[] calldata values) external onlyOwner {
        require(keys.length == values.length, "length");
        _requireWritable(tokenId);
        for (uint256 i; i < keys.length; ) {
            _traits[tokenId][keys[i]] = values[i];
            emit TraitUpdated(keys[i], tokenId, values[i]);
            unchecked {
                ++i;
            }
        }
        emit MetadataUpdate(tokenId);
    }

    function setTraitMetadataURI(string calldata uri) external onlyOwner {
        _traitMetadataURI = uri;
        emit TraitMetadataURIUpdated();
    }

    function setLore(uint256 tokenId, string calldata lore) external onlyOwner {
        _requireWritable(tokenId);
        loreOf[tokenId] = lore;
        emit LoreSet(tokenId, lore);
        emit MetadataUpdate(tokenId);
    }

    function sealLore(uint256 tokenId) external onlyOwner {
        _requireWritable(tokenId);
        isCanonical[tokenId] = true;
        emit LoreSealed(tokenId);
        emit MetadataUpdate(tokenId);
    }

    function _requireWritable(uint256 tokenId) private view {
        _requireMinted(tokenId);
        if (isCanonical[tokenId]) revert LoreIsCanonical(tokenId);
    }

    // ------------------------------------------------------------------ metadata (ERC-4906)

    function setBaseURI(string calldata uri) external onlyOwner {
        _baseTokenURI = uri;
        emit BatchMetadataUpdate(1, MAX_TORII);
    }

    function setContractURI(string calldata uri) external onlyOwner {
        contractURI = uri;
    }

    function _baseURI() internal view override returns (string memory) {
        return _baseTokenURI;
    }

    function supportsInterface(bytes4 interfaceId) public view override(ERC721, ERC2981) returns (bool) {
        return interfaceId == bytes4(0x49064906) // ERC-4906
            || interfaceId == type(IERC7496).interfaceId
            || super.supportsInterface(interfaceId);
    }
}
