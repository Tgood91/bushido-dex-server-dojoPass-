import { createHash } from 'node:crypto';
import { Router, type Request, type Response } from 'express';
import { ContractFunctionRevertedError, getAddress, isAddress, type Address } from 'viem';
import { ChainNotConfiguredError, NoPassError, getPassAttributes, type PassAttributes } from './aggregator.js';
import { CHAINS, CHAIN_KEYS, clientFor, editionAbi, type ChainConfig, type ChainKey } from './chains.js';
import { buildContractMetadata, buildMetadata } from './metadata.js';
import { renderPassSvg } from './render.js';
import { ARTWORKS } from './art.js';
import { BADGE_TTL_SECONDS, readThrough, storeFromEnv } from './cache.js';
import {
  NoSuchToriiError, TORII_ARTWORKS, buildToriiContractMetadata, buildToriiMetadata, buildToriiTraitMetadata, getToriiState,
  renderToriiSvg, rpcToriiReader, toriiIdFromParam, type ToriiReader, type ToriiState,
} from './torii.js';

/** Torii chain reads; tests swap in a stub. */
let toriiReader: ToriiReader = rpcToriiReader;
export function setToriiReader(r: ToriiReader): void {
  toriiReader = r;
}

// Badge-read cache (Render Key Value via REDIS_URL). Fail-open: without it every read goes to chain.
const cache = storeFromEnv();

// Same attributes -> same SVG; keyed by attribute hash so a change regenerates.
const svgCache = new Map<string, string>();
const MAX_CACHE = 500;

function cachedSvg(a: PassAttributes): string {
  const key = createHash('sha256').update(JSON.stringify(a)).digest('hex');
  let svg = svgCache.get(key);
  if (!svg) {
    svg = renderPassSvg(a);
    if (svgCache.size >= MAX_CACHE) svgCache.delete(svgCache.keys().next().value!);
    svgCache.set(key, svg);
  }
  return svg;
}

function baseUrl(req: Request): string {
  return process.env.PUBLIC_BASE_URL?.replace(/\/$/, '') || `${req.protocol}://${req.get('host')}`;
}

/**
 * Accepts a holder address, or a DojoPassDNA tokenId (decimal), which is uint160(holder) by
 * construction. Returns null if neither.
 */
export function holderFromParam(p: string): `0x${string}` | null {
  if (isAddress(p)) return getAddress(p);
  if (!/^\d{1,49}$/.test(p)) return null;
  const id = BigInt(p);
  if (id === 0n || id >= 1n << 160n) return null;
  return getAddress(`0x${id.toString(16).padStart(40, '0')}`);
}

/** DojoPassDNAEdition token IDs are sequential decimals from 1. */
export function editionTokenIdFromParam(p: string): bigint | null {
  if (!/^\d{1,78}$/.test(p)) return null;
  const id = BigInt(p);
  return id === 0n || id >= 1n << 256n ? null : id;
}

/** Who holds an edition badge. null when the token does not exist (ownerOf reverts). */
export interface EditionReader {
  ownerOf(cfg: ChainConfig, tokenId: bigint): Promise<Address | null>;
}

export const rpcEditionReader: EditionReader = {
  async ownerOf(cfg, tokenId) {
    try {
      return await clientFor(cfg.key).readContract({ address: cfg.edition!, abi: editionAbi, functionName: 'ownerOf', args: [tokenId] });
    } catch (e) {
      // A revert means no such badge; anything else (RPC down) is a real error.
      if (e instanceof Error && 'walk' in e && (e as { walk: (f: (x: unknown) => boolean) => unknown }).walk((x) => x instanceof ContractFunctionRevertedError)) return null;
      throw e;
    }
  },
};

export class EditionNotConfiguredError extends Error {
  constructor(chain: ChainKey) {
    super(`No DojoPassDNAEdition configured for ${chain}`);
  }
}

export class NoSuchBadgeError extends Error {
  constructor(chain: ChainKey, tokenId: bigint) {
    super(`No Dojo Pass DNA badge #${tokenId} on ${chain}`);
  }
}

/** Resolve an edition token ID to its holder via ownerOf on that chain's edition. */
export async function resolveEditionHolder(
  chain: ChainKey,
  tokenId: bigint,
  reader: EditionReader = rpcEditionReader,
  chains: Record<ChainKey, ChainConfig> = CHAINS,
): Promise<Address> {
  const cfg = chains[chain];
  if (!cfg.edition) throw new EditionNotConfiguredError(chain);
  const holder = await reader.ownerOf(cfg, tokenId);
  if (!holder) throw new NoSuchBadgeError(chain, tokenId);
  return getAddress(holder);
}

function chainParam(req: Request, res: Response): ChainKey | null {
  const chain = String(req.params.chain);
  if (!CHAIN_KEYS.includes(chain as ChainKey)) {
    res.status(400).json({ error: `chain must be one of ${CHAIN_KEYS.join(', ')}` });
    return null;
  }
  return chain as ChainKey;
}

async function load(req: Request, res: Response): Promise<PassAttributes | null> {
  const chain = chainParam(req, res);
  if (!chain) return null;
  const holder = holderFromParam(String(req.params.id));
  if (!holder) {
    res.status(400).json({ error: 'invalid address or tokenId' });
    return null;
  }
  return attributesFor(chain, holder, res);
}

/** Edition route: tokenId -> ownerOf -> holder -> attributes. */
async function loadEdition(req: Request, res: Response): Promise<{ a: PassAttributes; tokenId: bigint } | null> {
  const chain = chainParam(req, res);
  if (!chain) return null;
  const tokenId = editionTokenIdFromParam(String(req.params.tokenId));
  if (tokenId === null) {
    res.status(400).json({ error: 'invalid edition tokenId' });
    return null;
  }
  let holder: Address;
  try {
    holder = await readThrough(cache, `owner:${chain}:${tokenId}`, BADGE_TTL_SECONDS, () => resolveEditionHolder(chain, tokenId));
  } catch (e) {
    if (e instanceof NoSuchBadgeError) res.status(404).json({ error: e.message });
    else if (e instanceof EditionNotConfiguredError) res.status(503).json({ error: e.message });
    else {
      console.error('dojo-pass edition error:', e);
      res.status(502).json({ error: 'Failed to read badge owner from chain' });
    }
    return null;
  }
  const a = await attributesFor(chain, holder, res);
  return a ? { a, tokenId } : null;
}

async function attributesFor(chain: ChainKey, holder: Address, res: Response): Promise<PassAttributes | null> {
  try {
    return await readThrough(cache, `attrs:${chain}:${holder.toLowerCase()}`, BADGE_TTL_SECONDS, () => getPassAttributes(chain, holder));
  } catch (e) {
    if (e instanceof NoPassError) res.status(404).json({ error: e.message });
    else if (e instanceof ChainNotConfiguredError) res.status(503).json({ error: e.message });
    else {
      console.error('dojo-pass error:', e);
      res.status(502).json({ error: 'Failed to read pass state from chain' });
    }
    return null;
  }
}

export const dojoPassRouter = Router();

// Full-size Torii artwork (owner photograph).
dojoPassRouter.get('/api/dojo-pass/art/torii-:art.jpg', (req, res) => {
  const art = TORII_ARTWORKS[String(req.params.art) as keyof typeof TORII_ARTWORKS];
  if (!art?.jpegBase64) {
    res.status(404).json({ error: 'no such artwork' });
    return;
  }
  res.set('Cache-Control', 'public, max-age=86400, immutable').type('image/jpeg').send(Buffer.from(art.jpegBase64, 'base64'));
});

// Full-size artwork, served from here (registered before the :chain routes).
dojoPassRouter.get('/api/dojo-pass/art/:file', (req, res) => {
  const m = /^([a-z]+)\.jpg$/.exec(String(req.params.file));
  const art = m ? ARTWORKS[m[1] as keyof typeof ARTWORKS] : undefined;
  if (!art || !art.fullBase64) {
    res.status(404).json({ error: 'no such artwork' });
    return;
  }
  res.set('Cache-Control', 'public, max-age=86400, immutable').type('image/jpeg').send(Buffer.from(art.fullBase64, 'base64'));
});

dojoPassRouter.get('/health', (_req, res) => {
  res.json({
    status: 'ok',
    cache: cache.status(),
    chains: Object.fromEntries(CHAIN_KEYS.map((k) => [k, { registry: CHAINS[k].dojoPass ?? null, honor: CHAINS[k].honor?.address ?? null }])),
  });
});

// DOJO TORII: baseURI = https://<host>/api/dojo-pass/<chain>/torii/ (set by the contract from the chain id).
// contract.json and traits.json are registered before :tokenId so they are never read as IDs.
dojoPassRouter.get('/api/dojo-pass/:chain/torii/contract.json', (req, res) => {
  const chain = chainParam(req, res);
  if (!chain) return;
  res.set('Cache-Control', 'public, max-age=3600').json(buildToriiContractMetadata(chain, baseUrl(req)));
});

dojoPassRouter.get('/api/dojo-pass/:chain/torii/traits.json', (req, res) => {
  if (!chainParam(req, res)) return;
  res.set('Cache-Control', 'public, max-age=3600').json(buildToriiTraitMetadata());
});

async function loadTorii(req: Request, res: Response): Promise<ToriiState | null> {
  const chain = chainParam(req, res);
  if (!chain) return null;
  const id = toriiIdFromParam(String(req.params.tokenId));
  if (id === null) {
    res.status(400).json({ error: 'Torii tokenId must be 1..5929' });
    return null;
  }
  try {
    return await readThrough(cache, `torii:${chain}:${id}`, BADGE_TTL_SECONDS, () => getToriiState(chain, id, toriiReader));
  } catch (e) {
    if (e instanceof NoSuchToriiError) res.status(404).json({ error: e.message });
    else {
      console.error('torii error:', e);
      res.status(502).json({ error: 'Failed to read Torii state from chain' });
    }
    return null;
  }
}

dojoPassRouter.get(['/api/dojo-pass/:chain/torii/:tokenId/metadata', '/api/dojo-pass/:chain/torii/:tokenId'], async (req, res) => {
  const t = await loadTorii(req, res);
  if (!t) return;
  res.set('Cache-Control', 'public, max-age=300').json(buildToriiMetadata(t, baseUrl(req)));
});

dojoPassRouter.get('/api/dojo-pass/:chain/torii/:tokenId/image.svg', async (req, res) => {
  const t = await loadTorii(req, res);
  if (!t) return;
  res.set('Cache-Control', 'public, max-age=300').type('image/svg+xml').send(renderToriiSvg(t));
});

// `/:chain/:id` is exactly what DojoPassDNA.tokenURI produces (baseURI + decimal tokenId).
dojoPassRouter.get(['/api/dojo-pass/:chain/:id/metadata', '/api/dojo-pass/:chain/:id'], async (req, res) => {
  const a = await load(req, res);
  if (!a) return;
  res.set('Cache-Control', 'public, max-age=300').json(buildMetadata(a, baseUrl(req)));
});

// DojoPassDNAEdition: baseURI = https://<host>/api/dojo-pass/<chain>/edition/ so tokenURI(id) lands here.
// Collection metadata for contractURI. Registered before the :tokenId routes so "contract.json" is never read as an ID.
dojoPassRouter.get('/api/dojo-pass/:chain/edition/contract.json', (req, res) => {
  const chain = chainParam(req, res);
  if (!chain) return;
  res.set('Cache-Control', 'public, max-age=3600').json(buildContractMetadata(CHAINS[chain].name));
});

dojoPassRouter.get(['/api/dojo-pass/:chain/edition/:tokenId/metadata', '/api/dojo-pass/:chain/edition/:tokenId'], async (req, res) => {
  const r = await loadEdition(req, res);
  if (!r) return;
  res.set('Cache-Control', 'public, max-age=300').json(buildMetadata(r.a, baseUrl(req), { tokenId: r.tokenId }));
});

dojoPassRouter.get('/api/dojo-pass/:chain/edition/:tokenId/image.svg', async (req, res) => {
  const r = await loadEdition(req, res);
  if (!r) return;
  res.set('Cache-Control', 'public, max-age=300').type('image/svg+xml').send(cachedSvg(r.a));
});

dojoPassRouter.get('/api/dojo-pass/:chain/:id/image.svg', async (req, res) => {
  const a = await load(req, res);
  if (!a) return;
  res.set('Cache-Control', 'public, max-age=300').type('image/svg+xml').send(cachedSvg(a));
});
