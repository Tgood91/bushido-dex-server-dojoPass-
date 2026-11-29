// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @notice Read side of the live Dojo Pass registry. Selector verified against Base
/// 0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c (BaseDojoPass.sol, verified on Basescan).
interface IDojoPassRegistry {
    function hasDojoPass(address account) external view returns (bool);
}

/// @notice ERC-5192 minimal soulbound interface (interface id 0xb45a3c0e).
interface IERC5192 {
    event Locked(uint256 tokenId);
    event Unlocked(uint256 tokenId);

    function locked(uint256 tokenId) external view returns (bool);
}

/// @title Dojo Pass DNA (edition)
/// @notice One living badge per Dojo Pass holder, mirrored from the registry on each chain.
/// The registry stays the source of truth for who holds a pass; this contract only records the
/// badge. It is soulbound (ERC-5192, always locked): the only movements are mint (syncMint) and
/// burn (syncRevoke), both owner-run. Token IDs are sequential from 1. tokenURI = baseURI + tokenId.
///
/// It also wraps the chain's native coin (ETH on Base, MON on Monad): wrap() credits the sender,
/// unwrap() pays it back. Wrapped balances are kept in wrappedOf, not as an ERC-20 (balanceOf is
/// the ERC-721 badge count). The owner has no access to wrapped funds, and unwrap is never paused.
///
/// @dev Built for CREATE2 deployment (deterministic deployer 0x4e59…956c): the owner is a
/// constructor argument, never msg.sender, and the deploy itself sets both URIs and backfills
/// the current holders. Ownership moves in two steps (Ownable2Step).
contract DojoPassDNAEdition is ERC721, Ownable2Step, Pausable, ReentrancyGuard, IERC5192 {
    /// @notice The registry this edition mirrors on this chain.
    IDojoPassRegistry public immutable registry;

    /// @notice Collection-level metadata URL.
    string public contractURI;

    /// @notice Next token ID to issue. Starts at 1, so 0 means "no badge".
    /// @dev Packed with totalSupply in one slot: a mint or burn writes one slot, not two.
    uint128 public nextTokenId;

    /// @notice Number of badges currently outstanding.
    uint128 public totalSupply;

    string private _baseTokenURI;

    /// @notice Badge ID per holder, 0 if none.
    mapping(address => uint256) public badgeOf;

    /// @notice Wrapped native coin per account, in wei.
    mapping(address => uint256) public wrappedOf;

    /// @notice Sum of all wrappedOf. The contract balance never drops below it.
    uint256 public totalWrapped;

    /// @notice What the owner must do to bring a holder in line with the registry.
    enum SyncStatus {
        InSync,
        NeedsMint,
        NeedsRevoke
    }

    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);
    event Wrapped(address indexed account, uint256 amount);
    event Unwrapped(address indexed account, address indexed to, uint256 amount);

    error ZeroAddress();
    error NoRegistryPass(address holder);
    error AlreadyHasBadge(address holder);
    error NoBadge(address holder);
    error PassStillActive(address holder);
    error Soulbound();
    error ZeroAmount();
    error InsufficientWrapped(uint256 requested, uint256 available);
    error PayoutFailed();

    /// @param registry_ The chain's Dojo Pass registry (BaseDojoPass / Monad Dojo Pass).
    /// @param owner_ The account that will run syncMint / syncRevoke (the owner's wallet).
    /// @param baseURI_ Prefix of every tokenURI, ending in "/".
    /// @param contractURI_ Collection metadata URL.
    /// @param holders Current pass holders to backfill. Each must hold a pass in the registry now.
    /// @dev Starts unpaused: by the end of the deploy the edition is fully configured.
    constructor(
        address registry_,
        address owner_,
        string memory baseURI_,
        string memory contractURI_,
        address[] memory holders
    ) ERC721("Dojo Pass DNA", "DOJODNA") {
        if (registry_ == address(0) || owner_ == address(0)) revert ZeroAddress();
        registry = IDojoPassRegistry(registry_);
        _transferOwnership(owner_);
        _baseTokenURI = baseURI_;
        contractURI = contractURI_;

        uint128 id = 1;
        uint256 n = holders.length;
        for (uint256 i; i < n; ) {
            _issue(IDojoPassRegistry(registry_), holders[i], id);
            unchecked {
                ++id;
                ++i;
            }
        }
        nextTokenId = id;
        totalSupply = id - 1;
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

    /// @notice Ask marketplaces to re-fetch every badge.
    function refreshAll() external onlyOwner {
        emit BatchMetadataUpdate(1, nextTokenId - 1);
    }

    function _baseURI() internal view override returns (string memory) {
        return _baseTokenURI;
    }

    // ------------------------------------------------------------------ sync (owner)

    /// @notice Mint the holder's badge if the registry shows a live pass and they have no badge yet.
    function syncMint(address holder) external onlyOwner whenNotPaused returns (uint256 tokenId) {
        uint128 id = nextTokenId;
        _issue(registry, holder, id);
        unchecked {
            nextTokenId = id + 1;
            ++totalSupply;
        }
        return id;
    }

    /// @notice Burn the holder's badge once the registry no longer shows a pass.
    function syncRevoke(address holder) external onlyOwner whenNotPaused {
        uint256 tokenId = badgeOf[holder];
        if (tokenId == 0) revert NoBadge(holder);
        if (registry.hasDojoPass(holder)) revert PassStillActive(holder);
        _revoke(holder, tokenId);
        unchecked {
            --totalSupply;
        }
    }

    /// @notice Mint for every listed holder that needs it. Holders already in sync (no pass, a badge
    /// already, the zero address, or listed twice) are skipped, so one stale entry never sinks the batch.
    /// @return minted Number of badges minted.
    function syncMintBatch(address[] calldata holders) external onlyOwner whenNotPaused returns (uint256 minted) {
        IDojoPassRegistry reg = registry;
        uint128 id = nextTokenId;
        uint256 n = holders.length;
        for (uint256 i; i < n; ) {
            address h = holders[i];
            if (h != address(0) && badgeOf[h] == 0 && reg.hasDojoPass(h)) {
                _issue(reg, h, id);
                unchecked {
                    ++id;
                    ++minted;
                }
            }
            unchecked {
                ++i;
            }
        }
        if (minted != 0) {
            nextTokenId = id;
            unchecked {
                totalSupply += uint128(minted);
            }
        }
    }

    /// @notice Burn for every listed holder whose pass has ended. Others are skipped.
    /// @return revoked Number of badges burned.
    function syncRevokeBatch(address[] calldata holders) external onlyOwner whenNotPaused returns (uint256 revoked) {
        IDojoPassRegistry reg = registry;
        uint256 n = holders.length;
        for (uint256 i; i < n; ) {
            address h = holders[i];
            uint256 tokenId = badgeOf[h];
            if (tokenId != 0 && !reg.hasDojoPass(h)) {
                _revoke(h, tokenId);
                unchecked {
                    ++revoked;
                }
            }
            unchecked {
                ++i;
            }
        }
        if (revoked != 0) {
            unchecked {
                totalSupply -= uint128(revoked);
            }
        }
    }

    /// @notice What the owner must do for this holder: nothing, a mint or a revoke.
    function syncStatus(address holder) public view returns (SyncStatus) {
        if (holder == address(0)) return SyncStatus.InSync;
        bool pass = registry.hasDojoPass(holder);
        bool badge = badgeOf[holder] != 0;
        if (pass && !badge) return SyncStatus.NeedsMint;
        if (!pass && badge) return SyncStatus.NeedsRevoke;
        return SyncStatus.InSync;
    }

    /// @notice syncStatus for many holders in one call.
    function syncStatusBatch(address[] calldata holders) external view returns (SyncStatus[] memory out) {
        uint256 n = holders.length;
        out = new SyncStatus[](n);
        for (uint256 i; i < n; ) {
            out[i] = syncStatus(holders[i]);
            unchecked {
                ++i;
            }
        }
    }

    /// @dev Checks and mints one badge. Counters are updated by the caller.
    function _issue(IDojoPassRegistry reg, address holder, uint256 id) private {
        if (holder == address(0)) revert ZeroAddress();
        if (badgeOf[holder] != 0) revert AlreadyHasBadge(holder);
        if (!reg.hasDojoPass(holder)) revert NoRegistryPass(holder);
        badgeOf[holder] = id;
        // Plain _mint: a badge that never moves needs no receiver callback, so delegated
        // EOAs (EIP-7702) can always receive it.
        _mint(holder, id);
        emit Locked(id);
    }

    /// @dev Burns one badge. totalSupply is updated by the caller.
    function _revoke(address holder, uint256 tokenId) private {
        delete badgeOf[holder];
        _burn(tokenId);
    }

    // ------------------------------------------------------------------ wrap / unwrap

    /// @notice Wrap native coin: credits msg.value to the sender.
    function wrap() public payable whenNotPaused {
        if (msg.value == 0) revert ZeroAmount();
        wrappedOf[msg.sender] += msg.value;
        totalWrapped += msg.value;
        emit Wrapped(msg.sender, msg.value);
    }

    /// @notice Plain transfers of native coin are wrapped for the sender.
    receive() external payable {
        wrap();
    }

    /// @notice Unwrap `amount` and send it to `to`. Never paused, so funds can always leave.
    function unwrap(uint256 amount, address to) public nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();
        uint256 bal = wrappedOf[msg.sender];
        if (amount > bal) revert InsufficientWrapped(amount, bal);
        unchecked {
            wrappedOf[msg.sender] = bal - amount;
            totalWrapped -= amount;
        }
        emit Unwrapped(msg.sender, to, amount);
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert PayoutFailed();
    }

    /// @notice Unwrap everything the sender holds, back to the sender.
    function unwrapAll() external {
        unwrap(wrappedOf[msg.sender], msg.sender);
    }

    // ------------------------------------------------------------------ pause (owner)

    /// @notice Pauses syncing and new wraps. Unwrap is never paused.
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // ------------------------------------------------------------------ soulbound (ERC-5192)

    /// @notice Every badge is permanently locked. Reverts for a token that does not exist.
    function locked(uint256 tokenId) external view returns (bool) {
        _requireMinted(tokenId);
        return true;
    }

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
            || interfaceId == type(IERC5192).interfaceId // ERC-5192 (0xb45a3c0e)
            || super.supportsInterface(interfaceId);
    }
}
