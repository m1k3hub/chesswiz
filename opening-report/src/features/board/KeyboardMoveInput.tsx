/*
 * KeyboardMoveInput — compact SAN/UCI keyboard move entry control with illegal-
 * move shake feedback and arrow-key propagation guard so cursor navigation
 * while typing never jumps move history.
 */

import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type FormEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react';
import './board.css';

export interface KeyboardMoveInputProps {
  disabled?: boolean;
  placeholder?: string;
  onSubmitMove: (input: string) => boolean | Promise<boolean>;
  className?: string;
}

const GUARDED_NAV_KEYS = new Set([
  'ArrowLeft',
  'ArrowRight',
  'ArrowUp',
  'ArrowDown',
  'Home',
  'End',
]);

export function KeyboardMoveInput({
  disabled = false,
  placeholder = 'Type move (e.g. Nf3, O-O, e2e4)...',
  onSubmitMove,
  className,
}: KeyboardMoveInputProps) {
  const [value, setValue] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [shaking, setShaking] = useState(false);
  const [busy, setBusy] = useState(false);

  const inputRef = useRef<HTMLInputElement>(null);
  const shakeTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const mountedRef = useRef(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      if (shakeTimerRef.current !== null) {
        clearTimeout(shakeTimerRef.current);
        shakeTimerRef.current = null;
      }
    };
  }, []);

  // Native keydown guard directly on the input element so bubbling listeners on
  // ancestor containers or window never hijack arrow keys while typing.
  useEffect(() => {
    const el = inputRef.current;
    if (!el) return;
    const onNativeKeyDown = (e: KeyboardEvent) => {
      if (GUARDED_NAV_KEYS.has(e.key)) {
        e.stopPropagation();
      }
    };
    el.addEventListener('keydown', onNativeKeyDown);
    return () => el.removeEventListener('keydown', onNativeKeyDown);
  }, []);

  const triggerIllegalFeedback = useCallback((attempted: string) => {
    setError(`Illegal move: ${attempted}`);
    setShaking(true);
    if (shakeTimerRef.current !== null) {
      clearTimeout(shakeTimerRef.current);
    }
    shakeTimerRef.current = setTimeout(() => {
      shakeTimerRef.current = null;
      if (mountedRef.current) setShaking(false);
    }, 360);
  }, []);

  const handleSubmit = useCallback(
    (e?: FormEvent) => {
      e?.preventDefault();
      if (disabled || busy) return;
      const trimmed = value.trim();
      if (!trimmed) return;

      const finishResult = (accepted: boolean) => {
        if (!mountedRef.current) return;
        if (accepted) {
          setValue('');
          setError(null);
          setShaking(false);
        } else {
          triggerIllegalFeedback(trimmed);
        }
      };

      try {
        const res = onSubmitMove(trimmed);
        if (res && typeof (res as Promise<boolean>).then === 'function') {
          setBusy(true);
          (res as Promise<boolean>)
            .then((ok) => {
              if (mountedRef.current) setBusy(false);
              finishResult(Boolean(ok));
            })
            .catch(() => {
              if (mountedRef.current) setBusy(false);
              finishResult(false);
            });
        } else {
          finishResult(Boolean(res));
        }
      } catch {
        finishResult(false);
      }
    },
    [disabled, busy, value, onSubmitMove, triggerIllegalFeedback],
  );

  const handleKeyDown = useCallback(
    (e: ReactKeyboardEvent<HTMLInputElement>) => {
      if (GUARDED_NAV_KEYS.has(e.key)) {
        e.stopPropagation();
        return;
      }
      if (e.key === 'Escape') {
        e.stopPropagation();
        setError(null);
        setShaking(false);
        return;
      }
      if (e.key === 'Enter') {
        e.preventDefault();
        e.stopPropagation();
        handleSubmit();
      }
    },
    [handleSubmit],
  );

  return (
    <form
      className={['scidb-kbd-move', shaking ? 'scidb-kbd-move-shake' : '', error ? 'has-error' : '', className ?? '']
        .filter(Boolean)
        .join(' ')}
      onSubmit={handleSubmit}
      data-testid="keyboard-move-input"
      noValidate
    >
      <div className="scidb-kbd-move-row">
        <input
          ref={inputRef}
          type="text"
          className="scidb-kbd-move-field"
          value={value}
          disabled={disabled || busy}
          placeholder={placeholder}
          aria-label="Keyboard move input"
          aria-invalid={error ? 'true' : undefined}
          autoComplete="off"
          autoCorrect="off"
          autoCapitalize="off"
          spellCheck={false}
          onChange={(e) => {
            setValue(e.target.value);
            if (error) setError(null);
          }}
          onKeyDown={handleKeyDown}
        />
        <button
          type="submit"
          className="scidb-kbd-move-btn"
          disabled={disabled || busy || value.trim().length === 0}
          aria-label="Submit move"
          title="Play typed move (Enter)"
        >
          ↵
        </button>
      </div>
      {error && (
        <div className="scidb-kbd-move-error" role="alert" data-testid="keyboard-move-error">
          {error}
        </div>
      )}
    </form>
  );
}

export default KeyboardMoveInput;
