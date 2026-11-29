import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  ChainNotConfiguredError, NOT_RECORDED, NoPassError, VIRTUES, getPassAttributes, rankFromStanding, virtueLevel,
  type PassAttributes, type PassReader,
} from '../src/aggregator.js';
import { buildMetadata } from '../src/metadata.js';
import { renderPassSvg } from '../src/render.js';
import { loadChains } from '../src/chains.js';

const HOLDER = '0xBA397fAae1D5Fe10C0356f2e585bef34577ab111' as const; // EIP-55 checksum
const NOW = 1_800_000_000;

type Stub = { base: boolean; monad: boolean; 'base-sepolia': boolean; 'monad-testnet': boolean; trades: number; honor: number; scores: number[] };
function stubReader(over: Partial<Stub> = {}): PassReader {
  const o: Stub = { base: true, monad: true, 'base-sepolia': true, 'monad-testnet': true, trades: 0, honor: 0, scores: [0, 0, 0, 0, 0], ...over };
  return {
    async pass(cfg) {
      const has = o[cfg.key];
      return { has, purchasedAt: has ? (cfg.family === 'base' ? NOW - 10 * 86400 : NOW - 20 * 86400) : 0, practitioner: has };
    },
    async honor(cfg) {
      return cfg.honor ? { tradeCount: o.trades, honorScore: o.honor, virtueScores: o.scores } : null;
    },
  };
}

test('rank bands match canon edges', () => {
  assert.equal(rankFromStanding(0), 'Tsurano');
  assert.equal(rankFromStanding(59), 'Tsurano');
  assert.equal(rankFromStanding(60), 'Samurai');
  assert.equal(rankFromStanding(74), 'Samurai');
  assert.equal(rankFromStanding(75), 'Bushido Master');
  assert.equal(rankFromStanding(89), 'Bushido Master');
  assert.equal(rankFromStanding(90), 'Shogun');
  assert.equal(rankFromStanding(100), 'Shogun');
});

test('virtue score 0-10 maps to tier 0-4', () => {
  assert.deepEqual([0, 1, 2.5, 3, 5, 6, 7.5, 8, 10, 99].map(virtueLevel), [0, 1, 1, 2, 2, 3, 3, 4, 4, 4]);
});

test('aggregator: real on-chain fields, honest gaps', async () => {
  const a = await getPassAttributes('base', HOLDER, stubReader({ honor: 77, trades: 3, scores: [10, 5, 2, 0, 8] }), NOW);
  assert.equal(a.passAgeDays, 10);
  assert.equal(a.recordedTrades, 3);
  assert.equal(a.rank, 'Bushido Master');
  assert.equal(a.homeChain, 'monad'); // trades recorded on HONOR (Monad)
  assert.deepEqual(VIRTUES.map((v) => a.virtues[v].level), [4, 2, 1, 0, 4, 0, 0, 0]);
  assert.deepEqual(VIRTUES.map((v) => a.virtues[v].recorded), [true, true, true, true, true, false, false, false]);
  assert.equal(a.checkInStreak, NOT_RECORDED);
  assert.equal(a.disciplineVolumeUsd, NOT_RECORDED);
});

test('aggregator: home chain falls back to earliest pass, standing clamps', async () => {
  const a = await getPassAttributes('base', HOLDER, stubReader({ monad: false, honor: 500 }), NOW);
  assert.equal(a.homeChain, 'base');
  assert.equal(a.standing, 100);
  assert.equal(a.rank, 'Shogun');
});

test('aggregator: NoPassError when holder has no pass on that chain', async () => {
  await assert.rejects(getPassAttributes('base', HOLDER, stubReader({ base: false }), NOW), NoPassError);
});

function sample(over: Partial<PassAttributes> = {}): PassAttributes {
  const virtues = Object.fromEntries(VIRTUES.map((v, i) => [v, { level: i % 5, recorded: i < 5 }])) as PassAttributes['virtues'];
  return {
    chain: 'monad', holder: HOLDER, practitioner: true, passPurchasedAt: NOW, passAgeDays: 19, epochsHeld: 2, weightKg: 14, weightClass: 'Paper', tenureBonus: 0, honorStanding: 0, recordedTrades: 0,
    disciplineVolumeUsd: NOT_RECORDED, checkInStreak: NOT_RECORDED, totalCheckIns: NOT_RECORDED,
    homeChain: 'monad', standing: 0, rank: 'Tsurano', virtues, ...over,
  };
}

test('renderer is deterministic and draws every layer', () => {
  const a = sample();
  const svg = renderPassSvg(a);
  assert.equal(svg, renderPassSvg(structuredClone(a)));
  for (const layer of ['background', 'frame', 'armour', 'figure']) assert.match(svg, new RegExp(`data-layer="${layer}"`));
  for (const v of VIRTUES) assert.match(svg, new RegExp(`data-virtue="${v}"`));
  assert.doesNotMatch(svg, /data-layer="flame"/); // streak not recorded -> no flame
});

test('renderer: frame per rank, flame at 7/30/90, chain colours', () => {
  const ranks = ['Tsurano', 'Samurai', 'Bushido Master', 'Shogun'] as const;
  const frames = new Set(ranks.map((rank) => renderPassSvg(sample({ rank }))));
  assert.equal(frames.size, 4);
  assert.doesNotMatch(renderPassSvg(sample({ checkInStreak: 6 })), /data-layer="flame"/);
  assert.match(renderPassSvg(sample({ checkInStreak: 7 })), /scale\(1\)/);
  assert.match(renderPassSvg(sample({ checkInStreak: 30 })), /scale\(1\.25\)/);
  assert.match(renderPassSvg(sample({ checkInStreak: 90 })), /scale\(1\.6\)/);
  assert.match(renderPassSvg(sample({ homeChain: 'base' })), /#0052FF/);
  assert.match(renderPassSvg(sample({ homeChain: 'monad' })), /#6E54FF/);
});

test('metadata: ERC-721 shape, numeric traits, string gaps', () => {
  const m = buildMetadata(sample(), 'https://example.test/');
  assert.equal(m.image, `https://example.test/api/dojo-pass/monad/${HOLDER}/image.svg`);
  const byType = Object.fromEntries(m.attributes.map((x) => [x.trait_type, x]));
  assert.deepEqual(byType['Rank'], { trait_type: 'Rank', value: 'Tsurano' });
  assert.deepEqual(byType['Virtue — Gi'], { trait_type: 'Virtue — Gi', value: 0, display_type: 'number', max_value: 4 });
  assert.deepEqual(byType['Virtue — Jisei'], { trait_type: 'Virtue — Jisei', value: NOT_RECORDED });
  assert.deepEqual(byType['Check-in Streak (days)'], { trait_type: 'Check-in Streak (days)', value: NOT_RECORDED });
  assert.match(m.description, /Not yet recorded on-chain: swap volume; check-ins; virtues Meiyo, Chugi, Jisei\./);
});

test('route param: address or DojoPassDNA tokenId (uint160(holder))', async () => {
  const { holderFromParam } = await import('../src/routes.js');
  const id = BigInt(HOLDER).toString(10);
  assert.equal(holderFromParam(id), HOLDER);
  assert.equal(holderFromParam(HOLDER.toLowerCase()), HOLDER);
  assert.equal(holderFromParam('0'), null);
  assert.equal(holderFromParam((1n << 160n).toString()), null);
  assert.equal(holderFromParam('12abc'), null);
});

const TEST_REGISTRY = '0x1111111111111111111111111111111111111111';

test('testnet: registry from env, no HONOR feed -> trades and virtues not recorded', async () => {
  const chains = loadChains({ DOJO_PASS_BASE_SEPOLIA: TEST_REGISTRY });
  const a = await getPassAttributes('base-sepolia', HOLDER, stubReader(), NOW, chains);
  assert.equal(a.passAgeDays, 10);
  assert.equal(a.recordedTrades, NOT_RECORDED);
  assert.equal(a.homeChain, 'base-sepolia'); // only configured testnet; mainnet chains never compete
  assert.equal(a.rank, 'Tsurano');
  assert.ok(VIRTUES.every((v) => !a.virtues[v].recorded));
  const m = buildMetadata(a, 'https://x.test');
  const t = Object.fromEntries(m.attributes.map((x) => [x.trait_type, x.value]));
  assert.equal(t['Recorded Trades'], NOT_RECORDED);
  assert.equal(t['Home Chain'], 'Base Sepolia');
  assert.match(m.description, /Not yet recorded on-chain: trades; swap volume; check-ins; virtues Gi, Yu, Jin, Rei, Makoto, Meiyo, Chugi, Jisei\./);
  assert.match(renderPassSvg(a), /#0052FF/); // Base family colours
});

test('testnet: unconfigured registry is a ChainNotConfiguredError', async () => {
  const chains = loadChains({});
  await assert.rejects(getPassAttributes('monad-testnet', HOLDER, stubReader(), NOW, chains), ChainNotConfiguredError);
});

test('testnet: home chain is the earliest pass among configured testnets', async () => {
  const chains = loadChains({ DOJO_PASS_BASE_SEPOLIA: TEST_REGISTRY, DOJO_PASS_MONAD_TESTNET: TEST_REGISTRY });
  const a = await getPassAttributes('base-sepolia', HOLDER, stubReader(), NOW, chains);
  assert.equal(a.homeChain, 'monad-testnet'); // monad pass is older in the stub
  assert.match(renderPassSvg(a), /#6E54FF/);
});

test('loadChains rejects a malformed registry address', () => {
  assert.throws(() => loadChains({ DOJO_PASS_MONAD_TESTNET: '0x123' }), /not an address/);
});

test('edition tokenId param: positive decimals only', async () => {
  const { editionTokenIdFromParam } = await import('../src/routes.js');
  assert.equal(editionTokenIdFromParam('1'), 1n);
  assert.equal(editionTokenIdFromParam('42'), 42n);
  assert.equal(editionTokenIdFromParam('0'), null);
  assert.equal(editionTokenIdFromParam('-1'), null);
  assert.equal(editionTokenIdFromParam('0x01'), null);
  assert.equal(editionTokenIdFromParam('1e3'), null);
});

test('edition: tokenId resolves to holder via ownerOf; missing badge and unconfigured chain are errors', async () => {
  const { resolveEditionHolder, NoSuchBadgeError, EditionNotConfiguredError } = await import('../src/routes.js');
  const EDITION = '0xa7605791758eF1D664D5c3a8639df41152069E79';
  const chains = loadChains({ DOJO_PASS_BASE_SEPOLIA: TEST_REGISTRY, DNA_EDITION_BASE_SEPOLIA: EDITION });
  assert.equal(chains['base-sepolia'].edition, EDITION);
  const seen: bigint[] = [];
  const reader = {
    async ownerOf(cfg: any, id: bigint) {
      seen.push(id);
      assert.equal(cfg.edition, EDITION);
      return id === 1n ? (HOLDER.toLowerCase() as `0x${string}`) : null;
    },
  };
  assert.equal(await resolveEditionHolder('base-sepolia', 1n, reader, chains), HOLDER); // checksummed
  await assert.rejects(resolveEditionHolder('base-sepolia', 2n, reader, chains), NoSuchBadgeError);
  await assert.rejects(resolveEditionHolder('monad-testnet', 1n, reader, chains), EditionNotConfiguredError);
  assert.deepEqual(seen, [1n, 2n]); // unconfigured chain never reaches the reader
});

test('metadata: edition badges are named and linked by token ID', async () => {
  const NOW = 1_800_000_000;
  const a = await getPassAttributes('base', HOLDER, stubReader({ honor: 40 }), NOW);
  const meta = buildMetadata(a, 'https://x.test/', { tokenId: 7n });
  assert.equal(meta.name, 'Dojo Pass DNA #7');
  assert.equal(meta.image, 'https://x.test/api/dojo-pass/base/edition/7/image.svg');
  assert.equal(meta.external_url, 'https://x.test/api/dojo-pass/base/edition/7/metadata');
  const legacy = buildMetadata(a, 'https://x.test');
  assert.equal(legacy.image, `https://x.test/api/dojo-pass/base/${HOLDER}/image.svg`);
});

test('loadChains rejects a malformed edition address', () => {
  assert.throws(() => loadChains({ DNA_EDITION_BASE_SEPOLIA: '0xnope' }), /not an address/);
});

test('toad evolves with on-chain interactions: stage thresholds 0/1/10/50/200', async () => {
  const { toadStage } = await import('../src/render.js');
  assert.equal(toadStage(NOT_RECORDED).name, 'Hatchling');
  assert.equal(toadStage(0).name, 'Hatchling');
  assert.equal(toadStage(1).name, 'Apprentice');
  assert.equal(toadStage(9).name, 'Apprentice');
  assert.equal(toadStage(10).name, 'Adept');
  assert.equal(toadStage(50).name, 'Sage');
  assert.equal(toadStage(199).name, 'Sage');
  assert.equal(toadStage(200).name, 'Legend');
  assert.equal(toadStage(5).progress, 4 / 9); // 4 of the 9 interactions from 1 to 10
  assert.equal(toadStage(500).next, null);
  assert.equal(toadStage(500).progress, 1);
});

test('renderer: toad is recoloured by stage, never overlaid; ring shows progress', () => {
  const TOAD = '0x1111111111111111111111111111111111111111' as const; // any holder without owner art
  const svg0 = renderPassSvg(sample({ recordedTrades: 0, holder: TOAD }));
  assert.match(svg0, /data-stage="Hatchling"/);
  assert.doesNotMatch(svg0, /filter="url\(#dojo-toad-/); // grey toad, no tint
  const svg = renderPassSvg(sample({ recordedTrades: 23, holder: TOAD }));
  assert.match(svg, /data-stage="Adept" data-interactions="23"/);
  assert.match(svg, /<image [^>]*filter="url\(#dojo-toad-2\)"/);
  assert.match(svg, /23\/50 to next stage/);
  // Nothing inside the toad's medallion group but the clip, disc and image
  const figure = svg.slice(svg.indexOf('data-layer="figure"'), svg.indexOf('data-layer="evolution"'));
  assert.doesNotMatch(figure, /data-layer="flame"|<path/);
  assert.equal(renderPassSvg(sample({ recordedTrades: 23, holder: TOAD })), svg); // deterministic
});

test('weight: epochs are whole weeks, weight steps 7 kg per epoch', async () => {
  const { epochsHeldFromDays, weightClassFromEpochs, tenureBonusFromEpochs, EPOCH_DAYS, KG_PER_EPOCH } = await import('../src/aggregator.js');
  assert.equal(EPOCH_DAYS, 7);
  assert.equal(KG_PER_EPOCH, 7);
  assert.equal(epochsHeldFromDays(6), 0); // a partial week does not count
  assert.equal(epochsHeldFromDays(7), 1);
  assert.equal(epochsHeldFromDays(13), 1);
  assert.equal(epochsHeldFromDays(14), 2);
  assert.equal(epochsHeldFromDays(365), 52);
});

test('weight classes: Paper 0-3, Wood 4-12, Stone 13-25, Iron 26-51, Mountain 52+', async () => {
  const { weightClassFromEpochs: c } = await import('../src/aggregator.js');
  assert.equal(c(0), 'Paper');
  assert.equal(c(3), 'Paper');
  assert.equal(c(4), 'Wood');
  assert.equal(c(12), 'Wood');
  assert.equal(c(13), 'Stone');
  assert.equal(c(25), 'Stone');
  assert.equal(c(26), 'Iron');
  assert.equal(c(51), 'Iron');
  assert.equal(c(52), 'Mountain');
});

test('tenure bonus: +1 per 5 epochs, capped at +10 from 50 epochs', async () => {
  const { tenureBonusFromEpochs: t } = await import('../src/aggregator.js');
  assert.equal(t(4), 0);
  assert.equal(t(5), 1);
  assert.equal(t(49), 9);
  assert.equal(t(50), 10);
  assert.equal(t(500), 10);
});

test('aggregator: tenure bonus adds to standing, rank uses the bonus, capped at 100', async () => {
  const NOW = 1_800_000_000;
  const heldFor = (days: number, r: PassReader): PassReader => ({
    ...r,
    async pass(cfg, h) { return { ...(await r.pass(cfg, h)), purchasedAt: NOW - days * 86400 }; },
  });
  // 260 days held = 37 epochs -> bonus 7; honor 70 -> standing 77 -> Bushido Master
  const a = await getPassAttributes('base', HOLDER, heldFor(260, stubReader({ honor: 70 })), NOW);
  assert.equal(a.passAgeDays, 260);
  assert.equal(a.epochsHeld, 37);
  assert.equal(a.weightKg, 259);
  assert.equal(a.weightClass, 'Iron');
  assert.equal(a.tenureBonus, 7);
  assert.equal(a.honorStanding, 70);
  assert.equal(a.standing, 77);
  assert.equal(a.rank, 'Bushido Master');
  // Cap: honor 95 + bonus 10 must not exceed 100
  const b = await getPassAttributes('base', HOLDER, heldFor(700, stubReader({ honor: 95 })), NOW);
  assert.equal(b.tenureBonus, 10);
  assert.equal(b.standing, 100);
  assert.equal(b.rank, 'Shogun');
});

test('metadata: weight attributes are number traits except Weight Class', async () => {
  const NOW = 1_800_000_000;
  const a = await getPassAttributes('base', HOLDER, stubReader({ honor: 40 }), NOW);
  const meta = buildMetadata(a, 'https://x.test');
  const byName = Object.fromEntries(meta.attributes.map((t: any) => [t.trait_type, t]));
  assert.equal(byName['Epochs Held'].display_type, 'number');
  assert.equal(byName['Weight Carried (kg)'].display_type, 'number');
  assert.equal(byName['Weight Class'].display_type, undefined);
  assert.equal(byName['Tenure Bonus'], undefined);
  // 37 epochs = 259 kg; per-day figure is weight / 365, rounded to 3 dp
  const a37 = await getPassAttributes('base', HOLDER, { ...stubReader({ honor: 40 }), async pass(c: any, h: any) { return { has: true, purchasedAt: NOW - 260 * 86400, practitioner: true }; } } as any, NOW);
  const per = Object.fromEntries(buildMetadata(a37, 'https://x.test').attributes.map((x: any) => [x.trait_type, x.value]));
  assert.equal(per['Weight Carried (kg)'], 259);
  assert.equal(per['Weight per Day (kg)'], 0.71);
});

test('edition contract.json: collection metadata, served before the tokenId route', async () => {
  const { app } = await import('../src/app.js');
  const server = app.listen(0);
  const port = (server.address() as { port: number }).port;
  try {
    const r = await fetch(`http://127.0.0.1:${port}/api/dojo-pass/base/edition/contract.json`);
    assert.equal(r.status, 200);
    const j = await r.json();
    assert.equal(j.name, 'Dojo Pass DNA');
    assert.match(j.description, /on Base\./);
    assert.equal(j.image, 'https://bushido-dojo.onrender.com/toad.jpg');
    assert.equal(j.external_link, 'https://bushido-dojo.onrender.com');
    assert.equal('seller_fee_basis_points' in j, false); // soulbound, no royalties
    const bad = await fetch(`http://127.0.0.1:${port}/api/dojo-pass/nope/edition/contract.json`);
    assert.equal(bad.status, 400);
  } finally {
    server.close();
  }
});

test('cache: read-through hits, misses, never caches errors, and fails open', async () => {
  const { readThrough, noStore, storeFromEnv } = await import('../src/cache.js');
  const mem = new Map<string, string>();
  const store = { async get(k: string) { return mem.get(k) ?? null; }, async set(k: string, v: string) { mem.set(k, v); }, status: () => 'redis' as const };
  let calls = 0;
  const load = async () => { calls++; return { n: 42 }; };
  assert.deepEqual(await readThrough(store, 'k', 300, load), { n: 42 });
  assert.deepEqual(await readThrough(store, 'k', 300, load), { n: 42 });
  assert.equal(calls, 1); // second read served from cache

  await assert.rejects(readThrough(store, 'bad', 300, async () => { throw new Error('no pass'); }), /no pass/);
  assert.equal(mem.has('bad'), false); // errors are not cached

  const broken = { async get(): Promise<string | null> { throw new Error('down'); }, async set() { throw new Error('down'); }, status: () => 'error' as const };
  assert.deepEqual(await readThrough(broken, 'k', 300, async () => 'fresh'), 'fresh'); // fail-open

  assert.equal(await readThrough(noStore, 'k', 300, async () => 7), 7);
  assert.equal(storeFromEnv({}).status(), 'off');
});

test('health reports cache status (off without REDIS_URL)', async () => {
  const { app } = await import('../src/app.js');
  const server = app.listen(0);
  try {
    const port = (server.address() as { port: number }).port;
    const j = await (await fetch(`http://127.0.0.1:${port}/health`)).json();
    assert.equal(j.status, 'ok');
    assert.equal(j.cache, 'off');
  } finally {
    server.close();
  }
});

test('check-ins: streak and total come from DojoCheckIn; a failed read falls back to Not yet recorded', async () => {
  const NOW = 1_800_000_000;
  const seen: string[] = [];
  const withCheckIn = {
    ...stubReader({ honor: 40 }),
    async checkIn(cfg: any) {
      seen.push(cfg.checkIn.chain);
      return { streak: 12, longest: 30, total: 45, checkedInToday: true };
    },
  };
  const a = await getPassAttributes('monad', HOLDER, withCheckIn, NOW);
  assert.equal(a.checkInStreak, 12);
  assert.equal(a.totalCheckIns, 45);
  assert.deepEqual(seen, ['base']); // mainnet badges read check-ins on Base, whatever the badge chain
  const meta = buildMetadata(a, 'https://x.test');
  const t = Object.fromEntries(meta.attributes.map((x: any) => [x.trait_type, x]));
  assert.equal(t['Check-in Streak (days)'].value, 12);
  assert.equal(t['Check-in Streak (days)'].display_type, 'number');
  assert.equal(t['Total Check-ins'].value, 45);
  assert.doesNotMatch(meta.description.split("Not yet recorded on-chain:")[1] ?? "", /check-ins/); // no longer listed as missing

  const failing = { ...stubReader({ honor: 40 }), async checkIn(): Promise<never> { throw new Error('rpc down'); } };
  const b = await getPassAttributes('base', HOLDER, failing, NOW);
  assert.equal(b.checkInStreak, NOT_RECORDED);
  assert.equal(b.totalCheckIns, NOT_RECORDED);
  assert.equal(b.rank, rankFromStanding(b.standing)); // badge still served
});

test('check-in config: Base for mainnet badges, Base Sepolia for testnet badges, one CREATE2 address', async () => {
  const { CHECKIN_ADDRESS } = await import('../src/chains.js');
  const chains = loadChains({});
  assert.equal(CHECKIN_ADDRESS, '0x7779992357b061BD1C94C0e34206c2dEAD0b0C5e');
  assert.deepEqual(chains.base.checkIn, { chain: 'base', address: CHECKIN_ADDRESS });
  assert.deepEqual(chains.monad.checkIn, { chain: 'base', address: CHECKIN_ADDRESS });
  assert.deepEqual(chains['base-sepolia'].checkIn, { chain: 'base-sepolia', address: CHECKIN_ADDRESS });
  assert.deepEqual(chains['monad-testnet'].checkIn, { chain: 'base-sepolia', address: CHECKIN_ADDRESS });
});

test('owner art: 0xBA39…b111 gets the Jade-Eyed Samurai, never recoloured; others keep the toad', async () => {
  const { artFor } = await import('../src/art.js');
  assert.equal(artFor(HOLDER).id, 'samurai');
  assert.equal(artFor(HOLDER.toLowerCase()).id, 'samurai');
  assert.equal(artFor('0x1111111111111111111111111111111111111111').id, 'toad');
  const svg = renderPassSvg(sample({ recordedTrades: 23 })); // HOLDER, Adept stage
  assert.match(svg, /data-art="samurai"/);
  assert.doesNotMatch(svg, /filter="url\(#dojo-toad-/); // owner art is not tinted
  assert.match(svg, /data-stage="Adept"/); // evolution ring still tracks interactions
});

test('artwork metadata: extensive traits and an artwork block, full art served from this service', async () => {
  const NOW = 1_800_000_000;
  const a = await getPassAttributes('base', HOLDER, stubReader({ honor: 40, trades: 12 }), NOW);
  const meta: any = buildMetadata(a, 'https://x.test', { tokenId: 1n });
  const t = Object.fromEntries(meta.attributes.map((x: any) => [x.trait_type, x.value]));
  assert.equal(t['Artwork'], 'Jade-Eyed Samurai');
  assert.equal(t['Artwork Edition'], 'Owner 1 of 1');
  assert.equal(t['Evolution Stage'], 'Adept');
  assert.equal(t['Art — Eyes'], 'Glowing jade');
  assert.equal(t['Art — Weapon'], 'Sheathed katana');
  assert.equal(meta.artwork.full, 'https://x.test/api/dojo-pass/art/samurai.jpg');
  assert.equal(meta.artwork.source, 'Owner-supplied artwork');
  assert.equal(meta.artwork.artist, 'Tanaz');
  assert.equal(t['Artist'], 'Tanaz');
  assert.doesNotMatch(JSON.stringify(meta), /raw\.githubusercontent|githack/);
  const other = await getPassAttributes('base', '0x1111111111111111111111111111111111111111', stubReader({ honor: 40 }), NOW);
  const m2: any = buildMetadata(other, 'https://x.test');
  assert.equal(m2.artwork.name, 'Dojo Toad');
  assert.equal(m2.artwork.full, null);
  assert.equal(m2.artwork.artist, null);
  assert.ok(!m2.attributes.some((x: { trait_type: string }) => x.trait_type === 'Artist'));

  const { app } = await import('../src/app.js');
  const server = app.listen(0);
  try {
    const port = (server.address() as { port: number }).port;
    const r = await fetch(`http://127.0.0.1:${port}/api/dojo-pass/art/samurai.jpg`);
    assert.equal(r.status, 200);
    assert.equal(r.headers.get('content-type'), 'image/jpeg');
    const bytes = Buffer.from(await r.arrayBuffer());
    assert.equal(bytes[0], 0xff); assert.equal(bytes[1], 0xd8); // JPEG magic
    assert.equal((await fetch(`http://127.0.0.1:${port}/api/dojo-pass/art/toad.jpg`)).status, 404);
    assert.equal((await fetch(`http://127.0.0.1:${port}/api/dojo-pass/art/../x`)).status, 404);
  } finally {
    server.close();
  }
});
