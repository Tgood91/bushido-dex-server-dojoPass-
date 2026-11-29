// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "./DojoToriiAccount.sol";

/// @notice Read side of the live Dojo Pass registry (same selector the badge edition uses).
interface IDojoPassRegistryTorii {
    function hasDojoPass(address account) external view returns (bool);
}

/// @notice ERC-6551 registry, canonical at 0x000000006551c19487814612e58FE06813775758
/// (identical code on Base, Monad, Base Sepolia and Monad testnet, checked 2026-11-29).
interface IERC6551Registry {
    function createAccount(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        returns (address account);

    function account(address implementation, bytes32 salt, uint256 chainId, address tokenContract, uint256 tokenId)
        external
        view
        returns (address account);
}

/// @notice ERC-7496 dynamic traits: on-chain, readable by other contracts.
interface IERC7496 {
    event TraitUpdated(bytes32 indexed traitKey, uint256 tokenId, bytes32 traitValue);
    event TraitMetadataURIUpdated();

    function getTraitValue(uint256 tokenId, bytes32 traitKey) external view returns (bytes32 traitValue);
    function getTraitValues(uint256 tokenId, bytes32[] calldata traitKeys) external view returns (bytes32[] memory traitValues);
    function getTraitMetadataURI() external view returns (string memory uri);
    function setTrait(uint256 tokenId, bytes32 traitKey, bytes32 newValue) external;
}

/// @title DOJO TORII: land deeds of the Dojo
/// @notice One Torii (plot) on a 77 × 77 grid of Dojo land. Every Dojo Pass holder can claim one
/// Torii for free; the owner can grant reserved ones. Torii are ordinary, transferable ERC-721s.
///  - ERC-721: the deed. tokenId = y * 77 + x + 1, so 0 is never a Torii.
///  - ERC-4906: MetadataUpdate / BatchMetadataUpdate whenever lore, traits or URIs change.
///  - ERC-7496: on-chain lore traits (biome, element, lore chapter …) written by the owner as lore keeper.
///  - ERC-6551: every Torii has its own wallet (DojoToriiAccount through the canonical registry), so a
///    plot can own buildings, items or coin. Whoever holds the deed controls that wallet.
/// Canonical lore: once a Torii's lore and traits are final, the owner seals them and nobody,
/// the owner included, can change them again.
/// @dev Same init code on every supported chain: the registry and URLs come from block.chainid, and
/// the account implementation's address is computed from its own CREATE2 deployment. So one mined
/// salt gives the same 0x777999777… address on Base, Monad and both testnets. No fees, no funds.
contract DojoTorii is ERC721, Ownable2Step, IERC7496 {
    uint256 public constant GRID = 77;
    uint256 public constant MAX_TORII = GRID * GRID;

    address public constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IERC6551Registry public constant ERC6551_REGISTRY = IERC6551Registry(0x000000006551c19487814612e58FE06813775758);
    bytes32 public constant ACCOUNT_SALT = bytes32(0);
    string internal constant HOST = "https://dojo-pass-traits.onrender.com/api/dojo-pass/";

    /// @notice This chain's Dojo Pass registry: who may claim.
    IDojoPassRegistryTorii public immutable registry;
    /// @notice DojoToriiAccount implementation (CREATE2, salt 0: same address on every chain).
    address public immutable accountImplementation;

    uint256 public totalSupply;
    /// @notice True once a pass holder has claimed their free Torii (never resets).
    mapping(address => bool) public hasClaimed;
    bool public claimsOpen;

    string public contractURI;
    string private _baseTokenURI;
    string private _traitMetadataURI;

    mapping(uint256 => mapping(bytes32 => bytes32)) private _traits;
    /// @notice Lore text or URI per Torii.
    mapping(uint256 => string) public loreOf;
    /// @notice Sealed Torii: lore and traits are final.
    mapping(uint256 => bool) public isCanonical;

    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);
    event ToriiClaimed(address indexed holder, uint256 indexed tokenId, uint256 x, uint256 y);
    event ToriiGranted(address indexed to, uint256 indexed tokenId, uint256 x, uint256 y);
    event LoreSet(uint256 indexed tokenId, string lore);
    event LoreSealed(uint256 indexed tokenId);
    event ClaimsOpen(bool open);

    error ZeroAddress();
    error UnsupportedChain(uint256 chainId);
    error ClaimsClosed();
    error NoDojoPass(address account);
    error AlreadyClaimed(address account);
    error OutOfBounds(uint256 x, uint256 y);
    error ToriiTaken(uint256 tokenId);
    error NoSuchTorii(uint256 tokenId);
    error LoreIsCanonical(uint256 tokenId);

    /// @param owner_ Lore keeper and admin. The same on every chain, so the init code is identical.
    constructor(address owner_) ERC721("Dojo Torii", "TORII") {
        if (owner_ == address(0)) revert ZeroAddress();
        (address reg, string memory key) = chainConfig(block.chainid);
        registry = IDojoPassRegistryTorii(reg);
        accountImplementation = predictAccountImplementation();
        _transferOwnership(owner_);
        string memory root = string.concat(HOST, key, "/torii/");
        _baseTokenURI = root;
        contractURI = string.concat(root, "contract.json");
        _traitMetadataURI = string.concat(root, "traits.json");
    }

    /// @notice Dojo Pass registry and URL key per chain.
    function chainConfig(uint256 chainId) public pure returns (address reg, string memory key) {
        if (chainId == 8453) return (0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c, "base");
        if (chainId == 143) return (0x2647faf3aaA708D0B9a110744790E1f637FCca53, "monad");
        if (chainId == 84532) return (0x3fb4a166f765c9dA4EfbeCFF7163b3286abFA3Ea, "base-sepolia");
        if (chainId == 10143) return (0x7F15F8e1c02a42c94cF8D88b043F7DA150CaFc3a, "monad-testnet");
        revert UnsupportedChain(chainId);
    }

    /// @notice Where DojoToriiAccount lands when deployed through the CREATE2 deployer with salt 0.
    function predictAccountImplementation() public pure returns (address) {
        bytes32 h = keccak256(
            abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, bytes32(0), keccak256(type(DojoToriiAccount).creationCode))
        );
        return address(uint160(uint256(h)));
    }

    // ------------------------------------------------------------------ grid and claims

    function toriiId(uint256 x, uint256 y) public pure returns (uint256) {
        if (x >= GRID || y >= GRID) revert OutOfBounds(x, y);
        return y * GRID + x + 1;
    }

    function toriiOf(uint256 tokenId) public pure returns (uint256 x, uint256 y) {
        if (tokenId == 0 || tokenId > MAX_TORII) revert NoSuchTorii(tokenId);
        uint256 i = tokenId - 1;
        return (i % GRID, i / GRID);
    }

    /// @notice A Dojo Pass holder claims their one free Torii at (x, y).
    function claim(uint256 x, uint256 y) external returns (uint256 tokenId) {
        if (!claimsOpen) revert ClaimsClosed();
        if (hasClaimed[msg.sender]) revert AlreadyClaimed(msg.sender);
        if (!registry.hasDojoPass(msg.sender)) revert NoDojoPass(msg.sender);
        tokenId = toriiId(x, y);
        hasClaimed[msg.sender] = true;
        _place(msg.sender, tokenId);
        emit ToriiClaimed(msg.sender, tokenId, x, y);
    }

    /// @notice Owner grants a reserved Torii (does not use up anyone's free claim).
    function grant(address to, uint256 x, uint256 y) external onlyOwner returns (uint256 tokenId) {
        if (to == address(0)) revert ZeroAddress();
        tokenId = toriiId(x, y);
        _place(to, tokenId);
        emit ToriiGranted(to, tokenId, x, y);
    }

    function setClaimsOpen(bool open) external onlyOwner {
        claimsOpen = open;
        emit ClaimsOpen(open);
    }

    function _place(address to, uint256 tokenId) private {
        if (_exists(tokenId)) revert ToriiTaken(tokenId);
        unchecked {
            ++totalSupply;
        }
        // Plain _mint: no receiver callback, so no re-entrancy and EIP-7702 wallets always work.
        _mint(to, tokenId);
    }

    // ------------------------------------------------------------------ ERC-6551 wallets

    /// @notice The Torii's wallet address (whether or not it is deployed yet).
    function accountOf(uint256 tokenId) public view returns (address) {
        return ERC6551_REGISTRY.account(accountImplementation, ACCOUNT_SALT, block.chainid, address(this), tokenId);
    }

    /// @notice Deploy the Torii's wallet. Anyone may; the address is fixed either way.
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

    /// @notice Make a Torii's lore and traits canonical: final, for everyone, forever.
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

    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        return interfaceId == bytes4(0x49064906) // ERC-4906
            || interfaceId == type(IERC7496).interfaceId
            || super.supportsInterface(interfaceId);
    }
}
