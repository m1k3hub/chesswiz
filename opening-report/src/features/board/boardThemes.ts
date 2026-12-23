/*
 * boardThemes — Lichess-grade board color palettes, piece-set catalog, and
 * right-click annotation colors for ChessBoard.
 */

export type BoardThemeId =
  | 'lagoon'
  | 'brown'
  | 'green'
  | 'blue'
  | 'walnut'
  | 'purple'
  | 'marble';

export type PieceSetId =
  | 'merida'
  | 'wizard'
  | 'rhosgfx'
  | 'celtic'
  | 'chessnut'
  | 'burnett';

export type ArrowColorKey = 'green' | 'red' | 'blue' | 'yellow';

export interface BoardTheme {
  id: BoardThemeId;
  label: string;
  light: string;
  dark: string;
  coordLight: string;
  coordDark: string;
  selected: string;
  lastMoveLight: string;
  lastMoveDark: string;
  legalDot: string;
  legalRing: string;
  premoveLight: string;
  premoveDark: string;
  frameBorder: string;
  arrowColors: Record<ArrowColorKey, string>;
}

export interface PieceSetMeta {
  id: PieceSetId;
  label: string;
  author: string;
  license: string;
}

export const ARROW_COLORS: Record<ArrowColorKey, string> = {
  green: '#15781b',
  red: '#dc2626',
  blue: '#2563eb',
  yellow: '#d97706',
};

export const REVIEW_BEST_ARROW_COLOR = '#0d9488';

export const BOARD_THEMES: Record<BoardThemeId, BoardTheme> = {
  lagoon: {
    id: 'lagoon',
    label: 'Lagoon',
    light: '#e8e9d8',
    dark: '#61928c',
    coordLight: '#396962',
    coordDark: '#f6f8e7',
    selected: 'rgba(255, 198, 58, 0.52)',
    lastMoveLight: '#f5e69f',
    lastMoveDark: '#bfbe66',
    legalDot: 'rgba(17, 58, 50, 0.38)',
    legalRing: 'rgba(17, 58, 50, 0.50)',
    premoveLight: '#d7bfed',
    premoveDark: '#a88fc9',
    frameBorder: '#41665f',
    arrowColors: ARROW_COLORS,
  },
  brown: {
    id: 'brown',
    label: 'Wood',
    light: '#f0d9b5',
    dark: '#b58863',
    coordLight: '#b58863',
    coordDark: '#f0d9b5',
    selected: 'rgba(20, 85, 30, 0.48)',
    lastMoveLight: '#cdd26a',
    lastMoveDark: '#aaa23a',
    legalDot: 'rgba(20, 85, 30, 0.36)',
    legalRing: 'rgba(20, 85, 30, 0.44)',
    premoveLight: '#9f85d6',
    premoveDark: '#7b5cb8',
    frameBorder: '#473628',
    arrowColors: ARROW_COLORS,
  },
  green: {
    id: 'green',
    label: 'Green',
    light: '#eeeed2',
    dark: '#769656',
    coordLight: '#769656',
    coordDark: '#eeeed2',
    selected: 'rgba(246, 246, 105, 0.72)',
    lastMoveLight: '#f6f669',
    lastMoveDark: '#baca2b',
    legalDot: 'rgba(20, 45, 20, 0.28)',
    legalRing: 'rgba(20, 45, 20, 0.36)',
    premoveLight: '#a78bfa',
    premoveDark: '#6d4db5',
    frameBorder: '#3b4d2b',
    arrowColors: ARROW_COLORS,
  },
  blue: {
    id: 'blue',
    label: 'Slate Blue',
    light: '#dee3e6',
    dark: '#8ca2ad',
    coordLight: '#6b828e',
    coordDark: '#eef2f5',
    selected: 'rgba(37, 99, 235, 0.42)',
    lastMoveLight: '#b3d7f4',
    lastMoveDark: '#6ca0cc',
    legalDot: 'rgba(20, 60, 100, 0.34)',
    legalRing: 'rgba(20, 60, 100, 0.44)',
    premoveLight: '#a98fe8',
    premoveDark: '#7256b8',
    frameBorder: '#3c4c57',
    arrowColors: ARROW_COLORS,
  },
  walnut: {
    id: 'walnut',
    label: 'Walnut',
    light: '#d8ba96',
    dark: '#7c5338',
    coordLight: '#7c5338',
    coordDark: '#e6cfb2',
    selected: 'rgba(34, 139, 34, 0.48)',
    lastMoveLight: '#c9c462',
    lastMoveDark: '#9d9434',
    legalDot: 'rgba(30, 15, 5, 0.34)',
    legalRing: 'rgba(30, 15, 5, 0.44)',
    premoveLight: '#a483d9',
    premoveDark: '#6c49a8',
    frameBorder: '#3b2619',
    arrowColors: ARROW_COLORS,
  },
  purple: {
    id: 'purple',
    label: 'Royal Purple',
    light: '#ebe3f5',
    dark: '#8865ad',
    coordLight: '#725096',
    coordDark: '#f3edfa',
    selected: 'rgba(234, 179, 8, 0.56)',
    lastMoveLight: '#f2e088',
    lastMoveDark: '#b99c47',
    legalDot: 'rgba(45, 20, 80, 0.34)',
    legalRing: 'rgba(45, 20, 80, 0.42)',
    premoveLight: '#f094c2',
    premoveDark: '#c04b8c',
    frameBorder: '#433059',
    arrowColors: ARROW_COLORS,
  },
  marble: {
    id: 'marble',
    label: 'Marble',
    light: '#eceae4',
    dark: '#959ca3',
    coordLight: '#697078',
    coordDark: '#f5f4f0',
    selected: 'rgba(20, 130, 90, 0.44)',
    lastMoveLight: '#c3e2b8',
    lastMoveDark: '#82ae79',
    legalDot: 'rgba(30, 35, 42, 0.32)',
    legalRing: 'rgba(30, 35, 42, 0.42)',
    premoveLight: '#a890e0',
    premoveDark: '#7358b0',
    frameBorder: '#42474d',
    arrowColors: ARROW_COLORS,
  },
};

export const BOARD_THEME_LIST: BoardTheme[] = [
  BOARD_THEMES.lagoon,
  BOARD_THEMES.brown,
  BOARD_THEMES.green,
  BOARD_THEMES.blue,
  BOARD_THEMES.walnut,
  BOARD_THEMES.purple,
  BOARD_THEMES.marble,
];

export const PIECE_SETS: PieceSetMeta[] = [
  { id: 'merida', label: 'Merida', author: 'Armando H. Marroquin', license: 'GPL-2.0+' },
  { id: 'wizard', label: 'Wizard', author: 'Chesswiz', license: 'GPL-2.0+' },
  { id: 'rhosgfx', label: 'RhosGFX', author: 'RhosGFX', license: 'CC0-1.0' },
  { id: 'celtic', label: 'Celtic', author: 'Maurizio Monge', license: 'MIT' },
  { id: 'chessnut', label: 'Chessnut', author: 'Alexis Luengas', license: 'Apache-2.0' },
  { id: 'burnett', label: 'Burnett', author: 'Colin M. L. Burnett', license: 'GPL-2.0+' },
];

export const VALID_THEME_IDS = new Set<string>(Object.keys(BOARD_THEMES));
export const VALID_PIECE_SET_IDS = new Set<string>(PIECE_SETS.map((s) => s.id));

export function getBoardTheme(id: BoardThemeId | string): BoardTheme {
  return BOARD_THEMES[id as BoardThemeId] ?? BOARD_THEMES.brown;
}

export function getPieceSvgUrl(pieceSet: PieceSetId, color: 'w' | 'b', pieceType: string): string {
  return `/pieces/${pieceSet}/${color}${pieceType.toUpperCase()}.svg`;
}
