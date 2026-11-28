// Behaviour tests for src/dna/DojoPassDNAEdition.sol on an in-process Ganache chain.
// Run: cd contracts && npm ci && cd test/chain && npm ci && npm test
import assert from 'node:assert/strict';
import { test, before } from 'node:test';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { createWalletClient, createPublicClient, custom, defineChain, parseAbi } from 'viem';
import { privateKeyToAccount, generatePrivateKey } from 'viem/accounts';

const here = new URL('.', import.meta.url).pathname;
const contractsDir = new URL('../../', import.meta.url).pathname;
const require = createRequire(import.meta.url);
const solc = createRequire(contractsDir + 'package.json')('solc');
const ganache = require('ganache');

function compile() {
  const sources = {
    'src/dna/DojoPassDNAEdition.sol': { content: readFileSync(contractsDir + 'src/dna/DojoPassDNAEdition.sol', 'utf8') },
    'test/mocks/MockRegistry.sol': { content: readFileSync(contractsDir + 'test/mocks/MockRegistry.sol', 'utf8') },
  };
  const input = {
    language: 'Solidity',
    sources,
    settings: { optimizer: { enabled: true, runs: 200 }, evmVersion: 'cancun', outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object'] } } },
  };
  const out = JSON.parse(
    solc.compile(JSON.stringify(input), {
      import: (p) => {
        try {
          return { contents: readFileSync(contractsDir + 'node_modules/' + p, 'utf8') };
        } catch {
          return { error: 'not found ' + p };
        }
      },
    }),
  );
  const errs = (out.errors || []).filter((e) => e.severity === 'error');
  if (errs.length) throw new Error(errs.map((e) => e.formattedMessage).join('\n'));
  return {
    edition: out.contracts['src/dna/DojoPassDNAEdition.sol'].DojoPassDNAEdition,
    mock: out.contracts['test/mocks/MockRegistry.sol'].MockRegistry,
  };
}

const chain = defineChain({ id: 84532, name: 'local-base-sepolia', nativeCurrency: { name: 'ETH', symbol: 'ETH', decimals: 18 }, rpcUrls: { default: { http: [] } } });
const registryAbi = parseAbi(['function setPass(address,bool)']);

let owner, holder, stranger, other, c;

before(async () => {
  const { edition, mock } = compile();
  const keys = [generatePrivateKey(), generatePrivateKey(), generatePrivateKey(), generatePrivateKey()];
  [owner, holder, stranger, other] = keys.map((k) => privateKeyToAccount(k));
  const provider = ganache.provider({
    logging: { quiet: true },
    chain: { chainId: 84532 },
    wallet: { accounts: keys.map((secretKey) => ({ secretKey, balance: '0x56BC75E2D63100000' })) },
  });
  const transport = custom(provider);
  const publicClient = createPublicClient({ chain, transport });
  const walletFor = (acct) => createWalletClient({ account: acct, chain, transport });
  const deploy = async (abi, bytecode, args) => {
    const hash = await walletFor(owner).deployContract({ abi, bytecode: '0x' + bytecode.object, args });
    return (await publicClient.waitForTransactionReceipt({ hash })).contractAddress;
  };
  const registry = await deploy(mock.abi, mock.evm.bytecode, []);
  const edAddr = await deploy(edition.abi, edition.evm.bytecode, [registry]);
  const ed = edition.abi;

  // Send a write, and fail with the decoded revert name if the call reverts.
  const send = async (acct, address, abi, fn, args = []) => {
    const w = walletFor(acct);
    const { request } = await publicClient.simulateContract({ account: acct, address, abi, functionName: fn, args, chain }).catch((e) => {
      throw e;
    });
    return publicClient.waitForTransactionReceipt({ hash: await w.writeContract(request) });
  };
  c = {
    publicClient,
    registry,
    setPass: (addr, v) => send(owner, registry, registryAbi, 'setPass', [addr, v]),
    // revert-checking: simulate, return the decoded error name (or null)
    revert: async (acct, fn, args = []) => {
      try {
        await publicClient.simulateContract({ account: acct, address: edAddr, abi: ed, functionName: fn, args, chain });
        return null;
      } catch (e) {
        const found = e.walk((x) => x.data && x.data.errorName);
        return found ? found.data.errorName : String(e.shortMessage || e.message);
      }
    },
    write: (acct, fn, args = []) => send(acct, edAddr, ed, fn, args),
    read: (fn, args = []) => publicClient.readContract({ address: edAddr, abi: ed, functionName: fn, args }),
  };
});

test('constructor: starts paused, registry wired', async () => {
  assert.equal(await c.read('paused'), true);
  assert.equal((await c.read('registry')).toLowerCase(), c.registry.toLowerCase());
});

test('syncMint reverts while paused', async () => {
  await c.setPass(holder.address, true);
  assert.equal(await c.revert(owner, 'syncMint', [holder.address]), 'EnforcedPause');
});

test('owner unpauses; non-owner cannot', async () => {
  assert.equal(await c.revert(stranger, 'unpause'), 'OwnableUnauthorizedAccount');
  await c.write(owner, 'unpause');
  assert.equal(await c.read('paused'), false);
});

test('syncMint: only for a live registry pass, once per holder, owner only', async () => {
  assert.equal(await c.revert(owner, 'syncMint', [other.address]), 'NoRegistryPass');
  assert.equal(await c.revert(stranger, 'syncMint', [holder.address]), 'OwnableUnauthorizedAccount');
  await c.write(owner, 'syncMint', [holder.address]);
  assert.equal(await c.read('badgeOf', [holder.address]), 1n);
  assert.equal((await c.read('ownerOf', [1n])).toLowerCase(), holder.address.toLowerCase());
  assert.equal(await c.read('totalSupply'), 1n);
  assert.equal(await c.revert(owner, 'syncMint', [holder.address]), 'AlreadyHasBadge');
});

test('soulbound: user transfers, approve and setApprovalForAll revert', async () => {
  assert.equal(await c.revert(holder, 'transferFrom', [holder.address, other.address, 1n]), 'Soulbound');
  assert.equal(await c.revert(holder, 'approve', [other.address, 1n]), 'Soulbound');
  assert.equal(await c.revert(holder, 'setApprovalForAll', [other.address, true]), 'Soulbound');
});

test('tokenURI = baseURI + tokenId', async () => {
  await c.write(owner, 'setBaseURI', ['https://example.test/api/dojo-pass/base-sepolia/']);
  assert.equal(await c.read('tokenURI', [1n]), 'https://example.test/api/dojo-pass/base-sepolia/1');
});

test('syncRevoke: refuses while the pass is live, burns once revoked', async () => {
  assert.equal(await c.revert(owner, 'syncRevoke', [holder.address]), 'PassStillActive');
  await c.setPass(holder.address, false);
  await c.write(owner, 'syncRevoke', [holder.address]);
  assert.equal(await c.read('badgeOf', [holder.address]), 0n);
  assert.equal(await c.read('totalSupply'), 0n);
  assert.equal(await c.revert(owner, 'syncRevoke', [holder.address]), 'NoBadge');
});

test('pause blocks syncMint and syncRevoke', async () => {
  await c.setPass(other.address, true);
  await c.write(owner, 'pause');
  assert.equal(await c.revert(owner, 'syncMint', [other.address]), 'EnforcedPause');
  await c.write(owner, 'unpause');
  await c.write(owner, 'syncMint', [other.address]);
  await c.write(owner, 'pause');
  await c.setPass(other.address, false);
  assert.equal(await c.revert(owner, 'syncRevoke', [other.address]), 'EnforcedPause');
});
