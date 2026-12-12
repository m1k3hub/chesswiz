import { useCallback, useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayChallenge } from '@/types';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, navigateToRoute } from './playRouting';

const api = createApiClient();

export interface ChallengePageProps {
  challengeId: string;
}

/**
 * ChallengePage — direct Friend Challenge view (`/challenge/:id`).
 *
 * - For the challenger: shows shareable link with 1-click Copy + Cancel, and
 *   auto-transitions into `/game/:matchId` when the friend accepts (via WS
 *   `match.paired` or fallback poll).
 * - For the invitee: shows challenger name, rating, time control, variant, and
 *   a prominent Accept Challenge button.
 * - Handles Expired / Cancelled / Accepted / Not Found cleanly.
 */
export default function ChallengePage({ challengeId }: ChallengePageProps) {
  const [challenge, setChallenge] = useState<PlayChallenge | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const mountedRef = useRef(true);
  const toast = window.ScidbWorkspace?.toast || console.log;

  const fetchChallenge = useCallback(async (silent = false) => {
    if (!silent) {
      setLoading(true);
      setError(null);
    }
    try {
      const data = await api.getChallenge(challengeId);
      if (!mountedRef.current) return;
      setChallenge(data);
      if (data.status === 'accepted' && data.matchId) {
        const store = useWorkspaceStore.getState();
        store.setActiveChallenge(null);
        if (isLocalPlayer(data.challenger.id)) {
          navigateToRoute({ kind: 'game', matchId: data.matchId });
        }
      }
    } catch (e) {
      if (!mountedRef.current) return;
      if (!silent) {
        setError(e instanceof Error ? e.message : String(e));
      }
    } finally {
      if (mountedRef.current && !silent) setLoading(false);
    }
  }, [challengeId]);

  useEffect(() => {
    mountedRef.current = true;
    void fetchChallenge(false);
    return () => {
      mountedRef.current = false;
    };
  }, [fetchChallenge]);

  // Light fallback poll while waiting as challenger in case a WS message was missed.
  const isWaitingAsOwner =
    Boolean(challenge) &&
    challenge!.status === 'open' &&
    isLocalPlayer(challenge!.challenger.id);

  useEffect(() => {
    if (!isWaitingAsOwner) return;
    const timer = window.setInterval(() => {
      void fetchChallenge(true);
    }, 3000);
    return () => window.clearInterval(timer);
  }, [isWaitingAsOwner, fetchChallenge]);

  const shareUrl =
    typeof window !== 'undefined'
      ? `${window.location.origin}/challenge/${encodeURIComponent(challengeId)}`
      : `/challenge/${encodeURIComponent(challengeId)}`;

  const handleCopy = async () => {
    try {
      if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(shareUrl);
      }
      setCopied(true);
      toast('Challenge link copied to clipboard', 'success');
      window.setTimeout(() => {
        if (mountedRef.current) setCopied(false);
      }, 2000);
    } catch {
      toast('Copy failed — select and copy the URL manually', 'warning');
    }
  };

  const handleAccept = async () => {
    if (busy || !challenge) return;
    setBusy(true);
    setError(null);
    try {
      const match = await api.acceptChallenge(challenge.id);
      const store = useWorkspaceStore.getState();
      store.setActiveChallenge(null);
      store.setActiveMatch(match);
      store.setActiveMatchMoves([]);
      navigateToRoute({ kind: 'game', matchId: match.id });
      toast('Challenge accepted — game starting!', 'success');
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setError(msg);
      toast(`Could not accept challenge: ${msg}`, 'warning');
    } finally {
      if (mountedRef.current) setBusy(false);
    }
  };

  const handleCancel = async () => {
    if (busy || !challenge) return;
    setBusy(true);
    setError(null);
    try {
      await api.cancelChallenge(challenge.id);
      useWorkspaceStore.getState().setActiveChallenge(null);
      toast('Challenge cancelled', 'neutral');
      navigateToRoute({ kind: 'play' });
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setError(msg);
      toast(`Could not cancel challenge: ${msg}`, 'warning');
    } finally {
      if (mountedRef.current) setBusy(false);
    }
  };

  const handleDecline = async () => {
    if (busy || !challenge) return;
    if (!challenge.targetUserId && !challenge.targetUsername) {
      backToLobby();
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await api.declineChallenge(challenge.id);
      useWorkspaceStore.getState().removeIncomingChallenge(challenge.id);
      toast('Challenge declined', 'neutral');
      navigateToRoute({ kind: 'play' });
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setError(msg);
      toast(`Could not decline challenge: ${msg}`, 'warning');
    } finally {
      if (mountedRef.current) setBusy(false);
    }
  };

  const backToLobby = () => {
    navigateToRoute({ kind: 'play' });
  };

  if (loading) {
    return (
      <div className="challenge-page">
        <div className="challenge-card">
          <span className="eyebrow">FRIEND CHALLENGE</span>
          <h3>Loading challenge…</h3>
        </div>
      </div>
    );
  }

  if (!challenge) {
    return (
      <div className="challenge-page">
        <div className="challenge-card">
          <span className="eyebrow">FRIEND CHALLENGE</span>
          <h3>Challenge unavailable</h3>
          <p className="challenge-notice">
            {error || 'This challenge link could not be found or has expired.'}
          </p>
          <div className="challenge-actions">
            <button type="button" className="primary-btn" onClick={backToLobby}>
              Back to Play Lobby
            </button>
          </div>
        </div>
      </div>
    );
  }

  const isOwner = isLocalPlayer(challenge.challenger.id);
  const opponentColorLabel =
    challenge.color === 'white'
      ? 'Black'
      : challenge.color === 'black'
        ? 'White'
        : 'Random';

  return (
    <div className="challenge-page">
      <div className="challenge-card">
        <span className="eyebrow">FRIEND CHALLENGE</span>
        <h3>
          {isOwner
            ? 'Challenge a friend'
            : `${challenge.challenger.name} challenges you!`}
        </h3>

        <div className="challenge-details">
          <div className="challenge-detail-item">
            <span>Challenger</span>
            <strong>
              {challenge.challenger.name} ({challenge.challenger.rating})
            </strong>
          </div>
          <div className="challenge-detail-item">
            <span>Time control</span>
            <strong>{formatTimeControlLabel(challenge.timeControl)}</strong>
          </div>
          <div className="challenge-detail-item">
            <span>Variant</span>
            <strong>{challenge.variant === 'chess960' ? 'Chess960' : 'Standard'}</strong>
          </div>
          <div className="challenge-detail-item">
            <span>Mode</span>
            <strong>{challenge.rated ? 'Rated' : 'Casual'}</strong>
          </div>
          <div className="challenge-detail-item">
            <span>{isOwner ? 'Your side' : 'You play'}</span>
            <strong>
              {isOwner
                ? challenge.color.charAt(0).toUpperCase() + challenge.color.slice(1)
                : opponentColorLabel}
            </strong>
          </div>
        </div>

        {error && (
          <div className="play-inline-error" role="alert">
            {error}
          </div>
        )}

        {challenge.status === 'expired' && (
          <div className="challenge-status-box expired">
            <strong>Challenge expired</strong>
            <p>Friend challenge links expire after 15 minutes.</p>
            <button type="button" className="primary-btn" onClick={backToLobby}>
              Back to Play Lobby
            </button>
          </div>
        )}

        {challenge.status === 'cancelled' && (
          <div className="challenge-status-box cancelled">
            <strong>Challenge cancelled</strong>
            <p>The challenger cancelled this invitation.</p>
            <button type="button" className="primary-btn" onClick={backToLobby}>
              Back to Play Lobby
            </button>
          </div>
        )}

        {challenge.status === 'declined' && (
          <div className="challenge-status-box cancelled">
            <strong>Challenge declined</strong>
            <p>This direct challenge was declined.</p>
            <button type="button" className="primary-btn" onClick={backToLobby}>
              Back to Play Lobby
            </button>
          </div>
        )}

        {challenge.status === 'accepted' && (
          <div className="challenge-status-box accepted">
            <strong>Challenge already accepted</strong>
            <p>This game is already underway.</p>
            <div className="challenge-actions">
              {challenge.matchId && (
                <button
                  type="button"
                  className="primary-btn"
                  onClick={() => navigateToRoute({ kind: 'game', matchId: challenge.matchId! })}
                >
                  Open Game
                </button>
              )}
              <button type="button" className="ghost-btn" onClick={backToLobby}>
                Back to Play Lobby
              </button>
            </div>
          </div>
        )}

        {challenge.status === 'open' && isOwner && (
          <div className="challenge-share-section">
            <p className="challenge-waiting-note">
              <span className="pool-pulse-dot" aria-hidden="true" />
              Share this link with your friend — the game starts automatically when they accept.
            </p>
            <div className="challenge-link-row">
              <input
                type="text"
                readOnly
                aria-label="Challenge link"
                value={shareUrl}
                onFocus={(e) => e.currentTarget.select()}
              />
              <button
                type="button"
                className="primary-btn copy-link-btn"
                onClick={() => void handleCopy()}
              >
                {copied ? 'Copied!' : 'Copy link'}
              </button>
            </div>
            <div className="challenge-actions">
              <button
                type="button"
                className="ghost-btn"
                onClick={() => void handleCancel()}
                disabled={busy}
              >
                Cancel challenge
              </button>
              <button type="button" className="ghost-btn" onClick={backToLobby}>
                Back to Lobby
              </button>
            </div>
          </div>
        )}

        {challenge.status === 'open' && !isOwner && (
          <div className="challenge-actions accept-actions">
            <button
              type="button"
              className="primary-btn accept-challenge-btn"
              onClick={() => void handleAccept()}
              disabled={busy}
            >
              {busy ? 'Joining…' : 'Accept Challenge'}
            </button>
            <button
              type="button"
              className="ghost-btn"
              onClick={() => void handleDecline()}
              disabled={busy}
            >
              Decline / Lobby
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
