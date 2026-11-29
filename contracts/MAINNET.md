# Dojo Pass DNA edition: mainnet

**Deployed 2026-11-29** on Base and Monad, owner `0xBA397fAae1D5Fe10C0356f2e585bef34577ab111`, source verified on
Sourcify (exact match, metadata included). Full record: [deployments/dojo-pass-dna-edition.json](deployments/dojo-pass-dna-edition.json).

| | Base | Monad |
|---|---|---|
| Chain ID | 8453 | 143 |
| Edition | `0x77799944F8D08880B962FEdC5EDDbFC46906A165` | `0x77799996E81B5a5230AEe58C0659520fe9f03bA2` |
| Registry | `0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c` | `0x2647faf3aaA708D0B9a110744790E1f637FCca53` |
| Deploy tx | `0x76238e96…6dae2c` | `0xa1ef5a4a…f2489d` |
| Gas | 2,737,456 | 3,998,291 (Monad bills the limit) |
| Badges at deploy | 1 | 4 |

Testnets (same code): Base Sepolia `0x77799940b587d661093fe52B9c67BdbA714fA718`, Monad testnet
`0x777999530c82825cE9292B01EA0cb5e1DC2515dC`.

## How it deploys

One transaction through the CREATE2 deterministic deployer (`0x4e59b44847b379578588920ca78fbf26c0b4956c`) to a mined
`0x777999…` address. The constructor sets the owner, both URIs and the backfill of current holders, and the edition
starts unpaused. The account that pays never owns or controls it. Each chain has its own init code, so its own salt
and address. `script/DeployDojoPassDNAEdition.s.sol` refuses a wrong registry, a salt that does not give `EXPECT`, or
an address that already has code, then reads back owner, registry, supply and paused state.

## Functions

| Group | Functions | Who |
|---|---|---|
| Sync | `syncMint`, `syncRevoke`, `syncMintBatch`, `syncRevokeBatch` (skip holders already in sync) | owner, not while paused |
| Status | `syncStatus(holder)` (0 in sync, 1 needs mint, 2 needs revoke), `syncStatusBatch` | anyone (view) |
| Metadata | `setBaseURI`, `setContractURI`, `refreshMetadata(id)`, `refreshAll()` (ERC-4906) | owner |
| Soulbound | `locked(id)` is always true (ERC-5192); every transfer and approval reverts | anyone (view) |
| Ownership | `transferOwnership` then `acceptOwnership` by the new owner (two-step) | owner, then new owner |
| Wrap | `wrap()` (or a plain transfer), `unwrap(amount, to)`, `unwrapAll()`, `wrappedOf`, `totalWrapped` | anyone |
| Pause | `pause`, `unpause`: stops syncing and new wraps, never unwraps | owner |

Wrapped coin (ETH on Base, MON on Monad) is held 1:1 and only its depositor can take it out; the owner has no access.
It is not an ERC-20 (`balanceOf` is the badge count), so wallets do not list wrapped balances. **This part holds user
funds and has had no external audit.** It is covered by fuzz tests and invariants (below) and a live round trip on
Base Sepolia (wrap `0xaae4649a…`, unwrapAll `0x05503afe…`).

## Tests

`cd contracts && forge test` runs every suite at 7,777 runs each (`foundry.toml` sets fuzz and invariant runs to 7,777,
invariant depth 64): constructor backfill and CREATE2 ownership, batch sync, sync status, every transfer path, every
owner-only function, ID reuse, two-step ownership, ERC-5192, wrap / unwrap edge cases and re-entrancy. Two invariant
suites (497,728 random calls each at 7,777 runs, 0 reverts) check that coin held equals `totalWrapped` and the sum of balances,
and that `totalSupply` equals the badges held, with unique IDs.

## Ongoing sync

New passes and revocations need an owner-run sync from `0xBA39…b111`. Read `syncStatusBatch` over the candidate
holders, then send one `syncMintBatch` and/or `syncRevokeBatch`. The agent job `dna.sync.prepare` can build the
unsigned transactions. A background syncer with its own key is out of scope.

## Redeploying (new chain or new code)

```bash
cd contracts
BC=$(forge inspect src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition bytecode)
ARGS=$(cast abi-encode 'c(address,address,string,string,address[])' <registry> <owner> \
  https://dojo-pass-traits.onrender.com/api/dojo-pass/<chain>/edition/ \
  https://dojo-pass-traits.onrender.com/api/dojo-pass/<chain>/edition/contract.json '[<holders>]')
printf '%s' "$BC${ARGS#0x}" > deployments/edition/<chain>.initcode.hex
cast create2 --starts-with 777999 --deployer 0x4e59b44847b379578588920cA78FbF26c0B4956C \
  --init-code-hash $(cast keccak $(cat deployments/edition/<chain>.initcode.hex))
CHAIN_KEY=<chain> DOJO_PASS=<registry> OWNER=<owner> HOLDERS=<a,b,c> SALT=<salt> EXPECT=<address> \
  forge script script/DeployDojoPassDNAEdition.s.sol --rpc-url <rpc>            # dry run; add --broadcast to send
forge verify-contract <address> src/dna/DojoPassDNAEdition.sol:DojoPassDNAEdition --chain <id> \
  --verifier sourcify --constructor-args 0x<everything after BC in the .initcode.hex>
```
