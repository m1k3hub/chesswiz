import { useEffect, useState, type ReactNode } from 'react';
import type { PlayMatch } from '@/types';

/**
 * ClockWidget — displays both players' clocks, interpolating the active
 * side's clock downward between server snapshots (server-authoritative: the
 * snapshot arrives via match.move / match.finish events and overrides local
 * drift). Supports both real-time (`m:ss` / `s.ts`) and correspondence
 * (`2d 14h` / `5h 12m`) time controls.
 */
export interface ClockWidgetProps {
  match: PlayMatch;
  myColor: 'w' | 'b';
  renderPlayer?: (mine: boolean) => ReactNode;
}

/** Formats multi-day / multi-hour correspondence remaining clock cleanly (`2d 14h`, `5h 12m`, `12m 30s`, `45s`). */
// eslint-disable-next-line react-refresh/only-export-components
export function formatCorrespondenceMs(ms: number): string {
  const clamped = Math.max(0, ms);
  if (clamped === 0) return '0s';
  const totalSec = Math.floor(clamped / 1000);
  const days = Math.floor(totalSec / 86_400);
  const hours = Math.floor((totalSec % 86_400) / 3600);
  const mins = Math.floor((totalSec % 3600) / 60);
  const secs = totalSec % 60;
  if (days > 0) {
    return `${days}d ${hours}h`;
  }
  if (hours > 0) {
    return `${hours}h ${mins}m`;
  }
  if (mins > 0) {
    return secs > 0 ? `${mins}m ${secs}s` : `${mins}m`;
  }
  return `${secs}s`;
}

/** Monotonically formats remaining clock milliseconds (`m:ss` >= 60s, `s.ts` < 60s, or correspondence units). */
// eslint-disable-next-line react-refresh/only-export-components
export function formatClockMs(ms: number, isCorrespondence = false): string {
  if (isCorrespondence) {
    return formatCorrespondenceMs(ms);
  }
  const clamped = Math.max(0, ms);
  if (clamped >= 60_000) {
    const totalSec = Math.ceil(clamped / 1000);
    const m = Math.floor(totalSec / 60);
    const s = totalSec % 60;
    return `${m}:${s.toString().padStart(2, '0')}`;
  }
  const tenthsTotal = Math.floor(clamped / 100);
  const s = Math.floor(tenthsTotal / 10);
  const tenths = tenthsTotal % 10;
  return `${s}.${tenths}s`;
}

export default function ClockWidget({ match, myColor, renderPlayer }: ClockWidgetProps) {
  const [, force] = useState(0);
  const isCorrespondence = match.timeControl.kind === 'correspondence';
  const unlimited = !isCorrespondence && match.timeControl.baseSeconds === 0;
  const running = !unlimited && match.status === 'playing';
  const blackStarts = match.startFen?.split(' ')[1] === 'b';
  const whiteToMove = (match.ply % 2 === 0) !== blackStarts;
  const turn = match.status === 'playing' ? (whiteToMove ? 'w' : 'b') : null;
  const elapsed = Math.max(0, Date.now() - match.clockUpdatedAt);
  const whiteMs = turn === 'w' ? match.clocks.whiteMs - elapsed : match.clocks.whiteMs;
  const blackMs = turn === 'b' ? match.clocks.blackMs - elapsed : match.clocks.blackMs;
  const remaining = turn === 'w' ? whiteMs : blackMs;

  // Schedule only the next visible digit change. Recalculate from the server
  // timestamp on wake, including after the tab has been in the background.
  useEffect(() => {
    if (!running || remaining <= 0 || !Number.isFinite(remaining)) return;
    const unit = isCorrespondence
      ? (remaining >= 86_400_000 ? 3_600_000 : remaining >= 3_600_000 ? 60_000 : 1000)
      : (remaining > 60_000 ? 1000 : 100);
    const floorDisplay = isCorrespondence || remaining <= 60_000;
    const delay = floorDisplay ? remaining % unit + 1 : remaining % unit || unit;
    const id = setTimeout(() => force(n => n + 1), delay);
    return () => clearTimeout(id);
  }, [running, remaining, isCorrespondence, turn, match.clockUpdatedAt]);

  function row(side: 'w' | 'b', ms: number) {
    const mine = side === myColor;
    const active = side === turn;
    return (
      <div className={`clock-row ${active ? 'active' : ''} ${mine ? 'mine' : ''}`}>
        <div className="clock-identity">
          {renderPlayer?.(mine)}
          <span className="clock-caption">
            <span className="clock-side">{side === 'w' ? 'White' : 'Black'}</span>
            {active && <span> to move</span>}
          </span>
        </div>
        <span className={`clock-time ${!unlimited && ms <= 0 ? 'flagged' : ''}`}>
          {unlimited ? '∞' : formatClockMs(ms, isCorrespondence)}
        </span>
      </div>
    );
  }

  return (
    <div className={`clock-widget ${isCorrespondence ? 'correspondence' : ''}`}>
      {row('w', whiteMs)}
      {row('b', blackMs)}
    </div>
  );
}
