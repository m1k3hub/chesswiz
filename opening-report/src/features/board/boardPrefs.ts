/*
 * boardPrefs — persistent board preferences (piece set, board theme, audio,
 * coordinates, premove, confirm move, zen mode) backed by localStorage with
 * reactive subscription across components.
 */

import { useSyncExternalStore } from 'react';
import {
  VALID_PIECE_SET_IDS,
  VALID_THEME_IDS,
  type BoardThemeId,
  type PieceSetId,
} from './boardThemes';

export interface BoardPreferences {
  pieceSet: PieceSetId;
  boardTheme: BoardThemeId;
  soundEnabled: boolean;
  showCoordinates: boolean;
  confirmMove: boolean;
  premoveEnabled: boolean;
  zenMode: boolean;
  animatePieces: boolean;
}

export type BoardPrefs = BoardPreferences;

export const BOARD_PREFS_STORAGE_KEY = 'chesswiz.boardPrefs.v1';

export const DEFAULT_BOARD_PREFS: BoardPreferences = {
  pieceSet: 'burnett',
  boardTheme: 'lagoon',
  soundEnabled: true,
  showCoordinates: true,
  confirmMove: false,
  premoveEnabled: true,
  zenMode: false,
  animatePieces: true,
};

function sanitizePrefs(raw: unknown): BoardPreferences {
  if (!raw || typeof raw !== 'object') return { ...DEFAULT_BOARD_PREFS };
  const obj = raw as Record<string, unknown>;
  return {
    pieceSet:
      typeof obj.pieceSet === 'string' && VALID_PIECE_SET_IDS.has(obj.pieceSet)
        ? (obj.pieceSet as PieceSetId)
        : DEFAULT_BOARD_PREFS.pieceSet,
    boardTheme:
      typeof obj.boardTheme === 'string' && VALID_THEME_IDS.has(obj.boardTheme)
        ? (obj.boardTheme as BoardThemeId)
        : DEFAULT_BOARD_PREFS.boardTheme,
    soundEnabled:
      typeof obj.soundEnabled === 'boolean'
        ? obj.soundEnabled
        : DEFAULT_BOARD_PREFS.soundEnabled,
    showCoordinates:
      typeof obj.showCoordinates === 'boolean'
        ? obj.showCoordinates
        : DEFAULT_BOARD_PREFS.showCoordinates,
    confirmMove:
      typeof obj.confirmMove === 'boolean'
        ? obj.confirmMove
        : DEFAULT_BOARD_PREFS.confirmMove,
    premoveEnabled:
      typeof obj.premoveEnabled === 'boolean'
        ? obj.premoveEnabled
        : DEFAULT_BOARD_PREFS.premoveEnabled,
    zenMode:
      typeof obj.zenMode === 'boolean'
        ? obj.zenMode
        : DEFAULT_BOARD_PREFS.zenMode,
    animatePieces:
      typeof obj.animatePieces === 'boolean'
        ? obj.animatePieces
        : DEFAULT_BOARD_PREFS.animatePieces,
  };
}

export function loadBoardPrefs(): BoardPreferences {
  if (typeof window === 'undefined') return { ...DEFAULT_BOARD_PREFS };
  try {
    const raw = window.localStorage.getItem(BOARD_PREFS_STORAGE_KEY);
    if (!raw) return { ...DEFAULT_BOARD_PREFS };
    return sanitizePrefs(JSON.parse(raw));
  } catch {
    return { ...DEFAULT_BOARD_PREFS };
  }
}

let cachedPrefs: BoardPreferences = loadBoardPrefs();
const listeners = new Set<() => void>();

function emit(): void {
  for (const fn of listeners) {
    fn();
  }
}

export function getBoardPrefs(): BoardPreferences {
  return cachedPrefs;
}

export function saveBoardPrefs(next: BoardPreferences): BoardPreferences {
  const sanitized = sanitizePrefs(next);
  cachedPrefs = sanitized;
  if (typeof window !== 'undefined') {
    try {
      window.localStorage.setItem(BOARD_PREFS_STORAGE_KEY, JSON.stringify(sanitized));
    } catch {
      // Ignore storage quota or private-browsing failures.
    }
  }
  emit();
  return sanitized;
}

export function updateBoardPref<K extends keyof BoardPreferences>(
  key: K,
  value: BoardPreferences[K],
): BoardPreferences {
  return saveBoardPrefs({ ...cachedPrefs, [key]: value });
}

export function resetBoardPrefs(): BoardPreferences {
  return saveBoardPrefs({ ...DEFAULT_BOARD_PREFS });
}

/** Reload cached prefs from localStorage (useful after test localStorage changes). */
export function reloadBoardPrefs(): BoardPreferences {
  cachedPrefs = loadBoardPrefs();
  emit();
  return cachedPrefs;
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function useBoardPrefs(): {
  prefs: BoardPreferences;
  setPref: <K extends keyof BoardPreferences>(key: K, value: BoardPreferences[K]) => void;
  resetPrefs: () => void;
} {
  const prefs = useSyncExternalStore(subscribe, getBoardPrefs, () => DEFAULT_BOARD_PREFS);
  return {
    prefs,
    setPref: updateBoardPref,
    resetPrefs: resetBoardPrefs,
  };
}
