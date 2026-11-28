import { createClient } from 'redis';

/**
 * Read-through cache for badge reads (RPC results). Fail-open: if the store is missing, slow or
 * down, the loader runs and its result is returned as if there were no cache. Never caches errors.
 */
export interface CacheStore {
  get(key: string): Promise<string | null>;
  set(key: string, value: string, ttlSeconds: number): Promise<void>;
  readonly status: () => 'redis' | 'off' | 'error';
}

/** Per-operation budget for Redis, so a stalled cache never delays a badge by more than this. */
const OP_TIMEOUT_MS = 250;
const PREFIX = 'dojo:v1:';

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  return new Promise((resolve, reject) => {
    const t = setTimeout(() => reject(new Error('cache timeout')), ms);
    p.then((v) => { clearTimeout(t); resolve(v); }, (e) => { clearTimeout(t); reject(e); });
  });
}

/** Redis-backed store. Connects lazily, reconnects in the background, and reports its state. */
export function redisStore(url: string): CacheStore {
  let healthy = false;
  const client = createClient({
    url,
    socket: { connectTimeout: 2000, reconnectStrategy: (retries) => Math.min(retries * 500, 10_000) },
  });
  client.on('ready', () => { healthy = true; });
  client.on('end', () => { healthy = false; });
  client.on('error', () => { healthy = false; }); // logged once below; never throws into a request
  client.connect().catch((e) => console.error('cache: redis connect failed, serving uncached:', (e as Error).message));
  return {
    async get(key) {
      if (!healthy) return null;
      return withTimeout(client.get(PREFIX + key), OP_TIMEOUT_MS);
    },
    async set(key, value, ttlSeconds) {
      if (!healthy) return;
      await withTimeout(client.set(PREFIX + key, value, { EX: ttlSeconds }), OP_TIMEOUT_MS);
    },
    status: () => (healthy ? 'redis' : 'error'),
  };
}

export const noStore: CacheStore = {
  async get() { return null; },
  async set() {},
  status: () => 'off',
};

/** REDIS_URL set -> Redis (Render Key Value, internal URL); unset -> no cache. */
export function storeFromEnv(env: NodeJS.ProcessEnv = process.env): CacheStore {
  const url = env.REDIS_URL?.trim();
  return url ? redisStore(url) : noStore;
}

/** Badge reads stay fresh for 5 minutes, matching the routes' Cache-Control: public, max-age=300. */
export const BADGE_TTL_SECONDS = 300;

/** Return the cached value for `key`, or run `load`, cache its result and return it. */
export async function readThrough<T>(store: CacheStore, key: string, ttlSeconds: number, load: () => Promise<T>): Promise<T> {
  try {
    const hit = await store.get(key);
    if (hit !== null) return JSON.parse(hit) as T;
  } catch {
    /* cache unavailable: fall through to the loader */
  }
  const value = await load();
  try {
    await store.set(key, JSON.stringify(value), ttlSeconds);
  } catch {
    /* best effort */
  }
  return value;
}
