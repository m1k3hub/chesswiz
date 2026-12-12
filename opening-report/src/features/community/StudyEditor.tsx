/**
 * StudyEditor — `/studies/:id` collaborative multi-chapter study editor.
 *
 * Layout: left chapter list (+ Add Chapter modal with name / optional FEN / PGN
 * import), center `<ChessBoard syncGlobalState={false}>` (interactive move entry
 * for the owner, read-only for viewers), right annotation panel (move list,
 * NAG glyphs, per-ply comment, Share Link, Save Chapter, Export Study PGN).
 *
 * Chess legality is decided by chess.js / the board — the editor only records
 * the mainline plus human annotations. No Jev or LLM calls are made here.
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Chess, validateFen } from 'chess.js';
import ChessBoard, { type ChessBoardHandle, type GameMove } from '@/features/board/ChessBoard';
import {
  addStudyChapter,
  buildChapterPgn,
  deleteStudy,
  errorMessage,
  getStudy,
  NAG_GLYPHS,
  patchStudyChapter,
  serializeNodes,
  studyPgnUrl,
  type CommunityPageBaseProps,
  type NagGlyph,
  type StudyChapter,
  type StudyDetail,
  type StudyNode,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityModal,
  CommunityNotice,
  CommunityPage,
  RouteLink,
  UserLink,
} from './CommunityUi';

export interface StudyEditorProps extends CommunityPageBaseProps {
  studyId: string;
}

const NAG_TITLES: Record<NagGlyph, string> = {
  '!!': 'Brilliant move',
  '!': 'Good move',
  '!?': 'Interesting move',
  '?!': 'Dubious move',
  '?': 'Mistake',
  '??': 'Blunder',
};

/** Replay SAN mainline from the chapter start, filling in `uci` / `fen` deterministically. */
function resolveChapterNodes(initialFen: string | null, nodes: StudyNode[]): StudyNode[] {
  let chess: Chess;
  try {
    chess = initialFen ? new Chess(initialFen) : new Chess();
  } catch {
    return nodes;
  }
  const out: StudyNode[] = [];
  for (const node of nodes) {
    try {
      const mv = chess.move(node.san);
      out.push({ ...node, ply: out.length + 1, san: mv.san, uci: `${mv.from}${mv.to}${mv.promotion ?? ''}`, fen: chess.fen() });
    } catch {
      break;
    }
  }
  return out;
}

function mergeBoardMoves(prev: StudyNode[], moves: GameMove[]): StudyNode[] {
  return moves.map((m, idx) => {
    const old = prev[idx];
    if (old && old.san === m.san) return { ...old, ply: idx + 1, uci: m.uci, fen: m.fen };
    return { ply: idx + 1, san: m.san, uci: m.uci, fen: m.fen, nags: [], comment: '' };
  });
}

function nodesEqual(a: StudyNode[], b: StudyNode[]): boolean {
  if (a.length !== b.length) return false;
  return a.every(
    (n, i) => n.san === b[i].san && n.comment === b[i].comment && n.nags.join(',') === b[i].nags.join(','),
  );
}

function moveLabel(initialFen: string | null, idx: number): { number: string; black: boolean } {
  let startMove = 1;
  let blackFirst = false;
  if (initialFen) {
    const parts = initialFen.trim().split(/\s+/);
    blackFirst = parts[1] === 'b';
    const mv = Number(parts[5]);
    if (Number.isInteger(mv) && mv > 0) startMove = mv;
  }
  const black = blackFirst ? idx % 2 === 0 : idx % 2 === 1;
  const n = startMove + Math.floor((idx + (blackFirst ? 1 : 0)) / 2);
  return { number: black ? `${n}…` : `${n}.`, black };
}

export function StudyEditor({ studyId, currentUser, onNavigate, onOpenAuth }: StudyEditorProps) {
  const [study, setStudy] = useState<StudyDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [activeChapterId, setActiveChapterId] = useState<string | null>(null);
  const [drafts, setDrafts] = useState<Record<string, StudyNode[]>>({});
  const [nameDrafts, setNameDrafts] = useState<Record<string, string>>({});
  const [selectedPly, setSelectedPly] = useState(0);
  const [saving, setSaving] = useState(false);
  const [addOpen, setAddOpen] = useState(false);
  const [shareUrl, setShareUrl] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [boardNonce, setBoardNonce] = useState(0);
  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const loadedBoardKeyRef = useRef<string | null>(null);

  const load = useCallback(
    async (preferChapterId?: string | null, signal?: AbortSignal) => {
      try {
        const detail = await getStudy(studyId, signal);
        if (signal?.aborted) return;
        setStudy(detail);
        setError(null);
        setActiveChapterId((current) => {
          const wanted = preferChapterId ?? current;
          if (wanted && detail.chapters.some((c) => c.id === wanted)) return wanted;
          return detail.chapters[0]?.id ?? null;
        });
      } catch (e) {
        if (signal?.aborted) return;
        setError(errorMessage(e));
        setStudy((s) => s);
      }
    },
    [studyId],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(null, ctrl.signal);
    return () => ctrl.abort();
  }, [load]);

  const isOwner = useMemo(() => {
    if (!study || !currentUser) return false;
    if (study.isOwner !== null) return study.isOwner;
    return (
      (Boolean(study.ownerId) && study.ownerId === currentUser.id) ||
      (Boolean(study.ownerUsername) && study.ownerUsername.toLowerCase() === currentUser.username.toLowerCase())
    );
  }, [study, currentUser]);

  const chapter: StudyChapter | null = useMemo(
    () => study?.chapters.find((c) => c.id === activeChapterId) ?? null,
    [study, activeChapterId],
  );

  const savedNodes = useMemo(
    () => (chapter ? resolveChapterNodes(chapter.initialFen, chapter.nodes) : []),
    [chapter],
  );
  const nodes = chapter ? drafts[chapter.id] ?? savedNodes : [];
  const chapterName = chapter ? nameDrafts[chapter.id] ?? chapter.name : '';
  const dirty = Boolean(chapter) && (!nodesEqual(nodes, savedNodes) || chapterName !== chapter!.name);
  const boardKey = chapter ? `${chapter.id}:${boardNonce}` : 'none';

  // Reset the selected ply whenever the board is (re)mounted for a chapter.
  useEffect(() => {
    setSelectedPly(nodes.length);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [boardKey]);

  const nodesRef = useRef(nodes);
  nodesRef.current = nodes;

  const chapterOrientation = chapter?.orientation ?? 'white';

  const handleBoardReady = useCallback(
    (api: ChessBoardHandle) => {
      boardApiRef.current = api;
      if (loadedBoardKeyRef.current === boardKey) return;
      loadedBoardKeyRef.current = boardKey;
      if (chapterOrientation === 'black') {
        api.toggleFlip();
      }
      for (const node of nodesRef.current) {
        if (!node.uci || !api.applyExternalMove(node.uci, node.fen || undefined, node.san)) break;
      }
    },
    [boardKey, chapterOrientation],
  );

  const updateDraft = useCallback(
    (updater: (prev: StudyNode[]) => StudyNode[]) => {
      if (!chapter) return;
      const id = chapter.id;
      setDrafts((d) => ({ ...d, [id]: updater(d[id] ?? nodesRef.current) }));
    },
    [chapter],
  );

  const handlePlayMove = useCallback(() => {
    const api = boardApiRef.current;
    if (!api || !isOwner) return;
    const moves = api.getMoves();
    updateDraft((prev) => mergeBoardMoves(prev, moves));
    setSelectedPly(moves.length);
  }, [isOwner, updateDraft]);

  const handleViewPlyChange = useCallback((ply: number | null) => {
    setSelectedPly(ply === null ? nodesRef.current.length : ply);
  }, []);

  const jumpTo = useCallback((ply: number) => {
    setSelectedPly(ply);
    boardApiRef.current?.jumpToPly(ply);
  }, []);

  const selectedNode = selectedPly > 0 ? nodes[selectedPly - 1] ?? null : null;

  const toggleNag = (glyph: NagGlyph) => {
    if (!selectedNode) return;
    const idx = selectedPly - 1;
    updateDraft((prev) =>
      prev.map((n, i) => (i === idx ? { ...n, nags: n.nags.includes(glyph) ? [] : [glyph] } : n)),
    );
  };

  const setComment = (text: string) => {
    if (!selectedNode) return;
    const idx = selectedPly - 1;
    updateDraft((prev) => prev.map((n, i) => (i === idx ? { ...n, comment: text.slice(0, 2000) } : n)));
  };

  const saveChapter = async () => {
    if (!study || !chapter) return;
    setSaving(true);
    setError(null);
    setNotice(null);
    try {
      const name = chapterName.trim() || chapter.name;
      await patchStudyChapter(study.id, chapter.id, {
        name,
        orientation: chapter.orientation,
        nodes: serializeNodes(nodes),
        pgn: buildChapterPgn({ name, initialFen: chapter.initialFen }, nodes, study.name),
      });
      const id = chapter.id;
      await load(id);
      setDrafts((d) => {
        const next = { ...d };
        delete next[id];
        return next;
      });
      setNameDrafts((d) => {
        const next = { ...d };
        delete next[id];
        return next;
      });
      setNotice('Chapter saved.');
    } catch (e) {
      setError(`Could not save chapter: ${errorMessage(e)}`);
    } finally {
      setSaving(false);
    }
  };

  const discardChanges = () => {
    if (!chapter) return;
    const id = chapter.id;
    setDrafts((d) => {
      const next = { ...d };
      delete next[id];
      return next;
    });
    setNameDrafts((d) => {
      const next = { ...d };
      delete next[id];
      return next;
    });
    loadedBoardKeyRef.current = null;
    setBoardNonce((n) => n + 1);
  };

  const copyShareLink = async () => {
    const origin = typeof window !== 'undefined' ? window.location.origin : '';
    const url = `${origin}/studies/${encodeURIComponent(studyId)}`;
    setShareUrl(url);
    try {
      await navigator.clipboard?.writeText(url);
      setNotice('Share link copied to clipboard.');
    } catch {
      setNotice('Copy the share link below.');
    }
  };

  const handleDelete = async () => {
    if (!study) return;
    try {
      await deleteStudy(study.id);
      onNavigate('/studies');
    } catch (e) {
      setError(`Could not delete study: ${errorMessage(e)}`);
      setConfirmDelete(false);
    }
  };

  if (!study) {
    return (
      <CommunityPage testId="study-editor" title="Study" wide>
        {error ? (
          <>
            <CommunityError message={error} onRetry={() => void load()} />
            <p>
              <RouteLink to="/studies" onNavigate={onNavigate}>
                ← Back to studies
              </RouteLink>
            </p>
          </>
        ) : (
          <CommunityLoading label="Loading study…" />
        )}
      </CommunityPage>
    );
  }

  const pgnFilename = `${(study.name || 'study').replace(/[^A-Za-z0-9_-]+/g, '_').slice(0, 60) || 'study'}.pgn`;

  return (
    <CommunityPage
      testId="study-editor"
      wide
      title={study.name}
      subtitle={
        <>
          <RouteLink to="/studies" onNavigate={onNavigate}>
            Studies
          </RouteLink>{' '}
          · by <UserLink username={study.ownerUsername} onNavigate={onNavigate} />
          {study.visibility !== 'public' && <span className={`cm-pill cm-pill-${study.visibility}`}>{study.visibility}</span>}
          {study.description && <span className="cm-study-desc"> — {study.description}</span>}
        </>
      }
      actions={
        <>
          <button type="button" className="ghost-btn" onClick={() => void copyShareLink()}>
            Share Link
          </button>
          <a className="ghost-btn cm-link-btn" href={studyPgnUrl(study.id)} download={pgnFilename}>
            Export Study PGN
          </a>
          {isOwner &&
            (confirmDelete ? (
              <>
                <button type="button" className="ghost-btn danger" onClick={() => void handleDelete()}>
                  Confirm delete
                </button>
                <button type="button" className="ghost-btn" onClick={() => setConfirmDelete(false)}>
                  Keep
                </button>
              </>
            ) : (
              <button type="button" className="ghost-btn" onClick={() => setConfirmDelete(true)}>
                Delete
              </button>
            ))}
        </>
      }
    >
      <CommunityError message={error} />
      <CommunityNotice message={notice} />
      {shareUrl && (
        <label className="cm-share-row">
          <span>Share link</span>
          <input className="cm-input" readOnly value={shareUrl} aria-label="Study share link" onFocus={(e) => e.target.select()} />
        </label>
      )}
      {!currentUser && (
        <div className="cm-banner cm-banner-info">
          <span>Viewing as guest.</span>
          <button type="button" className="ghost-btn small-action" onClick={() => onOpenAuth('login')}>
            Sign in
          </button>
        </div>
      )}

      <div className="study-layout">
        <aside className="study-chapters cm-card" aria-label="Chapters">
          <div className="cm-section-head">
            <h2>Chapters</h2>
            {isOwner && (
              <button type="button" className="ghost-btn small-action" onClick={() => setAddOpen(true)}>
                + Add Chapter
              </button>
            )}
          </div>
          <ol className="study-chapter-list">
            {study.chapters.map((c, i) => (
              <li key={c.id}>
                <button
                  type="button"
                  className={`study-chapter-btn ${c.id === activeChapterId ? 'active' : ''}`}
                  aria-current={c.id === activeChapterId ? 'true' : undefined}
                  onClick={() => setActiveChapterId(c.id)}
                >
                  <span className="cm-muted">{i + 1}.</span> {c.name}
                  {drafts[c.id] && <span className="study-dirty-dot" title="Unsaved changes" aria-label="Unsaved changes" />}
                </button>
              </li>
            ))}
          </ol>
          {study.chapters.length === 0 && <p className="cm-muted">No chapters yet.</p>}
        </aside>

        <section className="study-board" aria-label="Study board">
          {chapter ? (
            <ChessBoard
              key={boardKey}
              mode="analysis"
              startFen={chapter.initialFen || undefined}
              syncGlobalState={false}
              readOnly={!isOwner}
              onBoardReady={handleBoardReady}
              onPlayMove={handlePlayMove}
              onViewPlyChange={handleViewPlyChange}
            />
          ) : (
            <div className="cm-empty">Select or add a chapter.</div>
          )}
        </section>

        <aside className="study-annotations cm-card" aria-label="Annotations">
          {chapter && (
            <>
              {isOwner ? (
                <label className="cm-field">
                  <span>Chapter name</span>
                  <input
                    className="cm-input"
                    value={chapterName}
                    maxLength={100}
                    onChange={(e) => {
                      const id = chapter.id;
                      const v = e.target.value;
                      setNameDrafts((d) => ({ ...d, [id]: v }));
                    }}
                  />
                </label>
              ) : (
                <h2 className="study-chapter-title">{chapter.name}</h2>
              )}

              <div className="study-move-list" role="list" aria-label="Moves">
                <button
                  type="button"
                  className={`study-move study-move-start ${selectedPly === 0 ? 'active' : ''}`}
                  onClick={() => jumpTo(0)}
                >
                  Start
                </button>
                {nodes.map((n, idx) => {
                  const lbl = moveLabel(chapter.initialFen, idx);
                  const showNumber = !lbl.black || idx === 0;
                  return (
                    <span key={`${idx}-${n.san}`} className="study-move-item" role="listitem">
                      {showNumber && <span className="study-move-no">{lbl.number}</span>}
                      <button
                        type="button"
                        className={`study-move ${selectedPly === idx + 1 ? 'active' : ''}`}
                        data-ply={idx + 1}
                        onClick={() => jumpTo(idx + 1)}
                      >
                        {n.san}
                        {n.nags.length > 0 && <span className="study-nag">{n.nags.join('')}</span>}
                      </button>
                      {n.comment && <span className="study-move-comment">{n.comment}</span>}
                    </span>
                  );
                })}
                {nodes.length === 0 && (
                  <p className="cm-muted">{isOwner ? 'Play moves on the board to build the chapter.' : 'No moves yet.'}</p>
                )}
              </div>

              <div className="study-nag-row" role="group" aria-label="Move glyphs">
                {NAG_GLYPHS.map((g) => (
                  <button
                    key={g}
                    type="button"
                    className={`study-nag-btn ${selectedNode?.nags.includes(g) ? 'active' : ''}`}
                    title={NAG_TITLES[g]}
                    aria-label={`${NAG_TITLES[g]} (${g})`}
                    aria-pressed={Boolean(selectedNode?.nags.includes(g))}
                    disabled={!isOwner || !selectedNode}
                    onClick={() => toggleNag(g)}
                  >
                    {g}
                  </button>
                ))}
              </div>

              <label className="cm-field">
                <span>
                  {selectedNode
                    ? `Comment on ${moveLabel(chapter.initialFen, selectedPly - 1).number}${selectedNode.san}`
                    : 'Select a move to comment'}
                </span>
                <textarea
                  className="cm-input study-comment"
                  rows={4}
                  aria-label="Move comment"
                  value={selectedNode?.comment ?? ''}
                  disabled={!isOwner || !selectedNode}
                  onChange={(e) => setComment(e.target.value)}
                />
              </label>

              {isOwner && (
                <div className="cm-row">
                  <button type="button" className="primary-btn" disabled={saving || !dirty} onClick={() => void saveChapter()}>
                    {saving ? 'Saving…' : 'Save Chapter'}
                  </button>
                  <button type="button" className="ghost-btn" disabled={saving || !dirty} onClick={discardChanges}>
                    Discard
                  </button>
                  {dirty && <span className="cm-muted">Unsaved changes</span>}
                </div>
              )}
            </>
          )}
        </aside>
      </div>

      {addOpen && (
        <AddChapterModal
          studyId={study.id}
          nextIndex={study.chapters.length + 1}
          onClose={() => setAddOpen(false)}
          onAdded={(newId) => {
            setAddOpen(false);
            setNotice('Chapter added.');
            void load(newId).then(() => {
              if (!newId) {
                setStudy((s) => {
                  const last = s?.chapters[s.chapters.length - 1];
                  if (last) setActiveChapterId(last.id);
                  return s;
                });
              }
            });
          }}
        />
      )}
    </CommunityPage>
  );
}

function AddChapterModal({
  studyId,
  nextIndex,
  onClose,
  onAdded,
}: {
  studyId: string;
  nextIndex: number;
  onClose: () => void;
  onAdded: (chapterId: string | null) => void;
}) {
  const [name, setName] = useState(`Chapter ${nextIndex}`);
  const [fen, setFen] = useState('');
  const [pgn, setPgn] = useState('');
  const [orientation, setOrientation] = useState<'white' | 'black'>('white');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    const trimmedName = name.trim();
    if (!trimmedName) {
      setError('Chapter name is required.');
      return;
    }
    const trimmedFen = fen.trim();
    if (trimmedFen) {
      const check = validateFen(trimmedFen);
      if (!check.ok) {
        setError(`Invalid FEN: ${check.error ?? 'unrecognized position'}`);
        return;
      }
    }
    if (pgn.length > 256 * 1024) {
      setError('PGN is too large (max 256 KiB).');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const res = await addStudyChapter(studyId, {
        name: trimmedName.slice(0, 100),
        orientation,
        ...(trimmedFen ? { initialFen: trimmedFen } : {}),
        ...(pgn.trim() ? { pgn: pgn.trim() } : {}),
      });
      const ch = (res.chapter && typeof res.chapter === 'object' ? res.chapter : null) as Record<string, unknown> | null;
      onAdded(ch && typeof ch.id === 'string' ? ch.id : null);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  };

  return (
    <CommunityModal
      title="Add Chapter"
      onClose={onClose}
      testId="add-chapter-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="add-chapter-form" className="primary-btn" disabled={busy}>
            {busy ? 'Adding…' : 'Add Chapter'}
          </button>
        </>
      }
    >
      <form
        id="add-chapter-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Name</span>
          <input className="cm-input" name="name" maxLength={100} value={name} onChange={(e) => setName(e.target.value)} />
        </label>
        <label className="cm-field">
          <span>Starting FEN (optional)</span>
          <input
            className="cm-input"
            name="fen"
            placeholder="rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
            value={fen}
            onChange={(e) => setFen(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Import PGN (optional)</span>
          <textarea
            className="cm-input"
            name="pgn"
            rows={5}
            placeholder="1. e4 e5 2. Nf3 Nc6 *"
            value={pgn}
            onChange={(e) => setPgn(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Orientation</span>
          <select
            className="cm-input"
            name="orientation"
            value={orientation}
            onChange={(e) => setOrientation(e.target.value === 'black' ? 'black' : 'white')}
          >
            <option value="white">White</option>
            <option value="black">Black</option>
          </select>
        </label>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

export default StudyEditor;
