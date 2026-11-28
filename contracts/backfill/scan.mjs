#!/usr/bin/env node
// Backfill list for DojoPassDNAEdition: current Dojo Pass holders on a chain.
// Candidates = PassPurchased + PassGranted - PassRevoked from the registry's logs (Etherscan V2 API);
// every candidate is then confirmed with registry.hasDojoPass(holder) on-chain, which is authoritative.
// Read-only: no keys, no transactions. Writes the result and the unsigned syncMint calldata to stdout.
//
// Usage: ETHERSCAN_API_KEY=... node contracts/backfill/scan.mjs base|monad [edition-address]
import { createPublicClient, http, getAddress, encodeFunctionData, parseAbi } from 'viem';
import { base } from 'viem/chains';

const CHAINS = {
  base: { id: 8453, registry: '0x6B6A971a0aaab34E70659E0723AD0dCe129f7D9c', rpc: process.env.RPC_BASE || 'https://mainnet.base.org', chain: base },
  monad: { id: 143, registry: '0x2647faf3aaA708D0B9a110744790E1f637FCca53', rpc: process.env.RPC_MONAD || 'https://rpc.monad.xyz',
    chain: { id: 143, name: 'Monad', nativeCurrency: { name: 'MON', symbol: 'MON', decimals: 18 }, rpcUrls: { default: { http: ['https://rpc.monad.xyz'] } } } },
};
// keccak256 of the event signatures (same on both registries; Monad indexes the address, Base does not)
const T = {
  purchased: '0x95f6a08cb3a2fbe1fae99a2b3b4e974c92f3f86c5abbe085486c5433d9a5ef6b',
  granted: '0x43080a79d975cde59dfd00cbcc2b7b074b49e109f4cba8f9c97ada82c6c16975',
  revoked: '0x02ccf6476fecff0cb345af8fe3d175368aa0c79d1832183a54268fb4c4146848',
};

const [key, edition] = process.argv.slice(2);
const cfg = CHAINS[key];
if (!cfg) { console.error('usage: node scan.mjs base|monad [edition-address]'); process.exit(2); }
const apiKey = process.env.ETHERSCAN_API_KEY;
if (!apiKey) { console.error('ETHERSCAN_API_KEY is not set'); process.exit(2); }

async function logs() {
  const out = [];
  for (let page = 1; ; page++) {
    const u = `https://api.etherscan.io/v2/api?chainid=${cfg.id}&module=logs&action=getLogs&address=${cfg.registry}&fromBlock=0&toBlock=latest&page=${page}&offset=1000&apikey=${apiKey}`;
    const j = await (await fetch(u)).json();
    if (j.status !== '1') { if (/No records/i.test(j.message)) break; throw new Error(`etherscan: ${j.message} ${j.result}`); }
    out.push(...j.result);
    if (j.result.length < 1000) break;
  }
  return out;
}

const holderOf = (l) => getAddress('0x' + (l.topics[1] ?? l.data.slice(0, 66)).slice(-40));
const all = await logs();
const state = new Map();
for (const l of all.sort((a, b) => Number(a.blockNumber) - Number(b.blockNumber) || Number(a.logIndex) - Number(b.logIndex))) {
  const t = l.topics[0];
  if (t === T.purchased || t === T.granted) state.set(holderOf(l), t === T.purchased ? 'purchased' : 'granted');
  else if (t === T.revoked) state.delete(holderOf(l));
}

const client = createPublicClient({ chain: cfg.chain, transport: http(cfg.rpc) });
const abi = parseAbi(['function hasDojoPass(address) view returns (bool)', 'function syncMint(address)']);
const blockNumber = await client.getBlockNumber();
const holders = [];
for (const [holder, via] of state) {
  const live = await client.readContract({ address: cfg.registry, abi, functionName: 'hasDojoPass', args: [holder], blockNumber });
  if (live) holders.push({ holder, via, syncMintCalldata: encodeFunctionData({ abi, functionName: 'syncMint', args: [holder] }) });
}
console.log(JSON.stringify({ chain: key, chainId: cfg.id, registry: cfg.registry, confirmedAtBlock: blockNumber.toString(), edition: edition ?? null,
  eventsScanned: all.length, holderCount: holders.length, holders }, null, 2));
