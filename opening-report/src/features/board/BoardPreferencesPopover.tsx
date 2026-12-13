/*
 * BoardPreferencesPopover — compact gear-button popover in the ChessBoard
 * toolbar for live switching of piece set, board theme, sound, coordinates,
 * premoves, move confirmation, and Zen mode.
 */

import { useEffect, useRef, useState } from 'react';
import {
  BOARD_THEME_LIST,
  PIECE_SETS,
  getPieceSvgUrl,
  type BoardThemeId,
  type PieceSetId,
} from './boardThemes';
import { type BoardPreferences } from './boardPrefs';

export interface BoardPreferencesPopoverProps {
  prefs: BoardPreferences;
  zenActive: boolean;
  onUpdatePref: <K extends keyof BoardPreferences>(key: K, value: BoardPreferences[K]) => void;
  onToggleZen: () => void;
}

export default function BoardPreferencesPopover({
  prefs,
  zenActive,
  onUpdatePref,
  onToggleZen,
}: BoardPreferencesPopoverProps) {
  const [open, setOpen] = useState(false);
  const rootRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setOpen(false);
      }
    };
    const onPointerDown = (e: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(e.target as Node)) {
        setOpen(false);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('pointerdown', onPointerDown, true);
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('pointerdown', onPointerDown, true);
    };
  }, [open]);

  return (
    <div className="scidb-prefs-anchor" ref={rootRef}>
      <button
        type="button"
        className={`ctrl-btn scidb-prefs-trigger${open ? ' active' : ''}`}
        title="Board preferences"
        aria-label="Board preferences"
        aria-expanded={open}
        onClick={() => setOpen((prev) => !prev)}
      >
        <svg
          width="15"
          height="15"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          strokeWidth="2"
          strokeLinecap="round"
          strokeLinejoin="round"
          aria-hidden="true"
        >
          <circle cx="12" cy="12" r="3" />
          <path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z" />
        </svg>
      </button>

      {open && (
        <div
          className="scidb-prefs-popover"
          role="dialog"
          aria-label="Board preferences"
        >
          <div className="scidb-prefs-header">
            <span className="scidb-prefs-title">Board preferences</span>
            <button
              type="button"
              className="scidb-prefs-close"
              aria-label="Close board preferences"
              onClick={() => setOpen(false)}
            >
              ✕
            </button>
          </div>

          <div className="scidb-prefs-section">
            <div className="scidb-prefs-label">Piece set</div>
            <div className="scidb-piece-set-grid">
              {PIECE_SETS.map((set) => {
                const active = prefs.pieceSet === set.id;
                return (
                  <button
                    key={set.id}
                    type="button"
                    className={`scidb-piece-set-btn${active ? ' active' : ''}`}
                    data-piece-set-option={set.id}
                    aria-pressed={active}
                    onClick={() => onUpdatePref('pieceSet', set.id as PieceSetId)}
                  >
                    <img
                      src={getPieceSvgUrl(set.id, 'w', 'n')}
                      alt=""
                      width={24}
                      height={24}
                      draggable={false}
                    />
                    <span>{set.label}</span>
                  </button>
                );
              })}
            </div>
          </div>

          <div className="scidb-prefs-section">
            <div className="scidb-prefs-label">Board theme</div>
            <div className="scidb-theme-grid">
              {BOARD_THEME_LIST.map((theme) => {
                const active = prefs.boardTheme === theme.id;
                return (
                  <button
                    key={theme.id}
                    type="button"
                    className={`scidb-theme-btn${active ? ' active' : ''}`}
                    data-theme-option={theme.id}
                    aria-pressed={active}
                    onClick={() => onUpdatePref('boardTheme', theme.id as BoardThemeId)}
                  >
                    <span
                      className="scidb-theme-swatch"
                      style={{
                        background: `linear-gradient(135deg, ${theme.light} 50%, ${theme.dark} 50%)`,
                      }}
                    />
                    <span>{theme.label}</span>
                  </button>
                );
              })}
            </div>
          </div>

          <div className="scidb-prefs-section scidb-prefs-toggles">
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                checked={prefs.soundEnabled}
                onChange={(e) => onUpdatePref('soundEnabled', e.target.checked)}
              />
              <span>Sound effects</span>
            </label>
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                checked={prefs.showCoordinates}
                onChange={(e) => onUpdatePref('showCoordinates', e.target.checked)}
              />
              <span>Board coordinates</span>
            </label>
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                checked={prefs.premoveEnabled}
                onChange={(e) => onUpdatePref('premoveEnabled', e.target.checked)}
              />
              <span>Enable premoves</span>
            </label>
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                checked={prefs.confirmMove}
                onChange={(e) => onUpdatePref('confirmMove', e.target.checked)}
              />
              <span>Confirm moves</span>
            </label>
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                checked={zenActive}
                onChange={onToggleZen}
              />
              <span>Zen mode</span>
            </label>
            <label className="scidb-pref-toggle">
              <input
                type="checkbox"
                data-pref-toggle="animatePieces"
                checked={prefs.animatePieces}
                onChange={(e) => onUpdatePref('animatePieces', e.target.checked)}
              />
              <span>Animate pieces</span>
            </label>
          </div>
        </div>
      )}
    </div>
  );
}
