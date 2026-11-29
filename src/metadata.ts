import { NOT_RECORDED, VIRTUES, type PassAttributes } from './aggregator.js';
import { CHAINS } from './chains.js';
import { artFor } from './art.js';
import { toadStage } from './render.js';

type Attr =
  | { trait_type: string; value: string }
  | { trait_type: string; value: number; display_type: 'number'; max_value?: number };

const num = (trait_type: string, value: number, max_value?: number): Attr =>
  max_value === undefined ? { trait_type, value, display_type: 'number' } : { trait_type, value, display_type: 'number', max_value };

/** Numeric trait, or an honest string when the feed has no server-side source yet. */
const maybeNum = (trait_type: string, value: number | typeof NOT_RECORDED): Attr =>
  value === NOT_RECORDED ? { trait_type, value } : num(trait_type, value);

/** Pass `edition` when serving a DojoPassDNAEdition badge: names and links use its token ID. */
export function buildMetadata(a: PassAttributes, baseUrl: string, edition?: { tokenId: bigint }) {
  const pending: string[] = [];
  if (a.recordedTrades === NOT_RECORDED) pending.push('trades');
  if (a.disciplineVolumeUsd === NOT_RECORDED) pending.push('swap volume');
  if (a.checkInStreak === NOT_RECORDED) pending.push('check-ins');
  const unrecordedVirtues = VIRTUES.filter((v) => !a.virtues[v].recorded);
  if (unrecordedVirtues.length) pending.push(`virtues ${unrecordedVirtues.join(', ')}`);

  const art = artFor(a.holder);
  const stage = toadStage(a.recordedTrades);
  const attributes: Attr[] = [
    { trait_type: 'Rank', value: a.rank },
    num('Standing', a.standing, 100),
    num('Pass Age (days)', a.passAgeDays),
    num('Epochs Held', a.epochsHeld),
    num('Weight Carried (kg)', a.weightKg),
    num('Weight per Day (kg)', Math.round((a.weightKg / 365) * 1000) / 1000),
    { trait_type: 'Weight Class', value: a.weightClass },
    maybeNum('Recorded Trades', a.recordedTrades),
    maybeNum('Discipline Volume (USD)', a.disciplineVolumeUsd),
    maybeNum('Check-in Streak (days)', a.checkInStreak),
    maybeNum('Total Check-ins', a.totalCheckIns),
    { trait_type: 'Home Chain', value: CHAINS[a.homeChain].name },
    { trait_type: 'Practitioner', value: a.practitioner ? 'Yes' : 'No' },
    { trait_type: 'Artwork', value: art.name },
    { trait_type: 'Artwork Edition', value: art.edition },
    ...(art.artist ? [{ trait_type: 'Artist', value: art.artist } as Attr] : []),
    { trait_type: 'Evolution Stage', value: stage.name },
    ...Object.entries(art.details).map(([k, v]): Attr => ({ trait_type: `Art — ${k}`, value: v })),
    ...VIRTUES.map((v): Attr =>
      a.virtues[v].recorded ? num(`Virtue — ${v}`, a.virtues[v].level, 4) : { trait_type: `Virtue — ${v}`, value: NOT_RECORDED },
    ),
  ];

  const root = baseUrl.replace(/\/$/, '');
  const path = edition ? `${root}/api/dojo-pass/${a.chain}/edition/${edition.tokenId}` : `${root}/api/dojo-pass/${a.chain}/${a.holder}`;
  return {
    name: edition ? `Dojo Pass DNA #${edition.tokenId}` : `Dojo Pass · ${a.holder.slice(0, 6)}…${a.holder.slice(-4)}`,
    description:
      'A living record of practice. This pass evolves with its holder\'s trades, check-ins and virtues.' +
      (pending.length ? ` Not yet recorded on-chain: ${pending.join('; ')}.` : '') +
      ' The app view is live; marketplaces update when they re-fetch metadata.',
    image: `${path}/image.svg`,
    external_url: `${path}/metadata`,
    attributes,
    artwork: {
      name: art.name,
      edition: art.edition,
      source: art.source,
      artist: art.artist ?? null,
      evolves: art.evolves,
      evolutionStage: stage.name,
      onChainInteractions: stage.interactions,
      nextStageAt: stage.next,
      medallion: `${path}/image.svg`,
      full: art.fullBase64 ? `${root}/api/dojo-pass/art/${art.id}.jpg` : null,
    },
  };
}

/** Hub that hosts the collection art and the human-facing pass page. */
export const DOJO_HUB_URL = 'https://bushido-dojo.onrender.com';

/**
 * Collection-level metadata for DojoPassDNAEdition.contractURI (OpenSea convention).
 * Soulbound and fee-free, so there are no royalty fields.
 */
export function buildContractMetadata(chainName: string) {
  return {
    name: 'Dojo Pass DNA',
    description:
      `One living, soulbound badge per Dojo Pass holder on ${chainName}. It mirrors the Dojo Pass registry and evolves ` +
      'with its holder\'s trades, check-ins, virtues and the weight of time held. Badges cannot be transferred or sold.',
    image: `${DOJO_HUB_URL}/toad.jpg`,
    external_link: DOJO_HUB_URL,
  };
}
