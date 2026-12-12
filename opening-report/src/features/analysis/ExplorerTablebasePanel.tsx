import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { getApiBaseUrl } from '@/config';
import { useWorkspaceStore } from '@/state/workspace';
import './analysis-explorer.css';

export type ExplorerSource = 'masters' | 'lichess';
export type ExplorerTab = 'explorer' | 'tablebase';

export interface AnalysisExplorerMove {
  uci: string;
  san: string;
  white: number;
  draws: number;
  black: number;
  averageRating?: number;
}

export interface AnalysisExplorerTopGame {
  id?: string;
  white: string;
  black: string;
  winner?: string | null;
  year?: number | null;
}

export interface AnalysisExplorerResponse {
  fen: string;
  source: string;
  eco: string;
  opening: string;
  pieceCount: number;
  tablebaseEligible: boolean;
  white: number;
  draws: number;
  black: number;
  moves: AnalysisExplorerMove[];
  topGames: AnalysisExplorerTopGame[];
}

export type TablebaseCategory =
  | 'win'
  | 'cursed-win'
  | 'draw'
  | 'blessed-loss'
  | 'loss'
  | 'unknown';

export interface TablebaseMove {
  uci: string;
  san: string;
  category: TablebaseCategory | string;
  dtz?: number | null;
  dtm?: number | null;
  zeroing?: boolean;
}

export interface TablebaseResponse {
  available: boolean;
  source?: 'syzygy_local' | 'lichess_tb' | string;
  fen: string;
  pieceCount: number;
  category?: TablebaseCategory | string;
  dtz?: number | null;
  dtm?: number | null;
  checkmate?: boolean;
  stalemate?: boolean;
  insufficientMaterial?: boolean;
  moves: TablebaseMove[];
  reason?: string;
}

export interface ExplorerTablebasePanelProps {
  fen?: string;
  movesSan?: string[];
  onPlayUci?: (uci: string) => void;
  debounceMs?: number;
  active?: boolean;
}

const DEFAULT_START_FEN = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

const CATEGORY_ORDER: readonly TablebaseCategory[] = [
  'win',
  'cursed-win',
  'draw',
  'blessed-loss',
  'loss',
  'unknown',
];

const CATEGORY_META: Record<
  TablebaseCategory,
  { label: string; groupLabel: string; tone: string }
> = {
  win: { label: 'Win', groupLabel: 'Winning moves', tone: 'win' },
  'cursed-win': { label: 'Cursed Win', groupLabel: 'Cursed wins (50-move draw)', tone: 'cursed-win' },
  draw: { label: 'Draw', groupLabel: 'Drawing moves', tone: 'draw' },
  'blessed-loss': { label: 'Blessed Loss', groupLabel: 'Blessed losses (50-move draw)', tone: 'blessed-loss' },
  loss: { label: 'Loss', groupLabel: 'Losing moves', tone: 'loss' },
  unknown: { label: 'Unknown', groupLabel: 'Other moves', tone: 'unknown' },
};

/**
 * Count the number of chess pieces in a FEN's board placement field.
 * Returns 0 if the FEN is empty or malformed.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function countFenPieces(fen: string | null | undefined): number {
  if (!fen || typeof fen !== 'string') return 0;
  const placement = fen.trim().split(/\s+/)[0];
  if (!placement) return 0;
  let count = 0;
  for (let i = 0; i < placement.length; i += 1) {
    const ch = placement[i];
    if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
      count += 1;
    }
  }
  return count;
}

function normalizeCategory(raw: string | undefined): TablebaseCategory {
  const norm = (raw || '').trim().toLowerCase();
  if (
    norm === 'win' ||
    norm === 'cursed-win' ||
    norm === 'draw' ||
    norm === 'blessed-loss' ||
    norm === 'loss'
  ) {
    return norm;
  }
  return 'unknown';
}

function formatCompactCount(n: number): string {
  if (!Number.isFinite(n) || n < 0) return '0';
  if (n >= 1_000_000) return `${(n / 1_000_000).toFixed(1).replace(/\.0$/, '')}M`;
  if (n >= 10_000) return `${Math.round(n / 1_000)}k`;
  if (n >= 1_000) return `${(n / 1_000).toFixed(1).replace(/\.0$/, '')}k`;
  return n.toLocaleString('en-US');
}

function formatSourceLabel(source: string | undefined): string {
  if (source === 'syzygy_local') return 'Local Syzygy';
  if (source === 'lichess_tb') return 'Lichess Syzygy';
  return 'Syzygy';
}

function formatWinnerResult(winner: string | null | undefined): string {
  if (winner === 'white' || winner === 'w' || winner === '1-0') return '1-0';
  if (winner === 'black' || winner === 'b' || winner === '0-1') return '0-1';
  return '½-½';
}

function winnerTone(winner: string | null | undefined): 'white' | 'black' | 'draw' {
  if (winner === 'white' || winner === 'w' || winner === '1-0') return 'white';
  if (winner === 'black' || winner === 'b' || winner === '0-1') return 'black';
  return 'draw';
}

function apiBase(): string {
  return getApiBaseUrl().replace(/\/+$/, '') || '/api';
}

function readWindowGameMovesSan(): string {
  if (typeof window === 'undefined') return '';
  const raw = (window as unknown as { __scidbGameMoves?: Array<{ san?: string }> }).__scidbGameMoves;
  if (!Array.isArray(raw) || raw.length === 0) return '';
  return raw
    .map((m) => (typeof m?.san === 'string' ? m.san.trim() : ''))
    .filter(Boolean)
    .join(',');
}

async function readErrorMessage(res: Response): Promise<string> {
  const fallback = `Request failed (${res.status})`;
  try {
    const ct = res.headers.get('content-type') || '';
    if (ct.includes('application/json')) {
      const payload = (await res.json()) as Record<string, unknown>;
      if (typeof payload.detail === 'string' && payload.detail.trim()) return payload.detail.trim();
      if (payload.detail && typeof payload.detail === 'object') {
        const d = payload.detail as Record<string, unknown>;
        if (typeof d.message === 'string' && d.message.trim()) return d.message.trim();
      }
      if (typeof payload.message === 'string' && payload.message.trim()) return payload.message.trim();
      if (typeof payload.error === 'string' && payload.error.trim()) return payload.error.trim();
    }
  } catch {
    // Ignore parse error; use fallback message.
  }
  return fallback;
}

/**
 * ExplorerTablebasePanel — Unified Lichess-style Opening Explorer + Syzygy
 * Endgame Tablebase inspector for the Analysis Workspace.
 *
 * - Opening Explorer tab queries `GET /api/analysis/explorer` (debounced 200ms
 *   with AbortController) with Masters / Lichess toggle, real `eco.bin` badge,
 *   proportional W/D/B move table, and notable games.
 * - Tablebase tab activates automatically whenever `pieceCount <= 7`, querying
 *   `GET /api/tablebase` (`AbortController` guarded) with Win/Draw/Loss verdict
 *   pills, DTZ/DTM badges, source badge, and clickable ranked moves.
 */
export function ExplorerTablebasePanel({
  fen,
  movesSan,
  onPlayUci,
  debounceMs = 200,
  active = true,
}: ExplorerTablebasePanelProps) {
  const storeFen = useWorkspaceStore((s) => s.currentFen);
  const effectiveFen = (fen ?? storeFen ?? DEFAULT_START_FEN).trim() || DEFAULT_START_FEN;

  const pieceCount = useMemo(() => countFenPieces(effectiveFen), [effectiveFen]);
  const tablebaseEligible = pieceCount >= 2 && pieceCount <= 7;

  const [activeTab, setActiveTab] = useState<ExplorerTab>(
    tablebaseEligible ? 'tablebase' : 'explorer',
  );
  const prevEligibleRef = useRef<boolean>(tablebaseEligible);

  const [source, setSource] = useState<ExplorerSource>('masters');
  const [explorerData, setExplorerData] = useState<AnalysisExplorerResponse | null>(null);
  const [explorerLoading, setExplorerLoading] = useState<boolean>(false);
  const [explorerError, setExplorerError] = useState<string | null>(null);
  const [explorerRetry, setExplorerRetry] = useState<number>(0);

  const [tbData, setTbData] = useState<TablebaseResponse | null>(null);
  const [tbLoading, setTbLoading] = useState<boolean>(false);
  const [tbError, setTbError] = useState<string | null>(null);
  const [tbRetry, setTbRetry] = useState<number>(0);

  const movesPropKey = useMemo(
    () => (movesSan !== undefined ? movesSan.filter(Boolean).join(',') : null),
    [movesSan],
  );

  // Auto-switch between Opening Explorer and Tablebase when crossing the 7-piece threshold.
  useEffect(() => {
    if (tablebaseEligible !== prevEligibleRef.current) {
      prevEligibleRef.current = tablebaseEligible;
      setActiveTab(tablebaseEligible ? 'tablebase' : 'explorer');
    }
  }, [tablebaseEligible]);

  // Debounced Opening Explorer fetch with AbortController.
  useEffect(() => {
    if (!active || activeTab !== 'explorer') return;

    const controller = new AbortController();
    setExplorerLoading(true);
    setExplorerError(null);

    const timer = window.setTimeout(() => {
      const params = new URLSearchParams({
        fen: effectiveFen,
        source,
      });
      const resolvedMoves =
        movesPropKey !== null ? movesPropKey : readWindowGameMovesSan();
      if (resolvedMoves) {
        params.set('moves', resolvedMoves);
      }

      fetch(`${apiBase()}/analysis/explorer?${params.toString()}`, {
        method: 'GET',
        credentials: 'include',
        headers: { Accept: 'application/json' },
        signal: controller.signal,
      })
        .then(async (res) => {
          if (!res.ok) {
            throw new Error(await readErrorMessage(res));
          }
          return (await res.json()) as AnalysisExplorerResponse;
        })
        .then((payload) => {
          if (controller.signal.aborted) return;
          setExplorerData(payload);
          setExplorerLoading(false);
        })
        .catch((err: unknown) => {
          if (controller.signal.aborted) return;
          if (err instanceof DOMException && err.name === 'AbortError') return;
          setExplorerError(
            err instanceof Error ? err.message : 'Unable to load opening explorer',
          );
          setExplorerLoading(false);
        });
    }, debounceMs);

    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [active, activeTab, effectiveFen, source, movesPropKey, explorerRetry, debounceMs]);

  // Syzygy Tablebase fetch guarded by pieceCount <= 7 and AbortController.
  useEffect(() => {
    if (!tablebaseEligible) {
      setTbData(null);
      setTbLoading(false);
      setTbError(null);
      return;
    }
    if (!active || activeTab !== 'tablebase') return;

    const controller = new AbortController();
    setTbLoading(true);
    setTbError(null);

    const params = new URLSearchParams({ fen: effectiveFen });
    fetch(`${apiBase()}/tablebase?${params.toString()}`, {
      method: 'GET',
      credentials: 'include',
      headers: { Accept: 'application/json' },
      signal: controller.signal,
    })
      .then(async (res) => {
        if (!res.ok) {
          throw new Error(await readErrorMessage(res));
        }
        return (await res.json()) as TablebaseResponse;
      })
      .then((payload) => {
        if (controller.signal.aborted) return;
        setTbData(payload);
        setTbLoading(false);
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted) return;
        if (err instanceof DOMException && err.name === 'AbortError') return;
        setTbError(err instanceof Error ? err.message : 'Unable to probe tablebase');
        setTbLoading(false);
      });

    return () => {
      controller.abort();
    };
  }, [active, activeTab, effectiveFen, tablebaseEligible, tbRetry]);

  const handlePlayUci = useCallback(
    (uci: string) => {
      const cleaned = uci.trim();
      if (!cleaned) return;
      if (onPlayUci) {
        onPlayUci(cleaned);
        return;
      }
      if (typeof window !== 'undefined') {
        const win = window as unknown as {
          __scidbApplyMove?: (moveUci: string) => boolean;
        };
        if (typeof win.__scidbApplyMove === 'function') {
          win.__scidbApplyMove(cleaned);
          return;
        }
        window.dispatchEvent(
          new CustomEvent('scidb:apply-move', { detail: { uci: cleaned } }),
        );
      }
    },
    [onPlayUci],
  );

  const explorerTotalGames = useMemo(() => {
    if (!explorerData) return 0;
    return (
      (explorerData.white || 0) +
      (explorerData.draws || 0) +
      (explorerData.black || 0)
    );
  }, [explorerData]);

  const groupedTablebaseMoves = useMemo(() => {
    if (!tbData?.available || !Array.isArray(tbData.moves)) return [];
    const buckets = new Map<TablebaseCategory, TablebaseMove[]>();
    for (const move of tbData.moves) {
      const cat = normalizeCategory(move.category);
      const list = buckets.get(cat);
      if (list) list.push(move);
      else buckets.set(cat, [move]);
    }
    return CATEGORY_ORDER.filter((cat) => (buckets.get(cat)?.length ?? 0) > 0).map(
      (cat) => ({
        category: cat,
        meta: CATEGORY_META[cat],
        moves: buckets.get(cat)!,
      }),
    );
  }, [tbData]);

  const tbVerdictCategory = normalizeCategory(tbData?.category);
  const tbVerdictMeta = CATEGORY_META[tbVerdictCategory];

  return (
    <section
      className="etb-panel"
      aria-label="Opening Explorer and Syzygy Tablebase"
      data-testid="explorer-tablebase-panel"
    >
      <div className="etb-header">
        <div
          className="etb-tablist"
          role="tablist"
          aria-label="Position lookup mode"
          onKeyDown={(e) => {
            if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
              e.preventDefault();
              setActiveTab((prev) => (prev === 'explorer' ? 'tablebase' : 'explorer'));
            }
          }}
        >
          <button
            type="button"
            id="etb-tab-explorer"
            role="tab"
            aria-selected={activeTab === 'explorer'}
            data-testid="etb-tab-explorer"
            className={`etb-tab ${activeTab === 'explorer' ? 'active' : ''}`}
            onClick={() => setActiveTab('explorer')}
          >
            <span>Opening Explorer</span>
          </button>
          <button
            type="button"
            id="etb-tab-tablebase"
            role="tab"
            aria-selected={activeTab === 'tablebase'}
            data-testid="etb-tab-tablebase"
            className={`etb-tab ${activeTab === 'tablebase' ? 'active' : ''}`}
            onClick={() => setActiveTab('tablebase')}
          >
            <span>Tablebase</span>
            {tablebaseEligible && (
              <span
                className="etb-tab-badge"
                data-testid="etb-tb-badge"
                title={`Syzygy active (${pieceCount} pieces)`}
              >
                {pieceCount}-men
              </span>
            )}
          </button>
        </div>

        {activeTab === 'explorer' && (
          <div className="etb-source-switch" role="group" aria-label="Opening database source">
            <button
              type="button"
              data-testid="etb-source-masters"
              aria-pressed={source === 'masters'}
              className={`etb-source-btn ${source === 'masters' ? 'active' : ''}`}
              onClick={() => setSource('masters')}
            >
              Masters
            </button>
            <button
              type="button"
              data-testid="etb-source-lichess"
              aria-pressed={source === 'lichess'}
              className={`etb-source-btn ${source === 'lichess' ? 'active' : ''}`}
              onClick={() => setSource('lichess')}
            >
              Lichess
            </button>
          </div>
        )}
      </div>

      {/* Opening Explorer Tab Panel */}
      <div
        role="tabpanel"
        aria-labelledby="etb-tab-explorer"
        hidden={activeTab !== 'explorer'}
        data-testid="etb-explorer-panel"
      >
        <div className="etb-body">
          {explorerData && (explorerData.eco || explorerData.opening) && (
            <div className="etb-eco-bar" data-testid="etb-eco-badge">
              {explorerData.eco && <span className="etb-eco-code">{explorerData.eco}</span>}
              <span className="etb-opening-name">
                {explorerData.opening || 'Opening position'}
              </span>
            </div>
          )}

          {explorerLoading && !explorerData ? (
            <div className="etb-status-box" role="status" data-testid="etb-explorer-loading">
              Loading {source === 'masters' ? 'Masters' : 'Lichess'} explorer…
            </div>
          ) : explorerError ? (
            <div className="etb-error-box" role="alert" data-testid="etb-explorer-error">
              <span>{explorerError}</span>
              <button
                type="button"
                className="etb-retry-btn"
                onClick={() => setExplorerRetry((n) => n + 1)}
              >
                Retry
              </button>
            </div>
          ) : explorerData ? (
            <>
              <div className="etb-summary-row">
                <span className="etb-summary-total">
                  {formatCompactCount(explorerTotalGames)}{' '}
                  {explorerTotalGames === 1 ? 'game' : 'games'}
                  {explorerLoading && <em className="etb-updating"> · updating…</em>}
                </span>
                {explorerTotalGames > 0 && (
                  <span className="etb-summary-wdl">
                    W {Math.round((explorerData.white / explorerTotalGames) * 100)}% · D{' '}
                    {Math.round((explorerData.draws / explorerTotalGames) * 100)}% · B{' '}
                    {Math.round((explorerData.black / explorerTotalGames) * 100)}%
                  </span>
                )}
              </div>

              {explorerData.moves.length === 0 ? (
                <div className="etb-empty-box" data-testid="etb-explorer-empty">
                  <p>
                    No {source === 'masters' ? 'Master' : 'Lichess'} games found in this
                    position.
                  </p>
                  {source === 'masters' && (
                    <button
                      type="button"
                      className="etb-inline-btn"
                      onClick={() => setSource('lichess')}
                    >
                      Try Lichess database
                    </button>
                  )}
                </div>
              ) : (
                <div className="etb-move-table" data-testid="etb-explorer-moves">
                  <div className="etb-move-table-head" aria-hidden="true">
                    <span>Move</span>
                    <span>Games</span>
                    <span>White / Draw / Black</span>
                  </div>
                  <div className="etb-move-list">
                    {explorerData.moves.map((move) => {
                      const rowTotal = move.white + move.draws + move.black;
                      const wPct = rowTotal > 0 ? (move.white / rowTotal) * 100 : 0;
                      const dPct = rowTotal > 0 ? (move.draws / rowTotal) * 100 : 0;
                      const bPct = rowTotal > 0 ? (move.black / rowTotal) * 100 : 0;
                      const sharePct =
                        explorerTotalGames > 0
                          ? Math.round((rowTotal / explorerTotalGames) * 100)
                          : 0;
                      const wRound = Math.round(wPct);
                      const dRound = Math.round(dPct);
                      const bRound = Math.round(bPct);

                      return (
                        <button
                          key={move.uci}
                          type="button"
                          className="etb-move-row"
                          data-testid={`etb-move-${move.uci}`}
                          onClick={() => handlePlayUci(move.uci)}
                          aria-label={`Play ${move.san}, ${rowTotal} games, ${wRound}% White, ${dRound}% Draw, ${bRound}% Black`}
                        >
                          <span className="etb-move-san">
                            <strong>{move.san}</strong>
                            {typeof move.averageRating === 'number' && move.averageRating > 0 && (
                              <small className="etb-move-elo">{move.averageRating}</small>
                            )}
                          </span>
                          <span className="etb-move-games">
                            <span>{formatCompactCount(rowTotal)}</span>
                            <small>{sharePct}%</small>
                          </span>
                          <span
                            className="etb-wdl-bar"
                            title={`${move.san}: White ${wRound}% / Draw ${dRound}% / Black ${bRound}%`}
                          >
                            {wPct > 0 && (
                              <span
                                className="etb-wdl-seg etb-wdl-w"
                                style={{ width: `${wPct}%` }}
                              >
                                {wRound >= 18 ? `${wRound}%` : ''}
                              </span>
                            )}
                            {dPct > 0 && (
                              <span
                                className="etb-wdl-seg etb-wdl-d"
                                style={{ width: `${dPct}%` }}
                              >
                                {dRound >= 18 ? `${dRound}%` : ''}
                              </span>
                            )}
                            {bPct > 0 && (
                              <span
                                className="etb-wdl-seg etb-wdl-b"
                                style={{ width: `${bPct}%` }}
                              >
                                {bRound >= 18 ? `${bRound}%` : ''}
                              </span>
                            )}
                          </span>
                        </button>
                      );
                    })}
                  </div>
                </div>
              )}

              {Array.isArray(explorerData.topGames) && explorerData.topGames.length > 0 && (
                <div className="etb-top-games" data-testid="etb-top-games">
                  <div className="etb-subhead">Notable Games</div>
                  <ul className="etb-game-list">
                    {explorerData.topGames.slice(0, 6).map((game, idx) => (
                      <li key={game.id ?? `${game.white}-${game.black}-${idx}`} className="etb-game-row">
                        <span className="etb-game-players">
                          <strong>{game.white}</strong>
                          <span className="etb-vs">–</span>
                          <strong>{game.black}</strong>
                        </span>
                        <span className="etb-game-meta">
                          {game.year ? <span className="etb-game-year">{game.year}</span> : null}
                          <span className={`etb-result-pill tone-${winnerTone(game.winner)}`}>
                            {formatWinnerResult(game.winner)}
                          </span>
                        </span>
                      </li>
                    ))}
                  </ul>
                </div>
              )}
            </>
          ) : null}
        </div>
      </div>

      {/* Syzygy Tablebase Tab Panel */}
      <div
        role="tabpanel"
        aria-labelledby="etb-tab-tablebase"
        hidden={activeTab !== 'tablebase'}
        data-testid="etb-tablebase-panel"
      >
        <div className="etb-body">
          {!tablebaseEligible ? (
            <div className="etb-inactive-box" data-testid="etb-tb-inactive">
              <div className="etb-inactive-icon" aria-hidden="true">
                ♔
              </div>
              <p className="etb-inactive-title">
                Syzygy tablebase activates automatically at 7 pieces or fewer.
              </p>
              <small className="etb-inactive-sub">
                Current position has {pieceCount} pieces on the board.
              </small>
            </div>
          ) : tbLoading && !tbData ? (
            <div className="etb-status-box" role="status" data-testid="etb-tb-loading">
              Probing {pieceCount}-piece Syzygy tablebase…
            </div>
          ) : tbError ? (
            <div className="etb-error-box" role="alert" data-testid="etb-tb-error">
              <span>{tbError}</span>
              <button
                type="button"
                className="etb-retry-btn"
                onClick={() => setTbRetry((n) => n + 1)}
              >
                Retry
              </button>
            </div>
          ) : tbData && !tbData.available ? (
            <div className="etb-empty-box" data-testid="etb-tb-unavailable">
              <p>
                {tbData.reason === 'upstream_unavailable'
                  ? 'Syzygy tablebase service is temporarily unavailable.'
                  : 'Tablebase evaluation is unavailable for this position.'}
              </p>
              <button
                type="button"
                className="etb-retry-btn"
                onClick={() => setTbRetry((n) => n + 1)}
              >
                Retry
              </button>
            </div>
          ) : tbData && tbData.available ? (
            <>
              <div className="etb-tb-header" data-testid="etb-tb-verdict">
                <div className="etb-tb-verdict-group">
                  <span className={`etb-verdict-pill tone-${tbVerdictMeta.tone}`}>
                    {tbData.checkmate
                      ? 'Checkmate'
                      : tbData.stalemate
                        ? 'Stalemate'
                        : tbData.insufficientMaterial
                          ? 'Insufficient Material'
                          : tbVerdictMeta.label}
                  </span>
                  {typeof tbData.dtz === 'number' && (
                    <span className="etb-metric-pill" data-testid="etb-tb-dtz">
                      DTZ {Math.abs(tbData.dtz)}
                    </span>
                  )}
                  {typeof tbData.dtm === 'number' && (
                    <span className="etb-metric-pill" data-testid="etb-tb-dtm">
                      DTM {Math.abs(tbData.dtm)}
                    </span>
                  )}
                </div>
                <span className="etb-source-badge" data-testid="etb-tb-source">
                  {formatSourceLabel(tbData.source)}
                </span>
              </div>

              {groupedTablebaseMoves.length === 0 ? (
                <div className="etb-empty-box">
                  <p>Terminal endgame position — no legal moves.</p>
                </div>
              ) : (
                <div className="etb-tb-groups" data-testid="etb-tb-moves">
                  {groupedTablebaseMoves.map((group) => (
                    <div key={group.category} className="etb-tb-group">
                      <div className={`etb-tb-group-head tone-${group.meta.tone}`}>
                        {group.meta.groupLabel}
                      </div>
                      <div className="etb-tb-move-list">
                        {group.moves.map((move) => {
                          const cat = normalizeCategory(move.category);
                          const meta = CATEGORY_META[cat];
                          return (
                            <button
                              key={move.uci}
                              type="button"
                              className={`etb-tb-move-row tone-${meta.tone}`}
                              data-testid={`etb-tb-move-${move.uci}`}
                              onClick={() => handlePlayUci(move.uci)}
                              aria-label={`Play ${move.san}, ${meta.label}${typeof move.dtz === 'number' ? `, DTZ ${Math.abs(move.dtz)}` : ''}`}
                            >
                              <span className="etb-tb-move-san">{move.san}</span>
                              <span className="etb-tb-move-badges">
                                {move.zeroing && (
                                  <span
                                    className="etb-zeroing-pill"
                                    title="Resets the 50-move rule counter"
                                  >
                                    50-reset
                                  </span>
                                )}
                                {typeof move.dtz === 'number' && (
                                  <span className="etb-dtz-pill">
                                    DTZ {Math.abs(move.dtz)}
                                  </span>
                                )}
                                {typeof move.dtm === 'number' && (
                                  <span className="etb-dtm-pill">
                                    DTM {Math.abs(move.dtm)}
                                  </span>
                                )}
                                <span className={`etb-cat-pill tone-${meta.tone}`}>
                                  {meta.label}
                                </span>
                              </span>
                            </button>
                          );
                        })}
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </>
          ) : null}
        </div>
      </div>
    </section>
  );
}

export default ExplorerTablebasePanel;
