# Dojo Pass DNA edition: mainnet package

Prepared, not run. Mainnet deploys only on the owner's explicit go. Do Base first, prove it, then Monad.

The edition deploys in **one transaction** through the CREATE2 deterministic deployer
(`0x4e59b44847b379578588920ca78fbf26c0b4956c`) to a mined `0x777999…` address. The constructor sets the owner
(`0xBA39…b111`), both URIs and the backfill of current holders, and the edition starts unpaused. The account that
pays for the deploy never owns or controls the edition, so any funded account can send it.

| | Base | Monad |
|---|---|---|
| Chain ID | 8453 | 143 |
| Live registry (`DOJO_PASS`) | `0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c` | `0x2647faf3aaA708D0B9a110744790E1f637FCca53` |
| Edition address | `0x777999De81cF9BBa9b0472650BAf58c1d548C80d` | `0x777999DeBafC941af3842760F94b5EB6172829ba` |
| Salt | `0xe66b38c1…b28c07` | `0xaa413bb4…a04d2c` |
| Holders backfilled (2026-11-29) | 1 | 4 |
| Init code | `deployments/edition/base.initcode.hex` | `deployments/edition/monad.initcode.hex` |

Full salts, init code hashes and the testnet runs are in [deployments/dojo-pass-dna-edition.json](deployments/dojo-pass-dna-edition.json).

## Rehearsal (done)

Same script, same constructor, mined `0x777999…` addresses, owner `0xBA39…b111`:

| Testnet | Edition | Deploy tx | Gas |
|---|---|---|---|
| Base Sepolia | `0x7779994AA97462663e0784532Dbd57e1dab7D993` | `0xcdee1815…3eca7` | 1,991,425 |
| Monad testnet | `0x777999FE9F61aD87dd5fd5708BdeDE0B8Dce0619` | `0xff87f75e…42626` | 2,636,388 (Monad bills the limit) |

Both read back owner, supply, `tokenURI(1)` and `contractURI`, and the badge renders on the trait service.
The previous flow (deploy, then setBaseURI, setContractURI, unpause, syncMint, transferOwnership) took six
transactions and about 2.6M gas on Base.

## 0. Before you start

1. Re-check the holders, because they can change. Read `PassPurchased` / `PassGranted` / `PassRevoked` logs on the
   registry since the block in `backfill/holders.json`, or run `ETHERSCAN_API_KEY=... node backfill/scan.mjs base`.
   **If the holder list changed, the init code changes: rebuild it and mine a new salt** (below).
2. `cd contracts && forge test --fuzz-runs 777`: all suites must pass.
3. Dry-run (no `--broadcast`); the script refuses a wrong registry, a salt that does not give `EXPECT`, or an
   address that already has code:

```bash
cd contracts
CHAIN_KEY=base DOJO_PASS=0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c \
OWNER=0xBA397fAae1D5Fe10C0356f2e585bef34577ab111 HOLDERS=0xBA397fAae1D5Fe10C0356f2e585bef34577ab111 \
SALT=0xe66b38c138409e22d58d2f0681ab5dd40c904bca1c07990024c94bfdf3b28c07 \
EXPECT=0x777999De81cF9BBa9b0472650BAf58c1d548C80d \
  forge script script/DeployDojoPassDNAEdition.s.sol --rpc-url https://mainnet.base.org
```

For Monad: `CHAIN_KEY=monad`, the Monad registry, the four holders comma-separated in `backfill/holders.json` order,
and the Monad salt and address from the table.

## 1. Deploy

Add `--broadcast` and a signer (`--ledger` or `--account <keystore>`). The script checks owner, registry, supply and
unpaused state after the deploy.

## 2. Verify the source

```bash
node .claude/skills/solidity-verify/scripts/onchain.mjs base 0x777999De81cF9BBa9b0472650BAf58c1d548C80d src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition
```

The constructor arguments for explorer verification are everything in the `.initcode.hex` after the creation code.

## 3. Point the server at it

On Render `dojo-pass-traits`, set `DNA_EDITION_BASE` (and `DNA_EDITION_MONAD`). Then check `/health` and
`/api/dojo-pass/base/edition/1`.

## 4. Check

- `owner()` is `0xBA39…b111`; `totalSupply()` equals the holder count; `badgeOf(holder)` is non-zero for each.
- `tokenURI(1)` resolves to JSON named "Dojo Pass DNA #1", and its image renders.
- `contractURI()` resolves to the collection JSON (no royalty fields: badges are soulbound).

## Re-mining a salt

```bash
cd contracts
BC=$(forge inspect src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition bytecode)
ARGS=$(cast abi-encode 'c(address,address,string,string,address[])' <registry> <owner> \
  https://dojo-pass-traits.onrender.com/api/dojo-pass/<chain>/edition/ \
  https://dojo-pass-traits.onrender.com/api/dojo-pass/<chain>/edition/contract.json '[<holders>]')
printf '%s' "$BC${ARGS#0x}" > deployments/edition/<chain>.initcode.hex
cast create2 --starts-with 777999 --deployer 0x4e59b44847b379578588920cA78FbF26c0B4956C \
  --init-code-hash $(cast keccak $(cat deployments/edition/<chain>.initcode.hex))
```

## Gas notes

- `nextTokenId` and `totalSupply` share one storage slot; mints and burns announce through the standard ERC-721
  `Transfer` event only. `syncMint` median went from 127.5k to 104.0k gas, `syncRevoke` from 45.0k to 31.9k.
- Optimizer runs stay at 200 (shared with DojoCheckIn's pinned build). Runs = 1 would save about 52k gas on the
  deploy and cost about 850 gas per mint; not worth a second compiler profile.

## Ongoing sync

New passes and revocations need an owner-run `syncMint` or `syncRevoke` from `0xBA39…b111`. The agent job
`dna.sync.prepare` can build the unsigned transactions. A background syncer with its own key is out of scope.
