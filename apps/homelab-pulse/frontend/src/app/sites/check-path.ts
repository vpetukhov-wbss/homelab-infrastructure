import { Site, SiteCheckParts } from './sites-contracts';
import { GlyphName } from './site-glyph';

export interface PathStop {
  key: 'check' | 'edge' | 'tunnel' | 'host' | 'app';
  icon: GlyphName;
  title: string;
  note: string;
  /** Where the check got no further. */
  broken: boolean;
  /** Behind the broken stop: this check did not get here. */
  beyond: boolean;
}

/**
 * The way a check goes. It starts inside the home and takes the same edge as every visitor, but it
 * does not cross the Internet. A site on the edge's own machine needs no tunnel.
 */
export function pathStops(site: Site): PathStop[] {
  const onEdge = site.node === 'gateway';
  const stops: Omit<PathStop, 'broken' | 'beyond'>[] = [
    { key: 'check', icon: 'probe', title: 'Pulse’s check', note: 'from inside the home' },
    { key: 'edge', icon: 'shield', title: 'Edge proxy', note: 'the way in for every site' },
  ];
  if (!onEdge) {
    stops.push({ key: 'tunnel', icon: 'tunnel', title: 'Tunnel', note: 'WireGuard' });
  }
  stops.push(
    {
      key: 'host',
      icon: 'server',
      title: site.node ?? 'Host',
      note: onEdge ? 'the edge’s own machine' : 'one of the lab’s machines',
    },
    { key: 'app', icon: site.icon, title: site.name, note: 'the app' },
  );
  const broken = brokenStop(site, onEdge);
  const at = stops.findIndex((stop) => stop.key === broken);
  return stops.map((stop, index) => ({
    ...stop,
    broken: index === at,
    beyond: at >= 0 && index > at,
  }));
}

/** The stop a known cause points at. Without a cause none is marked: nobody has said where it broke. */
function brokenStop(site: Site, onEdge: boolean): PathStop['key'] | null {
  if (site.state !== 'down' || !site.cause) return null;
  return {
    edge: 'edge' as const,
    certificate: 'edge' as const,
    path: onEdge ? ('host' as const) : ('tunnel' as const),
    app: 'app' as const,
  }[site.cause];
}

export interface SplitPart {
  key: 'connect' | 'encrypt' | 'wait' | 'download';
  name: string;
  milliseconds: number;
  /** Where the most time went. */
  largest: boolean;
}

/** The measured parts of one check, in the order they happen. */
export function checkSplit(parts: SiteCheckParts | null | undefined): SplitPart[] {
  if (!parts) return [];
  const named = [
    { key: 'connect' as const, name: 'Connecting', milliseconds: parts.connect },
    { key: 'encrypt' as const, name: 'Encrypting', milliseconds: parts.encrypt },
    { key: 'wait' as const, name: 'Waiting for the answer', milliseconds: parts.wait },
    { key: 'download' as const, name: 'Download', milliseconds: parts.download },
  ];
  const most = Math.max(...named.map((part) => part.milliseconds));
  const largest = named.findIndex((part) => part.milliseconds === most);
  return named.map((part, index) => ({ ...part, largest: index === largest }));
}

/**
 * When the bead passes each stop, from 0 to 1. What is measured up to the edge is the connection
 * and the encryption; behind it only the whole wait is known, so those stops share it evenly.
 */
export function beadOffsets(stops: number, parts: SiteCheckParts | null): number[] {
  const legs = stops - 1;
  if (legs < 1) return [0];
  const toEdge = parts ? parts.connect + parts.encrypt : 0;
  const behind = parts ? parts.wait + parts.download : 0;
  const all = toEdge + behind;
  // Every leg stays long enough to be seen.
  const first = all > 0 && legs > 1 ? Math.min(0.6, Math.max(0.15, toEdge / all)) : 1 / legs;
  const offsets = [0];
  for (let leg = 1; leg <= legs; leg++) {
    offsets.push(legs === 1 ? 1 : first + ((1 - first) * (leg - 1)) / (legs - 1));
  }
  return offsets;
}

/** How long the bead takes: the check slowed down until the eye can follow it. */
export function beadDuration(milliseconds: number | null): number {
  return Math.min(7000, Math.max(3000, (milliseconds ?? 0) * 45));
}
