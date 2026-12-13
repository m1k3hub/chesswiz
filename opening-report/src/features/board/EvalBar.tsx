/*
 * EvalBar — Lichess-style vertical live evaluation gauge displaying White vs
 * Black advantage using a calibrated win-probability sigmoid, forced-mate
 * saturation, smooth height transitions, board-flip alignment, and winning-edge
 * numeric score display.
 */

import './board.css';

export interface EvalBarProps {
  evalCp?: number | null;
  mate?: number | null;
  flipped?: boolean;
  compact?: boolean;
  className?: string;
}

/**
 * Convert centipawn evaluation (White's perspective) into White's visual
 * bar percentage using Lichess's calibrated win-chance sigmoid, clamped to
 * 4%..96% so both sides remain subtly visible in non-mate positions.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function winPercent(cp: number): number {
  if (!Number.isFinite(cp)) return 50;
  const raw = 50 + 50 * (2 / (1 + Math.exp(-0.00368208 * cp)) - 1);
  return Math.max(4, Math.min(96, raw));
}

/** Format numeric evaluation label (`+1.4`, `-0.8`, `M3`, `-M2`, `0.0`). */
// eslint-disable-next-line react-refresh/only-export-components
export function formatEvalLabel(evalCp?: number | null, mate?: number | null): string {
  if (mate != null && Number.isFinite(mate) && mate !== 0) {
    const plies = Math.abs(Math.trunc(mate));
    return mate > 0 ? `M${plies}` : `-M${plies}`;
  }
  if (evalCp != null && Number.isFinite(evalCp)) {
    const pawns = evalCp / 100;
    if (Math.abs(pawns) < 0.05) return '0.0';
    return pawns > 0 ? `+${pawns.toFixed(1)}` : pawns.toFixed(1);
  }
  return '0.0';
}

export function EvalBar({
  evalCp = null,
  mate = null,
  flipped = false,
  compact = false,
  className,
}: EvalBarProps) {
  const hasMate = mate != null && Number.isFinite(mate) && mate !== 0;
  const hasCp = evalCp != null && Number.isFinite(evalCp);

  let whitePct = 50;
  let whiteWinning = true;

  if (hasMate) {
    whiteWinning = (mate as number) > 0;
    whitePct = whiteWinning ? 100 : 0;
  } else if (hasCp) {
    whitePct = winPercent(evalCp as number);
    whiteWinning = (evalCp as number) >= 0;
  }

  const label = formatEvalLabel(evalCp, mate);
  // Winning side edge: White is bottom when !flipped and top when flipped;
  // Black is top when !flipped and bottom when flipped.
  const scoreEdge: 'top' | 'bottom' = whiteWinning
    ? (flipped ? 'top' : 'bottom')
    : (flipped ? 'bottom' : 'top');

  const classes = [
    'scidb-eval-bar',
    flipped ? 'flipped' : '',
    compact ? 'compact' : '',
    className ?? '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <div
      className={classes}
      role="meter"
      aria-label="Engine evaluation"
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(whitePct)}
      aria-valuetext={label}
      data-testid="eval-bar"
      data-flipped={flipped ? 'true' : 'false'}
      data-compact={compact ? 'true' : undefined}
      data-winning={whiteWinning ? 'white' : 'black'}
      title={`Evaluation: ${label}`}
    >
      <div
        className="scidb-eval-fill-white"
        data-white-pct={whitePct.toFixed(1)}
        style={{ height: `${whitePct.toFixed(2)}%` }}
      />
      <span className="scidb-eval-midline" aria-hidden="true" />
      <span
        className={`scidb-eval-score edge-${scoreEdge} ${whiteWinning ? 'on-white' : 'on-black'}`}
        data-edge={scoreEdge}
        data-testid="eval-bar-score"
      >
        {label}
      </span>
    </div>
  );
}

export default EvalBar;
