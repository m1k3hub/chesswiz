import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import { useAccount } from '@/features/auth/AccountProvider';
import {
  RACER_WS_DOM_EVENT,
  acquireSharedPlaySocket,
  type RacerWsEvent,
} from '@/features/play/playSocket';
import { isLocalPlayer } from '@/features/play/playIdentity';
import {
  createRace,
  finishRace,
  formatCountdown,
  formatSetupMove,
  getRace,
  joinRace,
  listRaces,
  normalizeRaceSummary,
  skipRacePuzzle,
  sortRacePlayers,
  startRace,
  submitRaceStep,
  toRaceEpochMs,
  type PuzzleCurrentUser,
  type PuzzlePayload,
  type RacePlayer,
  type RaceSummary,
} from './puzzleApi';
import './puzzles.css';

export interface PuzzleRacerProps {
  raceId?: string;
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onAnalyzeFen?: (fen: string) => void;
  onOpenAuth?: (mode: 'login' | 'register') => void;
}

interface RacerFlash {
  id: number;
  kind: 'bonus' | 'penalty';
  text: string;
}

const MEDALS = ['🥇', '🥈', '🥉'] as const;

function resolveMyPlayer(
  race: RaceSummary | null,
  currentUser: PuzzleCurrentUser | null,
): RacePlayer | null {
  if (!race) return null;
  if (race.myPlayer) {
    const fresh = race.players.find((p) => p.userId === race.myPlayer?.userId);
    return fresh ?? race.myPlayer;
  }
  if (currentUser?.id) {
    const byCurrent = race.players.find((p) => p.userId === currentUser.id);
    if (byCurrent) return byCurrent;
  }
  const byLocal = race.players.find((p) => isLocalPlayer(p.userId));
  return byLocal ?? null;
}

function isGuestUserId(userId: string): boolean {
  return !userId || userId.startsWith('guest-') || userId.startsWith('anon-');
}

export function PuzzleRacer({
  raceId,
  currentUser,
  onNavigate,
  onOpenAuth,
}: PuzzleRacerProps) {
  const { loading: accountLoading } = useAccount();
  const isGuest = !currentUser;

  // Lobby state
  const [openRaces, setOpenRaces] = useState<RaceSummary[]>([]);
  const [lobbyLoading, setLobbyLoading] = useState<boolean>(!raceId);
  const [creating, setCreating] = useState<boolean>(false);

  // Race room state
  const [race, setRace] = useState<RaceSummary | null>(null);
  const [roomLoading, setRoomLoading] = useState<boolean>(Boolean(raceId));
  const [puzzle, setPuzzle] = useState<PuzzlePayload | null>(null);
  const [plyIndex, setPlyIndex] = useState<number>(0);
  const [boardKey, setBoardKey] = useState<number>(0);
  const [submitting, setSubmitting] = useState<boolean>(false);
  const [joining, setJoining] = useState<boolean>(false);
  const [starting, setStarting] = useState<boolean>(false);
  const [skipping, setSkipping] = useState<boolean>(false);
  const [copiedInvite, setCopiedInvite] = useState<boolean>(false);
  const [statusMessage, setStatusMessage] = useState<string>('');
  const [flash, setFlash] = useState<RacerFlash | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [nowMs, setNowMs] = useState<number>(() => Date.now());

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const mountedRef = useRef<boolean>(true);
  const finishingRef = useRef<boolean>(false);
  const lastCountdownFetchAtRef = useRef<number>(0);
  const lastMissingPuzzleFetchAtRef = useRef<number>(0);
  const needsPuzzleRef = useRef<boolean>(false);
  const puzzleIdRef = useRef<string | null>(null);
  puzzleIdRef.current = puzzle?.id ?? null;
  const raceRef = useRef<RaceSummary | null>(null);
  raceRef.current = race;
  const flashTimerRef = useRef<number | null>(null);
  const copyTimerRef = useRef<number | null>(null);
  const flashSeqRef = useRef<number>(0);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      if (flashTimerRef.current !== null) {
        window.clearTimeout(flashTimerRef.current);
        flashTimerRef.current = null;
      }
      if (copyTimerRef.current !== null) {
        window.clearTimeout(copyTimerRef.current);
        copyTimerRef.current = null;
      }
    };
  }, []);

  const triggerFlash = useCallback((kind: 'bonus' | 'penalty', text: string) => {
    if (flashTimerRef.current !== null) {
      window.clearTimeout(flashTimerRef.current);
    }
    const id = ++flashSeqRef.current;
    setFlash({ id, kind, text });
    flashTimerRef.current = window.setTimeout(() => {
      if (mountedRef.current) {
        setFlash((prev) => (prev && prev.id === id ? null : prev));
      }
      flashTimerRef.current = null;
    }, 1400);
  }, []);

  const applyPuzzleIfChanged = useCallback((nextPuzzle: PuzzlePayload | null | undefined, forceReset = false) => {
    if (nextPuzzle === undefined) return;
    if (nextPuzzle === null) {
      setPuzzle(null);
      setPlyIndex(0);
      return;
    }
    if (forceReset || puzzleIdRef.current !== nextPuzzle.id) {
      setPuzzle(nextPuzzle);
      setPlyIndex(0);
      setBoardKey((k) => k + 1);
      setStatusMessage(
        `Find the best move for ${nextPuzzle.toMove === 'b' ? 'Black' : 'White'}`,
      );
    }
  }, []);

  const mergeRaceUpdate = useCallback(
    (incoming: RaceSummary, opts?: { preserveMyPlayer?: boolean; nextPuzzle?: PuzzlePayload | null }) => {
      setRace((prev) => {
        const mergedMyPlayer =
          incoming.myPlayer !== undefined
            ? incoming.myPlayer
            : opts?.preserveMyPlayer && prev?.myPlayer
              ? (incoming.players.find((p) => p.userId === prev.myPlayer?.userId) ?? prev.myPlayer)
              : prev?.myPlayer;
        const merged: RaceSummary = {
          ...incoming,
          myPlayer: mergedMyPlayer ?? null,
          currentPuzzle:
            opts?.nextPuzzle !== undefined
              ? opts.nextPuzzle
              : incoming.currentPuzzle !== undefined
                ? incoming.currentPuzzle
                : prev?.currentPuzzle ?? null,
        };
        return merged;
      });
    },
    [],
  );

  // ---- Lobby list loader ----
  const refreshLobby = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const res = await listRaces({ isGuest, signal });
        if (signal?.aborted || !mountedRef.current) return;
        setOpenRaces(Array.isArray(res.races) ? res.races : []);
        setError(null);
      } catch (err: unknown) {
        if (signal?.aborted || !mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to load Puzzle Races');
      } finally {
        if (!signal?.aborted && mountedRef.current) {
          setLobbyLoading(false);
        }
      }
    },
    [isGuest],
  );

  useEffect(() => {
    if (raceId) return;
    setLobbyLoading(true);
    setRace(null);
    setPuzzle(null);
    setError(null);

    const controller = new AbortController();
    void refreshLobby(controller.signal);
    const pollId = window.setInterval(() => {
      if (mountedRef.current) {
        void refreshLobby();
      }
    }, 5000);

    return () => {
      controller.abort();
      window.clearInterval(pollId);
    };
  }, [raceId, refreshLobby]);

  // ---- Race room initial fetch ----
  const refreshRoom = useCallback(
    async (targetRaceId: string, signal?: AbortSignal, allowResetBoard = false) => {
      try {
        const res = await getRace(targetRaceId, { isGuest, signal });
        if (signal?.aborted || !mountedRef.current) return;
        setRace(res.race);
        if (res.currentPuzzle !== undefined) {
          applyPuzzleIfChanged(res.currentPuzzle, allowResetBoard);
        }
        setError(null);
      } catch (err: unknown) {
        if (signal?.aborted || !mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to load Puzzle Race');
      } finally {
        if (!signal?.aborted && mountedRef.current) {
          setRoomLoading(false);
        }
      }
    },
    [isGuest, applyPuzzleIfChanged],
  );

  useEffect(() => {
    if (!raceId) return;
    setRoomLoading(true);
    setError(null);
    setPuzzle(null);
    setPlyIndex(0);
    setFlash(null);
    setStatusMessage('');
    finishingRef.current = false;
    lastCountdownFetchAtRef.current = 0;
    lastMissingPuzzleFetchAtRef.current = 0;

    const controller = new AbortController();
    void refreshRoom(raceId, controller.signal, true);

    return () => {
      controller.abort();
    };
  }, [raceId, refreshRoom]);

  // ---- Live WebSocket subscription (`racer.watch` + `scidb:racer-event`) & polling fallback ----
  useEffect(() => {
    if (!raceId || accountLoading) return;
    const { socket, release } = acquireSharedPlaySocket();
    socket.watchRacer(raceId);

    const onRacerDomEvent = (ev: Event) => {
      if (!mountedRef.current) return;
      const custom = ev as CustomEvent<RacerWsEvent>;
      const payload = custom.detail;
      if (!payload || typeof payload !== 'object') return;
      const evRaceId =
        typeof payload.raceId === 'string'
          ? payload.raceId
          : payload.race && typeof payload.race === 'object' && typeof payload.race.id === 'string'
            ? String(payload.race.id)
            : '';
      if (evRaceId && evRaceId !== raceId) return;

      if (payload.race && typeof payload.race === 'object') {
        const prevStatus = raceRef.current?.status;
        const normalized = normalizeRaceSummary(payload.race);
        if (payload.type === 'racer.finish') {
          normalized.status = 'finished';
        }
        mergeRaceUpdate(normalized, { preserveMyPlayer: true });
        if (normalized.currentPuzzle) {
          applyPuzzleIfChanged(normalized.currentPuzzle);
        } else if (
          !puzzleIdRef.current &&
          (normalized.status === 'racing' ||
            (normalized.status === 'countdown' && prevStatus === 'lobby'))
        ) {
          // Public WS frames omit per-player currentPuzzle; fetch our active puzzle on
          // lobby->countdown, lobby->racing, and countdown->racing transitions.
          lastMissingPuzzleFetchAtRef.current = Date.now();
          void refreshRoom(raceId);
        }
      } else {
        void refreshRoom(raceId);
      }
    };

    window.addEventListener(RACER_WS_DOM_EVENT, onRacerDomEvent);

    const pollId = window.setInterval(() => {
      if (!mountedRef.current) return;
      const cur = raceRef.current;
      if (!cur || cur.status === 'finished') return;
      // Poll gently in lobby/countdown, when WS is disconnected, or when a joined
      // racer in status === 'racing' still has no currentPuzzle loaded.
      if (
        cur.status !== 'racing' ||
        !socket.connected ||
        (needsPuzzleRef.current && !puzzleIdRef.current)
      ) {
        void refreshRoom(raceId);
      }
    }, 2500);

    return () => {
      window.removeEventListener(RACER_WS_DOM_EVENT, onRacerDomEvent);
      window.clearInterval(pollId);
      socket.unwatchRacer(raceId);
      release();
    };
  }, [raceId, accountLoading, mergeRaceUpdate, applyPuzzleIfChanged, refreshRoom]);

  // ---- Countdown & 90s live timer tick ----
  const finalizeCurrentRace = useCallback(
    async (targetRaceId: string) => {
      if (finishingRef.current) return;
      finishingRef.current = true;
      try {
        const res = await finishRace(targetRaceId, { isGuest });
        if (!mountedRef.current) return;
        setRace(res.race);
      } catch {
        // Fallback: refresh room state in case another player already finalized it.
        if (mountedRef.current) {
          void refreshRoom(targetRaceId);
        }
      }
    },
    [isGuest, refreshRoom],
  );

  const raceStatus = race?.status;
  const startsAtMs = toRaceEpochMs(race?.startsAt);
  const endsAtMs = toRaceEpochMs(race?.endsAt);

  useEffect(() => {
    if (!raceId || (raceStatus !== 'countdown' && raceStatus !== 'racing')) return;
    setNowMs(Date.now());
    const tickId = window.setInterval(() => {
      const now = Date.now();
      setNowMs(now);

      if (raceStatus === 'countdown' && startsAtMs && now >= startsAtMs) {
        // Retry every 500ms while still in 'countdown' rather than permanently latching once,
        // so a slightly-ahead client clock recovers cleanly once the server flips to 'racing'.
        if (now - lastCountdownFetchAtRef.current >= 500) {
          lastCountdownFetchAtRef.current = now;
          void refreshRoom(raceId);
        }
      }

      if (endsAtMs && now >= endsAtMs && !finishingRef.current) {
        void finalizeCurrentRace(raceId);
      }
    }, 100);

    return () => {
      window.clearInterval(tickId);
    };
  }, [raceId, raceStatus, startsAtMs, endsAtMs, refreshRoom, finalizeCurrentRace]);

  const effectiveStatus = useMemo(() => {
    if (!race) return 'lobby' as const;
    if (race.status === 'finished') return 'finished' as const;
    if (race.status === 'countdown') {
      if (startsAtMs && nowMs >= startsAtMs) return 'racing' as const;
      return 'countdown' as const;
    }
    return race.status;
  }, [race, startsAtMs, nowMs]);

  const countdownSec = useMemo(() => {
    if (effectiveStatus !== 'countdown' || !startsAtMs) return 3;
    const leftMs = Math.max(0, startsAtMs - nowMs);
    return Math.max(1, Math.ceil(leftMs / 1000));
  }, [effectiveStatus, startsAtMs, nowMs]);

  const remainingMs = useMemo(() => {
    if (!race) return 90_000;
    if (effectiveStatus === 'finished') return 0;
    if (endsAtMs) {
      return Math.max(0, endsAtMs - nowMs);
    }
    return Math.max(0, (race.durationSec || 90) * 1000);
  }, [race, effectiveStatus, endsAtMs, nowMs]);

  const myPlayer = useMemo(
    () => resolveMyPlayer(race, currentUser),
    [race, currentUser],
  );
  const isJoined = Boolean(myPlayer);
  const hasRemainingPuzzles = Boolean(
    myPlayer && race && myPlayer.puzzleIndex < (race.totalPuzzles || 60),
  );
  needsPuzzleRef.current = Boolean(
    isJoined && hasRemainingPuzzles && effectiveStatus === 'racing',
  );

  // Guard: if a joined, non-finished player enters 'racing' with puzzle === null
  // (e.g. WS racer.state omitted currentPuzzle), immediately fetch our active puzzle.
  useEffect(() => {
    if (!raceId || effectiveStatus !== 'racing' || !isJoined || !hasRemainingPuzzles || puzzle || roomLoading) {
      return;
    }
    const now = Date.now();
    if (now - lastMissingPuzzleFetchAtRef.current < 400) return;
    lastMissingPuzzleFetchAtRef.current = now;
    void refreshRoom(raceId);
  }, [raceId, effectiveStatus, isJoined, hasRemainingPuzzles, puzzle, roomLoading, refreshRoom]);

  const isHost = Boolean(
    race &&
      (myPlayer?.isHost ||
        (currentUser?.id && race.hostId === currentUser.id) ||
        isLocalPlayer(race.hostId)),
  );

  const sortedPlayers = useMemo(
    () => sortRacePlayers(race?.players ?? []),
    [race?.players],
  );

  const inviteUrl = useMemo(() => {
    if (!raceId) return '';
    const path = `/puzzles/racer/${encodeURIComponent(raceId)}`;
    if (typeof window !== 'undefined' && window.location?.origin) {
      return `${window.location.origin}${path}`;
    }
    return path;
  }, [raceId]);

  // ---- Actions ----
  const handleCreateRace = useCallback(async () => {
    if (creating) return;
    setCreating(true);
    setError(null);
    try {
      const res = await createRace({ durationSec: 90, isPublic: true }, { isGuest });
      if (!mountedRef.current) return;
      onNavigate(`/puzzles/racer/${encodeURIComponent(res.race.id)}`);
    } catch (err: unknown) {
      if (!mountedRef.current) return;
      setError(err instanceof Error ? err.message : 'Failed to create Puzzle Race');
    } finally {
      if (mountedRef.current) setCreating(false);
    }
  }, [creating, isGuest, onNavigate]);

  const handleJoinRace = useCallback(async () => {
    if (!raceId || joining) return;
    setJoining(true);
    setError(null);
    try {
      const res = await joinRace(raceId, { isGuest });
      if (!mountedRef.current) return;
      setRace(res.race);
      if (res.currentPuzzle) {
        applyPuzzleIfChanged(res.currentPuzzle, true);
      }
    } catch (err: unknown) {
      if (!mountedRef.current) return;
      setError(err instanceof Error ? err.message : 'Failed to join race');
    } finally {
      if (mountedRef.current) setJoining(false);
    }
  }, [raceId, joining, isGuest, applyPuzzleIfChanged]);

  const handleStartRace = useCallback(async () => {
    if (!raceId || starting) return;
    setStarting(true);
    setError(null);
    lastCountdownFetchAtRef.current = 0;
    lastMissingPuzzleFetchAtRef.current = 0;
    finishingRef.current = false;
    try {
      const res = await startRace(raceId, { isGuest });
      if (!mountedRef.current) return;
      setRace(res.race);
      setNowMs(Date.now());
      if (res.currentPuzzle) {
        applyPuzzleIfChanged(res.currentPuzzle, true);
      }
    } catch (err: unknown) {
      if (!mountedRef.current) return;
      setError(err instanceof Error ? err.message : 'Failed to start race');
    } finally {
      if (mountedRef.current) setStarting(false);
    }
  }, [raceId, starting, isGuest, applyPuzzleIfChanged]);

  const handleCopyInvite = useCallback(async () => {
    if (!inviteUrl) return;
    try {
      if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(inviteUrl);
      }
    } catch {
      // Ignore clipboard permission errors in restricted environments.
    }
    if (!mountedRef.current) return;
    setCopiedInvite(true);
    if (copyTimerRef.current !== null) {
      window.clearTimeout(copyTimerRef.current);
    }
    copyTimerRef.current = window.setTimeout(() => {
      if (mountedRef.current) setCopiedInvite(false);
      copyTimerRef.current = null;
    }, 2000);
  }, [inviteUrl]);

  const handleBoardReady = useCallback((api: ChessBoardHandle) => {
    boardApiRef.current = api;
  }, []);

  const handleMove = useCallback(
    (uci: string) => {
      if (
        !raceId ||
        !race ||
        !puzzle ||
        effectiveStatus !== 'racing' ||
        !isJoined ||
        submitting ||
        finishingRef.current
      ) {
        boardApiRef.current?.rollbackLastMove();
        return;
      }

      const prevScore = myPlayer?.score ?? 0;
      const activePly = plyIndex;
      setSubmitting(true);
      setError(null);

      void submitRaceStep(raceId, { uci, plyIndex: activePly }, { isGuest })
        .then(async (res) => {
          if (!mountedRef.current) return;

          if (res.race) {
            mergeRaceUpdate(res.race, {
              preserveMyPlayer: true,
              nextPuzzle: res.nextPuzzle,
            });
          }

          if (res.correct) {
            if (res.complete) {
              const updatedSelf = resolveMyPlayer(res.race, currentUser);
              const delta = Math.max(1, (updatedSelf?.score ?? prevScore + 1) - prevScore);
              triggerFlash('bonus', `+${delta} pt${delta > 1 ? 's' : ''}`);
              setStatusMessage(`Solved! +${delta} point${delta > 1 ? 's' : ''}`);

              if (res.race?.status === 'finished') {
                return;
              }
              if (res.nextPuzzle) {
                applyPuzzleIfChanged(res.nextPuzzle, true);
              } else {
                await refreshRoom(raceId, undefined, true);
              }
            } else {
              setPlyIndex(res.nextPlyIndex);
              setStatusMessage('Good move! Keep going…');
              if (res.replyUci && boardApiRef.current) {
                const applied = boardApiRef.current.applyExternalMove(
                  res.replyUci,
                  res.fenAfter ?? undefined,
                  res.replySan ?? undefined,
                );
                if (!applied) {
                  boardApiRef.current.applyExternalMove(res.replyUci);
                }
              }
            }
          } else {
            boardApiRef.current?.rollbackLastMove();
            triggerFlash('penalty', 'Miss!');
            setStatusMessage('Missed — combo reset, advancing to next puzzle');

            if (res.race?.status === 'finished') {
              return;
            }
            if (res.nextPuzzle) {
              applyPuzzleIfChanged(res.nextPuzzle, true);
            } else {
              await refreshRoom(raceId, undefined, true);
            }
          }
        })
        .catch((err: unknown) => {
          if (!mountedRef.current) return;
          boardApiRef.current?.rollbackLastMove();
          setError(err instanceof Error ? err.message : 'Failed to submit move');
        })
        .finally(() => {
          if (mountedRef.current) setSubmitting(false);
        });
    },
    [
      raceId,
      race,
      puzzle,
      effectiveStatus,
      isJoined,
      submitting,
      myPlayer?.score,
      plyIndex,
      isGuest,
      mergeRaceUpdate,
      currentUser,
      triggerFlash,
      applyPuzzleIfChanged,
      refreshRoom,
    ],
  );

  const handleSkip = useCallback(async () => {
    if (!raceId || !isJoined || myPlayer?.skipped || skipping || submitting) return;
    setSkipping(true);
    setError(null);
    try {
      const res = await skipRacePuzzle(raceId, { isGuest });
      if (!mountedRef.current) return;
      mergeRaceUpdate(res.race, {
        preserveMyPlayer: true,
        nextPuzzle: res.nextPuzzle,
      });
      if (res.nextPuzzle) {
        applyPuzzleIfChanged(res.nextPuzzle, true);
      }
      setStatusMessage('Puzzle skipped (0 skips remaining)');
    } catch (err: unknown) {
      if (!mountedRef.current) return;
      setError(err instanceof Error ? err.message : 'Could not skip puzzle');
    } finally {
      if (mountedRef.current) setSkipping(false);
    }
  }, [
    raceId,
    isJoined,
    myPlayer?.skipped,
    skipping,
    submitting,
    isGuest,
    mergeRaceUpdate,
    applyPuzzleIfChanged,
  ]);

  // ---- Shared Live Race Track renderer ----
  const renderRaceTrack = () => {
    if (!race) return null;
    const leaderScore = sortedPlayers.reduce((m, p) => Math.max(m, p.score), 0);
    const trackScale = Math.max(15, Math.min(race.totalPuzzles || 60, Math.max(20, leaderScore + 5)));

    return (
      <section
        className="puzzle-card racer-track-card"
        aria-label="Live race track"
        data-testid="racer-track"
      >
        <div className="racer-track-head">
          <h3 className="puzzle-card-title" style={{ margin: 0 }}>
            🏁 Live Race Track
          </h3>
          <span className="racer-track-meta">
            {sortedPlayers.length} {sortedPlayers.length === 1 ? 'racer' : 'racers'} ·{' '}
            {race.totalPuzzles || 60} puzzles
          </span>
        </div>

        <div className="racer-lanes">
          {sortedPlayers.map((player, idx) => {
            const isSelf = myPlayer?.userId === player.userId;
            const pct = Math.min(100, Math.max(0, Math.round((player.score / trackScale) * 100)));
            const mult = player.combo >= 12 ? 3 : player.combo >= 5 ? 2 : 1;

            return (
              <div
                key={player.userId}
                className={`racer-lane${isSelf ? ' is-self' : ''}`}
                data-testid={`racer-lane-${player.userId}`}
              >
                <div className="racer-lane-header">
                  <span className="racer-lane-name">
                    <span className="racer-lane-rank">
                      {idx < 3 ? MEDALS[idx] : `#${idx + 1}`}
                    </span>
                    <strong>{player.username}</strong>
                    {isSelf && <span className="racer-you-pill">You</span>}
                    {player.isHost && <span className="racer-host-pill">Host</span>}
                  </span>
                  <span className="racer-lane-stats">
                    {player.combo >= 2 && (
                      <span
                        className={`racer-combo-pill${mult > 1 ? ' hot' : ''}`}
                        data-testid={`racer-combo-${player.userId}`}
                      >
                        🔥 {player.combo}
                        {mult > 1 ? ` (×${mult})` : ''}
                      </span>
                    )}
                    <strong className="racer-lane-score" data-testid={`racer-score-${player.userId}`}>
                      {player.score}
                    </strong>
                  </span>
                </div>

                <div className="racer-track-bar" aria-label={`${player.username} progress: ${player.score} points`}>
                  <div className="racer-track-fill" style={{ width: `${pct}%` }} />
                  <span
                    className="racer-track-marker"
                    style={{ left: `calc(${pct}% - ${pct > 90 ? 18 : 8}px)` }}
                    aria-hidden="true"
                  >
                    ♞
                  </span>
                  <span className="racer-track-flag" aria-hidden="true">
                    🏁
                  </span>
                </div>
              </div>
            );
          })}
        </div>
      </section>
    );
  };

  // =========================================================================
  // VIEW 1: RACER LOBBY (`/puzzles/racer`)
  // =========================================================================
  if (!raceId) {
    return (
      <div className="puzzles-workspace" data-testid="puzzle-racer-lobby">
        <div className="puzzles-board-col">
          <div className="puzzle-card puzzle-run-hero">
            <h2>🏁 Puzzle Racer</h2>
            <p>
              Race head-to-head against friends — or sprint solo — through 60 escalating tactical
              puzzles in 90 seconds. Chain solves to ignite combo multipliers (+2 pts at 5+, +3 pts
              at 12+) with 1 free skip per race!
            </p>
            <div className="puzzle-kpi-row">
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Sprint Clock</span>
                <span className="puzzle-kpi-value">1:30</span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Puzzles</span>
                <span className="puzzle-kpi-value">60</span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Free Skips</span>
                <span className="puzzle-kpi-value accent">1</span>
              </div>
            </div>

            {error && (
              <div className="puzzle-error-banner" role="alert">
                <span>{error}</span>
              </div>
            )}

            <div className="puzzle-guest-cta-actions">
              <button
                type="button"
                className="puzzle-btn puzzle-btn-primary puzzle-btn-lg"
                data-testid="racer-create-btn"
                disabled={creating}
                onClick={() => void handleCreateRace()}
              >
                {creating ? 'Creating Race…' : '🏁 Create a Race'}
              </button>
              {!currentUser && onOpenAuth && (
                <button
                  type="button"
                  className="puzzle-btn"
                  onClick={() => onOpenAuth('login')}
                >
                  Sign in for named standings
                </button>
              )}
            </div>
          </div>
        </div>

        <aside className="puzzles-sidebar" aria-label="Open puzzle races">
          <section className="puzzle-card" data-testid="racer-lobby-list">
            <div className="puzzle-section-heading">
              <h3>Active &amp; Open Races</h3>
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => void refreshLobby()}
              >
                ↻ Refresh
              </button>
            </div>

            {lobbyLoading && openRaces.length === 0 ? (
              <div className="puzzle-empty">Loading open races…</div>
            ) : openRaces.length === 0 ? (
              <div className="puzzle-empty">
                No active public races right now. Click <strong>Create a Race</strong> to start one!
              </div>
            ) : (
              <ul className="racer-open-list">
                {openRaces.map((r) => (
                  <li key={r.id} className="racer-open-row" data-testid={`racer-open-${r.id}`}>
                    <div className="racer-open-info">
                      <div className="racer-open-title">
                        <strong>{r.hostUsername}&rsquo;s Race</strong>
                        <span className={`racer-status-pill status-${r.status}`}>
                          {r.status === 'lobby'
                            ? 'Open'
                            : r.status === 'countdown'
                              ? 'Starting'
                              : r.status === 'racing'
                                ? 'Live'
                                : 'Finished'}
                        </span>
                      </div>
                      <div className="racer-open-meta">
                        <span>
                          {r.players.length} {r.players.length === 1 ? 'player' : 'players'}
                        </span>
                        <span>·</span>
                        <span>{r.durationSec}s</span>
                      </div>
                    </div>
                    <button
                      type="button"
                      className="puzzle-btn puzzle-btn-primary"
                      onClick={() => onNavigate(`/puzzles/racer/${encodeURIComponent(r.id)}`)}
                    >
                      {r.status === 'lobby' ? 'Join' : 'Watch'}
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </aside>
      </div>
    );
  }

  // =========================================================================
  // LOADING / ERROR GUARD FOR RACE ROOM
  // =========================================================================
  if (roomLoading && !race) {
    return (
      <div className="puzzle-card puzzle-loading" role="status" data-testid="racer-loading">
        Loading Puzzle Race…
      </div>
    );
  }

  if (!race) {
    return (
      <div className="puzzle-card" data-testid="racer-not-found">
        <div className="puzzle-error-banner" role="alert">
          <span>{error || 'Puzzle race not found.'}</span>
          <button
            type="button"
            className="puzzle-btn"
            onClick={() => onNavigate('/puzzles/racer')}
          >
            Back to Racer Lobby
          </button>
        </div>
      </div>
    );
  }

  // =========================================================================
  // VIEW 2: RACE ROOM LOBBY (`status === 'lobby'`)
  // =========================================================================
  if (effectiveStatus === 'lobby') {
    return (
      <div className="puzzles-workspace" data-testid="puzzle-racer-room-lobby">
        <div className="puzzles-board-col">
          <section className="puzzle-card puzzle-run-hero">
            <div className="puzzle-section-heading">
              <h2>🏁 Race Lobby</h2>
              <span className="racer-status-pill status-lobby">Waiting to Start</span>
            </div>
            <p>
              Share the invite link below with friends, or click <strong>Start Race</strong> right
              away to sprint solo!
            </p>

            <div className="racer-invite-box">
              <label htmlFor="racer-invite-input" className="puzzle-card-title" style={{ margin: 0 }}>
                Invite Link
              </label>
              <div className="racer-invite-row">
                <input
                  id="racer-invite-input"
                  data-testid="racer-invite-input"
                  type="text"
                  className="racer-invite-input"
                  readOnly
                  value={inviteUrl}
                  onFocus={(e) => e.currentTarget.select()}
                />
                <button
                  type="button"
                  className="puzzle-btn"
                  data-testid="racer-copy-invite-btn"
                  onClick={() => void handleCopyInvite()}
                >
                  {copiedInvite ? '✓ Copied' : 'Copy Link'}
                </button>
              </div>
            </div>

            {error && (
              <div className="puzzle-error-banner" role="alert">
                <span>{error}</span>
              </div>
            )}

            <div className="puzzle-guest-cta-actions">
              {!isJoined && (
                <button
                  type="button"
                  className="puzzle-btn puzzle-btn-primary puzzle-btn-lg"
                  data-testid="racer-join-btn"
                  disabled={joining}
                  onClick={() => void handleJoinRace()}
                >
                  {joining ? 'Joining…' : 'Join Race'}
                </button>
              )}
              {isHost && (
                <button
                  type="button"
                  className="puzzle-btn puzzle-btn-primary puzzle-btn-lg"
                  data-testid="racer-start-btn"
                  disabled={starting || race.players.length < 1}
                  onClick={() => void handleStartRace()}
                >
                  {starting ? 'Starting…' : '🚦 Start Race'}
                </button>
              )}
              {isJoined && !isHost && (
                <span className="racer-waiting-note" role="status">
                  Waiting for <strong>{race.hostUsername}</strong> to start the race…
                </span>
              )}
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onNavigate('/puzzles/racer')}
              >
                ← All Races
              </button>
            </div>
          </section>
        </div>

        <aside className="puzzles-sidebar" aria-label="Joined racers">
          <section className="puzzle-card" data-testid="racer-players-list">
            <div className="puzzle-section-heading">
              <h3>Racers ({race.players.length})</h3>
              <span className="puzzle-setup-chip">{race.durationSec}s sprint</span>
            </div>
            {race.players.length === 0 ? (
              <div className="puzzle-empty">No players joined yet.</div>
            ) : (
              <ul className="racer-roster-list">
                {race.players.map((p) => (
                  <li key={p.userId} className="racer-roster-item">
                    <span className="racer-roster-name">
                      <span aria-hidden="true">♞</span>
                      <strong>{p.username}</strong>
                      {p.isHost && <span className="racer-host-pill">Host</span>}
                      {myPlayer?.userId === p.userId && (
                        <span className="racer-you-pill">You</span>
                      )}
                    </span>
                    <span className="racer-ready-badge">Ready</span>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </aside>
      </div>
    );
  }

  // =========================================================================
  // VIEW 3: PODIUM STANDINGS (`status === 'finished'`)
  // =========================================================================
  if (effectiveStatus === 'finished') {
    const podium = sortedPlayers.slice(0, 3);
    return (
      <div className="racer-finished-shell" data-testid="puzzle-racer-finished">
        <section className="puzzle-card puzzle-run-hero">
          <div className="puzzle-section-heading">
            <h2>🏆 Race Finished!</h2>
            <div className="puzzle-guest-cta-actions">
              <button
                type="button"
                className="puzzle-btn puzzle-btn-primary"
                data-testid="racer-again-btn"
                disabled={creating}
                onClick={() => void handleCreateRace()}
              >
                {creating ? 'Creating…' : '🏁 Race Again'}
              </button>
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onNavigate('/puzzles/racer')}
              >
                Back to Lobby
              </button>
            </div>
          </div>

          <div className="racer-podium-grid" data-testid="racer-podium">
            {podium.map((player, idx) => (
              <div
                key={player.userId}
                className={`racer-podium-card place-${idx + 1}${myPlayer?.userId === player.userId ? ' is-self' : ''}`}
              >
                <div className="racer-podium-medal" aria-hidden="true">
                  {MEDALS[idx]}
                </div>
                <div className="racer-podium-name">
                  {!isGuestUserId(player.userId) ? (
                    <button
                      type="button"
                      className="puzzle-link-btn"
                      onClick={() => onNavigate(`/@/${encodeURIComponent(player.username)}`)}
                    >
                      {player.username}
                    </button>
                  ) : (
                    <span>{player.username}</span>
                  )}
                </div>
                <div className="racer-podium-score">{player.score} pts</div>
                <div className="racer-podium-sub">
                  {player.solvedCount} solved · {player.mistakes} missed
                </div>
              </div>
            ))}
          </div>

          <div className="puzzle-table-wrap">
            <table className="puzzle-table">
              <thead>
                <tr>
                  <th>Rank</th>
                  <th>Player</th>
                  <th>Score</th>
                  <th>Solved</th>
                  <th>Mistakes</th>
                </tr>
              </thead>
              <tbody>
                {sortedPlayers.map((player, idx) => (
                  <tr key={player.userId}>
                    <td data-label="Rank">{idx < 3 ? MEDALS[idx] : `#${idx + 1}`}</td>
                    <td data-label="Player">
                      <strong>{player.username}</strong>
                      {myPlayer?.userId === player.userId ? ' (You)' : ''}
                    </td>
                    <td data-label="Score">
                      <strong>{player.score}</strong>
                    </td>
                    <td data-label="Solved">{player.solvedCount}</td>
                    <td data-label="Mistakes">{player.mistakes}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>

        {renderRaceTrack()}
      </div>
    );
  }

  // =========================================================================
  // VIEW 4: COUNTDOWN OVERLAY & ACTIVE RACING
  // =========================================================================
  return (
    <div className="racer-active-shell" data-testid="puzzle-racer-active">
      {renderRaceTrack()}

      {effectiveStatus === 'countdown' && (
        <div
          className="racer-countdown-overlay"
          role="status"
          aria-live="assertive"
          data-testid="racer-countdown-overlay"
        >
          <div className="racer-countdown-card">
            <div className="racer-countdown-label">Race Starting In</div>
            <div className="racer-countdown-number" data-testid="racer-countdown-number">
              {countdownSec}
            </div>
            <div className="racer-countdown-sub">Get ready to solve!</div>
          </div>
        </div>
      )}

      <div className="puzzles-workspace">
        <div className="puzzles-board-col">
          {!isJoined && (
            <div className="puzzle-hint-banner" role="status">
              👁 Spectating live race — watch the track update in real time!
            </div>
          )}

          {puzzle ? (
            <ChessBoard
              key={`${puzzle.id}-${boardKey}`}
              mode="play"
              myColor={puzzle.toMove}
              startFen={puzzle.fenAfterSetup}
              readOnly={submitting || !isJoined || effectiveStatus !== 'racing'}
              syncGlobalState={false}
              onPlayMove={handleMove}
              onBoardReady={handleBoardReady}
            />
          ) : (
            <div className="puzzle-card puzzle-loading" role="status">
              {effectiveStatus === 'countdown' ? 'Preparing first puzzle…' : 'Loading next puzzle…'}
            </div>
          )}
        </div>

        <aside className="puzzles-sidebar" aria-label="Puzzle Racer HUD">
          {/* Live Countdown Timer, Score & Combo */}
          <section className="puzzle-card storm-timer-card" aria-label="Race timer">
            <div>
              <div className="puzzle-kpi-label">Time Left</div>
              <div
                className={`storm-timer-readout ${remainingMs <= 15_000 ? 'low-time' : ''}`}
                data-testid="racer-timer"
              >
                {formatCountdown(remainingMs)}
              </div>
            </div>

            {flash && (
              <span
                key={flash.id}
                className={`storm-flash-badge ${flash.kind}`}
                data-testid="racer-flash"
                role="status"
              >
                {flash.text}
              </span>
            )}

            <div style={{ textAlign: 'right' }}>
              <div className="puzzle-kpi-label">Your Score</div>
              <div className="puzzle-kpi-value accent" data-testid="racer-my-score">
                {myPlayer?.score ?? 0}
              </div>
            </div>
          </section>

          <section className="puzzle-card racer-hud-stats">
            <div className="puzzle-kpi-row">
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Combo</span>
                <span className="puzzle-kpi-value good" data-testid="racer-my-combo">
                  🔥 {myPlayer?.combo ?? 0}
                </span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Puzzle</span>
                <span className="puzzle-kpi-value">
                  {(myPlayer?.puzzleIndex ?? 0) + 1}/{race.totalPuzzles || 60}
                </span>
              </div>
            </div>
          </section>

          {puzzle && (
            <div className="puzzle-turn-banner" role="status" aria-live="polite">
              <div className={`puzzle-turn-swatch side-${puzzle.toMove}`} aria-hidden="true">
                {puzzle.toMove === 'w' ? '♔' : '♚'}
              </div>
              <div className="puzzle-turn-copy">
                <p className="puzzle-turn-title">
                  {statusMessage ||
                    `Find the best move for ${puzzle.toMove === 'b' ? 'Black' : 'White'}`}
                </p>
                <div className="puzzle-turn-sub">
                  {puzzle.setupMove && (
                    <span className="puzzle-setup-chip">
                      Setup: {formatSetupMove(puzzle.setupMove)}
                    </span>
                  )}
                  <span className="puzzle-setup-chip">Rating {puzzle.rating}</span>
                </div>
              </div>
            </div>
          )}

          {error && (
            <div className="puzzle-error-banner" role="alert">
              <span>{error}</span>
            </div>
          )}

          <div className="puzzle-card racer-controls-card">
            {isJoined && (
              <button
                type="button"
                className="puzzle-btn puzzle-btn-full"
                data-testid="racer-skip-btn"
                disabled={Boolean(myPlayer?.skipped) || skipping || submitting || effectiveStatus !== 'racing'}
                onClick={() => void handleSkip()}
              >
                {myPlayer?.skipped
                  ? 'Skip Used (0 left)'
                  : skipping
                    ? 'Skipping…'
                    : '⏭ Skip (1 free)'}
              </button>
            )}
            {isHost && (
              <button
                type="button"
                className="puzzle-btn puzzle-btn-full"
                data-testid="racer-finish-btn"
                onClick={() => void finalizeCurrentRace(race.id)}
              >
                Finish Race
              </button>
            )}
          </div>
        </aside>
      </div>
    </div>
  );
}

export default PuzzleRacer;
