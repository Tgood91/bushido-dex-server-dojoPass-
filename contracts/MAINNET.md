# Dojo Pass DNA edition: mainnet package

Prepared, not run. Every step below is owner-signed. Nothing in this repo signs or broadcasts on its own.
Do Base first, prove it, then repeat for Monad.

| | Base | Monad |
|---|---|---|
| Chain ID | 8453 | 143 |
| Live registry (`DOJO_PASS`) | `0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c` | `0x2647faf3aaA708D0B9a110744790E1f637FCca53` |
| Base URI | `https://dojo-pass-traits.onrender.com/api/dojo-pass/base/edition/` | `https://dojo-pass-traits.onrender.com/api/dojo-pass/monad/edition/` |
| Contract URI | `https://dojo-pass-traits.onrender.com/api/dojo-pass/base/edition/contract.json` | `https://dojo-pass-traits.onrender.com/api/dojo-pass/monad/edition/contract.json` |
| Holders to backfill (2026-11-28) | 1 | 4 |
| Deploy cost (dry run) | about 2.2M gas, about 0.000024 ETH | not simulated |

Sign with a hardware wallet (`--ledger`) or a keystore account (`--account <name>`). Never pass a raw private key.

## 0. Before you start

1. Merge this package and the edition server code to `main`, and point the Render service `dojo-pass-traits` at `main`.
2. Re-run the backfill scan, because holders can change: `ETHERSCAN_API_KEY=... node contracts/backfill/scan.mjs base`.
   Compare it with `contracts/backfill/holders.json`.
3. Check the build: `cd contracts && forge test --match-path test/DojoPassDNAEdition.t.sol --fuzz-runs 777`.
4. Dry-run the deploy (no `--broadcast`):
   `DOJO_PASS=0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c forge script script/DeployDojoPassDNAEdition.s.sol --rpc-url https://mainnet.base.org`

## 1. Deploy (starts paused)

```bash
cd contracts
DOJO_PASS=0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c \
  forge script script/DeployDojoPassDNAEdition.s.sol --rpc-url https://mainnet.base.org --ledger --broadcast
```

The script refuses any registry other than the live one for the chain. It also checks that the edition is paused and
wired to the right registry. Record the edition address as `ED`.

## 2. Verify the source

```bash
node .claude/skills/solidity-verify/scripts/onchain.mjs base $ED src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition
ETHERSCAN_API_KEY=... node .claude/skills/solidity-verify/scripts/verify.mjs base $ED \
  src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition --args 0x0000000000000000000000006b6a971a0aaab34e70659e0723ad0dce129f7d9c
```

## 3. Point the server at it

On Render `dojo-pass-traits`, set `DNA_EDITION_BASE=$ED`. Then check `https://dojo-pass-traits.onrender.com/health`.

## 4. Post-deploy, in this order

```bash
R=https://mainnet.base.org
cast send $ED 'setBaseURI(string)' 'https://dojo-pass-traits.onrender.com/api/dojo-pass/base/edition/' --rpc-url $R --ledger
cast send $ED 'setContractURI(string)' 'https://dojo-pass-traits.onrender.com/api/dojo-pass/base/edition/contract.json' --rpc-url $R --ledger
cast send $ED 'unpause()' --rpc-url $R --ledger
# backfill: one syncMint per holder in backfill/holders.json (calldata is pre-encoded there)
cast send $ED 'syncMint(address)' 0xBA397fAae1D5Fe10C0356f2e585bef34577ab111 --rpc-url $R --ledger
```

**Order differs from the brief.** The brief says setBaseURI, then setContractURI, then the backfill, then unpause.
The contract blocks `syncMint` while it is paused, as the brief also requires, so `unpause` has to come before the
backfill. Unpausing first exposes nothing: only the owner can sync, and badges never transfer.

## 5. Check

- `totalSupply()` equals the holder count, and `badgeOf(holder)` is non-zero for each holder.
- `tokenURI(1)` resolves to JSON named "Dojo Pass DNA #1", and its image renders.
- `contractURI()` resolves to the collection JSON ("Dojo Pass DNA", the toad image, no royalty fields: badges are soulbound).
- `syncMint` for a non-holder reverts with `NoRegistryPass`.

The whole sequence (deploy, setBaseURI, setContractURI, unpause, backfill, read back) was rehearsed on a local anvil
fork of Base mainnet at block ~63.57M, signed as `0xBA39…b111` through impersonation. Every step succeeded.

## Open items

- **Monad:** repeat steps 1 to 5 with chain 143, the Monad registry and the `monad` base URI. Monad has 4 holders.
- **Ongoing sync:** new passes and revocations need an owner-run `syncMint` or `syncRevoke`. The agent job
  `dna.sync.prepare` can build the unsigned transactions. A background syncer with its own key is out of scope for v1.
