import { useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import { isAuthEnabled } from '@/config';
import { useAuth } from '@/features/auth/AuthProvider';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayChallenge, PlayVariant } from '@/types';
import { classifyTimeControlKind, navigateToRoute } from './playRouting';

const api = createApiClient();

const MINUTE_STEPS = [0.5, 1, 2, 3, 5, 10, 15, 20, 30, 45, 60] as const;
const INCREMENT_STEPS = [0, 1, 2, 3, 5, 10, 15, 20, 30] as const;

export interface CustomSeekModalProps {
  open: boolean;
  initialMode?: 'seek' | 'friend';
  onClose: () => void;
  onSeekCreated?: () => void;
  onChallengeCreated?: (challenge: PlayChallenge) => void;
}

/**
 * CustomSeekModal — configure a custom public seek or direct friend challenge link.
 * Uses native `<dialog>` with graceful jsdom fallback and click-outside dismiss.
 */
export default function CustomSeekModal({
  open,
  initialMode = 'seek',
  onClose,
  onSeekCreated,
  onChallengeCreated,
}: CustomSeekModalProps) {
  const dialogRef = useRef<HTMLDialogElement>(null);
  const pressedOutsideRef = useRef(false);
  const { isAuthenticated } = useAuth();
  const canRate = isAuthEnabled() && isAuthenticated;
  const toast = window.ScidbWorkspace?.toast || console.log;

  const [mode, setMode] = useState<'seek' | 'friend'>(initialMode);
  const [variant, setVariant] = useState<PlayVariant>('standard');
  const [unlimited, setUnlimited] = useState(false);
  const [minIdx, setMinIdx] = useState(4); // 5 min
  const [incIdx, setIncIdx] = useState(3); // 3 sec
  const [rated, setRated] = useState(false);
  const [color, setColor] = useState<'random' | 'white' | 'black'>('random');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (open) {
      setMode(initialMode);
      setError(null);
    }
  }, [open, initialMode]);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog || !open) return;
    if (typeof dialog.showModal === 'function') {
      if (!dialog.open) dialog.showModal();
    } else {
      dialog.setAttribute('open', '');
    }
    const handleCancel = (ev: Event) => {
      ev.preventDefault();
      onClose();
    };
    dialog.addEventListener('cancel', handleCancel);
    return () => {
      dialog.removeEventListener('cancel', handleCancel);
      if (typeof dialog.close === 'function' && dialog.open) {
        dialog.close();
      } else {
        dialog.removeAttribute('open');
      }
    };
  }, [open, onClose]);

  if (!open) return null;

  const minutes = MINUTE_STEPS[minIdx];
  const incrementSeconds = INCREMENT_STEPS[incIdx];
  const baseSeconds = unlimited ? 0 : Math.round(minutes * 60);
  const kind = classifyTimeControlKind(baseSeconds, unlimited ? 0 : incrementSeconds);

  const isOutside = (e: React.PointerEvent<HTMLDialogElement>): boolean => {
    const dialog = dialogRef.current;
    if (!dialog) return false;
    const rect = dialog.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) return false;
    return (
      e.clientX < rect.left ||
      e.clientX > rect.right ||
      e.clientY < rect.top ||
      e.clientY > rect.bottom
    );
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    setError(null);
    const effectiveRated = canRate ? rated : false;
    const tc = {
      kind,
      baseSeconds,
      incrementSeconds: unlimited ? 0 : incrementSeconds,
    };

    try {
      if (mode === 'friend') {
        const challenge = await api.createChallenge({
          timeControl: tc,
          variant,
          color,
          rated: effectiveRated,
        });
        useWorkspaceStore.getState().setActiveChallenge(challenge);
        toast('Challenge link created — share it with your friend!', 'success');
        onChallengeCreated?.(challenge);
        onClose();
        navigateToRoute({ kind: 'challenge', challengeId: challenge.id });
      } else {
        const seekColor = color === 'white' ? 'w' : color === 'black' ? 'b' : 'random';
        await api.createSeek({
          timeControl: tc,
          variant,
          rated: effectiveRated,
          color: seekColor,
          ratingRange: null,
        });
        toast('Seek created — waiting for an opponent', 'accent');
        onSeekCreated?.();
        onClose();
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      setError(msg);
      toast(msg, 'warning');
    } finally {
      setBusy(false);
    }
  };

  return (
    <dialog
      ref={dialogRef}
      className="play-dialog"
      aria-labelledby="custom-seek-dialog-title"
      onPointerDown={(e) => {
        pressedOutsideRef.current = isOutside(e);
      }}
      onPointerUp={(e) => {
        if (pressedOutsideRef.current && isOutside(e)) {
          onClose();
        }
        pressedOutsideRef.current = false;
      }}
    >
      <div className="play-dialog-inner">
        <div className="play-dialog-header">
          <h1 id="custom-seek-dialog-title">
            {mode === 'friend' ? 'Play with a friend' : 'Create a game'}
          </h1>
          <button
            type="button"
            className="modal-close"
            aria-label="Close dialog"
            onClick={onClose}
          >
            ✕
          </button>
        </div>

        <div className="play-dialog-mode-tabs" role="tablist">
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'seek'}
            className={`play-dialog-tab ${mode === 'seek' ? 'active' : ''}`}
            onClick={() => setMode('seek')}
          >
            Open Lobby Seek
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'friend'}
            className={`play-dialog-tab ${mode === 'friend' ? 'active' : ''}`}
            onClick={() => setMode('friend')}
          >
            Friend Challenge Link
          </button>
        </div>

        <form className="play-dialog-form" onSubmit={(e) => void handleSubmit(e)}>
          <div className="play-field">
            <label htmlFor="custom-variant">Variant</label>
            <select
              id="custom-variant"
              value={variant}
              onChange={(e) => setVariant(e.target.value as PlayVariant)}
            >
              <option value="standard">Standard</option>
              <option value="chess960">Chess960</option>
            </select>
          </div>

          <div className="play-field">
            <label>Time control</label>
            <div className="play-segmented">
              <button
                type="button"
                className={!unlimited ? 'active' : ''}
                onClick={() => setUnlimited(false)}
              >
                Real time
              </button>
              <button
                type="button"
                className={unlimited ? 'active' : ''}
                onClick={() => setUnlimited(true)}
              >
                Unlimited
              </button>
            </div>
          </div>

          {!unlimited && (
            <>
              <div className="play-field">
                <label htmlFor="custom-minutes">
                  Minutes per side: <strong>{minutes}</strong>
                </label>
                <input
                  id="custom-minutes"
                  type="range"
                  min={0}
                  max={MINUTE_STEPS.length - 1}
                  step={1}
                  value={minIdx}
                  onChange={(e) => setMinIdx(Number(e.target.value))}
                />
              </div>

              <div className="play-field">
                <label htmlFor="custom-increment">
                  Increment in seconds: <strong>{incrementSeconds}</strong>
                </label>
                <input
                  id="custom-increment"
                  type="range"
                  min={0}
                  max={INCREMENT_STEPS.length - 1}
                  step={1}
                  value={incIdx}
                  onChange={(e) => setIncIdx(Number(e.target.value))}
                />
              </div>
            </>
          )}

          <div className="play-field">
            <label>Mode</label>
            <div className="play-segmented">
              <button
                type="button"
                className={!rated || !canRate ? 'active' : ''}
                onClick={() => setRated(false)}
              >
                Casual
              </button>
              <button
                type="button"
                className={rated && canRate ? 'active' : ''}
                disabled={!canRate}
                title={canRate ? 'Rated game' : 'Sign in required for rated games'}
                onClick={() => canRate && setRated(true)}
              >
                Rated {!canRate && '(sign in)'}
              </button>
            </div>
          </div>

          <div className="play-field">
            <label>Side</label>
            <div className="play-color-picker" role="group" aria-label="Choose color">
              <button
                type="button"
                className={`color-choice ${color === 'white' ? 'active' : ''}`}
                onClick={() => setColor('white')}
                title="Play as White"
              >
                ♔ White
              </button>
              <button
                type="button"
                className={`color-choice ${color === 'random' ? 'active' : ''}`}
                onClick={() => setColor('random')}
                title="Random side"
              >
                ◐ Random
              </button>
              <button
                type="button"
                className={`color-choice ${color === 'black' ? 'active' : ''}`}
                onClick={() => setColor('black')}
                title="Play as Black"
              >
                ♚ Black
              </button>
            </div>
          </div>

          {error && (
            <div className="play-inline-error" role="alert">
              {error}
            </div>
          )}

          <div className="play-dialog-footer">
            <button type="button" className="ghost-btn" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="primary-btn" disabled={busy}>
              {busy
                ? 'Creating…'
                : mode === 'friend'
                  ? 'Create Challenge Link'
                  : 'Create Seek'}
            </button>
          </div>
        </form>
      </div>
    </dialog>
  );
}
