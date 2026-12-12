export type DatabaseFormat = 'SCI' | 'SI3' | 'CBH' | 'CBV' | 'PGN';

export interface Database {
  id: string;
  name: string;
  format: DatabaseFormat;
  games: number;
  readOnly: boolean;
}

export interface GameSummary {
  id: string;
  white: string;
  whiteElo: number;
  black: string;
  blackElo: number;
  event: string;
  site: string;
  date: string;
  result: string;
  eco: string;
}

export type SearchType = 'advanced' | 'material' | 'rating' | 'cql';

export interface AdvancedQuery {
  white?: string;
  black?: string;
  event?: string;
  site?: string;
  ecoFrom?: string;
  ecoTo?: string;
  result?: string;
  yearFrom?: number;
  yearTo?: number;
}

export interface MaterialQuery {
  whiteQ?: number;
  whiteR?: number;
  whiteB?: number;
  whiteN?: number;
  whiteP?: number;
  blackQ?: number;
  blackR?: number;
  blackB?: number;
  blackN?: number;
  blackP?: number;
  imbalance?: 'up' | 'down' | 'equal';
}

export interface RatingQuery {
  whiteEloMin?: number;
  whiteEloMax?: number;
  blackEloMin?: number;
  blackEloMax?: number;
  averageEloMin?: number;
  averageEloMax?: number;
}

export interface CqlQuery {
  cql?: string;
}

export type SearchQuery = AdvancedQuery | MaterialQuery | RatingQuery | CqlQuery;

export interface SearchPayload {
  databaseId?: string;
  type: SearchType;
  query: SearchQuery;
}

export interface SearchJob {
  jobId: string;
  status: 'pending' | 'running' | 'complete' | 'error' | 'cancelled' | 'stopped';
  total: number;
  games?: GameSummary[];
  query?: SearchPayload;
}

export interface EngineInfo {
  engineId: string;
  name: string;
  path: string;
}

export interface AnalysisLine {
  pv: string;
  eval: string;
  depth: number;
}

export interface AnalysisJob {
  jobId: string;
  status: 'pending' | 'running' | 'complete' | 'stopped' | 'unknown';
  fen: string;
  depth: number;
  multiPv: number;
  lines: AnalysisLine[];
  nodes: number;
  nps: number;
  startedAt?: number;
}

export interface OpeningMove {
  san: string;
  uci: string;
  games: number;
  score: number;
  white: number;
  draw: number;
  black: number;
  eco: string;
}

export interface SavedWorkingSet {
  id: string;
  name: string;
  games: GameSummary[];
}

export interface WorkspaceState {
  activeDatabaseId: string;
  activeGameId: string | null;
  activePanel: string;
  currentFen: string;
  pendingJobId: string | null;
  workingSet: GameSummary[];
  savedWorkingSets: SavedWorkingSet[];
  activeSearchJobId: string | null;
  activeEngineJobId: string | null;
}

export type WorkspaceListener = (state: WorkspaceState) => void;

// ===== Search & Tree hardening types (milestone 3) =====

export type GameSortField = 'white' | 'black' | 'event' | 'site' | 'date' | 'eco' | 'result';
export type SortOrder = 'asc' | 'desc';

export interface PaginatedGamesRequest {
  databaseId?: string;
  page?: number;
  limit?: number;
  sort?: GameSortField;
  order?: SortOrder;
  query?: string;
}

export interface PaginatedGames {
  games: GameSummary[];
  page: number;
  limit: number;
  total: number;
  totalPages: number;
}

export interface OpeningTreeRequest {
  moves: { uci: string; san: string }[];
  fen?: string;
  source?: string;
}

export interface EcoEntry {
  code: string;
  name: string;
  games: number;
}

export type IndexType = 'players' | 'events' | 'sites' | 'annotators' | 'eco';

export interface NamebaseEntry {
  id: string;
  name: string;
  games: number;
}

// ===== Job types =====

export type JobStatus = 'pending' | 'running' | 'complete' | 'error' | 'cancelled' | 'stopped';
export type JobType = 'search' | 'import' | 'export' | 'report' | 'maintenance' | 'analysis';

export interface JobProgress {
  jobId: string;
  type: JobType;
  status: JobStatus;
  progress: number;
  total: number;
  databaseId?: string;
  message?: string;
  startedAt: number;
  finishedAt?: number;
  result?: unknown;
}

export interface ImportPayload {
  databaseId: string;
  format: DatabaseFormat;
  filename: string;
}

export interface ExportPayload {
  databaseId: string;
  format: DatabaseFormat;
  gameIds?: string[];
}

export interface ImportJob {
  jobId: string;
  type: 'import';
  status: JobStatus;
  progress: number;
  total: number;
  databaseId: string;
  filename: string;
  format: DatabaseFormat;
  message: string;
  startedAt: number;
  finishedAt?: number;
}

export interface ExportJob {
  jobId: string;
  type: 'export';
  status: JobStatus;
  progress: number;
  total: number;
  databaseId: string;
  format: DatabaseFormat;
  gameCount: number;
  downloadUrl?: string;
  message: string;
  startedAt: number;
  finishedAt?: number;
}

// ===== Opening Report types =====

export interface MoveEntry {
  san: string;
  uci: string;
}

export interface OpeningInfo {
  eco: string;
  name: string;
}

export interface ExplorerMove {
  uci: string;
  san: string;
  white: number;
  draws: number;
  black: number;
  averageRating?: number;
}

export interface TopGame {
  id: string;
  month?: string;
}

export interface ExplorerOpts {
  source?: string;
  speed?: string;
  ratings?: number[];
}

export interface ExplorerData {
  white: number;
  draws: number;
  black: number;
  moves: ExplorerMove[];
  opening?: OpeningInfo;
  turn: string;
  topGames: TopGame[];
  fen: string;
}

export interface EloRange {
  label: string;
  min: number;
  max: number;
}

export interface EloSegment {
  range: EloRange;
  data: ExplorerData;
}

export interface YearlyData {
  year: number;
  count: number;
}

export interface HistoricalData {
  yearlyData: YearlyData[];
  topGames: TopGame[];
  totalGames: number;
}

export interface GameWithPgn extends TopGame {
  pgn: string | null;
  index: number;
}

export interface CharacterTrait {
  icon: string;
  title: string;
  desc: string;
}

export interface TacticPosition {
  fen: string;
  solution: string;
  solutionUci: string;
  motif: string;
  turn: string;
  moveNum: number;
  gamePgn: string;
}

export interface Transposition {
  moves: string;
  description: string;
}

export interface Maneuver {
  key: string;
  piece: string;
  color: string;
  pathStr: string;
  games: number;
  frequency: string;
  successLabel: string;
}

export interface ReportOptions {
  source: string;
  speed: string;
  ratingRange: string;
}

export interface ReportData {
  moves: MoveEntry[];
  fen: string;
  openingInfo: OpeningInfo;
  mainData: ExplorerData;
  eloData: EloSegment[];
  historicalData: HistoricalData;
  topGames: TopGame[];
  gamesWithPgn: GameWithPgn[];
  characterization: CharacterTrait[];
  transpositions: Transposition[];
  maneuvers: Maneuver[];
  tactics: TacticPosition[];
  options: ReportOptions;
}

// ===== Game Editor types (milestone 2) =====

/** Numeric annotation glyph, e.g. $1 = "!". */
export interface NAG {
  code: number;
  label: string;
}

/** A text comment attached to a move or position. */
export interface Comment {
  text: string;
  color?: string;
}

/** A non-move annotation such as a clock time or evaluation mark. */
export interface Annotation {
  type: 'clock' | 'eval' | 'arrow' | 'square';
  value: string;
  from?: string;
  to?: string;
  color?: string;
}

/** A sub-line branching from a parent move. */
export interface Variation {
  id: string;
  moves: EditorMove[];
  comment?: Comment;
}

/** A single move inside the game tree (main line or variation). */
export interface EditorMove {
  id: string;
  san: string;
  uci: string;
  fen: string;
  color: 'w' | 'b';
  ply: number;
  comment?: Comment;
  nags: NAG[];
  annotations: Annotation[];
  variations: Variation[];
}

/** Editable PGN-style header tags. */
export interface GameHeaders {
  Event?: string;
  Site?: string;
  Date?: string;
  Round?: string;
  White?: string;
  Black?: string;
  WhiteElo?: string;
  BlackElo?: string;
  Result?: string;
  ECO?: string;
  [key: string]: string | undefined;
}

/** Full game detail returned by GET /games/:id. */
export interface GameDetail {
  id: string;
  headers: GameHeaders;
  moves: EditorMove[];
  pgn: string;
}

/** Payload for PATCH /games/:id — update headers and/or top-level comments. */
export interface GameUpdatePayload {
  headers?: Partial<GameHeaders>;
  comment?: Comment;
}

/** Payload for POST /games/:id/variations — create a new variation at a move. */
export interface VariationPayload {
  parentMoveId: string;
  moves: { san: string }[];
  comment?: Comment;
}

/** Payload for POST /games/:id/moves/:moveId/comments. */
export interface MoveCommentPayload {
  comment: Comment;
}

// ===== Maintenance types (milestone 5) =====

export type MaintenanceOperation =
  | 'duplicate-detection'
  | 'eco-stats'
  | 'compaction'
  | 'strip-variants';

export interface MaintenanceJobRequest {
  databaseId: string;
  operation: MaintenanceOperation;
}

export interface DuplicateGroup {
  gameId: string;
  duplicates: string[];
  white: string;
  black: string;
  date: string;
}

export interface EcoStatRow {
  eco: string;
  name: string;
  games: number;
  whiteScore: number;
  drawRate: number;
}

export interface CompactionResult {
  bytesBefore: number;
  bytesAfter: number;
  savedBytes: number;
  savedPercent: number;
}

export interface StripResult {
  strippedVariations: number;
  strippedComments: number;
  strippedNags: number;
}

export interface MaintenanceReport {
  jobId: string;
  operation: MaintenanceOperation;
  databaseId: string;
  status: JobStatus;
  duplicates?: DuplicateGroup[];
  ecoStats?: EcoStatRow[];
  compaction?: CompactionResult;
  strip?: StripResult;
  message?: string;
}

// ===== Crosstable types (milestone 5) =====

export interface CrosstableQuery {
  event?: string;
  site?: string;
  players?: string[];
}

export interface CrosstablePlayerRow {
  player: string;
  games: number;
  points: number;
  wins: number;
  draws: number;
  losses: number;
  sonnebornBerger: number;
  rank: number;
}

export interface CrosstableResult {
  event: string;
  site: string;
  players: CrosstablePlayerRow[];
  totalRounds: number;
}

// ===== Preparation types (milestone 4) =====

/** A single move entry inside a repertoire line. */
export interface RepertoireEntry {
  san: string;
  uci: string;
  fen: string;
  comment?: string;
}

/** A repertoire line for one side (White or Black). */
export interface Repertoire {
  id: string;
  name: string;
  side: 'white' | 'black';
  eco: string;
  moves: RepertoireEntry[];
  updatedAt: string;
}

/** Request body for POST /prep/reports (opening prep). */
export interface OpeningPrepRequest {
  repertoireId: string;
  databaseId?: string;
}

/** Request body for POST /players/:id/prep (opponent prep). */
export interface PlayerPrepRequest {
  playerId: string;
  databaseId?: string;
  color?: 'white' | 'black';
}

/** A player summary returned by GET /players. */
export interface PlayerSummary {
  id: string;
  name: string;
  elo: number;
  title?: string;
  country?: string;
  games: number;
}

/** A detailed player card returned by GET /players/:id/card. */
export interface PlayerCard {
  id: string;
  name: string;
  elo: number;
  title?: string;
  country?: string;
  peakElo: number;
  games: number;
  winRate: number;
  drawRate: number;
  lossRate: number;
  topOpenings: { eco: string; name: string; games: number; score: number }[];
  recentGames: GameSummary[];
}

/** A prep report (opening or opponent) returned by POST /prep/reports or POST /players/:id/prep. */
export interface PrepReport {
  jobId: string;
  status: JobStatus;
  type: 'opening' | 'opponent';
  subject: string;
  databaseId: string;
  lines: PrepLine[];
  summary: string;
  createdAt: number;
}

/** A single line inside a prep report. */
export interface PrepLine {
  san: string;
  uci: string;
  games: number;
  whiteScore: number;
  blackScore: number;
  performance: 'good' | 'solid' | 'risky' | 'rare' | 'neutral';
  note: string;
}

/* ---------- Online play (Phase 1 Lichess ICS parity) ---------- */

export type PlayMode = 'analysis' | 'play';

export type AppRoute =
  | { kind: 'play' }
  | { kind: 'game'; matchId: string }
  | { kind: 'challenge'; challengeId: string }
  | { kind: 'tv' }
  | { kind: 'profile'; username: string }
  | { kind: 'players' }
  | { kind: 'friends' }
  | { kind: 'analysis' };

export interface AccountUser {
  id: string;
  username: string;
  displayName: string;
  bio: string;
  country: string | null;
  title: string | null;
  createdAt: number;
  lastSeenAt: number;
}

export interface AccountMeResponse {
  authenticated: boolean;
  user: AccountUser | null;
  csrfToken: string | null;
}

export interface AccountAuthResponse {
  user: AccountUser;
  csrfToken: string;
  upgradedFromGuest?: string;
}

export interface AccountProfilePatch {
  bio?: string;
  country?: string | null;
  displayName?: string;
}

export type PlayPerf =
  | 'bullet'
  | 'blitz'
  | 'rapid'
  | 'classical'
  | 'correspondence'
  | 'chess960'
  | 'threeCheck'
  | 'kingOfTheHill'
  | 'crazyhouse'
  | 'antichess'
  | 'losers';

export interface PlayRatingChange {
  perf: PlayPerf | string;
  before: number;
  after: number;
  delta: number;
}

export interface PlayRatingChanges {
  white?: PlayRatingChange;
  black?: PlayRatingChange;
}

export interface BillingStatus {
  active: boolean;
  status: string;
  plan: string;
  currentPeriodEnd: number;
  cancelAtPeriodEnd: boolean;
}

/** Every chess variant accepted across seeks, challenges, tournaments, simuls & matches. */
export type ChessVariant =
  | 'standard'
  | 'chess960'
  | 'threeCheck'
  | 'kingOfTheHill'
  | 'crazyhouse'
  | 'antichess'
  | 'losers';

export type PlayVariant = ChessVariant;

/** Crazyhouse pocket piece letters (uppercase, side-independent). */
export type PocketPiece = 'P' | 'N' | 'B' | 'R' | 'Q';

/** Server-authoritative variant extras (Three-Check counters, Crazyhouse pockets). */
export interface VariantState {
  checks?: { w: number; b: number };
  pockets?: { w: Record<string, number>; b: Record<string, number> };
}

export type PlayTimeControlKind =
  | 'unlimited'
  | 'bullet'
  | 'blitz'
  | 'rapid'
  | 'classical'
  | 'correspondence';

export interface PlayTimeControl {
  kind: PlayTimeControlKind;
  baseSeconds: number;      // initial clock, 0 = unlimited
  incrementSeconds: number;  // per-move increment
  daysPerMove?: number;     // correspondence: 1 | 2 | 3 | 5 | 7 | 14
}

export interface PlayUser {
  id: string;        // OIDC subject, account id, 'guest-<random>', or 'ai-stockfish-L{level}'
  name: string;      // display name; 'Guest-XXXX' for anonymous
  username?: string; // registered account handle when available
  rating: number;    // Glicko-2 rating; provisional default for guests
  title?: string;
  isGuest?: boolean;
  isAi?: boolean;
  aiLevel?: number;
}

export interface PlaySeek {
  id: string;
  owner: PlayUser;          // null/anonymous for open seeks
  timeControl: PlayTimeControl;
  variant: PlayVariant;
  rated: boolean;
  color: 'w' | 'b' | 'random';
  ratingRange: [number, number] | null;
  startFen?: string;        // custom/Chess960 start
  createdAt: number;        // epoch ms
}

export type PlayMatchState = 'seeking' | 'paired' | 'playing' | 'finished';

export type PlayResult =
  | { kind: 'mate'; winner: 'w' | 'b' }
  | { kind: 'resign'; winner: 'w' | 'b' }
  | { kind: 'timeout'; winner: 'w' | 'b' }
  | { kind: 'draw'; reason: 'agreement' | 'stalemate' | 'insufficient' | 'threefold' | 'fifty' | 'timeout-both' }
  | { kind: 'aborted' }      // no rated effect, too few plies
  | { kind: 'adjourned' }
  /** Variant-specific win (King of the Hill, Three-Check, Antichess, Losers...). */
  | { kind: 'variant'; winner: 'w' | 'b'; reason?: string };

export interface PlayMatch {
  id: string;
  variant: PlayVariant;
  timeControl: PlayTimeControl;
  rated: boolean;
  white: PlayUser;
  black: PlayUser;
  startFen: string;
  ply: number;              // moves played (0 = start)
  status: PlayMatchState;
  result: PlayResult | null;
  clocks: { whiteMs: number; blackMs: number };  // server snapshot at last event
  clockUpdatedAt: number;   // epoch ms of clock snapshot
  drawOfferSide: 'w' | 'b' | null;
  rematchOfferSide: 'w' | 'b' | null;
  takebackOfferSide?: 'w' | 'b' | null;
  spectators?: number;
  ratingChanges?: PlayRatingChanges | null;
  conditionalPremoves?: Record<string, string>;
  myTurn?: boolean;
  /** Mock-only: the tab that arbitrates clocks/timeout. Not part of the wire
   *  contract; the real server handles this server-side. */
  arbiterId?: string;
  /** Three-Check counters / Crazyhouse pockets for native variants. */
  variantState?: VariantState | null;
  /** Arena / Swiss tournament this match belongs to (if any). */
  tournamentId?: string | null;
  /** Arena tournament match where players may berserk before their first move. */
  berserkable?: boolean;
  whiteBerserk?: boolean;
  blackBerserk?: boolean;
}

export interface PlayMove {
  ply: number;
  san: string;
  uci: string;
  fen: string;
  clockMsAfter: number;
  latencyMs: number;
}

export interface PlayGuestSession {
  guestId: string;
  guestToken: string;
  name: string;
}

export interface PlayWsTicket {
  ticket: string;
  userId: string;
  name: string;
  isGuest: boolean;
  expiresIn: number;
}

export interface PlayMe {
  userId: string;
  name: string;
  isGuest: boolean;
}

export interface PlayPoolJoinPayload {
  baseSeconds: number;
  incrementSeconds: number;
  rated: boolean;
  variant: PlayVariant;
}

export type PlayPoolJoinResponse =
  | { status: 'waiting'; poolKey: string; entryId: string }
  | { status: 'paired'; match: PlayMatch };

export type PlayChallengeStatus = 'open' | 'accepted' | 'declined' | 'cancelled' | 'expired';

export interface PlayChallengePayload {
  timeControl: PlayTimeControl;
  variant: PlayVariant;
  color: 'random' | 'white' | 'black';
  rated: boolean;
  startFen?: string;
  targetUsername?: string;
}

export interface PlayChallenge {
  id: string;
  url: string;
  challenger: PlayUser;
  targetUserId?: string | null;
  targetUsername?: string | null;
  timeControl: PlayTimeControl;
  variant: PlayVariant;
  color: 'random' | 'white' | 'black';
  rated: boolean;
  status: PlayChallengeStatus;
  matchId?: string | null;
  startFen?: string | null;
  createdAt: number;
  expiresAt: number;
}

export interface PlayAiPayload {
  level: number;
  color: 'random' | 'white' | 'black';
  variant: PlayVariant;
  timeControl: PlayTimeControl;
  startFen?: string;
}

export interface PlayMatchSummary {
  id: string;
  variant: PlayVariant;
  timeControl: PlayTimeControl;
  rated: boolean;
  white: PlayUser;
  black: PlayUser;
  status?: PlayMatchState;
  ply?: number;
  movesCount?: number;
  spectators?: number;
  startedAt?: number;
  clocks?: { whiteMs: number; blackMs: number };
  clockUpdatedAt?: number;
  startFen?: string;
  result?: PlayResult | null;
  myTurn?: boolean;
  ratingChanges?: PlayRatingChanges | null;
}

export interface PlayMyGamesResponse {
  active: PlayMatchSummary[];
  recent: PlayMatchSummary[];
}

export interface PlayLiveGamesResponse {
  matches: PlayMatchSummary[];
  count: number;
}

export interface PlayTvResponse {
  match: PlayMatch | null;
  moves: PlayMove[];
  spectators: number;
}

export interface PlayChatMessage {
  id: string;
  matchId: string;
  from?: string;
  side?: 'w' | 'b';
  name: string;
  text: string;
  ts: number;
}

export interface ReviewPly {
  ply: number;
  san: string;
  uci: string;
  fenBefore: string;
  evalCp: number;
  mate: number | null;
  winPct: number;
  bestMove: string | null;
  classification: string;
  cpLoss: number;
}

export interface ReviewSideSummary {
  inaccuracies: number;
  mistakes: number;
  blunders: number;
}

export interface ReviewKeyMoment {
  ply: number;
  san: string;
  reason: string;
  bestMove: string | null;
}

export interface GameReviewResult {
  status: 'none' | 'running' | 'complete' | 'error';
  matchId: string;
  completed?: number;
  total?: number;
  whiteAccuracy?: number;
  blackAccuracy?: number;
  whiteAcpl?: number;
  blackAcpl?: number;
  summary?: {
    white: ReviewSideSummary;
    black: ReviewSideSummary;
  };
  plies?: ReviewPly[];
  keyMoments?: ReviewKeyMoment[];
  error?: string;
}

/** Server→client event union for the /api/ws/play channel (and the mock). */
export type PlayEvent =
  | { type: 'seek.list'; seeks: PlaySeek[] }
  | { type: 'seek.created'; seek: PlaySeek }
  | { type: 'seek.cancelled'; seekId: string }
  | { type: 'match.paired'; match: PlayMatch }
  | { type: 'match.resync'; match: PlayMatch; moves: PlayMove[]; spectators?: number }
  | { type: 'match.move'; matchId: string; move: PlayMove; clocks: PlayMatch['clocks']; clockUpdatedAt: number; variantState?: VariantState | null }
  | { type: 'match.finish'; matchId: string; result: PlayResult; clocks: PlayMatch['clocks']; ratingChanges?: PlayRatingChanges | null }
  | { type: 'match.clock'; matchId: string; clocks: PlayMatch['clocks']; clockUpdatedAt?: number; addedBy?: 'w' | 'b'; addedMs?: number }
  | { type: 'match.takeback'; matchId: string; match: PlayMatch; moves: PlayMove[] }
  | { type: 'match.spectators'; matchId: string; count: number }
  | { type: 'match.offer'; matchId: string; offer: 'draw' | 'rematch' | 'takeback'; side: 'w' | 'b' }
  | { type: 'match.offer.response'; matchId: string; offer: 'draw' | 'rematch' | 'takeback'; accepted: boolean; side: 'w' | 'b' }
  | { type: 'match.chat'; matchId: string; side?: 'w' | 'b'; from?: string; name?: string; text: string; ts?: number }
  | { type: 'match.review.progress'; matchId: string; completed: number; total: number }
  | { type: 'match.review.done'; matchId: string; review: GameReviewResult }
  | { type: 'challenge.received'; challenge: PlayChallenge }
  | { type: 'challenge.declined'; challengeId: string }
  | { type: 'match.error'; code: string; message: string }
  | { type: 'tournament.paired'; tournamentId: string; match: PlayMatch }
  | { type: 'match.berserk'; matchId: string; side: 'w' | 'b'; clocks?: PlayMatch['clocks']; clockUpdatedAt?: number };

/* ---------- Phase 4: Arena & Swiss tournaments ---------- */

export type TournamentSystem = 'arena' | 'swiss';
export type TournamentStatus = 'created' | 'started' | 'finished';

export interface TournamentSummary {
  id: string;
  name: string;
  system: TournamentSystem;
  variant: ChessVariant;
  timeControl: PlayTimeControl;
  rated: boolean;
  durationMinutes?: number | null;
  nbRounds?: number | null;
  currentRound?: number | null;
  status: TournamentStatus;
  berserkable?: boolean;
  createdBy?: string | null;
  createdByUsername?: string | null;
  startsAt?: number | null;
  endsAt?: number | null;
  createdAt?: number | null;
  nbPlayers?: number;
}

export interface TournamentStanding {
  userId: string;
  username: string;
  rating: number;
  score: number;
  performance?: number | null;
  streak?: number;
  gamesPlayed?: number;
  wins?: number;
  draws?: number;
  losses?: number;
  berserkCount?: number;
  tiebreakBuchholz?: number | null;
  tiebreakSb?: number | null;
  withdrawn?: boolean;
  rank?: number;
}

export interface TournamentPairing {
  id: string;
  roundNumber: number;
  matchId: string | null;
  whiteId: string;
  blackId: string | null;
  whiteUsername?: string | null;
  blackUsername?: string | null;
  whiteBerserk?: boolean;
  blackBerserk?: boolean;
  /** `null` while playing; otherwise '1-0' | '0-1' | '1/2-1/2' | 'bye' (server-defined). */
  result?: string | null;
  createdAt?: number | null;
}

export interface TournamentDetailResponse {
  tournament: TournamentSummary;
  standings: TournamentStanding[];
  pairings: TournamentPairing[];
  myJoined: boolean;
}

export interface TournamentCreatePayload {
  name: string;
  system: TournamentSystem;
  variant?: ChessVariant;
  timeControl: PlayTimeControl;
  rated?: boolean;
  durationMinutes?: number;
  nbRounds?: number;
  berserkable?: boolean;
}

/* ---------- Phase 4: fair-play reports ---------- */

export type PlayReportCategory = 'cheat' | 'abuse' | 'sandbagging' | 'stall';

export interface PlayReportPayload {
  targetUsername: string;
  matchId?: string;
  category: PlayReportCategory;
  note?: string;
}

export interface PlayReportResponse {
  report: { id: string; status?: string; category?: PlayReportCategory; [key: string]: unknown };
}

/* ---------- Phase 4: variant display helpers (runtime constants) ---------- */

export const CHESS_VARIANT_OPTIONS: ReadonlyArray<{ value: ChessVariant; label: string }> = [
  { value: 'standard', label: 'Standard' },
  { value: 'chess960', label: 'Chess960' },
  { value: 'threeCheck', label: 'Three-Check' },
  { value: 'kingOfTheHill', label: 'King of the Hill' },
  { value: 'crazyhouse', label: 'Crazyhouse' },
  { value: 'antichess', label: 'Antichess' },
  { value: 'losers', label: 'Losers' },
];

/** Native tkchesswiz variants validated server-side (client must not pre-reject moves). */
export const NATIVE_SERVER_VARIANTS: ReadonlySet<string> = new Set(['threeCheck', 'crazyhouse', 'antichess', 'losers']);

export function formatChessVariant(variant: string | null | undefined): string {
  const hit = CHESS_VARIANT_OPTIONS.find((o) => o.value === variant);
  return hit ? hit.label : variant ? String(variant) : 'Standard';
}
