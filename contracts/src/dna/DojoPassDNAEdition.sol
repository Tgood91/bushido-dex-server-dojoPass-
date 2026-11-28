// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @notice Read side of the live Dojo Pass registry. Selector verified against Base
/// 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c (BaseDojoPass.sol, verified on Basescan).
interface IDojoPassRegistry {
    function hasDojoPass(address account) external view returns (bool);
}

/// @title Dojo Pass DNA (edition)
/// @notice One living badge per Dojo Pass holder, mirrored from the registry on each chain.
/// The registry stays the source of truth for who holds a pass; this contract only records the
/// badge. It is soulbound: the only movements are mint (syncMint) and burn (syncRevoke), both
/// owner-run. Token IDs are sequential from 1. tokenURI = baseURI + tokenId, served by the
/// dex-app metadata endpoint. No fees, no payments, no public mint.
contract DojoPassDNAEdition is ERC721, Ownable, Pausable {
    /// @notice The registry this edition mirrors on this chain.
    IDojoPassRegistry public immutable registry;

    /// @notice Collection-level metadata URL.
    string public contractURI;

    /// @notice Next token ID to issue. Starts at 1, so 0 means "no badge".
    uint256 public nextTokenId = 1;

    /// @notice Number of badges currently outstanding.
    uint256 public totalSupply;

    string private _baseTokenURI;

    /// @notice Badge ID per holder, 0 if none.
    mapping(address => uint256) public badgeOf;

    event BadgeSynced(address indexed holder, uint256 indexed tokenId);
    event BadgeRevoked(address indexed holder, uint256 indexed tokenId);
    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);

    error ZeroAddress();
    error NoRegistryPass(address holder);
    error AlreadyHasBadge(address holder);
    error NoBadge(address holder);
    error PassStillActive(address holder);
    error Soulbound();

    /// @param registry_ The chain's Dojo Pass registry (BaseDojoPass / Monad Dojo Pass).
    /// @dev Starts paused. Owner unpauses after setBaseURI and the backfill.
    constructor(address registry_) ERC721("Dojo Pass DNA", "DOJODNA") {
        if (registry_ == address(0)) revert ZeroAddress();
        registry = IDojoPassRegistry(registry_);
        _pause();
    }

    // ------------------------------------------------------------------ metadata

    /// @notice Prefix of every tokenURI. Must be the dex-app endpoint, ending in "/".
    function setBaseURI(string memory newBaseURI) external onlyOwner {
        _baseTokenURI = newBaseURI;
        emit BatchMetadataUpdate(1, nextTokenId - 1);
    }

    function setContractURI(string memory newContractURI) external onlyOwner {
        contractURI = newContractURI;
    }

    /// @notice Ask marketplaces to re-fetch one badge after its record changed.
    function refreshMetadata(uint256 tokenId) external onlyOwner {
        _requireMinted(tokenId);
        emit MetadataUpdate(tokenId);
    }

    function _baseURI() internal view override returns (string memory) {
        return _baseTokenURI;
    }

    // ------------------------------------------------------------------ sync (owner)

    /// @notice Mint the holder's badge if the registry shows a live pass and they have no badge yet.
    function syncMint(address holder) external onlyOwner whenNotPaused returns (uint256 tokenId) {
        if (holder == address(0)) revert ZeroAddress();
        if (badgeOf[holder] != 0) revert AlreadyHasBadge(holder);
        if (!registry.hasDojoPass(holder)) revert NoRegistryPass(holder);

        tokenId = nextTokenId++;
        badgeOf[holder] = tokenId;
        unchecked {
            ++totalSupply;
        }
        // Plain _mint: a badge that never moves needs no receiver callback, so delegated
        // EOAs (EIP-7702) can always receive it.
        _mint(holder, tokenId);
        emit BadgeSynced(holder, tokenId);
    }

    /// @notice Burn the holder's badge once the registry no longer shows a pass.
    function syncRevoke(address holder) external onlyOwner whenNotPaused {
        uint256 tokenId = badgeOf[holder];
        if (tokenId == 0) revert NoBadge(holder);
        if (registry.hasDojoPass(holder)) revert PassStillActive(holder);

        delete badgeOf[holder];
        unchecked {
            --totalSupply;
        }
        _burn(tokenId);
        emit BadgeRevoked(holder, tokenId);
    }

    // ------------------------------------------------------------------ pause (owner)

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // ------------------------------------------------------------------ soulbound

    /// @dev Only mint (from == 0) and burn (to == 0) are allowed. Any user-to-user move reverts.
    function _beforeTokenTransfer(address from, address to, uint256 firstTokenId, uint256 batchSize)
        internal
        override
    {
        if (from != address(0) && to != address(0)) revert Soulbound();
        super._beforeTokenTransfer(from, to, firstTokenId, batchSize);
    }

    function approve(address, uint256) public pure override {
        revert Soulbound();
    }

    function setApprovalForAll(address, bool) public pure override {
        revert Soulbound();
    }

    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        return interfaceId == bytes4(0x49064906) // ERC-4906
            || super.supportsInterface(interfaceId);
    }
}
