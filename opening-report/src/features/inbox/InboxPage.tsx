import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type FormEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react';
import type { AccountUser } from '@/types';
import {
  INBOX_MESSAGE_DOM_EVENT,
  acquireSharedPlaySocket,
  type InboxWsEvent,
} from '@/features/play/playSocket';
import {
  MAX_INBOX_BODY_LENGTH,
  fetchInboxThread,
  fetchInboxThreads,
  fetchInboxUnreadCount,
  formatInboxTime,
  normalizeInboxMessage,
  sendInboxMessage,
  sumUnreadThreads,
  type InboxMessage,
  type InboxPeer,
  type InboxThreadSummary,
} from './inboxApi';
import './inbox.css';

export interface InboxPageProps {
  peerUsername: string | null;
  currentUser: AccountUser | null;
  onNavigate: (path: string) => void;
  onOpenAuth: (tab: 'login' | 'register') => void;
  onUnreadChange?: (count: number) => void;
}

function isSameUser(a: string | null | undefined, b: string | null | undefined): boolean {
  if (!a || !b) return false;
  return a.trim().toLowerCase() === b.trim().toLowerCase();
}

export function InboxPage({
  peerUsername,
  currentUser,
  onNavigate,
  onOpenAuth,
  onUnreadChange,
}: InboxPageProps) {
  const [threads, setThreads] = useState<InboxThreadSummary[]>([]);
  const [threadsLoading, setThreadsLoading] = useState<boolean>(false);
  const [threadsError, setThreadsError] = useState<string | null>(null);

  const [peer, setPeer] = useState<InboxPeer | null>(null);
  const [messages, setMessages] = useState<InboxMessage[]>([]);
  const [threadLoading, setThreadLoading] = useState<boolean>(false);
  const [threadError, setThreadError] = useState<string | null>(null);

  const [newRecipient, setNewRecipient] = useState<string>('');
  const [newRecipientError, setNewRecipientError] = useState<string | null>(null);

  const [draft, setDraft] = useState<string>('');
  const [sending, setSending] = useState<boolean>(false);
  const [sendError, setSendError] = useState<string | null>(null);

  const mountedRef = useRef<boolean>(true);
  const messagesEndRef = useRef<HTMLDivElement | null>(null);
  const onUnreadChangeRef = useRef(onUnreadChange);
  onUnreadChangeRef.current = onUnreadChange;
  const peerUsernameRef = useRef<string | null>(peerUsername);
  peerUsernameRef.current = peerUsername;
  const currentUserRef = useRef<AccountUser | null>(currentUser);
  currentUserRef.current = currentUser;

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const scrollToBottom = useCallback(() => {
    const el = messagesEndRef.current;
    if (el && typeof el.scrollIntoView === 'function') {
      try {
        el.scrollIntoView({ behavior: 'smooth', block: 'end' });
      } catch {
        // Ignore jsdom scroll errors.
      }
    }
  }, []);

  const notifyUnread = useCallback((count: number) => {
    const safe = Math.max(0, Math.floor(count));
    onUnreadChangeRef.current?.(safe);
    if (typeof window !== 'undefined' && typeof CustomEvent !== 'undefined') {
      window.dispatchEvent(new CustomEvent('scidb:inbox-unread', { detail: { unread: safe } }));
    }
  }, []);

  const syncUnreadFromServer = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const res = await fetchInboxUnreadCount(signal);
        if (!signal?.aborted && mountedRef.current) {
          notifyUnread(res.unread);
        }
      } catch {
        // Non-fatal; local thread sum already updated.
      }
    },
    [notifyUnread],
  );

  const loadThreads = useCallback(
    async (signal?: AbortSignal) => {
      setThreadsLoading(true);
      setThreadsError(null);
      try {
        const res = await fetchInboxThreads(signal);
        if (signal?.aborted || !mountedRef.current) return;
        const list = Array.isArray(res.threads) ? res.threads : [];
        setThreads(list);
        // Only emit unread count here if no active thread is concurrently being marked read.
        if (!peerUsernameRef.current) {
          notifyUnread(sumUnreadThreads(list));
        }
      } catch (err: unknown) {
        if (signal?.aborted || !mountedRef.current) return;
        setThreadsError(err instanceof Error ? err.message : 'Failed to load conversations');
      } finally {
        if (!signal?.aborted && mountedRef.current) {
          setThreadsLoading(false);
        }
      }
    },
    [notifyUnread],
  );

  const currentUserId = currentUser?.id ?? null;

  // Load thread list when signed in.
  useEffect(() => {
    if (!currentUserId) {
      setThreads([]);
      setPeer(null);
      setMessages([]);
      setThreadsError(null);
      setThreadError(null);
      return;
    }
    const controller = new AbortController();
    void loadThreads(controller.signal);
    return () => controller.abort();
  }, [currentUserId, loadThreads]);

  // Load selected conversation thread (which also marks incoming messages read on server).
  useEffect(() => {
    if (!currentUserId) return;
    if (!peerUsername) {
      setPeer(null);
      setMessages([]);
      setThreadError(null);
      setThreadLoading(false);
      setSendError(null);
      return;
    }

    const controller = new AbortController();
    setThreadLoading(true);
    setThreadError(null);
    setSendError(null);

    fetchInboxThread(peerUsername, 50, controller.signal)
      .then((res) => {
        if (controller.signal.aborted || !mountedRef.current) return;
        setPeer(res.peer);
        setMessages(res.messages);
        setThreadLoading(false);

        // Zero unread count locally for this thread & notify Header immediately.
        setThreads((prev) => {
          const updated = prev.map((t) =>
            isSameUser(t.username, res.peer.username) ? { ...t, unread: 0 } : t,
          );
          notifyUnread(sumUnreadThreads(updated));
          return updated;
        });

        // Also sync authoritative unread count if server supports it.
        void syncUnreadFromServer(controller.signal);
        scrollToBottom();
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted || !mountedRef.current) return;
        setPeer(null);
        setMessages([]);
        setThreadError(err instanceof Error ? err.message : `Could not load conversation with @${peerUsername}`);
        setThreadLoading(false);
      });

    return () => controller.abort();
  }, [currentUserId, peerUsername, scrollToBottom, syncUnreadFromServer, notifyUnread]);

  // Keep shared WebSocket open while signed in on /inbox & listen for live `inbox.message` events.
  useEffect(() => {
    if (!currentUserId) return;
    const { release } = acquireSharedPlaySocket();

    const onInboxMessage = (ev: Event) => {
      if (!mountedRef.current) return;
      const custom = ev as CustomEvent<InboxWsEvent | InboxMessage>;
      const detail = custom.detail;
      if (!detail || typeof detail !== 'object') return;

      const rawMsg =
        'message' in detail && detail.message && typeof detail.message === 'object'
          ? (detail.message as unknown as Record<string, unknown>)
          : (detail as unknown as Record<string, unknown>);
      if (!rawMsg.id && !rawMsg.body) return;
      const incoming = normalizeInboxMessage(rawMsg);
      const me = currentUserRef.current;
      if (!me) return;

      const fromMe = incoming.senderId === me.id || isSameUser(incoming.senderUsername, me.username);
      const counterpartUsername = fromMe ? incoming.recipientUsername : incoming.senderUsername;
      const counterpartUserId = fromMe ? incoming.recipientId : incoming.senderId;
      const activePeer = peerUsernameRef.current;
      const isActiveThread = Boolean(activePeer && isSameUser(activePeer, counterpartUsername));

      if (isActiveThread) {
        setMessages((prev) => {
          if (incoming.id && prev.some((m) => m.id === incoming.id)) return prev;
          return [...prev, incoming];
        });
        scrollToBottom();
        // If we received an incoming DM in the currently open thread, mark it read on server.
        if (!fromMe && activePeer) {
          void fetchInboxThread(activePeer)
            .then((res) => {
              if (!mountedRef.current) return;
              setPeer(res.peer);
              setMessages(res.messages);
              void syncUnreadFromServer();
            })
            .catch(() => {});
        }
      }

      setThreads((prev) => {
        const idx = prev.findIndex((t) => isSameUser(t.username, counterpartUsername));
        const existing = idx >= 0 ? prev[idx] : null;
        const nextUnread =
          fromMe || isActiveThread ? 0 : (existing?.unread ?? 0) + 1;
        const updatedRow: InboxThreadSummary = {
          username: existing?.username || counterpartUsername,
          userId: existing?.userId || counterpartUserId,
          displayName: existing?.displayName || counterpartUsername,
          lastBody: incoming.body,
          lastAt: incoming.createdAt || Date.now(),
          unread: nextUnread,
          online: existing?.online ?? !fromMe,
        };
        const rest = idx >= 0 ? prev.filter((_, i) => i !== idx) : prev;
        const nextList = [updatedRow, ...rest];
        notifyUnread(sumUnreadThreads(nextList));
        return nextList;
      });
    };

    window.addEventListener(INBOX_MESSAGE_DOM_EVENT, onInboxMessage);
    return () => {
      window.removeEventListener(INBOX_MESSAGE_DOM_EVENT, onInboxMessage);
      release();
    };
  }, [currentUserId, scrollToBottom, syncUnreadFromServer, notifyUnread]);

  const handleOpenNewMessage = useCallback(
    (e: FormEvent) => {
      e.preventDefault();
      const cleaned = newRecipient.trim().replace(/^@+/, '');
      if (!cleaned) {
        setNewRecipientError('Enter a player username.');
        return;
      }
      if (currentUser && isSameUser(cleaned, currentUser.username)) {
        setNewRecipientError('You cannot message yourself.');
        return;
      }
      setNewRecipientError(null);
      setNewRecipient('');
      onNavigate(`/inbox/${encodeURIComponent(cleaned)}`);
    },
    [newRecipient, currentUser, onNavigate],
  );

  const submitDraft = useCallback(async () => {
    const targetUsername = peer?.username || peerUsername;
    if (!targetUsername || !currentUser || sending) return;
    const trimmed = draft.trim();
    if (!trimmed) return;
    if (trimmed.length > MAX_INBOX_BODY_LENGTH) {
      setSendError(`Message must be at most ${MAX_INBOX_BODY_LENGTH} characters.`);
      return;
    }

    setSending(true);
    setSendError(null);
    try {
      const res = await sendInboxMessage(targetUsername, trimmed);
      if (!mountedRef.current) return;
      const sent = res.message;
      setDraft('');
      setMessages((prev) => {
        if (sent.id && prev.some((m) => m.id === sent.id)) return prev;
        return [...prev, sent];
      });
      setThreads((prev) => {
        const idx = prev.findIndex((t) => isSameUser(t.username, targetUsername));
        const existing = idx >= 0 ? prev[idx] : null;
        const updatedRow: InboxThreadSummary = {
          username: peer?.username || existing?.username || targetUsername,
          userId: peer?.id || existing?.userId || sent.recipientId,
          displayName: peer?.displayName || existing?.displayName || targetUsername,
          lastBody: sent.body,
          lastAt: sent.createdAt || Date.now(),
          unread: 0,
          online: peer?.online ?? existing?.online ?? false,
        };
        const rest = idx >= 0 ? prev.filter((_, i) => i !== idx) : prev;
        return [updatedRow, ...rest];
      });
      scrollToBottom();
    } catch (err: unknown) {
      if (!mountedRef.current) return;
      setSendError(err instanceof Error ? err.message : 'Failed to send message');
    } finally {
      if (mountedRef.current) setSending(false);
    }
  }, [peer, peerUsername, currentUser, sending, draft, scrollToBottom]);

  const handleComposerSubmit = useCallback(
    (e: FormEvent) => {
      e.preventDefault();
      void submitDraft();
    },
    [submitDraft],
  );

  const handleComposerKeyDown = useCallback(
    (e: ReactKeyboardEvent<HTMLTextAreaElement>) => {
      if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
        e.preventDefault();
        void submitDraft();
      }
    },
    [submitDraft],
  );

  const totalUnread = useMemo(() => sumUnreadThreads(threads), [threads]);
  const hasActivePeer = Boolean(peerUsername);

  // =========================================================================
  // GUEST AUTH GATE
  // =========================================================================
  if (!currentUser) {
    return (
      <div className="inbox-page" data-testid="inbox-auth-gate">
        <div className="inbox-auth-shell">
          <div className="inbox-card inbox-auth-gate-card">
            <div className="inbox-auth-icon" aria-hidden="true">
              ✉
            </div>
            <h1>Direct Messages</h1>
            <p>
              Sign in to send and receive direct messages with other players, coordinate matches,
              and discuss games.
            </p>
            <div className="inbox-auth-actions">
              <button
                type="button"
                className="inbox-btn inbox-btn-primary"
                data-testid="inbox-signin-btn"
                onClick={() => onOpenAuth('login')}
              >
                Sign In
              </button>
              <button
                type="button"
                className="inbox-btn"
                data-testid="inbox-register-btn"
                onClick={() => onOpenAuth('register')}
              >
                Create Account
              </button>
            </div>
          </div>
        </div>
      </div>
    );
  }

  // =========================================================================
  // SIGNED-IN TWO-PANE INBOX
  // =========================================================================
  return (
    <div
      className={`inbox-page${hasActivePeer ? ' has-active-peer' : ''}`}
      data-testid="inbox-page"
    >
      <div className="inbox-layout">
        {/* Left Pane: New Message + Threads List */}
        <aside className="inbox-sidebar" aria-label="Message conversations">
          <div className="inbox-sidebar-header">
            <div className="inbox-sidebar-title-row">
              <h1>✉ Inbox</h1>
              {totalUnread > 0 && (
                <span className="inbox-unread-pill" data-testid="inbox-total-unread">
                  {totalUnread}
                </span>
              )}
            </div>
            <button
              type="button"
              className="inbox-btn inbox-btn-sm"
              aria-label="Refresh conversations"
              onClick={() => void loadThreads()}
            >
              ↻
            </button>
          </div>

          <form
            className="inbox-new-msg-form"
            aria-label="Start new conversation"
            onSubmit={handleOpenNewMessage}
          >
            <label htmlFor="inbox-new-recipient" className="inbox-sr-only">
              Start conversation with username
            </label>
            <div className="inbox-new-msg-row">
              <input
                id="inbox-new-recipient"
                data-testid="inbox-new-recipient"
                type="text"
                className="inbox-input"
                placeholder="New message: @username…"
                value={newRecipient}
                onChange={(e) => {
                  setNewRecipient(e.target.value);
                  if (newRecipientError) setNewRecipientError(null);
                }}
              />
              <button
                type="submit"
                className="inbox-btn inbox-btn-primary inbox-btn-sm"
                data-testid="inbox-new-submit"
              >
                Open
              </button>
            </div>
            {newRecipientError && (
              <div className="inbox-inline-error" role="alert">
                {newRecipientError}
              </div>
            )}
          </form>

          <div className="inbox-threads-scroll" data-testid="inbox-threads-list">
            {threadsLoading && threads.length === 0 ? (
              <div className="inbox-empty-pane" role="status">
                Loading conversations…
              </div>
            ) : threadsError ? (
              <div className="inbox-error-banner" role="alert">
                <span>{threadsError}</span>
              </div>
            ) : threads.length === 0 ? (
              <div className="inbox-empty-pane" data-testid="inbox-threads-empty">
                No conversations yet. Enter a <code>@username</code> above or visit a player&rsquo;s
                profile to send a message.
              </div>
            ) : (
              <ul className="inbox-thread-list">
                {threads.map((thread) => {
                  const isActive = Boolean(
                    peerUsername && isSameUser(peerUsername, thread.username),
                  );
                  return (
                    <li key={thread.userId || thread.username}>
                      <button
                        type="button"
                        className={`inbox-thread-row${isActive ? ' active' : ''}${thread.unread > 0 ? ' has-unread' : ''}`}
                        data-testid={`inbox-thread-${thread.username}`}
                        aria-current={isActive ? 'true' : undefined}
                        onClick={() => onNavigate(`/inbox/${encodeURIComponent(thread.username)}`)}
                      >
                        <div className="inbox-thread-top">
                          <span className="inbox-thread-user">
                            <span
                              className={`inbox-presence-dot ${thread.online ? 'online' : 'offline'}`}
                              title={thread.online ? 'Online' : 'Offline'}
                              aria-label={thread.online ? 'Online' : 'Offline'}
                            />
                            <strong className="inbox-thread-handle">@{thread.username}</strong>
                          </span>
                          <span className="inbox-thread-meta">
                            {thread.lastAt > 0 && (
                              <span className="inbox-thread-time">
                                {formatInboxTime(thread.lastAt)}
                              </span>
                            )}
                            {thread.unread > 0 && (
                              <span
                                className="inbox-unread-pill"
                                data-testid={`inbox-unread-${thread.username}`}
                              >
                                {thread.unread}
                              </span>
                            )}
                          </span>
                        </div>
                        <p className="inbox-thread-snippet">{thread.lastBody || 'No messages yet'}</p>
                      </button>
                    </li>
                  );
                })}
              </ul>
            )}
          </div>
        </aside>

        {/* Right Pane: Active Conversation */}
        <section className="inbox-conversation" aria-label="Active conversation">
          {!peerUsername ? (
            <div className="inbox-placeholder" data-testid="inbox-no-selection">
              <div className="inbox-placeholder-icon" aria-hidden="true">
                ✉
              </div>
              <h2>Select a conversation</h2>
              <p>
                Pick a thread from the left or enter any player&rsquo;s <code>@username</code> to
                start messaging.
              </p>
            </div>
          ) : (
            <>
              <header className="inbox-conv-header">
                <button
                  type="button"
                  className="inbox-btn inbox-btn-sm inbox-mobile-back"
                  onClick={() => onNavigate('/inbox')}
                >
                  ← Inbox
                </button>
                <div className="inbox-conv-peer">
                  <span
                    className={`inbox-presence-dot ${peer?.online ? 'online' : 'offline'}`}
                    aria-label={peer?.online ? 'Online' : 'Offline'}
                  />
                  <button
                    type="button"
                    className="inbox-peer-link"
                    data-testid="inbox-peer-profile-link"
                    onClick={() =>
                      onNavigate(`/@/${encodeURIComponent(peer?.username || peerUsername)}`)
                    }
                  >
                    @{peer?.username || peerUsername}
                  </button>
                  {peer?.displayName &&
                    !isSameUser(peer.displayName, peer.username) && (
                      <span className="inbox-peer-display">{peer.displayName}</span>
                    )}
                </div>
                <span className="inbox-peer-status">
                  {peer?.online ? 'Online' : 'Offline'}
                </span>
              </header>

              <div className="inbox-messages-scroll" data-testid="inbox-messages-list">
                {threadLoading && messages.length === 0 ? (
                  <div className="inbox-empty-pane" role="status">
                    Loading messages…
                  </div>
                ) : threadError ? (
                  <div className="inbox-error-banner" role="alert" data-testid="inbox-thread-error">
                    <span>{threadError}</span>
                  </div>
                ) : messages.length === 0 ? (
                  <div className="inbox-empty-pane" data-testid="inbox-empty-thread">
                    No messages with <strong>@{peer?.username || peerUsername}</strong> yet. Send a
                    message below to start the conversation!
                  </div>
                ) : (
                  <ol className="inbox-bubble-list">
                    {messages.map((msg) => {
                      const mine =
                        msg.senderId === currentUser.id ||
                        isSameUser(msg.senderUsername, currentUser.username);
                      return (
                        <li
                          key={msg.id}
                          className={`inbox-bubble-row ${mine ? 'mine' : 'theirs'}`}
                          data-testid={`inbox-msg-${msg.id}`}
                        >
                          <div className={`inbox-bubble ${mine ? 'mine' : 'theirs'}`}>
                            <p className="inbox-bubble-body">{msg.body}</p>
                            <div className="inbox-bubble-meta">
                              <span>{formatInboxTime(msg.createdAt)}</span>
                              {mine && (
                                <span
                                  className="inbox-read-mark"
                                  title={msg.readAt ? 'Read' : 'Sent'}
                                >
                                  {msg.readAt ? '✓✓' : '✓'}
                                </span>
                              )}
                            </div>
                          </div>
                        </li>
                      );
                    })}
                  </ol>
                )}
                <div ref={messagesEndRef} />
              </div>

              {!threadError && (
                <form
                  className="inbox-composer"
                  aria-label={`Message @${peer?.username || peerUsername}`}
                  onSubmit={handleComposerSubmit}
                >
                  {sendError && (
                    <div
                      className="inbox-error-banner"
                      role="alert"
                      data-testid="inbox-send-error"
                    >
                      <span>{sendError}</span>
                    </div>
                  )}
                  <label htmlFor="inbox-composer-input" className="inbox-sr-only">
                    Message text
                  </label>
                  <textarea
                    id="inbox-composer-input"
                    data-testid="inbox-composer-input"
                    className="inbox-textarea"
                    rows={2}
                    maxLength={MAX_INBOX_BODY_LENGTH}
                    placeholder={`Message @${peer?.username || peerUsername}… (Enter to send, Shift+Enter for newline)`}
                    value={draft}
                    disabled={sending}
                    onChange={(e) => {
                      setDraft(e.target.value);
                      if (sendError) setSendError(null);
                    }}
                    onKeyDown={handleComposerKeyDown}
                  />
                  <div className="inbox-composer-footer">
                    <span
                      className={`inbox-char-count${draft.length >= MAX_INBOX_BODY_LENGTH - 100 ? ' near-limit' : ''}`}
                      data-testid="inbox-char-count"
                    >
                      {draft.length} / {MAX_INBOX_BODY_LENGTH}
                    </span>
                    <button
                      type="submit"
                      className="inbox-btn inbox-btn-primary"
                      data-testid="inbox-send-btn"
                      disabled={sending || !draft.trim()}
                    >
                      {sending ? 'Sending…' : 'Send'}
                    </button>
                  </div>
                </form>
              )}
            </>
          )}
        </section>
      </div>
    </div>
  );
}

export default InboxPage;
