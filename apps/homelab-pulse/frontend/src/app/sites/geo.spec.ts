import { describe, expect, it } from 'vitest';
import { MAP_HEIGHT, countryName, countryPoint, distanceKm, landPath } from './geo';
import { LAND, POINTS } from './world-data';

describe('The map', () => {
  it('has a cell of land wherever a grid of 3 degrees finds one', () => {
    expect(LAND).toHaveLength(44);
    expect(LAND.every((row) => /^[0-9a-f]{30}$/.test(row))).toBe(true);
    const dots = landPath().match(/M/g) ?? [];
    expect(dots).toHaveLength(1796);
    // Bulgaria is land, and the middle of the Pacific is not.
    expect(landPath()).toContain('M205.5 31.5h0');
    expect(landPath()).not.toContain('M37.5 76.5h0');
  });

  it('puts each country where its name goes, and what lies past the edge on it', () => {
    expect(countryPoint('BG')).toEqual({ x: 205.2, y: 32.5 });
    expect(countryPoint('AQ')?.y).toBe(MAP_HEIGHT - 1);
    expect(countryPoint('ZZ')).toBeNull();
    expect(Object.keys(POINTS)).toHaveLength(250);
  });

  it('measures along the earth from country to country', () => {
    expect(distanceKm('BG', 'BG')).toBe(0);
    expect(distanceKm('BG', 'DE')).toBeCloseTo(1507.4, 0);
    expect(distanceKm('BG', 'US')).toBeCloseTo(9225.9, 0);
    expect(distanceKm('BG', 'NZ')).toBeCloseTo(17302.4, 0);
    expect(distanceKm('BG', 'ZZ')).toBeNull();
  });

  it('names a country in English, and says so where nobody knows it', () => {
    expect(countryName('BG')).toBe('Bulgaria');
    expect(countryName('US')).toBe('United States');
    expect(countryName('ZZ')).toBe('Not known');
    expect(countryName('AP')).toBe('Asia and the Pacific');
  });
});
