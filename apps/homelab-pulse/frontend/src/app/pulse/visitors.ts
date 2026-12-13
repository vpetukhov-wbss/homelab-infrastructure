import { RecentVisitor, Visitors } from './contracts';

/** Set in a browser the owner marked as theirs: its page loads hide its address instead of counting. */
export const OWNER_KEY = 'pulse.owner';

/** localStorage, or nothing where the browser blocks it (reading the property itself can throw). */
export function browserStorage(): Storage | undefined {
  try {
    return globalThis.localStorage ?? undefined;
  } catch {
    return undefined;
  }
}

/**
 * `?me` marks this browser as the owner's and `?me=off` clears the mark. It runs before the app
 * starts, so the router never sees the parameter; the rest of the address stays as it was.
 */
export function applyOwnerMark(
  location: Pick<Location, 'href'>,
  history: Pick<History, 'state' | 'replaceState'>,
  storage: Storage | undefined,
): void {
  const url = new URL(location.href);
  if (!url.searchParams.has('me')) return;
  try {
    if (url.searchParams.get('me') === 'off') storage?.removeItem(OWNER_KEY);
    else storage?.setItem(OWNER_KEY, '1');
  } catch {
    // Storage is blocked: the mark cannot be kept, and the visit counts as anyone's.
  }
  url.searchParams.delete('me');
  history.replaceState(history.state, '', url.pathname + url.search + url.hash);
}

export function isOwnerBrowser(storage: Storage | undefined): boolean {
  try {
    return storage?.getItem(OWNER_KEY) === '1';
  } catch {
    return false;
  }
}

function count(value: unknown): value is number {
  return Number.isSafeInteger(value) && (value as number) >= 0;
}

function time(value: unknown): value is string {
  return typeof value === 'string' && Number.isFinite(Date.parse(value));
}

function recentVisitor(value: unknown): value is RecentVisitor {
  const item = value as RecentVisitor | null;
  return (
    typeof item === 'object' &&
    item !== null &&
    typeof item.address === 'string' &&
    time(item.lastSeen) &&
    typeof item.client === 'string' &&
    typeof item.bot === 'boolean' &&
    count(item.visits)
  );
}

export function validVisitors(value: unknown): value is Visitors {
  const snapshot = value as Visitors | null;
  return (
    typeof snapshot === 'object' &&
    snapshot !== null &&
    snapshot.schemaVersion === 1 &&
    time(snapshot.generatedAt) &&
    count(snapshot.total) &&
    count(snapshot.lastDay) &&
    (snapshot.countingSince === null || time(snapshot.countingSince)) &&
    typeof snapshot.masked === 'boolean' &&
    Array.isArray(snapshot.recent) &&
    snapshot.recent.every(recentVisitor)
  );
}

/** How long ago, by the receiver's clock: a browser whose clock is wrong shows the same. */
export function ago(lastSeen: string, generatedAt: string): string {
  const seconds = (Date.parse(generatedAt) - Date.parse(lastSeen)) / 1000;
  if (!Number.isFinite(seconds)) return '—';
  if (seconds < 60) return 'just now';
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return `${Math.floor(hours / 24)} d ago`;
}

export function visitorCount(value: number): string {
  return value.toLocaleString('en-US');
}
