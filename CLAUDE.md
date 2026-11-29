# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

Node 20+ (`render.yaml` pins Node 22). Everything runs through npm scripts; there is no Foundry in this repo.

- Install: `npm ci`. For the contracts: `cd contracts && npm ci`.
- Test all: `npm test` (Node's test runner via `tsx`, file `test/dojoPass.test.ts`).
- Single test by name: `node --import tsx --test --test-name-pattern="weight" test/dojoPass.test.ts`.
- Typecheck: `npm run typecheck`. Build: `npm run build` (emits to `dist/`). Run the built server: `npm start`. Dev server: `npm run dev`.
- Solidity rebuild and bytecode comparison: `npm run contracts:build`. It needs `contracts/node_modules` installed first.
- Other solidity-verify scripts live in `.claude/skills/solidity-verify/scripts/` (`onchain.mjs`, `selectors.mjs`, `verify.mjs`). Read `SKILL.md` there before using them.

## Architecture

The service is a read-only metadata and SVG server for Dojo Pass holders. It doesn't write to chain.

- **Request path.** `server.ts` starts `app.ts` (Express, CORS open, `trust proxy` for Render). `routes.ts` mounts `dojoPassRouter`. The `:id` param is a holder address or a decimal tokenId, which is `uint160(holder)`. `holderFromParam` converts it. Every route calls `load()`, which calls `getPassAttributes`. Errors map to 400 (bad input), 404 (`NoPassError`), 503 (`ChainNotConfiguredError`), and 502 (RPC failure).
- **Aggregator (`aggregator.ts`).** This is the core. `getPassAttributes` reads the Dojo Pass registry for the requested chain and its same-network peers (`hasDojoPass`, `passPurchasedAt`, `isPractitioner`), and reads HONOR on the chain that hosts it. The pass reader is injected as `PassReader`, so tests stub RPC without a network.
  - Pass age is `passPurchasedAt`, not the NFT mint. Epochs held = floor(age days / 7). Weight carried = epochs × 7 kg. Weight per day = weight / 365, in metadata only.
  - Tenure bonus = min(10, floor(epochs / 5)), added to HONOR standing, with standing capped at 100. Rank bands are in `rankFromStanding`.
  - Virtues: HONOR records five of the eight (`RECORDED_VIRTUES`). The other three stay `NOT_RECORDED`, and so does swap volume, because no feed for them exists in this repo.
  - Check-in streak and total come from `DojoCheckIn` (`0x7779…0C5e`, same address on every chain): Base for mainnet badges, Base Sepolia for testnet badges. A failed read falls back to `NOT_RECORDED`, never breaks the badge.
  - Home chain is the HONOR chain when it has trades, otherwise the earliest pass on that network.
- **Honest gaps.** Missing data is always `NOT_RECORDED` ("Not yet recorded"), never 0. Keep it that way for new sources. Metadata lists the gaps in the description, and the renderer leaves them out.
- **Metadata and rendering.** `metadata.ts` builds the ERC-721 JSON from `PassAttributes`. `render.ts` builds a deterministic layered SVG: chain background, rank frame, eight virtue pieces, and a streak flame at 7, 30 and 90 days. Same attributes must give the same bytes, so don't add randomness, clocks or order-dependent ids.
- **Chains (`chains.ts`).** `loadChains(env)` is the single config source. Mainnet registry addresses are hard-coded. Testnet registries come from `DOJO_PASS_BASE_SEPOLIA` and `DOJO_PASS_MONAD_TESTNET`, and an unset address means `ChainNotConfiguredError`. RPC overrides use `RPC_<CHAIN>`. The `dojoPassAbi` and `honorAbi` selectors are checked against bytecode by `solidity-verify`.
- **Contracts (`contracts/src`).** Two contracts. `DojoPassDNA` is the older Zerion-based soulbound token, with a holder-minted `mint()`. `DojoPassDNAEdition` is the owner-synced badge that mirrors the registry (`syncMint` / `syncRevoke`), which is what the brief specifies. Its constructor takes the owner, both URIs and the backfill list, so it deploys in one CREATE2 transaction to a mined `0x777999…` address (salts and init code in `contracts/deployments/`). It is live on Base, Monad and both testnets (v3: batch sync, `syncStatus`, `refreshAll`, ERC-5192, Ownable2Step, native-coin wrap/unwrap), verified on Sourcify. The wrap feature holds user funds: never add an owner path to it. Run `forge test` (7,777 fuzz and invariant runs, set in `foundry.toml`; takes about 5 minutes) after any contract change, and re-mine the salt: any change to the code or the holder list changes the address. `TestDojoPass` is the testnet registry stand-in. `contracts/reference.json` holds the bytecode the burner page deploys, and `npm run contracts:build` compares against it. The default build targets only `DojoPassDNA` and `TestDojoPass`, so pass the edition explicitly as `src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition`.
- **DOJO TORII (`contracts/src/torii`).** Land deeds: ERC-721 on a 77 × 77 grid, ERC-4906, ERC-7496 lore (sealable), and an ERC-6551 wallet per Torii (`DojoToriiAccount`). Same init code and the same address on every chain: `0x777999777965F6cF2Eb89E616Fc698383A63D660`, wallet implementation `0x21E2…fd59`. Live on Base, Monad and both testnets; record in `contracts/deployments/torii/dojo-torii.json`. **DojoToriiV2** (`0x777999d95b23b66d2f0fD5ffd0cA6c9e2aA312Fe`, same everywhere) adds the self-serve sale: `buy(x, y)` at 0.0005 ETH (Base) / 10 MON (Monad), owner-only `withdraw`, 5% ERC-2981 royalty, sales and claims start closed. Live on Base, Monad and both testnets (record `dojo-torii-v2.json`); the trait service's Torii routes read V2 (`toriiAddressFor`, override `TORII_ADDRESS_<CHAIN>`). v1 stays deployed but unused.
- **Optimizer.** The default profile stays at 200 runs: every deployed contract was built that way and must keep rebuilding to its on-chain bytecode. New contracts use `FOUNDRY_PROFILE=optimized` (7,777 runs).
- **Source of truth.** The live registries are the source of truth for who holds a pass. This service and the edition only mirror them.

## Constraints

- Don't change the registry contracts' pricing, minting or Practitioner logic. They live in `bushido-future` `roadmap/contracts`, and this repo doesn't own them.
- Don't add a background syncer with its own key. Syncing is owner-run only.
- Mainnet deploys need explicit approval. Use Base Sepolia for testing.
- **Deploy tag (owner's standing rule).** Right after every contract deploy, on every chain, testnets included, send one 0-value transaction from the deployer to itself carrying "Welcome Bushido GANG, TGFL" as UTF-8 input data (`0x57656c636f6d65204275736869646f2047414e472c205447464c`). Use `RPC=<rpc> contracts/script/tag.sh <signer flags>`, check that it reads back, and record the hash as `messageTx` in the deployment JSON. Never put the tag inside the deploy transaction: that changes the init code and the mined address.
- Monad mainnet verification: also verify on MonadVision with `forge verify-contract --rpc-url https://rpc.monad.xyz --verifier sourcify --verifier-url 'https://sourcify-api-monad.blockvision.org/' --chain-id 143 <address> <file>:<contract>`.
