import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { Address } from 'viem';
import {
  NoSuchToriiError, TORII_ARTWORKS, buildToriiMetadata, buildToriiTraitMetadata, decodeTrait, getToriiState, renderToriiSvg,
  toriiArtFor, toriiIdFromParam, toriiPosition, traitKeyHex, type ToriiReader,
} from '../src/torii.js';

const OWNER = '0xBA397fAae1D5Fe10C0356f2e585bef34577ab111' as Address;
const OTHER = '0x00EA354571962aFdd7e82aF6aC07797206838BEf' as Address;
const WALLET = '0x869fc8111Bb4cD46844d8b6F39fC464C66e09Ec0' as Address;

function stub(holder: Address | null, over: Partial<{ lore: string; canonical: boolean; traits: Record<string, string> }> = {}): ToriiReader {
  return {
    async read() {
      if (!holder) return null;
      return { holder, wallet: WALLET, lore: over.lore ?? '', canonical: over.canonical ?? false, traits: over.traits ?? {} };
    },
  };
}

test('torii grid: tokenId <-> (x, y) matches the contract (y * 77 + x + 1); bad ids rejected', () => {
  assert.deepEqual(toriiPosition(1), { x: 0, y: 0 });
  assert.deepEqual(toriiPosition(77), { x: 76, y: 0 });
  assert.deepEqual(toriiPosition(78), { x: 0, y: 1 });
  assert.deepEqual(toriiPosition(5929), { x: 76, y: 76 });
  assert.throws(() => toriiPosition(0), NoSuchToriiError);
  assert.throws(() => toriiPosition(5930), NoSuchToriiError);
  assert.equal(toriiIdFromParam('42'), 42);
  for (const bad of ['0', '5930', 'abc', '-1', '1.5', '99999']) assert.equal(toriiIdFromParam(bad), null);
});

test('torii traits: bytes32 ASCII keys round-trip; zero is unset; binary stays hex', () => {
  assert.equal(decodeTrait(traitKeyHex('biome')), 'biome');
  assert.equal(decodeTrait(`0x${'0'.repeat(64)}`), null);
  const bin = `0x${'ff'.repeat(32)}` as const;
  assert.equal(decodeTrait(bin), bin);
  assert.deepEqual(Object.keys(buildToriiTraitMetadata().traits), ['biome', 'element', 'chapter', 'shrine', 'season']);
});

test('torii art: the owner wallet gets the Skyline Rising photograph; everyone else the generated gate', async () => {
  assert.equal(toriiArtFor(OWNER).id, 'skyline');
  assert.equal(toriiArtFor(OWNER.toLowerCase()).id, 'skyline');
  assert.equal(toriiArtFor(OTHER).id, 'gate');
  assert.ok(TORII_ARTWORKS.skyline.jpegBase64 && TORII_ARTWORKS.skyline.jpegBase64.length > 50_000, 'photo embedded');
  const mine = await getToriiState('base', 1, stub(OWNER));
  const svg = renderToriiSvg(mine);
  assert.match(svg, /data:image\/jpeg;base64,\/9j\//, 'photo embedded in the SVG');
  const theirs = renderToriiSvg(await getToriiState('base', 1, stub(OTHER)));
  assert.doesNotMatch(theirs, /data:image\/jpeg/, 'no photo for other holders');
});

test('torii metadata: name, position, wallet, lore, traits and artwork; SVG is deterministic and escaped', async () => {
  const t = await getToriiState('monad', 79, stub(OWNER, { lore: 'The gate <of> "cranes"', canonical: true, traits: { biome: 'City', element: 'Steel' } }));
  const m = buildToriiMetadata(t, 'https://x.test/');
  assert.equal(m.name, 'Dojo Torii #79 (1, 1)');
  assert.equal(m.image, 'https://x.test/api/dojo-pass/monad/torii/79/image.svg');
  const a = Object.fromEntries(m.attributes.map((x) => [x.trait_type, x.value]));
  assert.equal(a.X, 1);
  assert.equal(a.Biome, 'City');
  assert.equal(a.Element, 'Steel');
  assert.equal(a.Lore, 'Canonical (sealed)');
  assert.equal(a.Artwork, 'Skyline Rising');
  assert.equal(m.torii.wallet, WALLET);
  assert.equal(m.torii.artwork.full, 'https://x.test/api/dojo-pass/art/torii-skyline.jpg');
  assert.match(m.description, /canonical/);
  const s1 = renderToriiSvg(t);
  assert.equal(s1, renderToriiSvg(t), 'same state, same bytes');
  assert.match(s1, /&lt;of&gt; &quot;cranes&quot;/);
  assert.match(s1, /CANONICAL LORE/);
});

test('torii: an unminted Torii is NoSuchToriiError', async () => {
  await assert.rejects(getToriiState('base', 5, stub(null)), NoSuchToriiError);
});

test('torii routes: metadata, image, contract.json, traits.json, photo; 404 unminted, 400 bad id', async () => {
  const { setToriiReader } = await import('../src/routes.js');
  const { app } = await import('../src/app.js');
  setToriiReader({ async read(_c, id) { return id === 1 ? { holder: OWNER, wallet: WALLET, lore: '', canonical: false, traits: {} } : null; } });
  const server = app.listen(0);
  try {
    const u = `http://127.0.0.1:${(server.address() as { port: number }).port}`;
    const m = await (await fetch(`${u}/api/dojo-pass/base-sepolia/torii/1`)).json();
    assert.equal(m.name, 'Dojo Torii #1 (0, 0)');
    const img = await fetch(`${u}/api/dojo-pass/base-sepolia/torii/1/image.svg`);
    assert.equal(img.status, 200);
    assert.match(img.headers.get('content-type') ?? '', /svg/);
    assert.equal((await fetch(`${u}/api/dojo-pass/base-sepolia/torii/2`)).status, 404);
    assert.equal((await fetch(`${u}/api/dojo-pass/base-sepolia/torii/0`)).status, 400);
    const c = await (await fetch(`${u}/api/dojo-pass/base/torii/contract.json`)).json();
    assert.equal(c.name, 'Dojo Torii');
    const tr = await (await fetch(`${u}/api/dojo-pass/base/torii/traits.json`)).json();
    assert.ok(tr.traits.biome);
    const photo = await fetch(`${u}/api/dojo-pass/art/torii-skyline.jpg`);
    assert.equal(photo.status, 200);
    assert.equal(photo.headers.get('content-type'), 'image/jpeg');
    const bytes = Buffer.from(await photo.arrayBuffer());
    assert.equal(bytes[0], 0xff);
    assert.equal(bytes[1], 0xd8);
    assert.equal((await fetch(`${u}/api/dojo-pass/art/torii-gate.jpg`)).status, 404);
    assert.equal((await fetch(`${u}/api/dojo-pass/art/samurai.jpg`)).status, 200, 'badge art route unaffected');
  } finally {
    server.close();
  }
});

test('torii addresses: V2 on Base and the testnets, v1 on Monad until V2 is there; env override; sale price in contract.json', async () => {
  const { toriiAddressFor, TORII_V1_ADDRESS, TORII_V2_ADDRESS, buildToriiContractMetadata } = await import('../src/torii.js');
  assert.equal(toriiAddressFor('base', {}), TORII_V2_ADDRESS);
  assert.equal(toriiAddressFor('base-sepolia', {}), TORII_V2_ADDRESS);
  assert.equal(toriiAddressFor('monad-testnet', {}), TORII_V2_ADDRESS);
  assert.equal(toriiAddressFor('monad', {}), TORII_V1_ADDRESS);
  assert.equal(toriiAddressFor('monad', { TORII_ADDRESS_MONAD: TORII_V2_ADDRESS.toLowerCase() }), TORII_V2_ADDRESS);
  assert.equal(toriiAddressFor('monad', { TORII_ADDRESS_MONAD: 'nope' }), TORII_V1_ADDRESS);
  assert.match(buildToriiContractMetadata('base', 'https://x.test').description, /0\.0005 ETH/);
  assert.doesNotMatch(buildToriiContractMetadata('monad', 'https://x.test').description, /mint an open plot/);
});
