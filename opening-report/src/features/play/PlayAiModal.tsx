import { useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayVariant } from '@/types';
import { classifyTimeControlKind, navigateToRoute } from './playRouting';

const api = createApiClient();

const AI_LEVELS = [
  { level: 1, rating: 800 },
  { level: 2, rating: 1100 },
  { level: 3, rating: 1400 },
  { level: 4, rating: 1700 },
  { level: 5, rating: 2000 },
  { level: 6, rating: 2300 },
  { level: 7, rating: 2600 },
  { level: 8, rating: 3000 },
] as const;

const MINUTE_STEPS = [1, 3, 5, 10, 15, 30] as const;
const INCREMENT_STEPS = [0, 2, 3, 5, 10] as const;

export interface PlayAiModalProps {
  open: boolean;
  onClose: () => void;
}

/**
 * PlayAiModal — launch an immediate match against Stockfish Level 1–8
 * (Standard or Chess960, Unlimited or timed clock, White / Random / Black).
 */
export default function PlayAiModal({ open, onClose }: PlayAiModalProps) {
  const dialogRef = useRef<HTMLDialogElement>(null);
  const pressedOutsideRef = useRef(false);
  const toast = window.ScidbWorkspace?.toast || console.log;

  const [level, setLevel] = useState(3);
  const [variant, setVariant] = useState<PlayVariant>('standard');
  const [unlimited, setUnlimited] = useState(true);
  const [minIdx, setMinIdx] = useState(3); // 10 min
  const [incIdx, setIncIdx] = useState(0); // 0 sec
  const [color, setColor] = useState<'random' | 'white' | 'black'>('white');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (open) setError(null);
  }, [open]);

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
  const baseSeconds = unlimited ? 0 : minutes * 60;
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
    try {
      const match = await api.createAiMatch({
        level,
        color,
        variant,
        timeControl: {
          kind,
          baseSeconds,
          incrementSeconds: unlimited ? 0 : incrementSeconds,
        },
      });
      const store = useWorkspaceStore.getState();
      store.setPoolSearch(null);
      store.setActiveMatch(match);
      store.setActiveMatchMoves([]);
      onClose();
      navigateToRoute({ kind: 'game', matchId: match.id });
      toast(`Started game vs Stockfish Level ${level}`, 'success');
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      setError(msg);
      toast(`Could not start AI game: ${msg}`, 'warning');
    } finally {
      setBusy(false);
    }
  };

  return (
    <dialog
      ref={dialogRef}
      className="play-dialog"
      aria-labelledby="play-ai-dialog-title"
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
          <h1 id="play-ai-dialog-title">Play with the computer</h1>
          <button
            type="button"
            className="modal-close"
            aria-label="Close dialog"
            onClick={onClose}
          >
            ✕
          </button>
        </div>

        <form className="play-dialog-form" onSubmit={(e) => void handleSubmit(e)}>
          <div className="play-field">
            <label>
              Stockfish Strength — <strong>Level {level} (~{AI_LEVELS[level - 1].rating})</strong>
            </label>
            <div className="ai-level-grid" role="group" aria-label="Stockfish level">
              {AI_LEVELS.map((item) => (
                <button
                  key={item.level}
                  type="button"
                  className={`ai-level-btn ${level === item.level ? 'active' : ''}`}
                  data-level={item.level}
                  onClick={() => setLevel(item.level)}
                >
                  <span>{item.level}</span>
                  <small>{item.rating}</small>
                </button>
              ))}
            </div>
          </div>

          <div className="play-field">
            <label htmlFor="ai-variant">Variant</label>
            <select
              id="ai-variant"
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
                className={unlimited ? 'active' : ''}
                onClick={() => setUnlimited(true)}
              >
                Unlimited
              </button>
              <button
                type="button"
                className={!unlimited ? 'active' : ''}
                onClick={() => setUnlimited(false)}
              >
                Real time
              </button>
            </div>
          </div>

          {!unlimited && (
            <>
              <div className="play-field">
                <label htmlFor="ai-minutes">
                  Minutes per side: <strong>{minutes}</strong>
                </label>
                <input
                  id="ai-minutes"
                  type="range"
                  min={0}
                  max={MINUTE_STEPS.length - 1}
                  step={1}
                  value={minIdx}
                  onChange={(e) => setMinIdx(Number(e.target.value))}
                />
              </div>
              <div className="play-field">
                <label htmlFor="ai-increment">
                  Increment in seconds: <strong>{incrementSeconds}</strong>
                </label>
                <input
                  id="ai-increment"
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
            <label>Side</label>
            <div className="play-color-picker" role="group" aria-label="Choose color">
              <button
                type="button"
                className={`color-choice ${color === 'white' ? 'active' : ''}`}
                onClick={() => setColor('white')}
              >
                ♔ White
              </button>
              <button
                type="button"
                className={`color-choice ${color === 'random' ? 'active' : ''}`}
                onClick={() => setColor('random')}
              >
                ◐ Random
              </button>
              <button
                type="button"
                className={`color-choice ${color === 'black' ? 'active' : ''}`}
                onClick={() => setColor('black')}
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
              {busy ? 'Starting…' : `Play vs Stockfish L${level}`}
            </button>
          </div>
        </form>
      </div>
    </dialog>
  );
}
