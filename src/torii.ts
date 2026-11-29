import { getAddress, hexToString, isHex, stringToHex, type Address, type Hex } from 'viem';
import { CHAINS, clientFor, type ChainKey } from './chains.js';
import { TORII_OWNER_JPEG_BASE64 } from './torii-art-data.js';

/** DOJO TORII v1 (claims and grants only): same address on Base, Monad and both testnets. */
export const TORII_V1_ADDRESS: Address = '0x777999777965F6cF2Eb89E616Fc698383A63D660';
/** DOJO TORII v2 (adds the self-serve sale): same address wherever it is deployed. */
export const TORII_V2_ADDRESS: Address = '0x777999d95b23b66d2f0fD5ffd0cA6c9e2aA312Fe';

/** V2 is live on every supported chain (Base, Monad and both testnets). v1 stays deployed but unused. */
const TORII_V2_CHAINS: readonly ChainKey[] = ['base', 'monad', 'base-sepolia', 'monad-testnet'];

/** Sale price shown in collection metadata (matches the contract's starting price). */
const TORII_PRICE: Record<ChainKey, string> = { base: '0.0005 ETH', 'base-sepolia': '0.0005 ETH', monad: '10 MON', 'monad-testnet': '10 MON' };

/** Torii contract the server reads on a chain. TORII_ADDRESS_<CHAIN> (e.g. TORII_ADDRESS_MONAD) overrides. */
export function toriiAddressFor(chain: ChainKey, env: NodeJS.ProcessEnv = process.env): Address {
  const o = env[`TORII_ADDRESS_${chain.toUpperCase().replace('-', '_')}`]?.trim();
  if (o && /^0x[0-9a-fA-F]{40}$/.test(o)) return getAddress(o);
  return TORII_V2_CHAINS.includes(chain) ? TORII_V2_ADDRESS : TORII_V1_ADDRESS;
}
export const TORII_GRID = 77;
export const TORII_MAX = TORII_GRID * TORII_GRID;

/** Lore trait keys the metadata reads (ERC-7496 keys are bytes32: these are short ASCII names). */
export const TORII_TRAIT_KEYS = ['biome', 'element', 'chapter', 'shrine', 'season'] as const;
export type ToriiTraitKey = (typeof TORII_TRAIT_KEYS)[number];
const LABELS: Record<ToriiTraitKey, string> = { biome: 'Biome', element: 'Element', chapter: 'Lore Chapter', shrine: 'Shrine', season: 'Season' };

export const toriiAbi = [
  { type: 'function', name: 'ownerOf', stateMutability: 'view', inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'address' }] },
  { type: 'function', name: 'loreOf', stateMutability: 'view', inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'string' }] },
  { type: 'function', name: 'isCanonical', stateMutability: 'view', inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'bool' }] },
  { type: 'function', name: 'accountOf', stateMutability: 'view', inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'address' }] },
  {
    type: 'function', name: 'getTraitValues', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }, { name: 'traitKeys', type: 'bytes32[]' }], outputs: [{ type: 'bytes32[]' }],
  },
] as const;

/** Everything the metadata and image need for one Torii. */
export interface ToriiState {
  chain: ChainKey;
  tokenId: number;
  x: number;
  y: number;
  holder: Address;
  wallet: Address;
  lore: string;
  canonical: boolean;
  traits: Partial<Record<ToriiTraitKey, string>>;
}

export class NoSuchToriiError extends Error {
  constructor(id: string) {
    super(`No Torii #${id} (not minted, or outside the 77 × 77 grid)`);
  }
}

/** Torii tokenId → grid position (same formula as DojoTorii.toriiOf). */
export function toriiPosition(tokenId: number): { x: number; y: number } {
  if (!Number.isInteger(tokenId) || tokenId < 1 || tokenId > TORII_MAX) throw new NoSuchToriiError(String(tokenId));
  const i = tokenId - 1;
  return { x: i % TORII_GRID, y: Math.floor(i / TORII_GRID) };
}

export function toriiIdFromParam(p: string): number | null {
  if (!/^\d{1,4}$/.test(p)) return null;
  const n = Number(p);
  return n >= 1 && n <= TORII_MAX ? n : null;
}

/** bytes32 trait value → readable text (ASCII names), else the hex. Zero means unset. */
export function decodeTrait(v: Hex): string | null {
  if (!isHex(v) || /^0x0*$/.test(v)) return null;
  const s = hexToString(v, { size: 32 }).replace(/\0+$/, '');
  return /^[\x20-\x7e]+$/.test(s) ? s : v;
}

export const traitKeyHex = (k: ToriiTraitKey): Hex => stringToHex(k, { size: 32 });

/** Chain reads, injected so tests run without a network. */
export interface ToriiReader {
  read(chain: ChainKey, tokenId: number): Promise<Omit<ToriiState, 'chain' | 'tokenId' | 'x' | 'y'> | null>;
}

export const rpcToriiReader: ToriiReader = {
  async read(chain, tokenId) {
    const c = clientFor(chain);
    const address = toriiAddressFor(chain);
    const id = BigInt(tokenId);
    let holder: Address;
    try {
      holder = await c.readContract({ address, abi: toriiAbi, functionName: 'ownerOf', args: [id] });
    } catch (e) {
      // ERC721 "invalid token ID" revert = not minted. Anything else is an RPC failure.
      if (/revert|invalid token/i.test(String((e as Error).message))) return null;
      throw e;
    }
    const [lore, canonical, wallet, values] = await Promise.all([
      c.readContract({ address, abi: toriiAbi, functionName: 'loreOf', args: [id] }),
      c.readContract({ address, abi: toriiAbi, functionName: 'isCanonical', args: [id] }),
      c.readContract({ address, abi: toriiAbi, functionName: 'accountOf', args: [id] }),
      c.readContract({ address, abi: toriiAbi, functionName: 'getTraitValues', args: [id, TORII_TRAIT_KEYS.map(traitKeyHex)] }),
    ]);
    const traits: ToriiState['traits'] = {};
    TORII_TRAIT_KEYS.forEach((k, i) => {
      const v = decodeTrait(values[i]);
      if (v) traits[k] = v;
    });
    return { holder: getAddress(holder), wallet: getAddress(wallet), lore, canonical, traits };
  },
};

export async function getToriiState(chain: ChainKey, tokenId: number, reader: ToriiReader = rpcToriiReader): Promise<ToriiState> {
  const pos = toriiPosition(tokenId);
  const r = await reader.read(chain, tokenId);
  if (!r) throw new NoSuchToriiError(String(tokenId));
  return { chain, tokenId, ...pos, ...r };
}

// ------------------------------------------------------------------ art

export interface ToriiArtwork {
  id: string;
  name: string;
  edition: string;
  source: string;
  jpegBase64?: string;
  details: Record<string, string>;
}

const OWNER = '0xba397faae1d5fe10c0356f2e585bef34577ab111';

export const TORII_ARTWORKS: Record<'gate' | 'skyline', ToriiArtwork> = {
  gate: {
    id: 'gate',
    name: 'Torii Gate',
    edition: 'Generated · every Torii',
    source: 'Drawn by this service from the plot',
    details: { Style: 'Vermilion torii over the plot grid' },
  },
  skyline: {
    id: 'skyline',
    name: 'Skyline Rising',
    edition: 'Owner 1 of 1',
    source: 'Owner-supplied photograph',
    jpegBase64: TORII_OWNER_JPEG_BASE64,
    details: {
      Scene: 'Tower cranes over a rising glass tower at dusk',
      Palette: 'Steel blue, storm grey, sodium orange',
      Style: 'Photograph',
    },
  },
};

/** The owner's wallet holds the photograph on any Torii it owns; every other Torii gets the generated gate. */
export function toriiArtFor(holder: string): ToriiArtwork {
  return holder.toLowerCase() === OWNER ? TORII_ARTWORKS.skyline : TORII_ARTWORKS.gate;
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

/** Deterministic SVG: same state, same bytes. */
export function renderToriiSvg(t: ToriiState): string {
  const art = toriiArtFor(t.holder);
  const W = 800;
  const H = 800;
  const frame = t.canonical ? '#d4af37' : '#b3261e';
  const label = `TORII #${t.tokenId} · (${t.x}, ${t.y})`;
  let scene: string;
  if (art.jpegBase64) {
    scene =
      `<image href="data:image/jpeg;base64,${art.jpegBase64}" x="40" y="160" width="720" height="405" preserveAspectRatio="xMidYMid slice"/>` +
      `<rect x="40" y="160" width="720" height="405" fill="none" stroke="${frame}" stroke-width="6"/>`;
  } else {
    // Plot grid with this Torii's cell marked, and a vermilion gate.
    const cell = 720 / TORII_GRID;
    const cx = 40 + t.x * cell;
    const cy = 160 + (t.y * 405) / TORII_GRID;
    scene =
      `<rect x="40" y="160" width="720" height="405" fill="#1b2a1f"/>` +
      `<rect x="${cx.toFixed(2)}" y="${cy.toFixed(2)}" width="${cell.toFixed(2)}" height="${(405 / TORII_GRID).toFixed(2)}" fill="#f2c14e"/>` +
      `<g fill="#c0392b"><rect x="250" y="250" width="300" height="26" rx="6"/><rect x="230" y="232" width="340" height="18" rx="9"/>` +
      `<rect x="285" y="276" width="26" height="250"/><rect x="489" y="276" width="26" height="250"/><rect x="270" y="310" width="260" height="16"/></g>`;
  }
  const lines = [
    t.lore ? esc(t.lore.length > 90 ? `${t.lore.slice(0, 87)}…` : t.lore) : 'Lore not yet written',
    Object.entries(t.traits).map(([k, v]) => `${LABELS[k as ToriiTraitKey]}: ${esc(v!)}`).join(' · ') || ' ',
  ];
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">` +
    `<rect width="${W}" height="${H}" fill="#0e0e12"/>` +
    `<rect x="16" y="16" width="${W - 32}" height="${H - 32}" fill="none" stroke="${frame}" stroke-width="8"/>` +
    `<text x="400" y="92" text-anchor="middle" font-family="Georgia, serif" font-size="44" fill="#f5f0e6" letter-spacing="6">DOJO TORII</text>` +
    `<text x="400" y="136" text-anchor="middle" font-family="Georgia, serif" font-size="24" fill="${frame}">${label}</text>` +
    scene +
    `<text x="400" y="625" text-anchor="middle" font-family="Georgia, serif" font-size="22" fill="#f5f0e6">${lines[0]}</text>` +
    `<text x="400" y="662" text-anchor="middle" font-family="Georgia, serif" font-size="18" fill="#a9a39a">${lines[1]}</text>` +
    `<text x="400" y="740" text-anchor="middle" font-family="Georgia, serif" font-size="18" fill="#7d776e">${t.canonical ? 'CANONICAL LORE · SEALED' : esc(art.name)} · ${esc(CHAINS[t.chain].name)}</text>` +
    `</svg>`
  );
}

// ------------------------------------------------------------------ metadata

type Attr = { trait_type: string; value: string | number; display_type?: string };

export function buildToriiMetadata(t: ToriiState, baseUrl: string) {
  const root = `${baseUrl.replace(/\/$/, '')}/api/dojo-pass/${t.chain}/torii/${t.tokenId}`;
  const art = toriiArtFor(t.holder);
  const attributes: Attr[] = [
    { trait_type: 'X', value: t.x, display_type: 'number' },
    { trait_type: 'Y', value: t.y, display_type: 'number' },
    { trait_type: 'Chain', value: CHAINS[t.chain].name },
    { trait_type: 'Lore', value: t.canonical ? 'Canonical (sealed)' : t.lore ? 'Written' : 'Not yet written' },
    ...TORII_TRAIT_KEYS.filter((k) => t.traits[k]).map((k): Attr => ({ trait_type: LABELS[k], value: t.traits[k]! })),
    { trait_type: 'Artwork', value: art.name },
    { trait_type: 'Artwork Edition', value: art.edition },
    ...Object.entries(art.details).map(([k, v]): Attr => ({ trait_type: `Art — ${k}`, value: v })),
  ];
  return {
    name: `Dojo Torii #${t.tokenId} (${t.x}, ${t.y})`,
    description:
      `A plot of Dojo land at (${t.x}, ${t.y}) on the 77 × 77 grid. It has its own wallet (ERC-6551) at ${t.wallet}, ` +
      `controlled by whoever holds this Torii.` +
      (t.lore ? ` Lore: ${t.lore}` : ' Its lore is not yet written.') +
      (t.canonical ? ' This lore is canonical: sealed on-chain and final.' : ''),
    image: `${root}/image.svg`,
    external_url: `${root}/metadata`,
    attributes,
    torii: {
      contract: toriiAddressFor(t.chain),
      chain: t.chain,
      x: t.x,
      y: t.y,
      holder: t.holder,
      wallet: t.wallet,
      lore: t.lore || null,
      canonical: t.canonical,
      traits: t.traits,
      artwork: { name: art.name, edition: art.edition, source: art.source, full: art.jpegBase64 ? `${baseUrl.replace(/\/$/, '')}/api/dojo-pass/art/torii-${art.id}.jpg` : null },
    },
  };
}

export function buildToriiContractMetadata(chain: ChainKey, baseUrl: string) {
  return {
    name: 'Dojo Torii',
    description:
      `Land deeds of the Dojo on ${CHAINS[chain].name}: one Torii per plot on a 77 × 77 grid. Dojo Pass holders claim one free` +
      (toriiAddressFor(chain) === TORII_V2_ADDRESS ? `; anyone can mint an open plot for ${TORII_PRICE[chain]}.` : '.') +
      ' Every Torii has its own wallet (ERC-6551) and on-chain lore (ERC-7496) that can be sealed as canonical.',
    image: `${baseUrl.replace(/\/$/, '')}/api/dojo-pass/art/torii-skyline.jpg`,
    external_link: 'https://bushido-dojo.onrender.com',
  };
}

/** ERC-7496 trait metadata (getTraitMetadataURI). */
export function buildToriiTraitMetadata() {
  return {
    traits: Object.fromEntries(
      TORII_TRAIT_KEYS.map((k) => [k, { displayName: LABELS[k], dataType: { type: 'string', minLength: 1, maxLength: 32 }, validateOnSale: 'none' }]),
    ),
  };
}
