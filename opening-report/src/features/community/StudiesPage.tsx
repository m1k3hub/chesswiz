/**
 * StudiesPage — `/studies` browser (public + own studies, search, Create Study
 * modal) and `/studies/:id` router into the collaborative StudyEditor.
 */

import { useCallback, useEffect, useState } from 'react';
import {
  createStudy,
  errorMessage,
  formatDate,
  listStudies,
  type CommunityPageBaseProps,
  type StudySummary,
  type StudyVisibility,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityModal,
  CommunityPage,
  RouteLink,
  SignInPrompt,
  UserLink,
} from './CommunityUi';
import StudyEditor from './StudyEditor';

export interface StudiesPageProps extends CommunityPageBaseProps {
  studyId: string | null;
}

export function StudiesPage({ studyId, currentUser, onNavigate, onOpenAuth }: StudiesPageProps) {
  if (studyId) {
    return (
      <StudyEditor
        key={studyId}
        studyId={studyId}
        currentUser={currentUser}
        onNavigate={onNavigate}
        onOpenAuth={onOpenAuth}
      />
    );
  }
  return <StudiesBrowser currentUser={currentUser} onNavigate={onNavigate} onOpenAuth={onOpenAuth} />;
}

type StudyFilter = 'all' | 'mine';

function StudiesBrowser({ currentUser, onNavigate, onOpenAuth }: CommunityPageBaseProps) {
  const [studies, setStudies] = useState<StudySummary[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [query, setQuery] = useState('');
  const [submittedQuery, setSubmittedQuery] = useState('');
  const [filter, setFilter] = useState<StudyFilter>('all');
  const [createOpen, setCreateOpen] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    const ctrl = new AbortController();
    setError(null);
    setStudies(null);
    listStudies(
      { q: submittedQuery || undefined, owner: filter === 'mine' && currentUser ? currentUser.username : undefined },
      ctrl.signal,
    )
      .then((list) => {
        if (!ctrl.signal.aborted) setStudies(list);
      })
      .catch((e) => {
        if (!ctrl.signal.aborted) {
          setError(errorMessage(e));
          setStudies([]);
        }
      });
    return () => ctrl.abort();
  }, [submittedQuery, filter, currentUser, reloadKey]);

  return (
    <CommunityPage
      testId="studies-page"
      title="Studies"
      subtitle="Collaborative multi-chapter analysis boards with annotations, glyphs and comments."
      actions={
        currentUser ? (
          <button type="button" className="primary-btn" onClick={() => setCreateOpen(true)}>
            + Create Study
          </button>
        ) : (
          <button type="button" className="ghost-btn" onClick={() => onOpenAuth('login')}>
            Sign in to create
          </button>
        )
      }
    >
      <form
        className="cm-toolbar"
        role="search"
        onSubmit={(e) => {
          e.preventDefault();
          setSubmittedQuery(query.trim());
        }}
      >
        <input
          type="search"
          className="cm-input"
          placeholder="Search studies…"
          aria-label="Search studies"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />
        <button type="submit" className="ghost-btn">
          Search
        </button>
        <div className="cm-tabs" role="tablist" aria-label="Study filter">
          <button
            type="button"
            role="tab"
            aria-selected={filter === 'all'}
            className={`cm-tab ${filter === 'all' ? 'active' : ''}`}
            onClick={() => setFilter('all')}
          >
            All studies
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={filter === 'mine'}
            className={`cm-tab ${filter === 'mine' ? 'active' : ''}`}
            disabled={!currentUser}
            onClick={() => setFilter('mine')}
          >
            My studies
          </button>
        </div>
      </form>

      <CommunityError message={error} onRetry={() => setReloadKey((k) => k + 1)} />

      {studies === null ? (
        <CommunityLoading label="Loading studies…" />
      ) : studies.length === 0 ? (
        <div className="cm-empty">
          <p>No studies found.</p>
          {!currentUser && <SignInPrompt what="create your own studies" onOpenAuth={onOpenAuth} />}
        </div>
      ) : (
        <ul className="cm-card-grid" aria-label="Studies">
          {studies.map((s) => (
            <li key={s.id} className="cm-card study-card" data-study-id={s.id}>
              <RouteLink to={`/studies/${encodeURIComponent(s.id)}`} onNavigate={onNavigate} className="cm-card-title">
                {s.name}
              </RouteLink>
              {s.description && <p className="cm-card-desc">{s.description}</p>}
              <div className="cm-card-meta">
                <UserLink username={s.ownerUsername} onNavigate={onNavigate} />
                <span>
                  {s.chapterCount} chapter{s.chapterCount === 1 ? '' : 's'}
                </span>
                {s.visibility !== 'public' && (
                  <span className={`cm-pill cm-pill-${s.visibility}`}>{s.visibility}</span>
                )}
                {s.updatedAt && <span className="cm-muted">{formatDate(s.updatedAt)}</span>}
              </div>
            </li>
          ))}
        </ul>
      )}

      {createOpen && (
        <CreateStudyModal
          onClose={() => setCreateOpen(false)}
          onCreated={(id) => {
            setCreateOpen(false);
            if (id) onNavigate(`/studies/${encodeURIComponent(id)}`);
            else setReloadKey((k) => k + 1);
          }}
        />
      )}
    </CommunityPage>
  );
}

function CreateStudyModal({ onClose, onCreated }: { onClose: () => void; onCreated: (id: string) => void }) {
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [visibility, setVisibility] = useState<StudyVisibility>('public');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = useCallback(async () => {
    const trimmed = name.trim();
    if (!trimmed) {
      setError('Study name is required.');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const study = await createStudy({ name: trimmed.slice(0, 100), description: description.trim().slice(0, 1000), visibility });
      onCreated(study.id);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  }, [name, description, visibility, onCreated]);

  return (
    <CommunityModal
      title="Create Study"
      onClose={onClose}
      testId="create-study-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="create-study-form" className="primary-btn" disabled={busy}>
            {busy ? 'Creating…' : 'Create Study'}
          </button>
        </>
      }
    >
      <form
        id="create-study-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Name</span>
          <input
            className="cm-input"
            name="name"
            maxLength={100}
            required
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Description</span>
          <textarea
            className="cm-input"
            name="description"
            rows={3}
            maxLength={1000}
            value={description}
            onChange={(e) => setDescription(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Visibility</span>
          <select
            className="cm-input"
            name="visibility"
            value={visibility}
            onChange={(e) => setVisibility(e.target.value as StudyVisibility)}
          >
            <option value="public">Public — listed for everyone</option>
            <option value="unlisted">Unlisted — anyone with the link</option>
            <option value="private">Private — only you</option>
          </select>
        </label>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

export default StudiesPage;
