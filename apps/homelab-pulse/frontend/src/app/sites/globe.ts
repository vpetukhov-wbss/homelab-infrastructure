import { LAND, POINTS } from './world-data';

/**
 * A point in space, in radii of the earth from its centre: x towards 0° E on the equator, y towards
 * 90° E, z towards the North Pole.
 */
export type Vector = readonly [number, number, number];

/** Which ways are towards the reader, to the right and up, for a globe turned to one place. */
export interface Turn {
  toward: Vector;
  right: Vector;
  up: Vector;
}

/** Where a point is seen: x to the right and y down, in radii from the globe's middle. */
export interface Seen {
  x: number;
  y: number;
  /** Towards the reader: below nothing it is on the far side. */
  z: number;
  /** Not hidden behind the globe. */
  shown: boolean;
}

const DEGREE = Math.PI / 180;
/** The map's land is in cells of 3 degrees, from 75° N and 180° W. */
const CELL = 3;
/**
 * The globe is turned so that the lab is this many degrees north and east of its middle. A way
 * goes up from the ground, and seen from straight above it would not show; off the middle it does.
 */
const LAB_NORTH = 16;
const LAB_EAST = 22;

export function vectorAt(latitude: number, longitude: number): Vector {
  const north = latitude * DEGREE;
  const east = longitude * DEGREE;
  return [Math.cos(north) * Math.cos(east), Math.cos(north) * Math.sin(east), Math.sin(north)];
}

/** Where a country is on the globe; null for one without a place on the map. */
export function countryVector(code: string): Vector | null {
  const point = POINTS[code];
  return point ? vectorAt(point[0], point[1]) : null;
}

export function turnTo(latitude: number, longitude: number): Turn {
  const north = latitude * DEGREE;
  const east = longitude * DEGREE;
  return {
    toward: vectorAt(latitude, longitude),
    right: [-Math.sin(east), Math.cos(east), 0],
    up: [-Math.sin(north) * Math.cos(east), -Math.sin(north) * Math.sin(east), Math.cos(north)],
  };
}

/**
 * How the globe is turned for a lab in `home`, with its middle `east` degrees further east than where
 * it rests; null for a country without a place on the map.
 */
export function globeTurn(home: string, east = 0): Turn | null {
  const point = POINTS[home];
  return point ? turnTo(point[0] - LAB_NORTH, point[1] - LAB_EAST + east) : null;
}

/**
 * Where the globe's middle is after a drag of `pixels` to the right, on a globe `radius` pixels across
 * its half: the ground under the pointer goes with it, and the middle goes west. In degrees east of
 * where the globe rests, from -180 to 180.
 */
export function dragged(east: number, pixels: number, radius: number): number {
  const turned = east - (pixels / radius) * (180 / Math.PI);
  return ((((turned + 180) % 360) + 360) % 360) - 180;
}

function dot(a: Vector, b: Vector): number {
  return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

/** A point as the reader sees it, looking at the globe from far away. */
export function see(turn: Turn, point: Vector): Seen {
  const x = dot(point, turn.right);
  const y = -dot(point, turn.up);
  const z = dot(point, turn.toward);
  // Behind the globe a point is hidden only inside its outline: high enough, it shows past the edge.
  return { x, y, z, shown: z >= 0 || x * x + y * y > 1 };
}

/** The angle between two places, seen from the earth's centre, in radians. */
export function angleBetween(a: Vector, b: Vector): number {
  return Math.acos(Math.min(1, Math.max(-1, dot(a, b))));
}

/** How high an arc rises in the middle, in radii: the longer the way, the higher. */
export function arcHeight(angle: number): number {
  return Math.min(0.42, 0.05 + 0.2 * angle);
}

/**
 * How long a request takes from its country to the lab, in ms: the longer the way, the longer, and
 * slow enough to be followed with the eye.
 */
export function flightMs(angle: number): number {
  return 1500 + (2500 * angle) / Math.PI;
}

/**
 * The arc from one place to another: along the shortest way over the earth, and raised over it as a
 * parabola, highest in the middle. Places on the same spot have none.
 */
export function arcPoints(from: Vector, to: Vector, steps = 48): Vector[] {
  const angle = angleBetween(from, to);
  const sine = Math.sin(angle);
  if (sine < 1e-6) return [];
  const height = arcHeight(angle);
  return Array.from({ length: steps + 1 }, (_, step) => {
    const share = step / steps;
    const a = Math.sin((1 - share) * angle) / sine;
    const b = Math.sin(share * angle) / sine;
    const lift = 1 + height * 4 * share * (1 - share);
    return [
      (a * from[0] + b * to[0]) * lift,
      (a * from[1] + b * to[1]) * lift,
      (a * from[2] + b * to[2]) * lift,
    ] as const;
  });
}

/** The point `at` steps along a way: between two of its points, where it is not on one. */
export function along(way: readonly Seen[], at: number): Seen {
  const index = Math.min(way.length - 1, Math.max(0, Math.floor(at)));
  const next = way[Math.min(way.length - 1, index + 1)];
  const share = Math.min(1, Math.max(0, at - index));
  const point = way[index];
  const x = point.x + (next.x - point.x) * share;
  const y = point.y + (next.y - point.y) * share;
  const z = point.z + (next.z - point.z) * share;
  return { x, y, z, shown: z >= 0 || x * x + y * y > 1 };
}

let land: Vector[] | undefined;

/**
 * The land: one place for each cell of the map, fewer towards the poles, where the cells are narrower,
 * so that the dots stay about as far apart there as at the equator.
 */
export function landVectors(): readonly Vector[] {
  if (land === undefined) {
    const places: Vector[] = [];
    LAND.forEach((row, line) => {
      const latitude = 75 - (line + 0.5) * CELL;
      const every = Math.max(1, Math.round(1 / Math.cos(latitude * DEGREE)));
      [...row].forEach((digit, place) => {
        const bits = parseInt(digit, 16);
        for (let bit = 0; bit < 4; bit++) {
          // The first bit of a digit is the cell furthest west.
          const column = place * 4 + bit;
          if (bits & (8 >> bit) && column % every === 0) {
            places.push(vectorAt(latitude, -180 + (column + 0.5) * CELL));
          }
        }
      });
    });
    land = places;
  }
  return land;
}

/** The lines of latitude and longitude every 30 degrees, each as places 3 degrees apart. */
export function gridLines(): Vector[][] {
  const lines: Vector[][] = [];
  for (let longitude = -180; longitude < 180; longitude += 30) {
    lines.push(Array.from({ length: 61 }, (_, step) => vectorAt(-90 + step * CELL, longitude)));
  }
  for (let latitude = -60; latitude <= 60; latitude += 30) {
    lines.push(Array.from({ length: 121 }, (_, step) => vectorAt(latitude, -180 + step * CELL)));
  }
  return lines;
}
