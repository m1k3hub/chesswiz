import { useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayChatMessage } from '@/types';
import { getLocalPlayUserId } from './playIdentity';

const api = createApiClient();
const EMPTY_MESSAGES: PlayChatMessage[] = [];

export interface MatchChatProps {
  matchId: string;
  canSend: boolean;
  open?: boolean;
  onToggle?: () => void;
}

function formatTime(ts: number): string {
  try {
    const d = new Date(ts);
    return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  } catch {
    return '';
  }
}

/**
 * MatchChat — toggleable live match chat wired to `POST /api/play/match/{id}/chat`
 * and WS `match.chat`. Surfaces moderation / rate-limit errors cleanly inline and
 * collapses in Zen mode.
 */
export default function MatchChat({
  matchId,
  canSend,
  open = true,
  onToggle,
}: MatchChatProps) {
  const messages = useWorkspaceStore((s) => s.matchChat[matchId] ?? EMPTY_MESSAGES);
  const [draft, setDraft] = useState('');
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const listRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = listRef.current;
    if (el) {
      el.scrollTop = el.scrollHeight;
    }
  }, [messages.length, open]);

  if (!open) {
    return (
      <div className="match-chat collapsed">
        <button type="button" className="ghost-btn match-chat-expand" onClick={onToggle}>
          💬 Show chat {messages.length > 0 && `(${messages.length})`}
        </button>
      </div>
    );
  }

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    const text = draft.trim();
    if (!text || sending || !canSend) return;
    setSending(true);
    setError(null);
    try {
      const res = await api.chatMatch(matchId, text);
      setDraft('');
      // Optimistically record if WS echo has not already inserted an identical recent message.
      const store = useWorkspaceStore.getState();
      const existing = store.matchChat[matchId] ?? [];
      const resText = res?.text || text;
      const resTs = res?.ts ?? Date.now();
      const alreadyEchoed = existing.some(
        (m) => m.text === resText && Math.abs(m.ts - resTs) < 2500,
      );
      if (!alreadyEchoed) {
        const myId = res?.from || getLocalPlayUserId();
        const match = store.activeMatch;
        const fallbackName =
          res?.name ||
          (match && match.white.id === myId
            ? match.white.name
            : match && match.black.id === myId
              ? match.black.name
              : 'You');
        store.appendMatchChat(matchId, {
          id: `${matchId}-${resTs}-${myId}-${resText.slice(0, 16)}`,
          matchId,
          from: myId,
          side: res?.side,
          name: fallbackName,
          text: resText,
          ts: resTs,
        });
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      setError(msg);
    } finally {
      setSending(false);
    }
  };

  return (
    <section className="match-chat" aria-label="Match chat">
      <div className="match-chat-header">
        <span>💬 Chat</span>
        {onToggle && (
          <button
            type="button"
            className="match-chat-collapse"
            aria-label="Hide chat"
            onClick={onToggle}
          >
            −
          </button>
        )}
      </div>

      <div ref={listRef} className="match-chat-messages" role="log" aria-live="polite">
        {messages.length === 0 ? (
          <p className="match-chat-empty">No messages yet. Say hello!</p>
        ) : (
          messages.map((m) => (
            <div key={m.id} className="match-chat-msg">
              <span className="chat-sender">{m.name}</span>
              <span className="chat-text">{m.text}</span>
              <span className="chat-time">{formatTime(m.ts)}</span>
            </div>
          ))
        )}
      </div>

      {error && (
        <div className="chat-error" role="alert">
          {error}
        </div>
      )}

      {canSend ? (
        <form className="match-chat-form" onSubmit={(e) => void handleSubmit(e)}>
          <input
            type="text"
            value={draft}
            maxLength={280}
            placeholder="Send a message…"
            aria-label="Chat message"
            onChange={(e) => setDraft(e.target.value)}
            disabled={sending}
          />
          <button
            type="submit"
            className="small-btn"
            disabled={sending || !draft.trim()}
          >
            Send
          </button>
        </form>
      ) : (
        <p className="match-chat-readonly">Chat is read-only for spectators.</p>
      )}
    </section>
  );
}
