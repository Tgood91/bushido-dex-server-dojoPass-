# Dojo Pass DNA

Living, soulbound Dojo Pass badges for Bushido. Each badge mirrors a holder's Dojo Pass and evolves with what they
actually do on-chain: trades recorded by HONOR, daily check-ins, the virtues they train and how long they have held the
pass. This repo holds the trait service that renders every badge, the Dojo hub, and the contracts behind them.

![Dojo Pass DNA: the toad evolves from Hatchling to Legend](docs/media/badge-evolution.png)

*From left: Hatchling (0 trades), Apprentice (1+), Adept (10+), Sage (50+), Legend (200+). The frame follows rank and
the flame follows the on-chain check-in streak. Rendered from sample attributes.*

## Live

| What | URL |
|---|---|
| Dojo hub (pass lookup, daily check-in, faucets) | https://bushido-dojo.onrender.com |
| Trait service: health | https://dojo-pass-traits.onrender.com/health |
| Badge #1 on Base Sepolia | https://dojo-pass-traits.onrender.com/api/dojo-pass/base-sepolia/edition/1 |

## The badge

Every badge is a deterministic SVG: the same attributes always give the same bytes, so marketplaces and caches agree.

| Layer | Driven by |
|---|---|
| Background | Home chain: Base blue or Monad purple |
| Frame | Rank: plain wood (Tsurano), iron (Samurai), steel (Bushido Master), black and gold (Shogun) |
| Medallion | The holder's artwork. The toad is recoloured by **evolution stage** |
| Ring | Progress toward the next stage, one step per recorded on-chain trade |
| Flame | Live on-chain check-in streak: appears at 7 days, grows at 30 and 90 |
| Virtue pieces | The eight virtues, four tiers each (Gi, Yu, Jin, Rei, Makoto from HONOR; Meiyo, Chugi, Jisei not yet recorded) |

Nothing is drawn over the artwork itself. Missing data is always shown as **"Not yet recorded"**, never as 0.

### Traits

Rank and standing, pass age, **Epochs Held** (full weeks), **Weight Carried (kg)** (7 kg per epoch), **Weight per Day
(kg)**, **Weight Class** (Paper, Wood, Stone, Iron, Mountain), Recorded Trades, **Check-in Streak**, **Total
Check-ins**, Home Chain, Practitioner, one trait per virtue, and the artwork traits below. A tenure bonus of
min(10, floor(epochs / 5)) is added to standing, which is capped at 100.

### Artwork

| Artwork | Artist | Edition | Who |
|---|---|---|---|
| Dojo Toad | | Evolving, all holders | Everyone by default |
| Jade-Eyed Samurai | Tanaz | Owner 1 of 1 | `0xBA39…b111` only |

<img src="docs/media/badge-owner-samurai.png" width="300" alt="The owner's badge with the Jade-Eyed Samurai">

Metadata carries `Artwork`, `Artist` (when credited), `Artwork Edition`, `Evolution Stage` and `Art — <detail>` traits (scene, armour, eyes,
weapon, palette, style), plus an `artwork` block with the source, stage, interactions and the full-size image.
All artwork is owner-supplied and served by this service (`/api/dojo-pass/art/<id>.jpg`), never from raw GitHub links.

## Contracts

| Contract | Chain | Address |
|---|---|---|
| Dojo Pass registry (live, not owned by this repo) | Base | `0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c` |
| Dojo Pass registry (live, not owned by this repo) | Monad | `0x2647faf3aaA708D0B9a110744790E1f637FCca53` |
| `DojoCheckIn` | Base, Monad, Base Sepolia, Monad testnet | `0x7779992357b061BD1C94C0e34206c2dEAD0b0C5e` |
| `DojoPassDNAEdition` (soulbound badge) | Base | `0x77799944F8D08880B962FEdC5EDDbFC46906A165` |
| `DojoPassDNAEdition` (soulbound badge) | Monad | `0x77799996E81B5a5230AEe58C0659520fe9f03bA2` |
| `DojoPassDNAEdition` (soulbound badge) | Base Sepolia | `0x77799940b587d661093fe52B9c67BdbA714fA718` |
| `DojoPassDNAEdition` (soulbound badge) | Monad testnet | `0x777999530c82825cE9292B01EA0cb5e1DC2515dC` |
| `TestDojoPass` (testnet registry stand-in) | Base Sepolia | `0x3fb4a166f765c9dA4EfbeCFF7163b3286abFA3Ea` |
| `TestDojoPass` (testnet registry stand-in) | Monad testnet | `0x7F15F8e1c02a42c94cF8D88b043F7DA150CaFc3a` |

- **`DojoCheckIn`**: `checkIn(virtue)` once per wallet per UTC day; `recordOf(wallet)` gives streak, longest, total and
  today. No owner, fees or funds. Deployed with CREATE2 to the same `0x777999…` address everywhere; see
  [contracts/CHECKIN.md](contracts/CHECKIN.md).
- **`DojoPassDNAEdition`**: one soulbound badge per holder (ERC-5192), minted and revoked only by the owner, singly or
  in batches, against the live registry; `syncStatus` shows who needs a sync. Two-step ownership. It also wraps the
  native coin (`wrap` / `unwrap`, owner has no access; not externally audited). Deployed in one CREATE2 transaction to a
  mined `0x777999…` address and verified on Sourcify; see [contracts/MAINNET.md](contracts/MAINNET.md).

## The hub

<img src="docs/media/hub-checkin.png" width="300" alt="Hub check-in tab with the on-chain record">

`hub/` is a static page: look up any pass, check in daily (on this device and on-chain), and reach the faucets. Reads
go through public RPCs, never the wallet. The on-chain check-in is simulated before the wallet is asked to sign.

## API

| Route | Returns |
|---|---|
| `GET /api/dojo-pass/<chain>/edition/<tokenId>` | Badge metadata (the edition's `tokenURI`) |
| `GET /api/dojo-pass/<chain>/edition/<tokenId>/image.svg` | Badge image |
| `GET /api/dojo-pass/<chain>/edition/contract.json` | Collection metadata (`contractURI`) |
| `GET /api/dojo-pass/<chain>/<address or uint160 id>[/metadata, /image.svg]` | Same, by holder |
| `GET /api/dojo-pass/art/<id>.jpg` | Full-size artwork |
| `GET /api/dojo-pass/<chain>/torii/<tokenId>[/image.svg]` | DOJO TORII metadata and image (tokenId 1..5929) |
| `GET /api/dojo-pass/<chain>/torii/contract.json`, `/traits.json` | Torii collection metadata and ERC-7496 trait metadata |
| `GET /api/dojo-pass/art/torii-skyline.jpg` | The owner's Torii photograph |
| `GET /health` | Status, registries and cache (`redis`, `error` or `off`) |

Chains: `base`, `monad`, `base-sepolia`, `monad-testnet`.

## Run it

```bash
npm ci && npm test && npm run build && npm start
cd contracts && npm ci && forge test --fuzz-runs 777
```

Environment: `PUBLIC_BASE_URL`, `DOJO_PASS_BASE_SEPOLIA`, `DOJO_PASS_MONAD_TESTNET`, `DNA_EDITION_<CHAIN>`,
`REDIS_URL` (optional read cache), `RPC_<CHAIN>` (optional). Deployed on Render (`render.yaml`).
More detail for contributors is in [CLAUDE.md](CLAUDE.md) and the `solidity-verify` skill.
