import type { Address } from 'viem';
import { HERO_JPEG_BASE64 } from './hero.js';
import { SAMURAI_FULL_JPEG_BASE64, SAMURAI_MEDALLION_JPEG_BASE64 } from './art-data.js';

/** One artwork the badge medallion can show. `evolves` = recoloured by the on-chain toad stage. */
export interface Artwork {
  id: 'toad' | 'samurai';
  name: string;
  edition: string;
  source: string;
  /** Credited artist, when the owner has named one. */
  artist?: string;
  evolves: boolean;
  medallionBase64: string;
  /** Full-size file served at /api/dojo-pass/art/<id>.jpg, if any. */
  fullBase64?: string;
  /** Descriptive traits for the metadata. Factual descriptions of the image, no invented provenance. */
  details: Record<string, string>;
}

export const ARTWORKS: Record<Artwork['id'], Artwork> = {
  toad: {
    id: 'toad',
    name: 'Dojo Toad',
    edition: 'Evolving · all holders',
    source: 'Owner-supplied artwork',
    evolves: true,
    medallionBase64: HERO_JPEG_BASE64,
    details: { Palette: 'Recoloured by evolution stage', Style: 'Chibi toad, bold outline' },
  },
  samurai: {
    id: 'samurai',
    name: 'Jade-Eyed Samurai',
    edition: 'Owner 1 of 1',
    source: 'Owner-supplied artwork',
    artist: 'Tanaz',
    evolves: false,
    medallionBase64: SAMURAI_MEDALLION_JPEG_BASE64,
    fullBase64: SAMURAI_FULL_JPEG_BASE64,
    details: {
      Scene: 'Night village, cherry blossoms, paper lanterns',
      Armour: 'Silver lamellar with jade inlay',
      Eyes: 'Glowing jade',
      Weapon: 'Sheathed katana',
      Palette: 'Jade, silver, storm blue',
      Style: 'Painted, cinematic',
    },
  },
};

/** Holder-specific artwork, set by the owner. Everyone else gets the evolving toad. */
const ARTWORK_BY_HOLDER: Record<string, Artwork['id']> = {
  '0xba397faae1d5fe10c0356f2e585bef34577ab111': 'samurai', // owner's pass (0xBA39…b111)
};

export function artFor(holder: Address | string): Artwork {
  return ARTWORKS[ARTWORK_BY_HOLDER[holder.toLowerCase()] ?? 'toad'];
}
