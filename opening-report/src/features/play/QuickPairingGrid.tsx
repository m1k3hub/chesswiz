import Icon from '@/components/Icon';
import { useState } from 'react';
import { createApiClient } from '@/api/client';
import { isAuthEnabled } from '@/config';
import { useAuth } from '@/features/auth/AuthProvider';
import { useAccount } from '@/features/auth/AccountProvider';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayVariant } from '@/types';
import { navigateToRoute } from './playRouting';

const api = createApiClient();

export interface QuickPairingPreset {
  id: string;
  clock: string;
  category: 'Bullet' | 'Blitz' | 'Rapid' | 'Classical';
  baseSeconds: number;
  incrementSeconds: number;
}

export const QUICK_PAIRING_PRESETS: readonly QuickPairingPreset[] = [
  { id: '1+0', clock: '1+0', category: 'Bullet', baseSeconds: 60, incrementSeconds: 0 },
  { id: '2+1', clock: '2+1', category: 'Bullet', baseSeconds: 120, incrementSeconds: 1 },
  { id: '3+0', clock: '3+0', category: 'Blitz', baseSeconds: 180, incrementSeconds: 0 },
  { id: '3+2', clock: '3+2', category: 'Blitz', baseSeconds: 180, incrementSeconds: 2 },
  { id: '5+0', clock: '5+0', category: 'Blitz', baseSeconds: 300, incrementSeconds: 0 },
  { id: '5+3', clock: '5+3', category: 'Blitz', baseSeconds: 300, incrementSeconds: 3 },
  { id: '10+0', clock: '10+0', category: 'Rapid', baseSeconds: 600, incrementSeconds: 0 },
  { id: '10+5', clock: '10+5', category: 'Rapid', baseSeconds: 600, incrementSeconds: 5 },
  { id: '15+10', clock: '15+10', category: 'Rapid', baseSeconds: 900, incrementSeconds: 10 },
  { id: '30+0', clock: '30+0', category: 'Classical', baseSeconds: 1800, incrementSeconds: 0 },
  { id: '30+20', clock: '30+20', category: 'Classical', baseSeconds: 1800, incrementSeconds: 20 },
] as const;

export interface QuickPairingGridProps {
  onOpenCustom: () => void;
}

/**
 * QuickPairingGrid — Lichess-style 12-tile (4×3) quick pairing grid.
 * Clicking any timed preset joins the matching server pairing pool via
 * `POST /api/play/pool/join`; clicking Cancel leaves via `DELETE /api/play/pool/leave`.
 */
export default function QuickPairingGrid({ onOpenCustom }: QuickPairingGridProps) {
  const poolSearch = useWorkspaceStore((s) => s.poolSearch);
  const setPoolSearch = useWorkspaceStore((s) => s.setPoolSearch);
  const { isAuthenticated } = useAuth();
  const account = useAccount();
  const canRate = Boolean(account.user) || (isAuthEnabled() && isAuthenticated);

  const [variant, setVariant] = useState<PlayVariant>('standard');
  const [rated, setRated] = useState(false);
  const [busyKey, setBusyKey] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const toast = window.ScidbWorkspace?.toast || console.log;

  const handleJoin = async (preset: QuickPairingPreset) => {
    if (busyKey) return;
    setError(null);
    setBusyKey(preset.id);
    const effectiveRated = canRate ? rated : false;
    try {
      const res = await api.joinPool({
        baseSeconds: preset.baseSeconds,
        incrementSeconds: preset.incrementSeconds,
        rated: effectiveRated,
        variant,
      });
      if (res.status === 'paired' && res.match) {
        setPoolSearch(null);
        const store = useWorkspaceStore.getState();
        if (store.activeMatchId !== res.match.id) {
          store.setActiveMatch(res.match);
          store.setActiveMatchMoves([]);
        }
        navigateToRoute({ kind: 'game', matchId: res.match.id });
        toast('Opponent found — match starting!', 'success');
      } else if (res.status === 'waiting') {
        setPoolSearch({
          poolKey: res.poolKey,
          entryId: res.entryId,
          label: `${preset.clock} ${preset.category}`,
          baseSeconds: preset.baseSeconds,
          incrementSeconds: preset.incrementSeconds,
          rated: effectiveRated,
          variant,
        });
      }
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setError(msg);
      toast(`Quick pairing failed: ${msg}`, 'warning');
    } finally {
      setBusyKey(null);
    }
  };

  const handleCancel = async () => {
    if (busyKey) return;
    setBusyKey('cancel');
    setError(null);
    try {
      await api.leavePool();
      setPoolSearch(null);
      toast('Cancelled pairing search', 'neutral');
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setError(msg);
      toast(`Failed to cancel search: ${msg}`, 'warning');
    } finally {
      setBusyKey(null);
    }
  };

  return (
    <div className="quick-pairing-wrap">
      <div className="quick-pairing-filters" aria-label="Quick pairing options">
        <div className="qp-toggle-group" role="group" aria-label="Variant">
          <button
            type="button"
            aria-pressed={variant === 'standard'}
            className={`qp-pill ${variant === 'standard' ? 'active' : ''}`}
            onClick={() => setVariant('standard')}
            disabled={Boolean(poolSearch)}
          >
            Standard
          </button>
          <button
            type="button"
            aria-pressed={variant === 'chess960'}
            className={`qp-pill ${variant === 'chess960' ? 'active' : ''}`}
            onClick={() => setVariant('chess960')}
            disabled={Boolean(poolSearch)}
          >
            Chess960
          </button>
        </div>
        <div className="qp-toggle-group" role="group" aria-label="Rating mode">
          <button
            type="button"
            aria-pressed={!rated || !canRate}
            className={`qp-pill ${!rated || !canRate ? 'active' : ''}`}
            onClick={() => setRated(false)}
            disabled={Boolean(poolSearch)}
          >
            Casual
          </button>
          <button
            type="button"
            aria-pressed={rated && canRate}
            className={`qp-pill ${rated && canRate ? 'active' : ''}`}
            onClick={() => canRate && setRated(true)}
            disabled={!canRate || Boolean(poolSearch)}
            title={canRate ? 'Play a rated game' : 'Sign in for rated games'}
          >
            {!canRate && <Icon name="lock" size={13} />} Rated
          </button>
        </div>
      </div>

      {poolSearch && (
        <div className="pool-searching-banner" role="status" aria-live="polite">
          <span className="pool-pulse-dot" aria-hidden="true" />
          <div className="pool-searching-text">
            <strong>Searching for opponent…</strong>
            <small>
              {poolSearch.label} · {poolSearch.variant === 'chess960' ? 'Chess960' : 'Standard'} ·{' '}
              {poolSearch.rated ? 'Rated' : 'Casual'}
            </small>
          </div>
          <button
            type="button"
            className="ghost-btn pool-cancel-btn"
            onClick={() => void handleCancel()}
            disabled={busyKey === 'cancel'}
          >
            Cancel
          </button>
        </div>
      )}

      {error && (
        <div className="play-inline-error" role="alert">
          {error}
        </div>
      )}

      <div className="quick-pairing-grid" role="group" aria-label="Quick pairing time controls">
        {QUICK_PAIRING_PRESETS.map((preset) => {
          const isSearchingThis =
            poolSearch !== null &&
            poolSearch.baseSeconds === preset.baseSeconds &&
            poolSearch.incrementSeconds === preset.incrementSeconds;
          return (
            <button
              key={preset.id}
              type="button"
              className={`qp-tile qp-${preset.category.toLowerCase()} ${isSearchingThis ? 'searching' : ''}`}
              title={`${preset.baseSeconds / 60} min + ${preset.incrementSeconds} sec per move`}
              data-preset={preset.id}
              disabled={busyKey !== null || (poolSearch !== null && !isSearchingThis)}
              onClick={() => (isSearchingThis ? void handleCancel() : void handleJoin(preset))}
            >
              <span className="qp-clock">{preset.clock}</span>
              <span className="qp-category"><Icon name={preset.category} size={15} />{isSearchingThis ? 'Searching…' : preset.category}</span>
            </button>
          );
        })}
        <button
          type="button"
          className="qp-tile qp-custom"
          data-preset="custom"
          disabled={Boolean(poolSearch)}
          onClick={onOpenCustom}
        >
          <span className="qp-clock">Custom</span>
          <span className="qp-category"><Icon name="sliders" size={15} />Settings</span>
        </button>
      </div>
    </div>
  );
}
