# Dojo Check-In (`0x7779992357b061BD1C94C0e34206c2dEAD0b0C5e`)

One check-in per wallet per UTC day: `checkIn(virtue)` with virtue 0-7 (Gi, Yu, Jin, Rei, Makoto, Meiyo, Chugi, Jisei).
Reads: `recordOf(wallet)` returns lastDay, live streak, longest, total and checkedInToday; `streakOf(wallet)` returns the
live streak, which drops to 0 once a whole UTC day is missed. No owner, fees, funds or constructor arguments.

The address is the same on every chain because it comes from the standard CREATE2 deployer
(`0x4e59b44847b379578588920ca78fbf26c0b4956c`), a fixed salt and the exact init code in `deployments/`.

| Chain | Status |
|---|---|
| Base (8453) | Deployed, runtime matches the build exactly |
| Monad (143) | Deployed, runtime matches the build exactly |
| Base Sepolia (84532) | Deployed and tested (first check-in recorded) |
| Monad testnet (10143) | Deployed, runtime matches the build exactly |

Deploy transactions are in `deployments/dojo-checkin.json`.

## Deploy on another chain (same address)

Owner-signed; anyone can deploy it since the address is fixed by the code, not the sender.

```bash
SALT=f8922e590b1bcdb9a563773a3c953101e072295135c8e9eb01eabdda47abf789
INIT=$(sed 's/0x//' contracts/deployments/DojoCheckIn.initcode.hex)
cast send 0x4e59b44847b379578588920ca78fbf26c0b4956c 0x${SALT}${INIT} --rpc-url <rpc> --ledger
cast code 0x7779992357b061BD1C94C0e34206c2dEAD0b0C5e --rpc-url <rpc>   # must be non-empty
```

Do not recompile and deploy: any source change (even a comment) changes the init code and so the address.

## Test

`forge test --match-path test/DojoCheckIn.t.sol --fuzz-runs 777`
