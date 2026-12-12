/**
 * BroadcastsPage — `/broadcasts` directory (Live/Finished filter + Create
 * Broadcast modal) and `/broadcasts/:id` viewer (round/board selector, live
 * parsed PGN rendered on a read-only `<ChessBoard syncGlobalState={false}>`,
 * plus owner Push PGN Update panel).
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Chess } from 'chess.js';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import {
  createBroadcast,
  errorMessage,
  formatDate,
  getBroadcast,
  listBroadcasts,
  pushBroadcastPgn,
  type BroadcastDetail,
  type BroadcastGame,
  type BroadcastSummary,
  type CommunityPageBaseProps,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityModal,
  CommunityNotice,
  CommunityPage,
  RouteLink,
  SignInPrompt,
  UserLink,
} from './CommunityUi';

export interface BroadcastsPageProps extends CommunityPageBaseProps {
  broadcastId: string | null;
}

export function BroadcastsPage({ broadcastId, currentUser, onNavigate, onOpenAuth }: BroadcastsPageProps) {
  if (broadcastId) {
    return (
      <BroadcastDetailView
        key={broadcastId}
        broadcastId={broadcastId}
        currentUser={currentUser}
        onNavigate={onNavigate}
        onOpenAuth={onOpenAuth}
      />
    );
  }
  return <BroadcastsBrowser currentUser={currentUser} onNavigate={onNavigate} onOpenAuth={onOpenAuth} />;
}

type BroadcastFilter = 'all' | 'live' | 'finished';

function BroadcastsBrowser({ currentUser, onNavigate, onOpenAuth }: CommunityPageBaseProps) {
  const [broadcasts, setBroadcasts] = useState<BroadcastSummary[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [filter, setFilter] = useState<BroadcastFilter>('all');
  const [createOpen, setCreateOpen] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    const ctrl = new AbortController();
    setError(null);
    setBroadcasts(null);
    listBroadcasts(filter === 'all' ? '' : filter, ctrl.signal)
      .then((list) => {
        if (!ctrl.signal.aborted) setBroadcasts(list);
      })
      .catch((e) => {
        if (!ctrl.signal.aborted) {
          setError(errorMessage(e));
          setBroadcasts([]);
        }
      });
    return () => ctrl.abort();
  }, [filter, reloadKey]);

  const visible = useMemo(() => {
    if (!broadcasts) return null;
    if (filter === 'all') return broadcasts;
    return broadcasts.filter((b) => b.status === filter);
  }, [broadcasts, filter]);

  return (
    <CommunityPage
      testId="broadcasts-page"
      title="Live Broadcasts"
      subtitle="Relay multi-board tournament PGNs live to spectators."
      actions={
        currentUser ? (
          <button type="button" className="primary-btn" onClick={() => setCreateOpen(true)}>
            + Create Broadcast
          </button>
        ) : (
          <button type="button" className="ghost-btn" onClick={() => onOpenAuth('login')}>
            Sign in to broadcast
          </button>
        )
      }
    >
      <div className="cm-toolbar">
        <div className="cm-tabs" role="tablist" aria-label="Broadcast status filter">
          {(['all', 'live', 'finished'] as const).map((tab) => (
            <button
              key={tab}
              type="button"
              role="tab"
              aria-selected={filter === tab}
              className={`cm-tab ${filter === tab ? 'active' : ''}`}
              onClick={() => setFilter(tab)}
            >
              {tab === 'all' ? 'All' : tab === 'live' ? 'Live' : 'Finished'}
            </button>
          ))}
        </div>
      </div>

      <CommunityError message={error} onRetry={() => setReloadKey((k) => k + 1)} />

      {visible === null ? (
        <CommunityLoading label="Loading broadcasts…" />
      ) : visible.length === 0 ? (
        <div className="cm-empty">
          <p>No broadcasts found.</p>
          {!currentUser && <SignInPrompt what="create a live PGN broadcast" onOpenAuth={onOpenAuth} />}
        </div>
      ) : (
        <ul className="cm-card-grid" aria-label="Broadcasts">
          {visible.map((b) => (
            <li key={b.id} className="cm-card broadcast-card" data-broadcast-id={b.id}>
              <div className="cm-card-top">
                <RouteLink to={`/broadcasts/${encodeURIComponent(b.id)}`} onNavigate={onNavigate} className="cm-card-title">
                  {b.name}
                </RouteLink>
                <span className={`cm-pill cm-pill-status-${b.status}`}>{b.status === 'live' ? 'Live' : 'Finished'}</span>
              </div>
              {b.description && <p className="cm-card-desc">{b.description}</p>}
              <div className="cm-card-meta">
                <span>
                  By <UserLink username={b.ownerUsername} onNavigate={onNavigate} />
                </span>
                <span>
                  {b.gameCount} board{b.gameCount === 1 ? '' : 's'}
                </span>
                {b.updatedAt && <span className="cm-muted">{formatDate(b.updatedAt)}</span>}
              </div>
            </li>
          ))}
        </ul>
      )}

      {createOpen && (
        <CreateBroadcastModal
          onClose={() => setCreateOpen(false)}
          onCreated={(id) => {
            setCreateOpen(false);
            if (id) onNavigate(`/broadcasts/${encodeURIComponent(id)}`);
            else setReloadKey((k) => k + 1);
          }}
        />
      )}
    </CommunityPage>
  );
}

function CreateBroadcastModal({ onClose, onCreated }: { onClose: () => void; onCreated: (id: string) => void }) {
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    const trimmed = name.trim();
    if (!trimmed) {
      setError('Broadcast name is required.');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const detail = await createBroadcast({ name: trimmed.slice(0, 100), description: description.trim().slice(0, 1000) });
      onCreated(detail.id);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  };

  return (
    <CommunityModal
      title="Create Broadcast"
      onClose={onClose}
      testId="create-broadcast-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="create-broadcast-form" className="primary-btn" disabled={busy}>
            {busy ? 'Creating…' : 'Create Broadcast'}
          </button>
        </>
      }
    >
      <form
        id="create-broadcast-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Broadcast name</span>
          <input
            className="cm-input"
            name="name"
            maxLength={100}
            required
            placeholder="Club Championship — Round 1"
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Description</span>
          <textarea
            className="cm-input"
            name="description"
            rows={3}
            maxLength={1000}
            value={description}
            onChange={(e) => setDescription(e.target.value)}
          />
        </label>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

interface ResolvedBroadcastMove {
  san: string;
  uci: string;
  fen: string;
}

function replayBroadcastGame(game: BroadcastGame): { startFen?: string; moves: ResolvedBroadcastMove[] } {
  const startFen = game.initialFen || undefined;
  let chess: Chess;
  try {
    chess = startFen ? new Chess(startFen) : new Chess();
  } catch {
    return { startFen: game.fen || undefined, moves: [] };
  }
  const resolved: ResolvedBroadcastMove[] = [];
  for (const san of game.moves) {
    try {
      const mv = chess.move(san);
      resolved.push({ san: mv.san, uci: `${mv.from}${mv.to}${mv.promotion ?? ''}`, fen: chess.fen() });
    } catch {
      break;
    }
  }
  if (resolved.length === 0 && game.fen) {
    return { startFen: game.fen, moves: [] };
  }
  return { startFen, moves: resolved };
}

function BroadcastDetailView({
  broadcastId,
  currentUser,
  onNavigate,
}: CommunityPageBaseProps & { broadcastId: string }) {
  const [broadcast, setBroadcast] = useState<BroadcastDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [selectedBoardIdx, setSelectedBoardIdx] = useState(0);
  const [viewPly, setViewPly] = useState(0);
  const [pgnDraft, setPgnDraft] = useState('');
  const [statusDraft, setStatusDraft] = useState<'live' | 'finished'>('live');
  const [pushing, setPushing] = useState(false);
  const [revision, setRevision] = useState(0);

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const loadedKeyRef = useRef<string | null>(null);

  const load = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const res = await getBroadcast(broadcastId, signal);
        if (signal?.aborted) return;
        setBroadcast(res);
        setPgnDraft(res.pgn);
        setStatusDraft(res.status);
        setSelectedBoardIdx((idx) => (res.games.length > 0 && idx < res.games.length ? idx : 0));
        setRevision((r) => r + 1);
        setError(null);
      } catch (e) {
        if (signal?.aborted) return;
        setError(errorMessage(e));
      }
    },
    [broadcastId],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(ctrl.signal);
    return () => ctrl.abort();
  }, [load]);

  const isOwner = useMemo(() => {
    if (!broadcast || !currentUser) return false;
    if (broadcast.isOwner !== null) return broadcast.isOwner;
    return (
      (Boolean(broadcast.ownerId) && broadcast.ownerId === currentUser.id) ||
      (Boolean(broadcast.ownerUsername) && broadcast.ownerUsername.toLowerCase() === currentUser.username.toLowerCase())
    );
  }, [broadcast, currentUser]);

  const selectedGame = broadcast?.games[selectedBoardIdx] ?? null;
  const replayed = useMemo(
    () => (selectedGame ? replayBroadcastGame(selectedGame) : { startFen: undefined, moves: [] }),
    [selectedGame],
  );
  const boardKey = selectedGame ? `${broadcast?.id}:${selectedBoardIdx}:${revision}` : 'empty';

  useEffect(() => {
    setViewPly(replayed.moves.length);
  }, [boardKey, replayed.moves.length]);

  const movesRef = useRef(replayed.moves);
  movesRef.current = replayed.moves;

  const handleBoardReady = useCallback(
    (api: ChessBoardHandle) => {
      boardApiRef.current = api;
      if (loadedKeyRef.current === boardKey) return;
      loadedKeyRef.current = boardKey;
      for (const mv of movesRef.current) {
        if (!api.applyExternalMove(mv.uci, mv.fen, mv.san)) break;
      }
    },
    [boardKey],
  );

  const jumpTo = (ply: number) => {
    setViewPly(ply);
    boardApiRef.current?.jumpToPly(ply);
  };

  const handlePushPgn = async () => {
    if (!broadcast) return;
    const trimmed = pgnDraft.trim();
    if (!trimmed) {
      setError('Paste at least one PGN game before pushing an update.');
      return;
    }
    if (trimmed.length > 512 * 1024) {
      setError('PGN payload exceeds the 512 KiB limit.');
      return;
    }
    setPushing(true);
    setError(null);
    setNotice(null);
    try {
      await pushBroadcastPgn(broadcast.id, trimmed, statusDraft);
      setNotice('Broadcast PGN updated.');
      await load();
    } catch (e) {
      setError(`Could not push PGN: ${errorMessage(e)}`);
    } finally {
      setPushing(false);
    }
  };

  if (!broadcast) {
    return (
      <CommunityPage testId="broadcast-detail-page" title="Broadcast" wide>
        {error ? (
          <>
            <CommunityError message={error} onRetry={() => void load()} />
            <p>
              <RouteLink to="/broadcasts" onNavigate={onNavigate}>
                ← Back to broadcasts
              </RouteLink>
            </p>
          </>
        ) : (
          <CommunityLoading label="Loading broadcast…" />
        )}
      </CommunityPage>
    );
  }

  return (
    <CommunityPage
      testId="broadcast-detail-page"
      wide
      title={broadcast.name}
      subtitle={
        <>
          <RouteLink to="/broadcasts" onNavigate={onNavigate}>
            Broadcasts
          </RouteLink>{' '}
          · By <UserLink username={broadcast.ownerUsername} onNavigate={onNavigate} />
          {broadcast.description && <span> — {broadcast.description}</span>}
        </>
      }
      actions={
        <span className={`cm-pill cm-pill-status-${broadcast.status}`}>
          {broadcast.status === 'live' ? 'Live' : 'Finished'}
        </span>
      }
    >
      <CommunityError message={error} />
      <CommunityNotice message={notice} />

      <div className="broadcast-layout">
        <aside className="broadcast-boards cm-card" aria-label="Boards">
          <div className="cm-section-head">
            <h2>Boards ({broadcast.games.length})</h2>
          </div>
          {broadcast.games.length === 0 ? (
            <p className="cm-muted">No games broadcasted yet.</p>
          ) : (
            <ol className="broadcast-board-list">
              {broadcast.games.map((g, idx) => (
                <li key={`${idx}-${g.white}-${g.black}`}>
                  <button
                    type="button"
                    className={`broadcast-board-btn ${idx === selectedBoardIdx ? 'active' : ''}`}
                    aria-current={idx === selectedBoardIdx ? 'true' : undefined}
                    onClick={() => setSelectedBoardIdx(idx)}
                  >
                    <div className="broadcast-board-head">
                      <span className="cm-muted">
                        Board {idx + 1}
                        {g.round ? ` · R${g.round}` : ''}
                      </span>
                      <span className="broadcast-result">{g.result}</span>
                    </div>
                    <div className="broadcast-players">
                      <span>{g.white}</span>
                      <span className="cm-muted">vs</span>
                      <span>{g.black}</span>
                    </div>
                    {g.eco && <small className="cm-muted">{g.eco}</small>}
                  </button>
                </li>
              ))}
            </ol>
          )}
        </aside>

        <section className="broadcast-stage" aria-label="Live game board">
          {selectedGame ? (
            <>
              <div className="cm-card broadcast-banner">
                <strong>
                  {selectedGame.white} — {selectedGame.black}
                </strong>
                <div className="cm-row">
                  {selectedGame.event && <span className="cm-muted">{selectedGame.event}</span>}
                  {selectedGame.round && <span className="cm-pill">Round {selectedGame.round}</span>}
                  {selectedGame.eco && <span className="cm-pill">{selectedGame.eco}</span>}
                  <span className="cm-pill">{selectedGame.result}</span>
                </div>
              </div>
              <ChessBoard
                key={boardKey}
                mode="analysis"
                startFen={replayed.startFen}
                syncGlobalState={false}
                readOnly
                onBoardReady={handleBoardReady}
                onViewPlyChange={(ply) => setViewPly(ply === null ? replayed.moves.length : ply)}
              />
              {replayed.moves.length > 0 && (
                <div className="cm-card study-move-list" aria-label="Broadcast moves">
                  <button
                    type="button"
                    className={`study-move study-move-start ${viewPly === 0 ? 'active' : ''}`}
                    onClick={() => jumpTo(0)}
                  >
                    Start
                  </button>
                  {replayed.moves.map((m, i) => (
                    <span key={`${i}-${m.san}`} className="study-move-item">
                      {i % 2 === 0 && <span className="study-move-no">{Math.floor(i / 2) + 1}.</span>}
                      <button
                        type="button"
                        className={`study-move ${viewPly === i + 1 ? 'active' : ''}`}
                        onClick={() => jumpTo(i + 1)}
                      >
                        {m.san}
                      </button>
                    </span>
                  ))}
                </div>
              )}
            </>
          ) : (
            <div className="cm-card cm-empty">
              {isOwner ? 'Paste PGN games in the Push PGN Update panel to go live.' : 'Waiting for the broadcaster to push PGN.'}
            </div>
          )}
        </section>

        {isOwner && (
          <aside className="broadcast-push cm-card" aria-label="Push PGN Update">
            <h2>Push PGN Update</h2>
            <form
              className="cm-form"
              onSubmit={(e) => {
                e.preventDefault();
                void handlePushPgn();
              }}
            >
              <label className="cm-field">
                <span>Multi-game PGN</span>
                <textarea
                  className="cm-input broadcast-pgn-input"
                  name="pgn"
                  rows={12}
                  placeholder={'[Event "Round 1"]\n[White "Alice"]\n[Black "Bob"]\n[Result "*"]\n\n1. e4 e5 2. Nf3 Nc6 *'}
                  value={pgnDraft}
                  onChange={(e) => setPgnDraft(e.target.value)}
                />
              </label>
              <label className="cm-field">
                <span>Broadcast status</span>
                <select
                  className="cm-input"
                  name="status"
                  value={statusDraft}
                  onChange={(e) => setStatusDraft(e.target.value === 'finished' ? 'finished' : 'live')}
                >
                  <option value="live">Live</option>
                  <option value="finished">Finished</option>
                </select>
              </label>
              <button type="submit" className="primary-btn" disabled={pushing}>
                {pushing ? 'Pushing…' : 'Push PGN Update'}
              </button>
            </form>
          </aside>
        )}
      </div>
    </CommunityPage>
  );
}

export default BroadcastsPage;
