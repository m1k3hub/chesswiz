import { memo, useState } from 'react';
import ChessBoard from '@/features/board/ChessBoard';
import Icon from '@/components/Icon';
import openings from './spotlight.json';

export default memo(function OpeningPreview({ onAnalyze }: { onAnalyze: (fen: string) => void }) {
  const [index, setIndex] = useState(0);
  const [flipped, setFlipped] = useState(false);
  const { fen, name, line } = openings[index];
  const step = (n: number) => setIndex(i => (i + n + openings.length) % openings.length);
  const turn = fen.split(' ')[1] === 'w' ? 'White' : 'Black';

  return (
    <section className="play-board-side lobby-board-preview" aria-label="Opening explorer">
      <ChessBoard key={fen} mode="play" myColor={flipped ? 'b' : 'w'} readOnly
        startFen={fen} syncGlobalState={false} onFlipChange={setFlipped} zenMode={false} />
      <div className="opening-strip">
        <Icon name="book" size={23} />
        <button className="opening-link" type="button" onClick={() => onAnalyze(fen)}
          title={`${line} · Open in Analysis`} aria-label={`Analyze ${name}, ${turn} to move`}>
          <span>Opening spotlight</span>
          <strong aria-live="polite">{name} <Icon name="open" size={15} /></strong>
        </button>
        <button type="button" aria-label="Previous opening" onClick={() => step(-1)}><Icon name="prev" /></button>
        <button type="button" aria-label="Next opening" onClick={() => step(1)}><Icon name="next" /></button>
      </div>
    </section>
  );
});
