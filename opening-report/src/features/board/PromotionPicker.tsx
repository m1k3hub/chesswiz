/*
 * PromotionPicker — overlay that asks the user to choose a promotion piece.
 *
 * Shown by ChessBoard in play mode when a pawn move reaches the last rank.
 * Analysis mode keeps the legacy auto-queen behaviour, so the picker is only
 * used when `mode === 'play'`.
 */

import { useState } from 'react';
import { getPieceSvgUrl, type PieceSetId } from './boardThemes';

export type PromoPiece = 'q' | 'r' | 'b' | 'n';

export interface PromotionPickerProps {
  color: 'w' | 'b';
  pieceSet?: PieceSetId;
  onSelect: (piece: PromoPiece) => void;
  onCancel: () => void;
}

const GLYPH: Record<PromoPiece, string> = {
  q: '♛',
  r: '♜',
  b: '♝',
  n: '♞',
};

const ORDER: PromoPiece[] = ['q', 'r', 'b', 'n'];

export default function PromotionPicker({
  color,
  pieceSet,
  onSelect,
  onCancel,
}: PromotionPickerProps) {
  const [imgFailed, setImgFailed] = useState<Record<string, boolean>>({});

  return (
    <div
      className="promotion-picker-overlay"
      onClick={(e) => {
        if (e.target === e.currentTarget) onCancel();
      }}
    >
      <div className="promotion-picker" role="dialog" aria-label="Choose promotion piece">
        <div className="promotion-picker-title">Promote to</div>
        <div className="promotion-picker-choices">
          {ORDER.map((p) => {
            const useSvg = Boolean(pieceSet) && !imgFailed[p];
            return (
              <button
                key={p}
                type="button"
                className={`promotion-choice ${color === 'w' ? 'white' : 'black'}`}
                onClick={() => onSelect(p)}
                aria-label={p}
              >
                {useSvg ? (
                  <img
                    className="promotion-choice-img"
                    src={getPieceSvgUrl(pieceSet!, color, p)}
                    alt=""
                    draggable={false}
                    onError={() => setImgFailed((prev) => ({ ...prev, [p]: true }))}
                  />
                ) : (
                  GLYPH[p]
                )}
              </button>
            );
          })}
        </div>
        <button type="button" className="promotion-cancel" onClick={onCancel}>
          Cancel
        </button>
      </div>
    </div>
  );
}
