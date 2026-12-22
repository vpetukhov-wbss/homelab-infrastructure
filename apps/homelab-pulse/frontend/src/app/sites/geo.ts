import { LAND, POINTS } from './world-data';

/**
 * The map is drawn in degrees, one unit to a degree: from 180° W to 180° E, and from 75° N down to
 * 57° S, where the land of the grid ends. What lies further north or south is put on its edge.
 */
export const MAP_WIDTH = 360;
export const MAP_HEIGHT = 132;
const CELL = 3;
const EARTH_KM = 6371;

/** Where a country is drawn on the map; null for one without a place on it. */
export function countryPoint(code: string): { x: number; y: number } | null {
  const point = POINTS[code];
  if (!point) return null;
  const [latitude, longitude] = point;
  return {
    x: longitude + 180,
    y: Math.min(MAP_HEIGHT - 1, Math.max(1, 75 - latitude)),
  };
}

let land: string | undefined;

/** The land as one dot for every cell of 3 degrees: one path, for a pen with round ends. */
export function landPath(): string {
  if (land === undefined) {
    const dots: string[] = [];
    LAND.forEach((row, line) => {
      [...row].forEach((digit, place) => {
        const bits = parseInt(digit, 16);
        for (let bit = 0; bit < 4; bit++) {
          // The first bit of a digit is the cell furthest west.
          if (bits & (8 >> bit)) {
            const column = place * 4 + bit;
            dots.push(`M${column * CELL + CELL / 2} ${line * CELL + CELL / 2}h0`);
          }
        }
      });
    });
    land = dots.join('');
  }
  return land;
}

/** How far apart two countries are, in km along the earth, from point to point; null if one has none. */
export function distanceKm(from: string, to: string): number | null {
  const a = POINTS[from];
  const b = POINTS[to];
  if (!a || !b) return null;
  const radians = Math.PI / 180;
  const [north, east] = [(b[0] - a[0]) * radians, (b[1] - a[1]) * radians];
  const share =
    Math.sin(north / 2) ** 2 +
    Math.cos(a[0] * radians) * Math.cos(b[0] * radians) * Math.sin(east / 2) ** 2;
  return 2 * EARTH_KM * Math.asin(Math.min(1, Math.sqrt(share)));
}

/** What the registries call a region of their own, which no country's name covers. */
const REGIONS: Record<string, string> = { ZZ: 'Not known', AP: 'Asia and the Pacific' };
let names: Intl.DisplayNames | null | undefined;

/** A country's name in English, by its two letters: the code itself when there is no name for it. */
export function countryName(code: string): string {
  if (REGIONS[code]) return REGIONS[code];
  if (names === undefined) {
    try {
      names = new Intl.DisplayNames(['en'], { type: 'region', fallback: 'code' });
    } catch {
      names = null;
    }
  }
  try {
    return names?.of(code) ?? code;
  } catch {
    return code;
  }
}
