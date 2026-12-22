import { describe, expect, it } from 'vitest';
import {
  Seen,
  Vector,
  along,
  arcHeight,
  arcPoints,
  countryVector,
  dragged,
  globeTurn,
  gridLines,
  landVectors,
  see,
  turnTo,
  vectorAt,
} from './globe';

const length = (point: Vector) => Math.hypot(...point);
const latitude = (point: Vector) => (Math.asin(point[2] / length(point)) * 180) / Math.PI;

describe('The globe', () => {
  it('shows the place it is turned to in its middle, with east to the right and north up', () => {
    const turn = turnTo(20, 10);
    const middle = see(turn, vectorAt(20, 10));
    expect(middle.x).toBeCloseTo(0);
    expect(middle.y).toBeCloseTo(0);
    expect(middle.z).toBeCloseTo(1);
    expect(see(turn, vectorAt(20, 40)).x).toBeGreaterThan(0.4);
    expect(see(turn, vectorAt(50, 10)).y).toBeLessThan(-0.4);
  });

  it('hides its far side, but not what rises past its edge', () => {
    const turn = turnTo(0, 0);
    expect(see(turn, vectorAt(0, 180)).shown).toBe(false);
    expect(see(turn, vectorAt(0, 100)).shown).toBe(false);
    expect(see(turn, vectorAt(0, 80)).shown).toBe(true);
    // High over a place just behind the edge, a point is seen past it.
    const high = vectorAt(0, 100).map((value) => value * 1.3) as unknown as Vector;
    expect(see(turn, high).shown).toBe(true);
  });

  it('is turned so that the lab is north and east of its middle, in sight', () => {
    const lab = see(globeTurn('BG')!, countryVector('BG')!);
    expect(lab.x).toBeGreaterThan(0.2);
    expect(lab.y).toBeLessThan(-0.2);
    expect(lab.z).toBeGreaterThan(0.6);
    expect(globeTurn('XX')).toBeNull();
    expect(countryVector('XX')).toBeNull();
  });

  it('raises the arc from a country to the lab as a parabola, the higher the longer the way', () => {
    const lab = countryVector('BG')!;
    const near = arcPoints(countryVector('DE')!, lab);
    const far = arcPoints(countryVector('US')!, lab);
    const peak = (way: Vector[]) => Math.max(...way.map(length));
    expect(near).toHaveLength(49);
    near[0].forEach((value, axis) => expect(value).toBeCloseTo(countryVector('DE')![axis]));
    near.at(-1)!.forEach((value, axis) => expect(value).toBeCloseTo(lab[axis]));
    expect(peak(near)).toBeGreaterThan(1.05);
    expect(peak(far)).toBeGreaterThan(peak(near) + 0.15);
    // Highest in the middle of the way, and as high on either side of it.
    expect(length(far[24])).toBeCloseTo(peak(far));
    expect(length(far[12])).toBeCloseTo(length(far[36]));
    expect(arcPoints(lab, lab)).toEqual([]);
    expect(arcHeight(Math.PI)).toBeLessThanOrEqual(0.42);
  });

  it('finds the points between those of a way', () => {
    const way: Seen[] = [
      { x: 0, y: 0, z: 1, shown: true },
      { x: 1, y: 0, z: 0, shown: true },
    ];
    expect(along(way, 0.5)).toEqual({ x: 0.5, y: 0, z: 0.5, shown: true });
    expect(along(way, 7)).toEqual({ x: 1, y: 0, z: 0, shown: true });
    expect(along(way, -1)).toEqual({ x: 0, y: 0, z: 1, shown: true });
  });

  it('keeps the dots of the land about as far apart near the poles as at the equator', () => {
    const land = landVectors();
    expect(land.length).toBeGreaterThan(1000);
    land.forEach((point) => expect(length(point)).toBeCloseTo(1));
    // The northernmost row of the map, at 73.5° N, where 3 degrees of longitude are less than 1 of arc.
    const row = land
      .filter((point) => Math.abs(latitude(point) - 73.5) < 0.1)
      .map((point) => Math.atan2(point[1], point[0]))
      .sort((a, b) => a - b);
    expect(row.length).toBeGreaterThan(5);
    const apart = row
      .slice(1)
      .map((east, index) => (east - row[index]) * Math.cos((73.5 * Math.PI) / 180));
    expect((Math.min(...apart) * 180) / Math.PI).toBeGreaterThan(2.5);
  });

  it('has a line of longitude every 30 degrees and of latitude from 60° S to 60° N', () => {
    const lines = gridLines();
    expect(lines).toHaveLength(12 + 5);
    expect(lines.flat().every((point) => Math.abs(length(point) - 1) < 1e-9)).toBe(true);
  });

  it('turns by hand to its far side, the ground under the pointer going with it', () => {
    // A drag to the right of a quarter of the globe's width turns its middle about 30° west.
    expect(dragged(0, 100, 200)).toBeCloseTo(-28.65, 1);
    expect(dragged(-28.65, -100, 200)).toBeCloseTo(0, 1);
    // Round and round it stays between 180° west and 180° east.
    expect(dragged(170, -100, 200)).toBeCloseTo(-161.35, 1);
    expect(dragged(-170, 100, 200)).toBeCloseTo(161.35, 1);
    // Turned so, a place to the east of the middle comes nearer to it, and one far away comes in front.
    const resting = globeTurn('BG')!;
    const turned = globeTurn('BG', 120)!;
    const tokyo = vectorAt(35.7, 139.7);
    expect(see(resting, tokyo).shown).toBe(false);
    expect(see(turned, tokyo).z).toBeGreaterThan(0.5);
    expect(see(turned, countryVector('BG')!).x).toBeLessThan(see(resting, countryVector('BG')!).x);
  });
});
