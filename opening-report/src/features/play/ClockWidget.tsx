import { useEffect, useState } from 'react';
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

export default function ClockWidget({ match, myColor }: ClockWidgetProps) {
  const [, force] = useState(0);
  const isCorrespondence = match.timeControl.kind === 'correspondence';
  const unlimited = !isCorrespondence && match.timeControl.baseSeconds === 0;
  const running = !unlimited && match.status === 'playing';
  const tickMs = isCorrespondence ? 1000 : 100;

  useEffect(() => {
    if (!running) return;
    const id = setInterval(() => force((n) => n + 1), tickMs);
    return () => clearInterval(id);
  }, [running, tickMs]);

  if (unlimited) {
    return (
      <div className="clock-widget">
        <div className="clock-row">White ∞</div>
        <div className="clock-row">Black ∞</div>
      </div>
    );
  }

  const now = Date.now();
  const elapsed = Math.max(0, now - match.clockUpdatedAt);
  const turn = match.status === 'playing' ? (match.ply % 2 === 0 ? 'w' : 'b') : null;
  const whiteMs = turn === 'w' ? match.clocks.whiteMs - elapsed : match.clocks.whiteMs;
  const blackMs = turn === 'b' ? match.clocks.blackMs - elapsed : match.clocks.blackMs;

  return (
    <div className={`clock-widget ${isCorrespondence ? 'correspondence' : ''}`}>
      <div className={`clock-row ${turn === 'w' ? 'active' : ''} ${myColor === 'w' ? 'mine' : ''}`}>
        <span className="clock-side">White</span>
        <span className={`clock-time ${whiteMs <= 0 ? 'flagged' : ''}`}>
          {formatClockMs(whiteMs, isCorrespondence)}
        </span>
      </div>
      <div className={`clock-row ${turn === 'b' ? 'active' : ''} ${myColor === 'b' ? 'mine' : ''}`}>
        <span className="clock-side">Black</span>
        <span className={`clock-time ${blackMs <= 0 ? 'flagged' : ''}`}>
          {formatClockMs(blackMs, isCorrespondence)}
        </span>
      </div>
    </div>
  );
}
