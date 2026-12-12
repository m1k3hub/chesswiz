# ======================================================================
# ::application::assistant::coach -- Full-Power Interactive Chess Coach:
#   1. "What-If" Board Sandbox (what_if) — Stockfish-grounded hypothetical
#      move & refutation explorer with 1-click variation insertion.
#   2. Socratic Blunder Drill (coach_drill) — interactive mistake drilling
#      from the current game with direct chessboard move capture,
#      Socratic hints (without spoiling the answer), and Stockfish grading.
#   3. One-Prompt Coach-Annotated Share Card (publish_coach_card) — pairs
#      AI coach headline/summary/key-moment notes with Stockfish accuracy
#      and eval graph, writes PGN comments, and publishes to chesswizapp.com/c/.
#
# Stockfish owns all evaluations, legality checks, classifications, and
# refutation lines; the LLM owns human coaching explanations and prose.
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-coach
}

package require Tcl 8.5

namespace eval application {
namespace eval assistant {

namespace eval coach {
	array set Priv {
		drillActive		0
		drillItems		{}
		drillIndex		0
		drillSolved		0
		drillAttempted	0
		drillDoneThis	0
		drillSide		both
		drillHintSq		-1
		drillHintTimer	{}
		lastWhatIf		{}
		lastCardUrl		""
		lastCardFile	""
		lastTournament	{}
		lastModels		{}
		lastRepertoire	{}
		lastTrap		{}
		sparringActive	0
		sparringState	{}
		sparringHintSq	-1
		sparringHintTimer {}
		evalCmd			""
		postCmd			""
		downloadCmd		""
		tablebaseCmd	""
	}
}

# Register the 7 full-power coaching tools in Actions BEFORE
# app-assistant-jobs.tcl runs the single ::action::register generator loop.
dict set Actions what_if {
	0 0 "test what-if move(s) %s on the board"
	"Test one or more hypothetical SAN moves ('moves', e.g. 'Qxb2', 'Bxh7+', or 'g4 hxg4') from the current board position (or 'fen') with Stockfish. Returns exact classification, evaluation shift, the opponent's concrete refutation/best reply PV in SAN, and the strongest alternative PV so you can explain WHY the idea works or fails in plain human chess language. Set add_variation true to insert the tested line + refutation as a variation on the board (reversible via Undo)."
	{{"type":"object","properties":{"moves":{"type":"string","description":"one or more hypothetical SAN moves to test, e.g. 'Qxb2' or 'Bxh7+ Kxh7'"},"fen":{"type":"string","description":"optional starting FEN; defaults to the current board position"},"depth":{"type":"integer","description":"engine search depth 4-26, default 14"},"add_variation":{"type":"boolean","description":"if true, insert the candidate move and Stockfish refutation as a variation on the board"}},"required":["moves"]}}
	::application::assistant::DoWhatIf
}

dict set Actions coach_drill {
	0 0 "run interactive blunder drill (%s)"
	"Run an interactive Socratic blunder drill on the current game. action='start' finds the game's mistakes/blunders (reusing Game Review or running Stockfish), places the board RIGHT BEFORE the first mistake without showing arrows, and gives you the hidden best move so you can ask a Socratic coaching question WITHOUT spoiling the move. action='check' grades a user's candidate 'move' with Stockfish (users can also play moves directly on the chessboard). action='hint' highlights the piece's starting square and gives a conceptual clue without revealing the destination. action='reveal' draws the green arrow and reveals the best line. action='next' advances to the next mistake. action='status' or 'stop' checks or ends the drill."
	{{"type":"object","properties":{"action":{"type":"string","enum":["start","check","hint","reveal","next","stop","status"],"description":"drill command"},"side":{"type":"string","enum":["auto","white","black","both"],"description":"for start: which side's mistakes to drill, default auto"},"max_items":{"type":"integer","description":"for start: max mistakes to drill (1-10, default 5)"},"depth":{"type":"integer","description":"for start: Stockfish depth (6-22, default 10)"},"move":{"type":"string","description":"for check: candidate SAN move the user guessed"}},"required":["action"]}}
	::application::assistant::DoCoachDrill
}

dict set Actions publish_coach_card {
	1 0 "publish a Coach-Annotated Share Card for this game"
	"Create and publish (or export to HTML) a Coach-Annotated Interactive Game Card combining Stockfish accuracy, eval graph, and badges with your human coaching headline, overall game summary, and key-moment move notes. Use when the user asks to annotate/review a game as a coach and publish a Share Link or HTML Game Card. Pass 'headline', 'summary', optional 'persona' (e.g. 'Witty IM Coach'), and 'notes' (list of {move, side, note} objects for key moments). Automatically runs Stockfish review if not already reviewed, writes the notes into the game's PGN comments when annotate_board is true (default), publishes to chesswizapp.com/c/<id> (mode='link', default) or exports an offline HTML file (mode='html'), and copies the live URL to the clipboard."
	{{"type":"object","properties":{"headline":{"type":"string","description":"punchy title for the Game Card (max 120 chars)"},"summary":{"type":"string","description":"2-4 sentence Coach's Takeaway summarizing the story of the game (max 600 chars)"},"persona":{"type":"string","description":"coach badge label, e.g. 'Chesswiz AI Coach' or 'Witty IM Coach'"},"notes":{"type":"array","description":"key-moment move comments","items":{"type":"object","properties":{"move":{"type":"integer","description":"1-based full move number"},"side":{"type":"string","enum":["white","black"],"description":"white or black move"},"ply":{"type":"integer","description":"optional 0-based ply index instead of move+side"},"note":{"type":"string","description":"coach commentary for this move (max 400 chars)"}},"required":["note"]}},"annotate_board":{"type":"boolean","description":"also write coach notes into the board game's PGN comments (default true)"},"run_review":{"type":"boolean","description":"run Stockfish review if none is cached so accuracy & eval graph are included (default true)"},"mode":{"type":"string","enum":["link","html"],"description":"'link' publishes to chesswizapp.com/c/<id> (default); 'html' exports a local offline HTML file"},"filename":{"type":"string","description":"optional output file path when mode='html'"}}}}
	::application::assistant::DoPublishCoachCard
}

dict set Actions tournament_companion {
	0 0 "run Live Tournament Companion (%s)"
	"Live Tournament Companion: inspect an active tournament database (or search & import a named Lichess Broadcast first via 'query' or 'broadcast', asking the user before downloading). Computes tournament scoreboard & decisive rate, leading scorers, top opening trends, biggest rating upsets, sharpest miniatures, and runs a 1-pass CQL6 attacking-fireworks scan (double bishop sacrifices, Greek gifts, smothered/back-rank/Anastasia/Boden mates, underpromotions, opposite-side castling) to rank the wildest games. When open_top is true (default), loads the #1 wildest game right on the board at the exact firework ply so you can narrate the tournament story and walk through the drama."
	{{"type":"object","properties":{"query":{"type":"string","description":"optional tournament name to search & import from Lichess Broadcasts first, e.g. 'Tata Steel 2026' or 'FIDE World Championship'"},"broadcast":{"type":"string","description":"optional Lichess Broadcast 8-char ID or URL to import first"},"event":{"type":"string","description":"optional Event name filter within the active database"},"focus":{"type":"string","enum":["all","wildest","openings","upsets","miniatures"],"description":"section emphasis, default all"},"open_top":{"type":"boolean","description":"automatically open the #1 wildest spotlight game on the board at its firework ply (default true)"}}}}
	::application::assistant::DoTournamentCompanion
}

dict set Actions model_game_finder {
	0 0 "find style twin and grandmaster model games"
	"Style Twin & Model Game Finder: profiles a player's pawn structures and endgame types in the active database (identifying their Style Twin archetype, signature strength, and weakest structure) and/or targets a requested 'structure' (e.g. 'isolated_queen_pawn' / 'IQP', 'carlsbad', 'maroczy_bind', 'opposite_castling', 'opposite_bishops', 'rook_endgame', 'pawn_endgame', 'queenless', 'hanging_pawns', 'stonewall', 'hedgehog', 'minority_attack', 'knight_outpost', 'lucena', 'philidor_position'). Finds the top 3 high-Elo master model games matching that structure via CQL6 and, when open_model is true (default), loads the #1 model game on the board right at the exact middlegame/endgame ply where the structure arises so you can teach the strategic plans."
	{{"type":"object","properties":{"player":{"type":"string","description":"optional player name to profile (defaults to remembered user if set)"},"structure":{"type":"string","description":"target structure/endgame pattern id or natural name (e.g. 'IQP', 'carlsbad', 'rook_endgame', 'opposite_castling', 'maroczy_bind')"},"side":{"type":"string","enum":["any","white","black"],"description":"preferred winning side to study from, default any"},"min_elo":{"type":"integer","description":"preferred minimum average Elo for master models (default 2400; automatically relaxes if database has fewer high-Elo matches)"},"open_model":{"type":"boolean","description":"open the #1 model game on the board at the key structure ply (default true)"}}}}
	::application::assistant::DoModelGameFinder
}

dict set Actions repertoire_builder {
	0 0 "build or diagnose opening repertoire (%s)"
	"Natural-Language Opening Repertoire Builder & Trap Doctor. action='stage': validates a proposed opening line ('moves' in SAN, e.g. '1.e4 c5 2.Nf3 d6 3.Bb5+ Bd7 4.Bxd7+ Qxd7 5.O-O'), sets up the tabiya on the board (adding optional 'title' and 'note' comment), checks Stockfish evaluation and database win rates, and prepares it for 1-click saving. action='save_line': saves the staged/current line (or supplied 'moves') directly into an open writable repertoire database ('repertoire'), or creates a new OpeningsWhite/OpeningsBlack .sci repertoire database after user confirmation. action='trap_doctor': scans a player's games in the active database for recurring short opening losses (<= max_moves, default 20), groups them by ECO and exact opening move signature to pinpoint the traps catching them, and loads the #1 trap game on the board so you can prescribe the antidote."
	{{"type":"object","properties":{"action":{"type":"string","enum":["stage","save_line","trap_doctor"],"description":"repertoire builder action"},"moves":{"type":"string","description":"for stage/save_line: SAN opening moves from move 1"},"color":{"type":"string","enum":["white","black"],"description":"repertoire side (white or black), default white"},"title":{"type":"string","description":"optional line title / Event tag, e.g. 'Moscow Anti-Sicilian'"},"note":{"type":"string","description":"optional coaching explanation written onto the tabiya move"},"repertoire":{"type":"string","description":"optional repertoire database name (created if none open when saving)"},"player":{"type":"string","description":"for trap_doctor: player name (defaults to remembered user)"},"max_moves":{"type":"integer","description":"for trap_doctor: max full moves for a quick opening loss (8-35, default 20)"},"open_trap":{"type":"boolean","description":"for trap_doctor: open the worst trap game on the board (default true)"}},"required":["action"]}}
	::application::assistant::DoRepertoireBuilder
}

dict set Actions endgame_sparring {
	0 0 "run interactive endgame sparring (%s)"
	"Endgame Sparring Partner (7-Man Syzygy Tablebase + Stockfish + Coach). Lets the user practice converting winning endgames or holding drawn endgames directly on the chessboard against optimal resistance, pausing immediately to coach if they throw away the win or draw. action='start': sets up a classic curated position ('lucena', 'philidor', 'vancura', 'opposition', 'queen_vs_pawn', 'rook_vs_bishop', 'knight_bishop_mate'), the 'current' board position, a real endgame pulled 'from_db' (user's own lost endgames via CQL6), or a custom 'fen'. action='move': checks & plays the user's SAN 'move' (users can also drag moves directly on the chessboard!), then plays the opponent's optimal resistance reply. action='hint': highlights the right piece's square without spoiling the move. action='reveal': draws green arrow for the optimal move. action='reset' restarts the starting tabiya; action='status' or 'stop' reports or ends sparring."
	{{"type":"object","properties":{"action":{"type":"string","enum":["start","move","hint","reveal","reset","status","stop"],"description":"sparring command"},"position":{"type":"string","enum":["lucena","philidor","vancura","opposition","queen_vs_pawn","rook_vs_bishop","knight_bishop_mate","current","from_db"],"description":"for start: classic endgame preset, current board, or from_db"},"fen":{"type":"string","description":"for start: optional custom FEN (overrides position preset)"},"player":{"type":"string","description":"for from_db: player name whose lost endgame to pull"},"move":{"type":"string","description":"for move: user's candidate SAN move"}},"required":["action"]}}
	::application::assistant::DoEndgameSparring
}

} ;# namespace assistant
} ;# namespace application


# ----------------------------------------------------------------------
# Argument validators for the 3 coach tools.
# ----------------------------------------------------------------------

proc ::application::assistant::CheckArgs_what_if {cargs} {
	set moves [string trim [Arg $cargs moves]]
	if {$moves eq ""} { error "moves must not be empty" }
	set fen [string trim [OptArg $cargs fen ""]]
	set depth [OptArg $cargs depth 14]
	if {![string is integer -strict $depth] || $depth < 4 || $depth > 26} {
		error "depth must be an integer from 4 to 26"
	}
	set addVar 0
	if {[dict exists $cargs add_variation]} {
		set addVar [expr {[string is true -strict [dict get $cargs add_variation]] ? 1 : 0}]
	}
	return [dict create moves $moves fen $fen depth $depth add_variation $addVar]
}


proc ::application::assistant::CheckArgs_coach_drill {cargs} {
	set action [string tolower [string trim [Arg $cargs action]]]
	if {$action ni {start check hint reveal next stop status}} {
		error "action must be start, check, hint, reveal, next, stop or status"
	}
	set side [string tolower [OptArg $cargs side auto]]
	if {$side ni {auto white black both}} {
		error "side must be auto, white, black or both"
	}
	set maxItems [OptArg $cargs max_items 5]
	if {![string is integer -strict $maxItems] || $maxItems < 1 || $maxItems > 10} {
		error "max_items must be an integer from 1 to 10"
	}
	set depth [OptArg $cargs depth 10]
	if {![string is integer -strict $depth] || $depth < 6 || $depth > 22} {
		error "depth must be an integer from 6 to 22"
	}
	set move [string trim [OptArg $cargs move ""]]
	if {$action eq "check" && $move eq ""} {
		error "action 'check' requires a 'move' argument in SAN"
	}
	return [dict create action $action side $side max_items $maxItems depth $depth move $move]
}


proc ::application::assistant::CheckArgs_publish_coach_card {cargs} {
	set headline [string trim [OptArg $cargs headline ""]]
	set summary  [string trim [OptArg $cargs summary ""]]
	set persona  [string trim [OptArg $cargs persona "Chesswiz AI Coach"]]
	set notes    [expr {[dict exists $cargs notes] ? [dict get $cargs notes] : {}}]
	set annBoard 1
	if {[dict exists $cargs annotate_board]} {
		set annBoard [expr {[string is true -strict [dict get $cargs annotate_board]] ? 1 : 0}]
	}
	set runRev 1
	if {[dict exists $cargs run_review]} {
		set runRev [expr {[string is true -strict [dict get $cargs run_review]] ? 1 : 0}]
	}
	set mode [string tolower [OptArg $cargs mode link]]
	if {$mode ni {link html}} { error "mode must be 'link' or 'html'" }
	set filename [string trim [OptArg $cargs filename ""]]
	return [dict create \
		headline $headline summary $summary persona $persona notes $notes \
		annotate_board $annBoard run_review $runRev mode $mode filename $filename]
}


# ----------------------------------------------------------------------
# Helpers shared across coach features.
# ----------------------------------------------------------------------

proc ::application::assistant::coach::EvalFen {fen depth {multipv 2}} {
	variable Priv
	if {$Priv(evalCmd) ne ""} {
		return [{*}$Priv(evalCmd) $fen $depth $multipv]
	}
	return [::ai::engine::evaluate $fen -depth $depth -multipv $multipv]
}


proc ::application::assistant::coach::CleanMoveTokens {moves} {
	set out {}
	foreach t [regexp -all -inline {\S+} [string trim $moves]] {
		if {[regexp {^\d+\.+$} $t]} continue
		regsub {^\d+\.+} $t {} t
		set t [string trim $t ".,;!?"]
		if {$t ne ""} { lappend out $t }
	}
	return $out
}


# Convert UCI PV list starting at $fen to plain SAN list (no move numbers).
proc ::application::assistant::coach::PvToSanList {fen uciMoves {max 6}} {
	set out {}
	set cur $fen
	foreach uci [lrange $uciMoves 0 [expr {$max - 1}]] {
		if {[catch { ::scidb::ai::moveFacts $uci $cur } facts]
		 || ![regexp {"san":"([^"]+)"} $facts -> san]
		 || ![regexp {"fenAfter":"([^"]+)"} $facts -> next]} {
			break
		}
		lappend out $san
		set cur $next
	}
	return $out
}


# Format a FEN + UCI PV list as numbered SAN ("14.Bxh7+ Kxh7 15.Ng5+").
proc ::application::assistant::coach::PvToNumberedSan {fen uciMoves {max 6}} {
	if {[llength [info commands ::application::assistant::EngineLine]]} {
		return [::application::assistant::EngineLine $fen $uciMoves $max]
	}
	return [join [PvToSanList $fen $uciMoves $max] " "]
}


proc ::application::assistant::coach::PieceNameOnSquare {fen sq} {
	if {![regexp -nocase {^([a-h])([1-8])$} $sq -> f r]} { return "piece" }
	set fileIdx [expr {[scan [string tolower $f] %c] - 97}]
	set rankIdx [expr {8 - $r}]
	set rows [split [lindex [split $fen " "] 0] "/"]
	if {$rankIdx < 0 || $rankIdx >= [llength $rows]} { return "piece" }
	set row [lindex $rows $rankIdx]
	set col 0
	foreach ch [split $row ""] {
		if {[string is digit -strict $ch]} {
			incr col $ch
		} else {
			if {$col == $fileIdx} {
				switch -- [string tolower $ch] {
					k { return "king" }
					q { return "queen" }
					r { return "rook" }
					b { return "bishop" }
					n { return "knight" }
					p { return "pawn" }
				}
			}
			incr col
		}
	}
	return "piece"
}


proc ::application::assistant::coach::WhiteEvalStr {fen ev} {
	set side [lindex [split $fen " "] 1]
	set cpl [expr {[dict exists $ev cpl] ? [dict get $ev cpl] : 0}]
	set wcp [expr {$side eq "b" ? -$cpl : $cpl}]
	set kind "cp"
	set wval $wcp
	if {[dict exists $ev multipv] && [llength [dict get $ev multipv]]} {
		set top [lindex [dict get $ev multipv] 0]
		if {[dict exists $top kind] && [dict get $top kind] eq "mate"} {
			set kind "mate"
			set v [dict get $top value]
			set wval [expr {$side eq "b" ? -$v : $v}]
		}
	}
	if {[llength [info commands ::gamereview::formatEval]]} {
		return [::gamereview::formatEval $wcp $kind $wval]
	}
	return [format "%+.1f" [expr {$wcp / 100.0}]]
}


proc ::application::assistant::coach::MoverScoreWords {cpMover} {
	if {abs($cpMover) >= 9000} {
		return [expr {$cpMover > 0 ? "forced mate for the mover" : "facing forced mate"}]
	}
	set m [expr {abs($cpMover)}]
	if {$m < 50}  { return "roughly equal" }
	if {$m < 150} { return [expr {$cpMover > 0 ? "slightly better" : "slightly worse"}] }
	if {$m < 300} { return [expr {$cpMover > 0 ? "clearly better" : "clearly worse"}] }
	return [expr {$cpMover > 0 ? "winning" : "losing"}]
}


# ----------------------------------------------------------------------
# Feature 1A: "What-If" Board Sandbox
# ----------------------------------------------------------------------

proc ::application::assistant::coach::analyzeWhatIf {moves {fen ""} {depth 14}} {
	if {$fen eq ""} { set fen [::scidb::pos::fen] }
	set tokens [CleanMoveTokens $moves]
	if {![llength $tokens]} {
		error "no moves found in '$moves'"
	}

	# Validate every move sequentially through the C++ legality/fact layer.
	set curFen $fen
	set resolvedSan {}
	set resolvedUci {}
	set firstFacts ""
	foreach tok $tokens {
		if {[catch { ::scidb::ai::moveFacts $tok $curFen } facts]
		 || ![regexp {"san":"([^"]+)"} $facts -> san]
		 || ![regexp {"uci":"([^"]+)"} $facts -> uci]
		 || ![regexp {"fenAfter":"([^"]+)"} $facts -> nextFen]} {
			error "illegal or unrecognized move '$tok' in position $curFen"
		}
		if {$firstFacts eq ""} { set firstFacts $facts }
		lappend resolvedSan $san
		lappend resolvedUci $uci
		set curFen $nextFen
	}

	set before [EvalFen $fen $depth 2]
	set after  [EvalFen $curFen $depth 2]

	set sideStart [lindex [split $fen " "] 1]
	set sideAfter [lindex [split $curFen " "] 1]
	set cpBefore  [dict get $before cpl]
	set rawAfter  [dict get $after cpl]
	# Convert resulting eval back to the starting side's POV!
	set cpAfterMover [expr {$sideAfter eq $sideStart ? $rawAfter : -$rawAfter}]

	set bestUci [expr {[dict exists $before bestMove] ? [dict get $before bestMove] : ""}]
	set bestPv {}
	if {[dict exists $before multipv] && [llength [dict get $before multipv]]} {
		set bestPv [dict get [lindex [dict get $before multipv] 0] pv]
	}
	set refPv {}
	if {[dict exists $after multipv] && [llength [dict get $after multipv]]} {
		set refPv [dict get [lindex [dict get $after multipv] 0] pv]
	}
	set gapCp [expr {[dict exists $before gapCp] ? [dict get $before gapCp] : 0}]

	set firstUci [lindex $resolvedUci 0]
	set clsDict [::gamereview::classifyMove \
		[expr {[llength $resolvedUci] == 1 ? $firstUci : ""}] \
		$bestUci $cpBefore $cpAfterMover $gapCp]
	set cls    [dict get $clsDict classification]
	set cpLoss [dict get $clsDict cpLoss]

	set bestSanList [PvToSanList $fen $bestPv 6]
	set bestLine    [PvToNumberedSan $fen $bestPv 6]
	set refSanList  [PvToSanList $curFen $refPv 6]
	set refLine     [PvToNumberedSan $curFen $refPv 6]

	set beforeStr [WhiteEvalStr $fen $before]
	set afterStr  [WhiteEvalStr $curFen $after]
	set verdictWords [MoverScoreWords $cpAfterMover]
	set beforeWords  [MoverScoreWords $cpBefore]

	set info [dict create \
		startFen $fen \
		fenAfter $curFen \
		movesSan $resolvedSan \
		movesUci $resolvedUci \
		classification $cls \
		cpBeforeMover $cpBefore \
		cpAfterMover $cpAfterMover \
		cpLoss $cpLoss \
		evalBeforeStr $beforeStr \
		evalAfterStr $afterStr \
		beforeWords $beforeWords \
		afterWords $verdictWords \
		bestSan [lindex $bestSanList 0] \
		bestUci $bestUci \
		bestSanList $bestSanList \
		bestLine $bestLine \
		refSan [lindex $refSanList 0] \
		refSanList $refSanList \
		refLine $refLine \
		depth $depth]

	variable Priv
	set Priv(lastWhatIf) $info
	return $info
}


proc ::application::assistant::coach::playLastWhatIfLine {{which refutation}} {
	variable Priv
	if {![dict size $Priv(lastWhatIf)]} {
		return "error: no recent What-If line to play on the board"
	}
	set info $Priv(lastWhatIf)
	if {$which eq "best"} {
		set seq [dict get $info bestSanList]
		set label "best line"
	} else {
		set seq [concat [dict get $info movesSan] [dict get $info refSanList]]
		set label "what-if refutation"
	}
	if {![llength $seq]} {
		return "error: no moves in the $label"
	}
	# Snapshot for Undo so clicking the chip is 100% reversible
	if {[llength [info commands ::application::assistant::undo::snapshotGame]]} {
		catch { ::application::assistant::undo::snapshotGame "play $label" }
	}
	set res [::application::assistant::DoPlayMoves [join $seq " "] 1]
	if {[string match "error:*" $res]} {
		# Fall back to setting up a scratch variation from startFen if the user moved away
		if {[llength [info commands ::ai::setup::position]]} {
			if {![catch { ::ai::setup::position -fen [dict get $info startFen] -moves [join $seq " "] }]} {
				return "Loaded $label on the board: [join $seq { }]."
			}
		}
		return $res
	}
	return "Added $label as a variation on the board: [join $seq { }]."
}


proc ::application::assistant::coach::ClickWhatIfChip {which} {
	set msg [playLastWhatIfLine $which]
	if {[string match "error:*" $msg]} {
		catch { ::application::assistant::Append error $msg }
	} else {
		catch { ::application::assistant::Append info $msg }
		if {[info exists ::application::assistant::Priv(turnUndoId)]
		 && $::application::assistant::Priv(turnUndoId) ne ""
		 && [llength [info commands ::application::assistant::AppendChips]]} {
			set uid $::application::assistant::Priv(turnUndoId)
			set ulabel $::application::assistant::Priv(turnUndoLabel)
			set ::application::assistant::Priv(turnUndoId) ""
			set ::application::assistant::Priv(turnUndoLabel) ""
			catch {
				::application::assistant::AppendChips [list \
					[list "Undo: $ulabel" [list ::application::assistant::ClickUndo $uid]]]
			}
		}
	}
	return $msg
}


proc ::application::assistant::DoWhatIf {moves fen depth add_variation} {
	variable Priv
	if {$::application::assistant::coach::Priv(evalCmd) eq ""} {
		if {[set err [EngineReady]] ne ""} { return $err }
	}
	if {[catch { set info [::application::assistant::coach::analyzeWhatIf $moves $fen $depth] } err]} {
		return "error: $err"
	}

	set playedStr [join [dict get $info movesSan] " "]
	set cls       [dict get $info classification]
	set bestSan   [dict get $info bestSan]
	set bestLine  [dict get $info bestLine]
	set refLine   [dict get $info refLine]
	set cpLoss    [format "%.2f" [expr {[dict get $info cpLoss] / 100.0}]]

	set out [list \
		"What-If Sandbox (Stockfish depth [dict get $info depth]):" \
		"Candidate move(s): $playedStr" \
		"Verdict: $cls (was [dict get $info beforeWords], [dict get $info evalBeforeStr]; becomes [dict get $info afterWords], [dict get $info evalAfterStr]; loss $cpLoss pawns)"]
	if {$refLine ne ""} {
		lappend out "Opponent's sharpest reply / refutation: $refLine"
	} else {
		lappend out "Opponent's reply: game ends immediately (mate or stalemate)."
	}
	if {$bestLine ne ""} {
		lappend out "Strongest alternative from start: $bestLine"
	}
	lappend out "Position after candidate: [dict get $info fenAfter]"

	set added ""
	if {$add_variation} {
		set added [::application::assistant::coach::playLastWhatIfLine refutation]
		lappend out "Board: $added"
	} else {
		lappend out "Tip: Explain WHY the candidate works or fails in human chess terms grounded in the concrete reply line above. The user can click 'Play refutation on board' below to step through it."
	}
	return [join $out "\n"]
}


# ----------------------------------------------------------------------
# Feature 1B: Socratic Blunder Drill (Interactive Board + Coach)
# ----------------------------------------------------------------------

proc ::application::assistant::coach::drillActive? {} {
	variable Priv
	return $Priv(drillActive)
}


proc ::application::assistant::coach::ClearDrillHint {} {
	variable Priv
	if {$Priv(drillHintTimer) ne ""} {
		catch { after cancel $Priv(drillHintTimer) }
		set Priv(drillHintTimer) {}
	}
	if {$Priv(drillHintSq) >= 0 && [info exists ::application::board::board]} {
		catch { ::board::diagram::hilite $::application::board::board $Priv(drillHintSq) off }
		set Priv(drillHintSq) -1
	}
}


proc ::application::assistant::coach::ResolveDrillSide {sideReq} {
	if {$sideReq in {white black both}} { return $sideReq }
	# Auto-detect from remembered player name, else losing side from Result tag, else both.
	set me ""
	catch { set me [string trim $::application::ai::Settings(me)] }
	set h [::share::CurrentGameHeader]
	if {$me ne ""} {
		if {[string match -nocase "*$me*" [dict get $h white]]} { return white }
		if {[string match -nocase "*$me*" [dict get $h black]]} { return black }
	}
	switch -- [dict get $h result] {
		1-0 { return black }
		0-1 { return white }
	}
	return both
}


# Build drill item list from Game Review results (filtering by side & mistake severity).
proc ::application::assistant::coach::SelectDrillItems {results side maxItems} {
	set primary {}
	set secondary {}
	foreach row $results {
		if {$side ne "both" && [dict get $row side] ne $side} { continue }
		set cls [dict get $row classification]
		if {$cls in {Blunder MissedWin Mistake}} {
			lappend primary $row
		} elseif {$cls eq "Inaccuracy"} {
			lappend secondary $row
		}
	}
	set chosen $primary
	if {![llength $chosen]} { set chosen $secondary }
	if {[llength $chosen] > $maxItems} {
		# Keep the largest win-percent drops in chronological game order
		set scored {}
		foreach r $chosen {
			lappend scored [list [dict get $r wpLoss] [dict get $r ply] $r]
		}
		set top [lrange [lsort -real -decreasing -index 0 $scored] 0 [expr {$maxItems - 1}]]
		set top [lsort -integer -increasing -index 1 $top]
		set chosen {}
		foreach s $top { lappend chosen [lindex $s 2] }
	}
	return $chosen
}


proc ::application::assistant::coach::JumpToDrillItem {idx} {
	variable Priv
	ClearDrillHint
	if {[llength [info commands ::gamereview::ClearBoardArrows]]} {
		catch { ::gamereview::ClearBoardArrows }
	}
	set total [llength $Priv(drillItems)]
	if {$idx < 0 || $idx >= $total} {
		return {}
	}
	set Priv(drillIndex) $idx
	set Priv(drillDoneThis) 0
	set row [lindex $Priv(drillItems) $idx]

	# Step the board RIGHT BEFORE the mistake (hiding the answer!)
	set prevKey [dict get $row prevKey]
	catch { ::application::switchTab board }
	if {$prevKey eq ""} {
		catch { ::scidb::game::go -1 start }
	} else {
		catch { ::scidb::game::go key $prevKey }
	}
	return $row
}


proc ::application::assistant::coach::FormatSocraticDossier {row idx total} {
	set fenBefore [dict get $row fenBefore]
	set bestUci   [dict get $row bestMove]
	set bestSan   [dict get $row bestSan]
	set fromSq ""
	set piece "piece"
	if {[regexp -nocase {^([a-h][1-8])} $bestUci -> fromSq]} {
		set piece [PieceNameOnSquare $fenBefore $fromSq]
	}
	set sideLbl [string totitle [dict get $row side]]
	set pvLine ""
	if {[dict exists $row bestPv] && [llength [dict get $row bestPv]]} {
		set pvLine [PvToNumberedSan $fenBefore [dict get $row bestPv] 5]
	}
	set lines [list \
		"Socratic Blunder Drill — Item [expr {$idx + 1}] of $total ($sideLbl to move):" \
		"Move reached: [dict get $row moveNum] (board is set right BEFORE the mistake)." \
		"Game move played: [dict get $row san] ([::gamereview::badgeLabel [dict get $row classification]], eval shifted [dict get $row evalBeforeStr] -> [dict get $row evalAfterStr])." \
		"Position FEN: $fenBefore" \
		"SECRET COACH DATA (DO NOT REVEAL THE BEST MOVE YET): best move is $bestSan ($bestUci, moving the $piece on [string toupper $fromSq])[expr {$pvLine ne "" ? "; line: $pvLine" : ""}]." \
		"COACH INSTRUCTION: Ask ONE short, vivid Socratic question pointing at the strategic/tactical theme of the position without naming $bestSan or its target square. Invite the player to play their move directly on the chessboard or type it here."]
	return [join $lines "\n"]
}


proc ::application::assistant::coach::BeginDrillWithResults {results side maxItems} {
	variable Priv
	set items [SelectDrillItems $results $side $maxItems]
	if {![llength $items]} {
		set Priv(drillActive) 0
		set Priv(drillItems) {}
		return "Clean game! No mistakes or inaccuracies found for $side — nothing to drill."
	}
	# Turn off Game Review retry if active so the two board hooks never collide
	if {[llength [info commands ::gamereview::StopRetry]]} {
		catch { ::gamereview::StopRetry }
	}
	set Priv(drillActive) 1
	set Priv(drillItems) $items
	set Priv(drillIndex) 0
	set Priv(drillSolved) 0
	set Priv(drillAttempted) 0
	set Priv(drillDoneThis) 0
	set Priv(drillSide) $side
	set row [JumpToDrillItem 0]
	return [FormatSocraticDossier $row 0 [llength $items]]
}


proc ::application::assistant::coach::CheckCandidateMove {san} {
	variable Priv
	if {!$Priv(drillActive) || ![llength $Priv(drillItems)]} {
		return [dict create ok 0 error "No blunder drill is active."]
	}
	set row       [lindex $Priv(drillItems) $Priv(drillIndex)]
	set fenBefore [dict get $row fenBefore]
	lassign [::gamereview::sanFactsInFen $san $fenBefore] userUci fenAfter
	if {$userUci eq ""} {
		return [dict create ok 0 illegal 1 error "'$san' is not a legal move in this position."]
	}

	set bestUci   [dict get $row bestMove]
	set bestSan   [dict get $row bestSan]
	set playedUci [dict get $row uci]
	set cpBefore  [dict get $row cpBeforeMover]
	set userCpAfter $cpBefore
	set refLine ""
	if {[string tolower $userUci] ne [string tolower $bestUci]
	 && [string tolower $userUci] ne [string tolower $playedUci]} {
		if {$fenAfter eq "" || [catch { EvalFen $fenAfter 12 1 } ev]} {
			return [dict create ok 0 error "Could not evaluate '$san' with the chess engine."]
		}
		set userCpAfter [expr {-[dict get $ev cpl]}]
		if {[dict exists $ev multipv] && [llength [dict get $ev multipv]]} {
			set pv [dict get [lindex [dict get $ev multipv] 0] pv]
			set refLine [PvToNumberedSan $fenAfter $pv 4]
		}
	}

	set grade  [::gamereview::gradeRetryMove $userUci $bestUci $playedUci $cpBefore $userCpAfter $bestSan]
	set passed [dict get $grade passed]
	set msg    [dict get $grade message]

	incr Priv(drillAttempted)
	if {$passed && !$Priv(drillDoneThis)} {
		set Priv(drillDoneThis) 1
		incr Priv(drillSolved)
		if {[llength [info commands ::gamereview::ShowBestArrow]]} {
			catch { ::gamereview::ShowBestArrow $userUci }
		}
	}

	return [dict create \
		ok 1 \
		passed $passed \
		san $san \
		uci $userUci \
		bestSan $bestSan \
		bestUci $bestUci \
		message $msg \
		refutation $refLine \
		solved $Priv(drillSolved) \
		total [llength $Priv(drillItems)] \
		index $Priv(drillIndex) \
		hasNext [expr {$Priv(drillIndex) + 1 < [llength $Priv(drillItems)]}]]
}


# Hook called directly by ::move::addMove when ::application::assistant::coach::drillActive? is true!
proc ::application::assistant::coach::onBoardMove {san} {
	variable Priv
	if {!$Priv(drillActive)} { return "" }

	set res [CheckCandidateMove $san]
	if {![dict get $res ok]} {
		catch { ::application::assistant::Append info [dict get $res error] }
		return $res
	}

	set passed [dict get $res passed]
	set score  "[dict get $res solved]/[dict get $res total]"
	set chips {}
	if {$passed} {
		set text "Board move $san — [dict get $res message] (Drill score: $score)"
		catch { ::application::assistant::Append assistant $text }
		if {[dict get $res hasNext]} {
			lappend chips [list "Next Blunder \u25b6" [list ::application::assistant::coach::ClickDrillAction next]]
		} else {
			lappend chips [list "Finish Drill" [list ::application::assistant::coach::ClickDrillAction stop]]
		}
	} else {
		set text "Board move $san — [dict get $res message]"
		if {[dict get $res refutation] ne ""} {
			append text " Opponent replies: [dict get $res refutation]."
		}
		catch { ::application::assistant::Append assistant $text }
		lappend chips [list "Socratic Hint" [list ::application::assistant::coach::ClickDrillAction hint]]
		lappend chips [list "Show Best Move" [list ::application::assistant::coach::ClickDrillAction reveal]]
		if {[dict get $res hasNext]} {
			lappend chips [list "Skip to Next \u25b6" [list ::application::assistant::coach::ClickDrillAction next]]
		}
	}
	lappend chips [list "End Drill" [list ::application::assistant::coach::ClickDrillAction stop]]
	if {[llength [info commands ::application::assistant::AppendChips]]} {
		catch { ::application::assistant::AppendChips $chips }
	}
	return $res
}


proc ::application::assistant::coach::ClickDrillAction {act} {
	variable Priv
	set reply [::application::assistant::DoCoachDrill $act auto 5 10 ""]
	catch { ::application::assistant::Append assistant $reply }
	if {$Priv(drillActive) && [llength [info commands ::application::assistant::AppendChips]]} {
		set chips {}
		if {$act in {next start}} {
			lappend chips [list "Socratic Hint" [list ::application::assistant::coach::ClickDrillAction hint]]
			lappend chips [list "Show Best Move" [list ::application::assistant::coach::ClickDrillAction reveal]]
		} elseif {$act eq "reveal" && $Priv(drillIndex) + 1 < [llength $Priv(drillItems)]} {
			lappend chips [list "Next Blunder \u25b6" [list ::application::assistant::coach::ClickDrillAction next]]
		}
		lappend chips [list "End Drill" [list ::application::assistant::coach::ClickDrillAction stop]]
		if {[llength $chips]} {
			catch { ::application::assistant::AppendChips $chips }
		}
	}
}


# 1-click entry point from Visual Game Review ("Coach Me (AI Drill)" button).
proc ::application::assistant::coach::startFromReview {{side auto}} {
	if {[llength [info commands ::application::assistant::show]]} {
		catch { ::application::assistant::show }
	}
	set modelOk [expr {[llength [info commands ::application::assistant::ModelConfigured?]]
		&& [::application::assistant::ModelConfigured?]}]
	if {$modelOk && [llength [info commands ::application::assistant::ask]]} {
		set prompt "Start a Socratic blunder drill on this game[expr {$side in {white black} ? " for $side" : ""}]. Guide me with a question before revealing any best move."
		::application::assistant::ask $prompt
		return
	}
	# Offline fallback: starts the interactive Stockfish drill directly with zero cloud key!
	set reply [::application::assistant::DoCoachDrill start $side 5 10 ""]
	if {[string match "\x00later:*" $reply]} { return }
	catch { ::application::assistant::Append assistant $reply }
	if {[drillActive?] && [llength [info commands ::application::assistant::AppendChips]]} {
		catch {
			::application::assistant::AppendChips [list \
				[list "Socratic Hint" [list ::application::assistant::coach::ClickDrillAction hint]] \
				[list "Show Best Move" [list ::application::assistant::coach::ClickDrillAction reveal]] \
				[list "End Drill" [list ::application::assistant::coach::ClickDrillAction stop]]]
		}
	}
}


proc ::application::assistant::coach::CachedReviewMatches {plies} {
	if {![info exists ::gamereview::Priv(results)] || ![llength $::gamereview::Priv(results)]} {
		return 0
	}
	if {[llength $::gamereview::Priv(results)] != [llength $plies]} {
		return 0
	}
	# Check first & last move SAN + FEN match
	set r0 [lindex $::gamereview::Priv(results) 0]
	set p0 [lindex $plies 0]
	if {[dict get $r0 san] ne [lindex $p0 1] || [dict get $r0 fenBefore] ne [lindex $p0 2]} {
		return 0
	}
	set rL [lindex $::gamereview::Priv(results) end]
	set pL [lindex $plies end]
	if {[dict get $rL san] ne [lindex $pL 1] || [dict get $rL fenBefore] ne [lindex $pL 2]} {
		return 0
	}
	return 1
}


proc ::application::assistant::DoCoachDrill {action side max_items depth move} {
	namespace upvar ::application::assistant::coach Priv CPriv

	switch -- $action {
		start {
			if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
				return "error: load or play a game with at least one move before starting a blunder drill."
			}
			set targetSide [::application::assistant::coach::ResolveDrillSide $side]
			if {[::application::assistant::coach::CachedReviewMatches $plies]} {
				return [::application::assistant::coach::BeginDrillWithResults $::gamereview::Priv(results) $targetSide $max_items]
			}
			if {$CPriv(evalCmd) eq ""} {
				if {[set err [EngineReady]] ne ""} { return $err }
			}
			# Run Stockfish review asynchronously so the GUI stays responsive
			set token [Later]
			set evalArgs [list -depth $depth]
			if {$CPriv(evalCmd) ne ""} {
				lappend evalArgs -evalCmd [list apply {{cmd fen} { {*}$cmd $fen 10 2 }} $CPriv(evalCmd)]
			}
			::gamereview::analyzeHeadless $plies \
				[list ::application::assistant::coach::OnDrillReviewDone $token $targetSide $max_items] \
				{*}$evalArgs
			return $token
		}
		check {
			set res [::application::assistant::coach::CheckCandidateMove $move]
			if {![dict get $res ok]} {
				return "error: [dict get $res error]"
			}
			set score "[dict get $res solved]/[dict get $res total]"
			if {[dict get $res passed]} {
				return "Solved! [dict get $res san] — [dict get $res message] (Drill score: $score). [expr {[dict get $res hasNext] ? {Offer to move on with action='next'.} : {That was the last mistake in this drill!}}]"
			}
			set out "Not quite: [dict get $res san] — [dict get $res message]"
			if {[dict get $res refutation] ne ""} {
				append out " Opponent's refutation: [dict get $res refutation]."
			}
			append out " (Do NOT spoil the secret best move [dict get $res bestSan] yet — explain briefly why [dict get $res san] falls short and give a fresh nudge or offer a hint.)"
			return $out
		}
		hint {
			if {!$CPriv(drillActive) || ![llength $CPriv(drillItems)]} {
				return "No blunder drill is active. Call coach_drill with action='start' first."
			}
			set row [lindex $CPriv(drillItems) $CPriv(drillIndex)]
			set bestUci [dict get $row bestMove]
			set fromSq ""
			if {[regexp -nocase {^([a-h][1-8])} $bestUci -> fromSq]} {
				::application::assistant::coach::ClearDrillHint
				if {[info exists ::application::board::board] && [llength [info commands ::board::diagram::hilite]]} {
					catch {
						set sqIdx [::board::diagram::square $fromSq]
						::board::diagram::hilite $::application::board::board $sqIdx suggested
						set CPriv(drillHintSq) $sqIdx
						set CPriv(drillHintTimer) [after 3500 ::application::assistant::coach::ClearDrillHint]
					}
				}
			}
			set piece [::application::assistant::coach::PieceNameOnSquare [dict get $row fenBefore] $fromSq]
			return "Hint highlighted on the board: look closely at your $piece on [string toupper $fromSq]. (Coach: give a conceptual hint about what that $piece can achieve WITHOUT naming the destination square or [dict get $row bestSan].)"
		}
		reveal {
			if {!$CPriv(drillActive) || ![llength $CPriv(drillItems)]} {
				return "No blunder drill is active."
			}
			set row [lindex $CPriv(drillItems) $CPriv(drillIndex)]
			if {[llength [info commands ::gamereview::ShowBestArrow]]} {
				catch { ::gamereview::ShowBestArrow [dict get $row bestMove] [dict get $row uci] }
			}
			set pvLine ""
			if {[dict exists $row bestPv] && [llength [dict get $row bestPv]]} {
				set pvLine [::application::assistant::coach::PvToNumberedSan [dict get $row fenBefore] [dict get $row bestPv] 5]
			}
			return "Revealed best move (green arrow on board): [dict get $row bestSan][expr {$pvLine ne "" ? " (line: $pvLine)" : ""}]. In the game [dict get $row san] dropped from [dict get $row evalBeforeStr] to [dict get $row evalAfterStr]."
		}
		next {
			if {!$CPriv(drillActive) || ![llength $CPriv(drillItems)]} {
				return "No blunder drill is active."
			}
			set nxt [expr {$CPriv(drillIndex) + 1}]
			set total [llength $CPriv(drillItems)]
			if {$nxt >= $total} {
				set solved $CPriv(drillSolved)
				DoCoachDrill stop auto 5 10 ""
				return "Drill complete! Final score: $solved/$total mistake(s) fixed."
			}
			set row [::application::assistant::coach::JumpToDrillItem $nxt]
			return [::application::assistant::coach::FormatSocraticDossier $row $nxt $total]
		}
		stop {
			::application::assistant::coach::ClearDrillHint
			if {[llength [info commands ::gamereview::ClearBoardArrows]]} {
				catch { ::gamereview::ClearBoardArrows }
			}
			set solved $CPriv(drillSolved)
			set total  [llength $CPriv(drillItems)]
			set wasActive $CPriv(drillActive)
			set CPriv(drillActive) 0
			set CPriv(drillItems) {}
			set CPriv(drillIndex) 0
			if {!$wasActive} { return "No blunder drill was running." }
			return "Blunder drill ended. Score: $solved/$total mistake(s) solved."
		}
		status {
			if {!$CPriv(drillActive)} { return "No blunder drill is currently active." }
			set total [llength $CPriv(drillItems)]
			set row [lindex $CPriv(drillItems) $CPriv(drillIndex)]
			return "Blunder drill active: item [expr {$CPriv(drillIndex) + 1}] of $total (move [dict get $row moveNum], score $CPriv(drillSolved)/$total)."
		}
	}
	return "error: unknown coach_drill action '$action'"
}


proc ::application::assistant::coach::OnDrillReviewDone {token side maxItems payload} {
	if {[dict get $payload error] ne ""} {
		set errReply "error: could not review game for drill: [dict get $payload error]"
		if {![::application::assistant::Resolve $token $errReply]} {
			catch { ::application::assistant::Append assistant $errReply }
		}
		return
	}
	set results [dict get $payload results]
	set reply [BeginDrillWithResults $results $side $maxItems]
	if {![::application::assistant::Resolve $token $reply]} {
		catch { ::application::assistant::Append assistant $reply }
		if {[drillActive?] && [llength [info commands ::application::assistant::AppendChips]]} {
			catch {
				::application::assistant::AppendChips [list \
					[list "Socratic Hint" [list ::application::assistant::coach::ClickDrillAction hint]] \
					[list "Show Best Move" [list ::application::assistant::coach::ClickDrillAction reveal]] \
					[list "End Drill" [list ::application::assistant::coach::ClickDrillAction stop]]]
			}
		}
	}
}


# ----------------------------------------------------------------------
# Feature 2: One-Prompt Coach-Annotated Share Card
# ----------------------------------------------------------------------

# Convert array of {move, side, ply, note} entries into a plyIndex -> note dict.
proc ::application::assistant::coach::NormalizeNotes {notes plies} {
	set byPly [dict create]
	set n [llength $plies]
	foreach item $notes {
		if {[catch { dict size $item }]} continue
		if {![dict exists $item note]} continue
		set txt [string trim [dict get $item note]]
		if {$txt eq ""} continue
		set ply -1
		if {[dict exists $item ply] && [string is integer -strict [dict get $item ply]]} {
			set ply [dict get $item ply]
		} elseif {[dict exists $item move] && [string is integer -strict [dict get $item move]]} {
			set mv [dict get $item move]
			set sd "white"
			if {[dict exists $item side]} { set sd [string tolower [dict get $item side]] }
			set ply [expr {($mv - 1) * 2 + ($sd eq "black" ? 1 : 0)}]
		}
		if {$ply >= 0 && $ply < $n} {
			dict set byPly $ply $txt
		}
	}
	return $byPly
}


proc ::application::assistant::coach::WriteBoardNotes {plies notesByPly} {
	if {![dict size $notesByPly]} { return 0 }
	if {[llength [info commands ::application::assistant::undo::snapshotGame]]} {
		catch { ::application::assistant::undo::snapshotGame "coach-annotate game" }
	}
	set savedKey ""
	catch { set savedKey [::scidb::game::query current] }
	set written 0
	dict for {ply txt} $notesByPly {
		if {$ply < 0 || $ply >= [llength $plies]} continue
		set key [lindex [lindex $plies $ply] 0]
		if {$key ne ""} {
			if {![catch {
				::scidb::game::go key $key
				::scidb::game::update addcomment $key after $txt
			}]} {
				incr written
			}
		}
	}
	if {$savedKey ne ""} { catch { ::scidb::game::go key $savedKey } }
	catch { ::application::pgn::refresh }
	return $written
}


proc ::application::assistant::DoPublishCoachCard {headline summary persona notes annotate_board run_review mode filename} {
	namespace upvar ::application::assistant::coach Priv CPriv

	if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
		return "error: load or play a game with at least one move before creating a Coach Share Card."
	}

	set header [::share::CurrentGameHeader]
	set notesByPly [::application::assistant::coach::NormalizeNotes $notes $plies]
	set written 0
	if {$annotate_board && [dict size $notesByPly]} {
		set written [::application::assistant::coach::WriteBoardNotes $plies $notesByPly]
	}

	set coachMeta [dict create \
		headline $headline \
		summary  $summary \
		persona  $persona \
		notes    $notesByPly]

	# Use cached review if it matches this exact game, or run headless Stockfish review if requested.
	if {[::application::assistant::coach::CachedReviewMatches $plies]} {
		set results $::gamereview::Priv(results)
		set sum     $::gamereview::Priv(summary)
		return [::application::assistant::coach::FinishPublishCard $header $plies $results $sum $coachMeta $written $mode $filename]
	}
	if {$run_review && ($CPriv(evalCmd) ne "" || ([llength [info commands ::ai::engine::available]] && [::ai::engine::available]))} {
		set token [Later]
		set evalArgs [list -depth 10]
		if {$CPriv(evalCmd) ne ""} {
			lappend evalArgs -evalCmd [list apply {{cmd fen} { {*}$cmd $fen 10 2 }} $CPriv(evalCmd)]
		}
		::gamereview::analyzeHeadless $plies \
			[list ::application::assistant::coach::OnCardReviewDone $token $header $plies $coachMeta $written $mode $filename] \
			{*}$evalArgs
		return $token
	}
	return [::application::assistant::coach::FinishPublishCard $header $plies {} {} $coachMeta $written $mode $filename]
}


proc ::application::assistant::coach::OnCardReviewDone {token header plies coachMeta written mode filename payload} {
	set results {}
	set summary {}
	if {[dict get $payload error] eq ""} {
		set results [dict get $payload results]
		set summary [dict get $payload summary]
	}
	set res [FinishPublishCard $header $plies $results $summary $coachMeta $written $mode $filename $token]
	if {$res ne $token} {
		::application::assistant::Resolve $token $res
	}
}


proc ::application::assistant::coach::FinishPublishCard {header plies results summary coachMeta written mode filename {existingToken ""}} {
	variable Priv
	set noteCount [dict size [dict get $coachMeta notes]]
	set accNote ""
	if {[dict exists $summary whiteAccuracy] && [dict exists $summary blackAccuracy]} {
		set accNote [format " (Stockfish accuracy: White %.1f%%, Black %.1f%%)" \
			[dict get $summary whiteAccuracy] [dict get $summary blackAccuracy]]
	}

	if {$mode eq "html"} {
		if {$filename eq ""} {
			set safeW [regsub -all {[^A-Za-z0-9_-]} [dict get $header white] "_"]
			set safeB [regsub -all {[^A-Za-z0-9_-]} [dict get $header black] "_"]
			set baseDir [expr {[info exists ::scidb::dir::user] ? $::scidb::dir::user : "/tmp"}]
			set filename [file join $baseDir "chesswiz-coach-${safeW}-vs-${safeB}.html"]
		}
		if {[catch { ::share::exportGameCard $filename $header $plies $results $summary $coachMeta } err]} {
			return "error: could not export HTML Game Card: $err"
		}
		set Priv(lastCardFile) $filename
		return "Exported Coach-Annotated HTML Game Card to $filename$accNote with $noteCount coach note(s)[expr {$written ? " ($written written to game PGN)" : ""}]."
	}

	# Mode = link: publish via ::share::publishGameCard (-confirm 0 since the assistant tool gate already confirmed!)
	set token [expr {$existingToken ne "" ? $existingToken : [::application::assistant::Later]}]
	set pubOpts [list -confirm 0 -coachMeta $coachMeta \
		-doneCmd [list ::application::assistant::coach::OnCardPublished $token $accNote $noteCount $written]]
	if {$Priv(postCmd) ne ""} {
		lappend pubOpts -postCmd $Priv(postCmd)
	}
	set parent [expr {[winfo exists .application] ? ".application" : "."}]
	set started [::share::publishGameCard $parent $header $plies $results $summary {*}$pubOpts]
	if {![dict get $started ok]} {
		set err [expr {[dict exists $started error] ? [dict get $started error] : "publish failed"}]
		return "error: $err"
	}
	return $token
}


proc ::application::assistant::coach::OnCardPublished {token accNote noteCount written reply} {
	variable Priv
	if {[dict exists $reply ok] && [dict get $reply ok] && [dict exists $reply url] && [dict get $reply url] ne ""} {
		set url [dict get $reply url]
		set Priv(lastCardUrl) $url
		set msg "Published Coach-Annotated Game Card & copied to clipboard: $url$accNote — includes $noteCount coach note(s)[expr {$written ? " ($written saved into game notation)" : ""}]."
		::application::assistant::ResolveOrDefer $token $msg
	} else {
		set err [expr {[dict exists $reply error] && [dict get $reply error] ne "" ? [dict get $reply error] : "unknown error"}]
		::application::assistant::ResolveOrDefer $token "error: could not publish Coach Game Card: $err"
	}
}


# ----------------------------------------------------------------------
# Feature 3: Live Tournament Companion (Import -> Story -> Wildest Game)
# ----------------------------------------------------------------------

proc ::application::assistant::CheckArgs_tournament_companion {cargs} {
	set query     [string trim [OptArg $cargs query ""]]
	set broadcast [string trim [OptArg $cargs broadcast ""]]
	set event     [string trim [OptArg $cargs event ""]]
	set focus     [string tolower [OptArg $cargs focus all]]
	if {$focus ni {all wildest openings upsets miniatures}} {
		error "focus must be all, wildest, openings, upsets or miniatures"
	}
	set openTop 1
	if {[dict exists $cargs open_top]} {
		set openTop [expr {[string is true -strict [dict get $cargs open_top]] ? 1 : 0}]
	}
	return [dict create query $query broadcast $broadcast event $event focus $focus open_top $openTop]
}


proc ::application::assistant::CheckArgs_model_game_finder {cargs} {
	set player    [string trim [OptArg $cargs player ""]]
	set structure [string trim [OptArg $cargs structure ""]]
	set side      [string tolower [OptArg $cargs side any]]
	if {$side ni {any white black}} {
		error "side must be any, white or black"
	}
	set minElo [OptArg $cargs min_elo 2400]
	if {![string is integer -strict $minElo] || $minElo < 0 || $minElo > 3500} {
		error "min_elo must be an integer from 0 to 3500"
	}
	set openModel 1
	if {[dict exists $cargs open_model]} {
		set openModel [expr {[string is true -strict [dict get $cargs open_model]] ? 1 : 0}]
	}
	return [dict create player $player structure $structure side $side min_elo $minElo open_model $openModel]
}


# Open game $number (0-based) from $base/$variant and jump directly to 1-based $ply.
proc ::application::assistant::coach::OpenDbGameAtPly {base variant number {ply 0}} {
	if {[catch { ::game::new .application -base $base -variant $variant -number $number } err]} {
		return [dict create ok 0 error $err]
	}
	catch { ::scidb::game::go start }
	set plies {}
	catch { set plies [::scidb::game::query mainline] }
	set jumpedPly 0
	if {$ply > 0 && [llength $plies] > 0} {
		set target [expr {min($ply, [llength $plies])}]
		set key [lindex [lindex $plies [expr {$target - 1}]] 0]
		if {$key ne ""} {
			catch { ::scidb::game::go key $key }
			set jumpedPly $target
		}
	}
	catch { ::application::switchTab board }
	set fen ""
	catch { set fen [::scidb::pos::fen] }
	return [dict create ok 1 ply $jumpedPly totalPlies [llength $plies] fen $fen]
}


proc ::application::assistant::coach::ReadGameTags {base variant number} {
	set d [dict create White "?" Black "?" Result "*" ECO "" Event "" Date "" WhiteElo 0 BlackElo 0 PlyCount 0]
	if {![catch { ::scidb::db::get tags $number $base $variant } pairs]} {
		foreach pair $pairs {
			lassign $pair k v
			switch -- $k {
				White - Black - Result - ECO - Event - Date {
					if {$v ne ""} { dict set d $k $v }
				}
				WhiteElo - BlackElo - PlyCount {
					if {[string is integer -strict $v]} { dict set d $k $v }
				}
			}
		}
	}
	return $d
}


proc ::application::assistant::coach::CollectDbGames {base variant {eventFilter ""} {maxGames 500}} {
	set total [::scidb::db::count games $base $variant]
	if {$total <= 0} { return {} }
	set lowEv [string tolower [string trim $eventFilter]]
	set numbers {}
	# Scan newest games first so large DBs focus on the most recent event games
	for {set i [expr {$total - 1}]} {$i >= 0 && [llength $numbers] < $maxGames} {incr i -1} {
		if {$lowEv ne ""} {
			set tags [ReadGameTags $base $variant $i]
			if {[string first $lowEv [string tolower [dict get $tags Event]]] < 0} { continue }
		}
		lappend numbers $i
	}
	return [lreverse $numbers]
}


proc ::application::assistant::coach::FormatPlyMoveNum {ply} {
	if {$ply <= 0} { return "start" }
	set p0 [expr {$ply - 1}]
	set mv [expr {($p0 / 2) + 1}]
	return [expr {$p0 % 2 == 0 ? "move ${mv}." : "move ${mv}..."}]
}


proc ::application::assistant::coach::analyzeTournament {base variant {eventFilter ""} {focus all} {openTop 1} {importNote ""}} {
	variable Priv

	set numbers [CollectDbGames $base $variant $eventFilter 500]
	if {![llength $numbers]} {
		if {$eventFilter ne ""} {
			return "No games found matching event '$eventFilter' in [::util::databaseName $base no]."
		}
		return "The active database [::util::databaseName $base no] has no games yet. Pass query='Tata Steel' (or another tournament name) to import from Lichess Broadcasts."
	}

	set total [llength $numbers]
	set wWins 0; set draws 0; set bWins 0
	array set playerPts {}
	array set playerGms {}
	array set ecoCount {}
	array set ecoWhitePts {}
	set upsets {}
	set miniatures {}
	array set gameMeta {}

	foreach num $numbers {
		set t [ReadGameTags $base $variant $num]
		set gameMeta($num) $t
		set w [dict get $t White]
		set b [dict get $t Black]
		set res [dict get $t Result]
		set eco [dict get $t ECO]
		set wElo [dict get $t WhiteElo]
		set bElo [dict get $t BlackElo]
		set plyCnt [dict get $t PlyCount]

		set wp ""; set bp ""
		switch -- $res {
			1-0     { incr wWins; set wp 1.0; set bp 0.0 }
			0-1     { incr bWins; set wp 0.0; set bp 1.0 }
			1/2-1/2 { incr draws; set wp 0.5; set bp 0.5 }
		}
		if {$wp ne ""} {
			if {$w ne "?"} {
				if {![info exists playerPts($w)]} { set playerPts($w) 0.0; set playerGms($w) 0 }
				set playerPts($w) [expr {$playerPts($w) + $wp}]
				incr playerGms($w)
			}
			if {$b ne "?"} {
				if {![info exists playerPts($b)]} { set playerPts($b) 0.0; set playerGms($b) 0 }
				set playerPts($b) [expr {$playerPts($b) + $bp}]
				incr playerGms($b)
			}
			if {$eco ne ""} {
				if {![info exists ecoCount($eco)]} { set ecoCount($eco) 0; set ecoWhitePts($eco) 0.0 }
				incr ecoCount($eco)
				set ecoWhitePts($eco) [expr {$ecoWhitePts($eco) + $wp}]
			}
		}

		# Upsets: decisive win by lower-rated player (both rated >= 1000)
		if {$res eq "1-0" && $wElo >= 1000 && $bElo >= 1000 && $bElo - $wElo >= 40} {
			lappend upsets [list [expr {$bElo - $wElo}] $num "$w ($wElo) beat $b ($bElo)"]
		} elseif {$res eq "0-1" && $wElo >= 1000 && $bElo >= 1000 && $wElo - $bElo >= 40} {
			lappend upsets [list [expr {$wElo - $bElo}] $num "$b ($bElo) beat $w ($wElo)"]
		}

		# Sharp miniatures: decisive game under 60 plies (30 full moves)
		if {$res in {1-0 0-1} && $plyCnt >= 10 && $plyCnt <= 60} {
			lappend miniatures [list $plyCnt $num "$w - $b ($res, [expr {($plyCnt + 1) / 2}] moves, $eco)"]
		}
	}

	# 1-pass CQL6 attacking-fireworks scan!
	set fireworkWeights {
		double_bishop_sacrifice 100
		smothered_mate           95
		greek_gift               90
		underpromotion           85
		boden_mate               80
		anastasia_mate           80
		arabian_mate             80
		back_rank_mate           75
		double_check             60
		opposite_castling        45
		checkmate                40
	}
	set fireworkIds {}
	set validIds [expr {[llength [info commands ::ai::search::patternIds]] ? [::ai::search::patternIds] : {}}]
	foreach {pid wt} $fireworkWeights {
		if {$pid in $validIds} { lappend fireworkIds $pid }
	}

	array set thrillScore {}
	array set thrillMotifs {}
	array set thrillPly {}
	if {[llength $fireworkIds] && [llength [info commands ::ai::cql::Engine6]] && [::ai::cql::Engine6 $variant]} {
		if {![catch { ::ai::cql::Matches6 $base $variant $numbers $fireworkIds } found]} {
			dict for {pid pairs} $found {
				set wt [dict get $fireworkWeights $pid]
				foreach {gnum ply} $pairs {
					if {![info exists thrillScore($gnum)]} {
						set thrillScore($gnum) 0
						set thrillMotifs($gnum) {}
						set thrillPly($gnum) $ply
					}
					incr thrillScore($gnum) $wt
					if {$pid ni $thrillMotifs($gnum)} { lappend thrillMotifs($gnum) $pid }
					# Prefer the ply of the highest-weight firework
					if {$wt >= 60} { set thrillPly($gnum) $ply }
				}
			}
		}
	}

	# Rank games by combined Excitement Score
	set ranked {}
	foreach num $numbers {
		set t $gameMeta($num)
		set res [dict get $t Result]
		set plyCnt [dict get $t PlyCount]
		set wElo [dict get $t WhiteElo]
		set bElo [dict get $t BlackElo]
		set score [expr {[info exists thrillScore($num)] ? $thrillScore($num) : 0}]
		set motifs [expr {[info exists thrillMotifs($num)] ? $thrillMotifs($num) : {}}]
		set kply   [expr {[info exists thrillPly($num)] ? $thrillPly($num) : 0}]
		if {$res in {1-0 0-1}} { incr score 20 }
		if {$res in {1-0 0-1} && $plyCnt >= 10 && $plyCnt <= 56} { incr score 25 }
		if {$wElo >= 2500 && $bElo >= 2500} { incr score 15 }
		set avgElo [expr {($wElo > 0 && $bElo > 0) ? ($wElo + $bElo) / 2 : max($wElo, $bElo)}]
		set label "[dict get $t White] - [dict get $t Black] ([dict get $t Result][expr {[dict get $t ECO] ne "" ? ", [dict get $t ECO]" : ""}])"
		lappend ranked [list $score $avgElo $num $kply $motifs $label]
	}
	set ranked [lsort -integer -decreasing -index 0 [lsort -integer -decreasing -index 1 $ranked]]
	set topWild [lrange $ranked 0 4]

	# Save for 1-click PostTurnChips
	set savedGames {}
	foreach item $topWild {
		lassign $item sc ae num kply motifs label
		lappend savedGames [dict create number $num ply $kply motifs $motifs label $label score $sc]
	}
	set Priv(lastTournament) [dict create base $base variant $variant games $savedGames cursor 0]

	# Auto-open #1 wildest game on the board at its firework ply!
	set openedLine ""
	if {$openTop && [llength $savedGames]} {
		set g0 [lindex $savedGames 0]
		set openRes [OpenDbGameAtPly $base $variant [dict get $g0 number] [dict get $g0 ply]]
		if {[dict get $openRes ok]} {
			set where [FormatPlyMoveNum [dict get $openRes ply]]
			set openedLine "Spotlight loaded on board: #[expr {[dict get $g0 number] + 1}] [dict get $g0 label] at $where (FEN: [dict get $openRes fen])."
		}
	}

	# Build structured dossier for the Full-Power Assistant
	set dbTitle [expr {$eventFilter ne "" ? "$eventFilter in [::util::databaseName $base no]" : [::util::databaseName $base no]}]
	set dec [expr {$wWins + $bWins}]
	set decPct [format "%.0f%%" [expr {$total > 0 ? 100.0 * $dec / $total : 0.0}]]
	set out {}
	if {$importNote ne ""} { lappend out $importNote }
	lappend out "Live Tournament Companion — $dbTitle ($total games):"
	lappend out "Scoreboard: White wins $wWins, Draws $draws, Black wins $bWins (decisive rate $decPct)."

	# Top leaders
	set leaderRows {}
	foreach p [array names playerPts] {
		lappend leaderRows [list $playerPts($p) $playerGms($p) $p]
	}
	set leaderRows [lrange [lsort -real -decreasing -index 0 $leaderRows] 0 4]
	if {[llength $leaderRows]} {
		set lparts {}
		foreach lr $leaderRows {
			lassign $lr pts gms pname
			lappend lparts [format "%s %.1f/%d" $pname $pts $gms]
		}
		lappend out "Leaders: [join $lparts { · }]"
	}

	# Opening trends
	if {$focus in {all openings} && [array size ecoCount]} {
		set ecoRows {}
		foreach ec [array names ecoCount] {
			set pct [format "%.0f%%" [expr {100.0 * $ecoWhitePts($ec) / $ecoCount($ec)}]]
			lappend ecoRows [list $ecoCount($ec) $ec $pct]
		}
		set ecoRows [lrange [lsort -integer -decreasing -index 0 $ecoRows] 0 4]
		set eparts {}
		foreach er $ecoRows {
			lassign $er cnt ec pct
			lappend eparts "$ec ($cnt games, White $pct)"
		}
		lappend out "Top Openings: [join $eparts { · }]"
	}

	# Biggest upsets
	if {$focus in {all upsets} && [llength $upsets]} {
		set topUps [lrange [lsort -integer -decreasing -index 0 $upsets] 0 2]
		lappend out "Biggest Upsets:"
		foreach u $topUps {
			lassign $u gap num desc
			lappend out "  - #[expr {$num + 1}] $desc (+$gap Elo upset)"
		}
	}

	# Sharpest miniatures
	if {$focus in {all miniatures} && [llength $miniatures]} {
		set topMin [lrange [lsort -integer -increasing -index 0 $miniatures] 0 2]
		lappend out "Sharpest Miniatures:"
		foreach m $topMin {
			lassign $m pcnt num desc
			lappend out "  - #[expr {$num + 1}] $desc"
		}
	}

	# Wildest attacking games
	if {$focus in {all wildest} && [llength $savedGames]} {
		lappend out "Wildest / Spotlight Games:"
		set rank 0
		foreach sg $savedGames {
			set mlist [dict get $sg motifs]
			set mStr [expr {[llength $mlist] ? " — motifs: [join [lmap m $mlist {string map {_ " "} $m}] {, }] ([FormatPlyMoveNum [dict get $sg ply]])" : ""}]
			lappend out "  [incr rank]. #[expr {[dict get $sg number] + 1}] [dict get $sg label]$mStr"
		}
	}

	if {$openedLine ne ""} { lappend out $openedLine }
	lappend out "Coach Tip: Tell the tournament story vividly (dominant openings, standout leaders/upsets, and why the #1 spotlight game on the board is a must-see) and offer to walk through its turning points or open the next wild game."
	return [join $out "\n"]
}


proc ::application::assistant::coach::ClickTournamentChip {idx} {
	variable Priv
	if {![dict size $Priv(lastTournament)]} { return "No recent tournament scan." }
	set games [dict get $Priv(lastTournament) games]
	if {$idx < 0 || $idx >= [llength $games]} { return "No more spotlight games in this event." }
	set g [lindex $games $idx]
	set base [dict get $Priv(lastTournament) base]
	set variant [dict get $Priv(lastTournament) variant]
	set res [OpenDbGameAtPly $base $variant [dict get $g number] [dict get $g ply]]
	if {[dict get $res ok]} {
		set msg "Loaded spotlight #[expr {$idx + 1}]: game #[expr {[dict get $g number] + 1}] [dict get $g label] at [FormatPlyMoveNum [dict get $res ply]]."
		catch { ::application::assistant::Append info $msg }
		return $msg
	}
	return "error: [dict get $res error]"
}


proc ::application::assistant::DoTournamentCompanion {query broadcast event focus open_top} {
	variable Priv
	namespace upvar ::application::assistant::coach Priv CPriv

	lassign [ActiveBase] base variant
	if {$base eq ""} {
		return "error: no active database is open"
	}

	# If query or broadcast is specified, confirm download first (same pattern as opponent_brief)
	if {$query ne "" || $broadcast ne ""} {
		set what [expr {$query ne "" ? "search Lichess Broadcasts for \"$query\" and import its games into [::util::databaseName $base no]" : "import Lichess Broadcast \"$broadcast\" into [::util::databaseName $base no]"}]
		set ask [expr {[llength $Priv(reqconfirm)] ? $Priv(reqconfirm) : $Priv(confirm)}]
		if {![{*}$ask $what]} {
			return $::application::assistant::mc::Denied
		}
		set token [Later]
		if {$CPriv(downloadCmd) ne ""} {
			after 0 [list {*}$CPriv(downloadCmd) $query $broadcast $base [list ::application::assistant::coach::OnTournamentDownloaded $token $base $variant $event $focus $open_top]]
			return $token
		}
		if {$query ne ""} {
			if {[catch {
				::application::download::searchBroadcasts $query \
					[list ::application::assistant::coach::OnTournamentSearchDone $token $base $variant $event $focus $open_top]
			} err]} {
				return "error: $err"
			}
		} else {
			if {[catch {
				::application::download::run $base [list -source broadcast -broadcast $broadcast] \
					[list ::application::assistant::coach::OnTournamentDownloaded $token $base $variant $event $focus $open_top $broadcast]
			} err]} {
				return "error: $err"
			}
		}
		return $token
	}

	return [::application::assistant::coach::analyzeTournament $base $variant $event $focus $open_top]
}


proc ::application::assistant::coach::OnTournamentSearchDone {token base variant event focus openTop res} {
	if {![dict get $res ok]} {
		::application::assistant::ResolveOrDefer $token "error: [dict get $res error]"
		return
	}
	set items [dict get $res results]
	set fb [expr {[dict exists $res fallback] && [dict get $res fallback]}]
	if {![llength $items]} {
		::application::assistant::ResolveOrDefer $token "No Lichess Broadcast found matching \"[dict get $res query]\". Try a broader tournament name or inspect the active database."
		return
	}
	if {$fb} {
		set lines [list "No exact broadcast exists yet for that year; closest Lichess Broadcasts for \"[dict get $res query]\":"]
		foreach item [lrange $items 0 4] {
			lappend lines "  - [dict get $item name] (broadcast id: [dict get $item id])"
		}
		lappend lines "Pass broadcast='<id>' to import one of these and launch the Live Tournament Companion."
		::application::assistant::ResolveOrDefer $token [join $lines "\n"]
		return
	}
	set top [lindex $items 0]
	set id   [dict get $top id]
	set name [dict get $top name]
	if {[catch {
		::application::download::run $base [list -source broadcast -broadcast $id] \
			[list ::application::assistant::coach::OnTournamentDownloaded $token $base $variant $event $focus $openTop $name]
	} err]} {
		::application::assistant::ResolveOrDefer $token "error downloading tournament \"$name\": $err"
	}
}


proc ::application::assistant::coach::OnTournamentDownloaded {token base variant event focus openTop name result} {
	if {![dict get $result ok]} {
		::application::assistant::ResolveOrDefer $token "error downloading tournament \"$name\": [dict get $result error]"
		return
	}
	set imported [expr {[dict exists $result imported] ? [dict get $result imported] : [dict get $result files]}]
	set note "Imported \"$name\" ($imported game(s)) into [::util::databaseName $base no]."
	# Filter by event only if explicitly provided; otherwise analyze the refreshed database
	set ev $event
	if {$ev eq "" && $name ne ""} {
		# Only narrow by event if the DB already had other events before this import
		set matched [CollectDbGames $base $variant $name 500]
		if {[llength $matched] > 0} { set ev $name }
	}
	set report [analyzeTournament $base $variant $ev $focus $openTop $note]
	::application::assistant::ResolveOrDefer $token $report
}


# ----------------------------------------------------------------------
# Feature 4: Style Twin & Model Game Finder
# ----------------------------------------------------------------------

proc ::application::assistant::coach::resolveStructureId {raw} {
	set s [string tolower [string trim $raw]]
	if {$s eq ""} { return "" }
	set norm [regsub -all {[^a-z0-9]+} $s "_"]
	set norm [string trim $norm "_"]

	set validIds [expr {[llength [info commands ::ai::search::patternIds]] ? [::ai::search::patternIds] : {}}]
	if {$norm in $validIds} { return $norm }

	set aliases {
		iqp isolated_queen_pawn
		isolated_pawn isolated_queen_pawn
		isolated_queen_s_pawn isolated_queen_pawn
		isolani isolated_queen_pawn
		carlsbad_structure carlsbad
		maroczy maroczy_bind
		opposite_side_castling opposite_castling
		opposite_wing_castling opposite_castling
		opposite_colored_bishops opposite_bishops
		opposite_coloured_bishops opposite_bishops
		rook_ending rook_endgame
		rook_endings rook_endgame
		pawn_ending pawn_endgame
		pawn_endings pawn_endgame
		queenless_middlegame queenless
		hanging_pawn hanging_pawns
		stonewall_structure stonewall
		hedgehog_structure hedgehog
		outpost knight_outpost
		knight_on_outpost knight_outpost
		passed_pawn protected_passed_pawn
		seventh_rank rook_seventh
		rook_on_7th rook_seventh
		rook_on_seventh rook_seventh
		philidor philidor_position
		vancura vancura_position
		boleslavsky boleslavsky_hole
		botvinnik botvinnik_formation
		fianchetto weakened_fianchetto
		minority minority_attack
		backward backward_pawn
		closed closed_center
	}
	if {[dict exists $aliases $norm]} {
		set mapped [dict get $aliases $norm]
		if {$mapped in $validIds} { return $mapped }
	}
	# Substring fallback over valid structure IDs
	foreach vid $validIds {
		if {[string first $norm $vid] >= 0 || [string first $vid $norm] >= 0} {
			return $vid
		}
	}
	return ""
}


proc ::application::assistant::coach::ComputeStyleTwin {profile} {
	set structs [dict get $profile structures]
	set total [dict get $profile games]
	if {$total <= 0} {
		return [dict create archetype "Balanced All-Rounder" twins "Magnus Carlsen / Viswanathan Anand" reason "too few games in the active database to profile yet" weakest "" signature ""]
	}

	set weakest ""
	set weakScore 101
	set weakGames 0
	set signature ""
	set sigGames 0
	set sigScore -1

	set counts [dict create]
	dict for {id s} $structs {
		set n [dict get $s games]
		set sc [dict get $s scored]
		set pts [dict get $s points]
		dict set counts $id $n
		if {$n >= 1} {
			set pct [expr {$sc > 0 ? round(100.0 * $pts / $sc) : 50}]
			if {$n > $sigGames || ($n == $sigGames && $pct > $sigScore)} {
				set signature $id
				set sigGames $n
				set sigScore $pct
			}
			if {$sc >= 2 && $pct < $weakScore} {
				set weakScore $pct
				set weakest $id
				set weakGames $sc
			}
		}
	}

	set oppCastle [expr {[dict exists $counts opposite_castling] ? [dict get $counts opposite_castling] : 0}]
	set iqp       [expr {[dict exists $counts isolated_queen_pawn] ? [dict get $counts isolated_queen_pawn] : 0}]
	set rookEnd   [expr {[dict exists $counts rook_endgame] ? [dict get $counts rook_endgame] : 0}]
	set pawnEnd   [expr {[dict exists $counts pawn_endgame] ? [dict get $counts pawn_endgame] : 0}]
	set queenless [expr {[dict exists $counts queenless] ? [dict get $counts queenless] : 0}]
	set carlsbad  [expr {[dict exists $counts carlsbad] ? [dict get $counts carlsbad] : 0}]
	set maroczy   [expr {[dict exists $counts maroczy_bind] ? [dict get $counts maroczy_bind] : 0}]

	if {$oppCastle >= max(2, $rookEnd)} {
		set arch "Opposite-Wing Attacker"
		set twins "Mikhail Tal / Shakhriyar Mamedyarov"
		set reason "frequent opposite-side castling battles ($oppCastle of $total games)"
	} elseif {$iqp >= 2 && $iqp >= $queenless} {
		set arch "Dynamic IQP Pressurer"
		set twins "Garry Kasparov / Boris Spassky"
		set reason "active piece-play positions around an Isolated Queen's Pawn ($iqp of $total games)"
	} elseif {[expr {$rookEnd + $pawnEnd}] >= max(3, $oppCastle * 2)} {
		set arch "Endgame Technician"
		set twins "Magnus Carlsen / Anatoly Karpov"
		set reason "heavy conversion work in rook & pawn endgames ([expr {$rookEnd + $pawnEnd}] of $total games)"
	} elseif {$queenless >= 2} {
		set arch "Queenless Positional Grinder"
		set twins "Ulf Andersson / Tigran Petrosian"
		set reason "frequent technical queenless middlegames ($queenless of $total games)"
	} elseif {[expr {$carlsbad + $maroczy}] >= 2} {
		set arch "Classical Structural Strategist"
		set twins "Vladimir Kramnik / Botvinnik"
		set reason "structured positional battles (Carlsbad/Maroczy setups in [expr {$carlsbad + $maroczy}] of $total games)"
	} else {
		set arch "Universal Practical Player"
		set twins "Viswanathan Anand / Fabiano Caruana"
		set reason "varied structures across $total profiled games"
	}

	return [dict create \
		archetype $arch twins $twins reason $reason \
		weakest $weakest weakScore $weakScore weakGames $weakGames \
		signature $signature sigGames $sigGames sigScore $sigScore]
}


proc ::application::assistant::coach::FindModelGames {base variant patternId {side any} {minElo 2400} {excludePlayer ""}} {
	set total [::scidb::db::count games $base $variant]
	if {$total <= 0} { return [dict create models {} thresholdUsed $minElo] }

	# Build progressive Elo fallback thresholds so smaller local DBs still return real model games
	set thresholds [list $minElo]
	foreach fb {2200 2000 0} {
		if {$fb < $minElo} { lappend thresholds $fb }
	}

	set exclLow [string tolower [string trim $excludePlayer]]
	set maxScan 2500

	foreach thr $thresholds {
		set candNums {}
		array unset meta
		for {set i [expr {$total - 1}]} {$i >= 0 && [llength $candNums] < $maxScan} {incr i -1} {
			set t [ReadGameTags $base $variant $i]
			set res [dict get $t Result]
			if {$side eq "white" && $res ne "1-0"} { continue }
			if {$side eq "black" && $res ne "0-1"} { continue }
			if {$side eq "any" && $res ni {1-0 0-1}} { continue }
			set wElo [dict get $t WhiteElo]
			set bElo [dict get $t BlackElo]
			if {$thr > 0} {
				set avg [expr {($wElo > 0 && $bElo > 0) ? ($wElo + $bElo) / 2 : max($wElo, $bElo)}]
				if {$avg < $thr} { continue }
			}
			if {$exclLow ne ""} {
				if {[string first $exclLow [string tolower [dict get $t White]]] >= 0
				 || [string first $exclLow [string tolower [dict get $t Black]]] >= 0} {
					continue
				}
			}
			set meta($i) $t
			lappend candNums $i
		}
		if {![llength $candNums]} { continue }

		# Run 1-pass CQL6 pattern search for $patternId over the candidate pool
		set pairs {}
		if {[llength [info commands ::ai::cql::Engine6]] && [::ai::cql::Engine6 $variant]} {
			if {![catch { ::ai::cql::Matches6 $base $variant $candNums [list $patternId] } found]} {
				if {[dict exists $found $patternId]} {
					set pairs [dict get $found $patternId]
				}
			}
		}
		if {![llength $pairs]} { continue }

		# Score model games: prefer high average Elo + clean instructive length (24-75 moves)
		set scored {}
		foreach {gnum ply} $pairs {
			if {![info exists meta($gnum)]} continue
			set t $meta($gnum)
			set wElo [dict get $t WhiteElo]
			set bElo [dict get $t BlackElo]
			set avgElo [expr {($wElo > 0 && $bElo > 0) ? ($wElo + $bElo) / 2 : max($wElo, $bElo)}]
			set plyCnt [dict get $t PlyCount]
			set lenBonus [expr {($plyCnt >= 44 && $plyCnt <= 140) ? 120 : ($plyCnt >= 24 ? 60 : 0)}]
			set rankScore [expr {$avgElo + $lenBonus}]
			set eloStr [expr {($wElo > 0 && $bElo > 0) ? " ($wElo vs $bElo)" : ""}]
			set label "[dict get $t White] - [dict get $t Black]$eloStr, [dict get $t Result] ([dict get $t Event] [string range [dict get $t Date] 0 3], [dict get $t ECO])"
			lappend scored [list $rankScore $gnum $ply $label $avgElo]
		}
		if {[llength $scored]} {
			set top [lrange [lsort -integer -decreasing -index 0 $scored] 0 2]
			set models {}
			foreach s $top {
				lassign $s rsc gnum ply label avgElo
				lappend models [dict create number $gnum ply $ply label $label avgElo $avgElo]
			}
			return [dict create models $models thresholdUsed $thr]
		}
	}

	return [dict create models {} thresholdUsed 0]
}


proc ::application::assistant::coach::ClickNextModelChip {} {
	variable Priv
	if {![dict size $Priv(lastModels)]} { return "No recent model game search." }
	set models [dict get $Priv(lastModels) models]
	if {[llength $models] < 2} { return "Only one model game was found in this database." }
	set cur [dict get $Priv(lastModels) cursor]
	set nxt [expr {($cur + 1) % [llength $models]}]
	dict set Priv(lastModels) cursor $nxt
	set m [lindex $models $nxt]
	set res [OpenDbGameAtPly [dict get $Priv(lastModels) base] [dict get $Priv(lastModels) variant] [dict get $m number] [dict get $m ply]]
	if {[dict get $res ok]} {
		set msg "Loaded Model Game #[expr {$nxt + 1}]: game #[expr {[dict get $m number] + 1}] [dict get $m label] at [FormatPlyMoveNum [dict get $res ply]]."
		catch { ::application::assistant::Append info $msg }
		return $msg
	}
	return "error: [dict get $res error]"
}


proc ::application::assistant::DoModelGameFinder {player structure side min_elo open_model} {
	namespace upvar ::application::assistant::coach Priv CPriv
	lassign [ActiveBase] base variant
	if {$base eq ""} {
		return "error: no active database is open"
	}

	# Default to remembered user if no player or structure was given
	if {$player eq ""} {
		catch { set player [string trim $::application::ai::Settings(me)] }
	}

	set targetId ""
	if {$structure ne ""} {
		set targetId [::application::assistant::coach::resolveStructureId $structure]
		if {$targetId eq ""} {
			return "error: unknown structure '$structure'. Try e.g. isolated_queen_pawn (IQP), carlsbad, maroczy_bind, opposite_castling, opposite_bishops, rook_endgame, pawn_endgame, queenless, hanging_pawns, stonewall, hedgehog, or knight_outpost."
		}
	}

	set out {}
	set twinInfo {}
	set profileSummary ""
	if {$player ne ""} {
		if {![catch { ::ai::cql::profile $base $variant $player -games 200 } profile]
		 && [dict get $profile games] > 0} {
			set twinInfo [::application::assistant::coach::ComputeStyleTwin $profile]
			set pName [dict get $profile player]
			lappend out "Style Twin Profile for $pName ([dict get $profile games] games in [::util::databaseName $base no]):"
			lappend out "  Archetype: [dict get $twinInfo archetype] — Style Twins: [dict get $twinInfo twins] ([dict get $twinInfo reason])."
			if {[dict get $twinInfo signature] ne ""} {
				lappend out "  Signature structure: [string map {_ { }} [dict get $twinInfo signature]] ([dict get $twinInfo sigGames] games, [dict get $twinInfo sigScore]% score)."
			}
			if {[dict get $twinInfo weakest] ne ""} {
				lappend out "  Weakest structure: [string map {_ { }} [dict get $twinInfo weakest]] ([dict get $twinInfo weakGames] scored games, [dict get $twinInfo weakScore]% score)."
			}
			if {$targetId eq ""} {
				set targetId [expr {[dict get $twinInfo weakest] ne "" ? [dict get $twinInfo weakest] : [dict get $twinInfo signature]}]
			}
		}
	}

	if {$targetId eq ""} {
		set targetId isolated_queen_pawn
	}
	set prettyTarget [string map {_ " "} $targetId]

	set found [::application::assistant::coach::FindModelGames $base $variant $targetId $side $min_elo $player]
	set models [dict get $found models]
	set thr    [dict get $found thresholdUsed]

	if {![llength $models]} {
		lappend out "No decisive model games matching '$prettyTarget' were found in [::util::databaseName $base no]. Try opening a larger master database (or download recent TWIC / tournament games)."
		return [join $out "\n"]
	}

	set CPriv(lastModels) [dict create base $base variant $variant structure $targetId models $models cursor 0]

	set thrNote [expr {$thr > 0 ? " (avg Elo >= $thr)" : " (relaxed Elo threshold for this database)"}]
	lappend out "Model Games for '$prettyTarget'$thrNote:"
	set rank 0
	foreach m $models {
		lappend out "  [incr rank]. #[expr {[dict get $m number] + 1}] [dict get $m label] — structure emerges at [::application::assistant::coach::FormatPlyMoveNum [dict get $m ply]]"
	}

	if {$open_model} {
		set m0 [lindex $models 0]
		set openRes [::application::assistant::coach::OpenDbGameAtPly $base $variant [dict get $m0 number] [dict get $m0 ply]]
		if {[dict get $openRes ok]} {
			lappend out "Loaded Model Game #1 on the board at [::application::assistant::coach::FormatPlyMoveNum [dict get $openRes ply]] (FEN: [dict get $openRes fen])."
		}
	}
	lappend out "Coach Tip: Teach the key middlegame/endgame plans for '$prettyTarget' directly from the tabiya now on the board, contrast it with the player's profile if shown, and invite them to ask 'what if' questions or click 'Next Model Game'."
	return [join $out "\n"]
}


# ----------------------------------------------------------------------
# Feature 5: Natural-Language Opening Repertoire Builder & Trap Doctor
# ----------------------------------------------------------------------

proc ::application::assistant::CheckArgs_repertoire_builder {cargs} {
	set action [string tolower [string trim [Arg $cargs action]]]
	if {$action ni {stage save_line trap_doctor}} {
		error "action must be stage, save_line or trap_doctor"
	}
	set moves      [string trim [OptArg $cargs moves ""]]
	set color      [string tolower [OptArg $cargs color white]]
	if {$color ni {white black}} { error "color must be 'white' or 'black'" }
	set title      [string trim [OptArg $cargs title ""]]
	set note       [string trim [OptArg $cargs note ""]]
	set repertoire [string trim [OptArg $cargs repertoire ""]]
	set player     [string trim [OptArg $cargs player ""]]
	set maxMoves   [OptArg $cargs max_moves 20]
	if {![string is integer -strict $maxMoves] || $maxMoves < 8 || $maxMoves > 35} {
		error "max_moves must be an integer from 8 to 35"
	}
	set openTrap 1
	if {[dict exists $cargs open_trap]} {
		set openTrap [expr {[string is true -strict [dict get $cargs open_trap]] ? 1 : 0}]
	}
	if {$action eq "stage" && $moves eq ""} {
		error "action 'stage' requires 'moves' in SAN"
	}
	return [dict create \
		action $action moves $moves color $color title $title note $note \
		repertoire $repertoire player $player max_moves $maxMoves open_trap $openTrap]
}


proc ::application::assistant::CheckArgs_endgame_sparring {cargs} {
	set action [string tolower [string trim [Arg $cargs action]]]
	if {$action ni {start move hint reveal reset status stop}} {
		error "action must be start, move, hint, reveal, reset, status or stop"
	}
	set position [string tolower [OptArg $cargs position lucena]]
	if {$position ni {lucena philidor vancura opposition queen_vs_pawn rook_vs_bishop knight_bishop_mate current from_db}} {
		error "position must be lucena, philidor, vancura, opposition, queen_vs_pawn, rook_vs_bishop, knight_bishop_mate, current or from_db"
	}
	set fen    [string trim [OptArg $cargs fen ""]]
	set player [string trim [OptArg $cargs player ""]]
	set move   [string trim [OptArg $cargs move ""]]
	if {$action eq "move" && $move eq ""} {
		error "action 'move' requires a 'move' argument in SAN"
	}
	return [dict create action $action position $position fen $fen player $player move $move]
}


proc ::application::assistant::coach::StageRepertoireLine {moves color title note} {
	variable Priv
	set tokens [CleanMoveTokens $moves]
	if {![llength $tokens]} {
		return "error: no valid SAN moves found in '$moves'"
	}

	# Validate every move sequentially from the start position before touching the board
	set curFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
	set cleanSan {}
	foreach tok $tokens {
		if {[catch { ::scidb::ai::moveFacts $tok $curFen } facts]
		 || ![regexp {"san":"([^"]+)"} $facts -> san]
		 || ![regexp {"fenAfter":"([^"]+)"} $facts -> nextFen]} {
			return "error: illegal opening move '$tok' after [join $cleanSan { }]"
		}
		lappend cleanSan $san
		set curFen $nextFen
	}

	# Load into a fresh board game (reversible via Undo)
	if {[llength [info commands ::application::assistant::undo::snapshotGame]]} {
		catch { ::application::assistant::undo::snapshotGame "stage repertoire line" }
	}
	::application::assistant::DoNewGame
	foreach san $cleanSan {
		::scidb::game::move $san
		::scidb::game::go 1
	}
	if {$note ne ""} {
		set key ""
		catch { set key [::scidb::game::query current] }
		if {$key ne ""} {
			catch { ::scidb::game::update comment $key a $note }
		}
	}
	catch { ::application::pgn::refresh }
	catch { ::application::switchTab board }

	# Evaluate tabiya with Stockfish if available
	set evalLine ""
	if {$Priv(evalCmd) ne "" || ([llength [info commands ::ai::engine::available]] && [::ai::engine::available])} {
		if {![catch { EvalFen $curFen 12 2 } ev]} {
			set evalStr [WhiteEvalStr $curFen $ev]
			set pvLine ""
			if {[dict exists $ev multipv] && [llength [dict get $ev multipv]]} {
				set pvLine [PvToNumberedSan $curFen [dict get [lindex [dict get $ev multipv] 0] pv] 5]
			}
			set evalLine "Stockfish tabiya verdict: $evalStr[expr {$pvLine ne "" ? " (main continuation: $pvLine)" : ""}]"
		}
	}

	# Probe active DB opening stats at the tabiya if available (sync only;
	# never leak an async \x00later:* token into the repertoire report).
	set dbLine ""
	if {[llength [info commands ::application::assistant::DoPositionMoves]]} {
		if {![catch { ::application::assistant::DoPositionMoves 5 } pm]
		 && ![string match "\x00later:*" $pm]
		 && ![string match "error:*" $pm]
		 && ![string match "*no moves*" [string tolower $pm]]} {
			set firstLines [lrange [split $pm "\n"] 0 4]
			set dbLine "Database tree at tabiya:\n  [join $firstLines "\n  "]"
		}
	}

	# Format numbered SAN string
	set numTokens {}
	set ply 0
	foreach s $cleanSan {
		if {$ply % 2 == 0} {
			lappend numTokens "[expr {($ply / 2) + 1}].$s"
		} else {
			lappend numTokens $s
		}
		incr ply
	}
	set lineStr [join $numTokens " "]
	set Priv(lastRepertoire) [dict create moves $lineStr color $color title $title note $note fen $curFen]

	set out [list \
		"Staged [string totitle $color] Repertoire Line on the board[expr {$title ne "" ? " ($title)" : ""}]:" \
		"Line: $lineStr" \
		"Tabiya FEN: $curFen"]
	if {$note ne ""} { lappend out "Note attached to tabiya: $note" }
	if {$evalLine ne ""} { lappend out $evalLine }
	if {$dbLine ne ""} { lappend out $dbLine }
	lappend out "Coach Tip: Explain the core middlegame plans, key tactical motifs, and traps for this line. The user can click 'Save to Repertoire' below to store it for spaced-repetition drilling."
	return [join $out "\n"]
}


proc ::application::assistant::coach::SaveRepertoireLine {moves color title note repertoire} {
	variable Priv
	namespace upvar ::application::assistant Priv APriv

	# Stage moves first if provided
	if {$moves ne ""} {
		set staged [StageRepertoireLine $moves $color $title $note]
		if {[string match "error:*" $staged]} { return $staged }
	} else {
		if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
			return "error: no moves on the board to save; pass 'moves' or stage a line first"
		}
	}

	set variant [::application::database::currentVariant]
	set bases {}
	catch { set bases [::application::database::repertoireBases 0 $variant] }
	if {$repertoire ne "" && [llength $bases]} {
		set matched [lmap b $bases {
			if {[string match -nocase "*$repertoire*" [::util::databaseName $b no]]} { set b } else continue
		}]
		set bases $matched
	}

	set targetBase ""
	set createdNote ""
	if {[llength $bases] == 1} {
		set targetBase [lindex $bases 0]
	} elseif {[llength $bases] > 1} {
		return "error: several writable repertoire databases are open ([join [lmap b $bases {::util::databaseName $b no}] {, }]); specify 'repertoire'"
	} else {
		# Create a dedicated OpeningsWhite / OpeningsBlack repertoire database after confirming!
		set sideTitle [string totitle $color]
		set dbType [expr {$color eq "black" ? "OpeningsBlack" : "OpeningsWhite"}]
		set baseName [expr {$repertoire ne "" ? $repertoire : "My-${sideTitle}-Repertoire"}]
		set what "create repertoire database \"$baseName\" ($dbType) and save this opening line"
		set ask [expr {[llength $APriv(reqconfirm)] ? $APriv(reqconfirm) : $APriv(confirm)}]
		if {![{*}$ask $what]} {
			return $::application::assistant::mc::Denied
		}
		set createRes [::application::assistant::DoCreateDatabase $baseName $dbType]
		if {[string match "error:*" $createRes]} {
			# If it already exists on disk, open it instead
			set p $baseName
			if {![string match *.sci [string tolower $p]]} { append p ".sci" }
			if {[file pathtype $p] eq "relative"} {
				set baseDir [expr {[info exists ::scidb::dir::user] ? $::scidb::dir::user : [pwd]}]
				set p [file join $baseDir $p]
			}
			set p [file normalize $p]
			if {[file isfile $p]} {
				::application::assistant::DoOpenDatabase $p
				set targetBase $p
			} else {
				return $createRes
			}
		} else {
			set targetBase [::scidb::db::get name]
			set createdNote " (created new $dbType database)"
		}
	}

	# Save current board game into $targetBase
	set pos [::scidb::game::current]
	set tags {}
	catch { set tags [::scidb::game::tags $pos] }
	set td [dict create Event [expr {$title ne "" ? $title : "[string totitle $color] Repertoire"}] \
		Site "Chesswiz" Date [clock format [clock seconds] -format "%Y.%m.%d"] \
		Round ? White "[string totitle $color] Repertoire" Black "Opponent" Result *]
	foreach pair $tags {
		if {[llength $pair] == 2} {
			lassign $pair tk tv
			if {$tv ne "" && $tv ne "?"} { dict set td $tk $tv }
		}
	}
	if {$title ne ""} { dict set td Event $title }

	if {[catch {
		set ok [::scidb::game::save $targetBase $variant $td {} {} ::application::assistant::SaveLogSink {} -replace 0]
	} err]} {
		return "error: could not save repertoire line: $err"
	}
	if {!$ok} { return "error: repertoire database rejected save" }
	catch { ::scidb::db::save $targetBase ::application::assistant::SaveLogSink {} }
	catch { ::application::database::refreshBase $targetBase }
	return "Saved opening line into repertoire [::util::databaseName $targetBase no]$createdNote! Ready to drill in Repertoire Trainer."
}


proc ::application::assistant::coach::ExtractOpeningSignature {base variant number {maxPlies 10}} {
	set sig {}
	if {![catch { ::scidb::game::dump $base $variant 0 $number } dumped]} {
		set text [lindex $dumped 1]
		# Strip PGN tags, comments, variations, NAGs, results
		regsub -all {\[[^\]]*\]} $text " " body
		regsub -all {\x7b[^\x7d]*\x7d} $body " " body
		regsub -all {\([^)]*\)} $body " " body
		regsub -all {\$\d+} $body " " body
		set toks [regexp -all -inline {\S+} $body]
		foreach t $toks {
			if {[regexp {^\d+\.+$} $t]} continue
			regsub {^\d+\.+} $t {} t
			set t [string trim $t ".,;!?"]
			if {$t in {"" "1-0" "0-1" "1/2-1/2" "*"}} continue
			lappend sig $t
			if {[llength $sig] >= $maxPlies} break
		}
	}
	return $sig
}


proc ::application::assistant::coach::RunTrapDoctor {player color maxMoves openTrap} {
	variable Priv
	lassign [::application::assistant::ActiveBase] base variant
	if {$base eq ""} {
		return "error: no active database is open"
	}

	if {$player eq ""} {
		catch { set player [string trim $::application::ai::Settings(me)] }
	}
	set numbers [CollectDbGames $base $variant "" 1000]
	if {![llength $numbers]} {
		return "The active database [::util::databaseName $base no] has no games to scan for opening traps."
	}

	set pLow [string tolower [string trim $player]]
	set maxPlies [expr {$maxMoves * 2}]
	set totalPlayerGames 0
	set quickLosses {}
	array set trapGroups {}

	foreach num $numbers {
		set t [ReadGameTags $base $variant $num]
		set w [dict get $t White]
		set b [dict get $t Black]
		set res [dict get $t Result]
		set eco [dict get $t ECO]
		if {$eco eq ""} { set eco "?" }

		set playerSide ""
		if {$pLow ne ""} {
			if {[string first $pLow [string tolower $w]] >= 0} {
				set playerSide white
			} elseif {[string first $pLow [string tolower $b]] >= 0} {
				set playerSide black
			} else {
				continue
			}
			incr totalPlayerGames
		} else {
			# Without a player name, analyze losses for the requested side
			set playerSide $color
			incr totalPlayerGames
		}

		set isLoss [expr {($playerSide eq "white" && $res eq "0-1") || ($playerSide eq "black" && $res eq "1-0")}]
		if {!$isLoss} { continue }

		# Read actual move sequence (up to maxPlies + 2 so we know exact length even if PlyCount tag is missing)
		set allSig [ExtractOpeningSignature $base $variant $num [expr {$maxPlies + 2}]]
		set pcnt [llength $allSig]
		if {$pcnt < 4 || $pcnt > $maxPlies} { continue }

		set openMoves [lrange $allSig 0 7]
		set key "${playerSide}|${eco}|[join $openMoves { }]"
		set item [dict create number $num side $playerSide eco $eco plies $pcnt \
			white $w black $b result $res moves [join $allSig " "] openKey [join $openMoves " "]]
		lappend quickLosses $item
		lappend trapGroups($key) $item
	}

	if {![llength $quickLosses]} {
		set who [expr {$player ne "" ? $player : "the active database"}]
		return "Trap Doctor scanned $totalPlayerGames game(s) for $who and found 0 quick opening losses (<= $maxMoves moves) — solid opening survival!"
	}

	# Rank trap clusters by frequency (recurring traps first!), then shortest game length
	set clusters {}
	foreach k [array names trapGroups] {
		set items $trapGroups($k)
		set cnt [llength $items]
		set shortest [lindex [lsort -integer -increasing [lmap it $items {dict get $it plies}]] 0]
		lappend clusters [list $cnt [expr {100 - $shortest}] $k $items]
	}
	set clusters [lsort -integer -decreasing -index 0 [lsort -integer -decreasing -index 1 $clusters]]

	set topCluster [lindex $clusters 0]
	set topItems   [lindex $topCluster 3]
	set worstGame  [lindex [lsort -integer -increasing -command {apply {{a b} {expr {[dict get $a plies] - [dict get $b plies]}}}} $topItems] 0]

	set Priv(lastTrap) [dict create base $base variant $variant game $worstGame clusters [lrange $clusters 0 3]]

	set openedLine ""
	if {$openTrap} {
		# Jump near the opening turning point (around 60% into the short loss, capped at ply 12)
		set targetPly [expr {min(12, max(4, [dict get $worstGame plies] - 2))}]
		set openRes [OpenDbGameAtPly $base $variant [dict get $worstGame number] $targetPly]
		if {[dict get $openRes ok]} {
			set openedLine "Loaded #1 trap game on board: #[expr {[dict get $worstGame number] + 1}] [dict get $worstGame white] - [dict get $worstGame black] ([dict get $worstGame result]) at [FormatPlyMoveNum [dict get $openRes ply]] (FEN: [dict get $openRes fen])."
		}
	}

	set who [expr {$player ne "" ? $player : [::util::databaseName $base no]}]
	set out [list \
		"Opening Trap Doctor for $who — found [llength $quickLosses] quick opening loss(es) (<= $maxMoves moves) out of $totalPlayerGames game(s):" \
		"Top Recurring Opening Traps:"]
	set rank 0
	foreach cl [lrange $clusters 0 3] {
		lassign $cl cnt _ k items
		set sample [lindex $items 0]
		set exNums [join [lmap it [lrange $items 0 2] {format "#%d" [expr {[dict get $it number] + 1}]}] ", "]
		lappend out "  [incr rank]. ECO [dict get $sample eco] as [string totitle [dict get $sample side]] — $cnt quick loss(es) ($exNums): [dict get $sample openKey]"
	}
	if {$openedLine ne ""} { lappend out $openedLine }
	lappend out "Full moves of worst trap game: [dict get $worstGame moves]"
	lappend out "Coach Tip: Name the trap clearly, pinpoint the exact opening mistake, show the clean antidote, and offer to stage & save the antidote directly into the user's repertoire with repertoire_builder(action='stage' / 'save_line')."
	return [join $out "\n"]
}


proc ::application::assistant::DoRepertoireBuilder {action moves color title note repertoire player max_moves open_trap} {
	switch -- $action {
		stage       { return [::application::assistant::coach::StageRepertoireLine $moves $color $title $note] }
		save_line   { return [::application::assistant::coach::SaveRepertoireLine $moves $color $title $note $repertoire] }
		trap_doctor { return [::application::assistant::coach::RunTrapDoctor $player $color $max_moves $open_trap] }
	}
	return "error: unknown repertoire_builder action '$action'"
}


proc ::application::assistant::coach::ClickSaveRepertoireChip {} {
	variable Priv
	if {![dict size $Priv(lastRepertoire)]} { return "No recently staged repertoire line." }
	set r $Priv(lastRepertoire)
	set res [SaveRepertoireLine "" [dict get $r color] [dict get $r title] [dict get $r note] ""]
	if {[string match "error:*" $res]} {
		catch { ::application::assistant::Append error $res }
	} else {
		catch { ::application::assistant::Append assistant $res }
	}
	return $res
}


# ----------------------------------------------------------------------
# Feature 6: Endgame Sparring Partner (7-Man Syzygy + Stockfish + Coach)
# ----------------------------------------------------------------------

proc ::application::assistant::coach::EndgamePresets {} {
	return [dict create \
		lucena [dict create \
			title "Lucena Position (Building the Bridge)" \
			fen "1K1k4/1P6/8/8/8/8/r7/2R5 w - - 0 1" \
			goal win \
			concept "Cut off Black's king with 1.Rc4! (or 1.Rd1+ first), bring your king out, and build the 4th-rank rook bridge to shield checks."] \
		philidor [dict create \
			title "Philidor Defense (Third-Rank Technique)" \
			fen "4k3/8/4K3/4P3/8/2r5/8/5R2 b - - 0 1" \
			goal draw \
			concept "Keep your rook on the 6th rank (...Rc6!) to stop White's king from advancing; once White pushes e6, drop the rook to the 1st rank for rear checks."] \
		vancura [dict create \
			title "Vancura Position (Flank Rook Defense)" \
			fen "8/R7/4k3/P7/6K1/8/8/1r6 b - - 0 1" \
			goal draw \
			concept "Attack the passed a-pawn from the side (...Rb5 / ...Rf6-a6) while keeping your king near f7/g7 so White's king can never escape side checks."] \
		opposition [dict create \
			title "King & Pawn Opposition (Key Squares)" \
			fen "4k3/8/4K3/4P3/8/8/8/8 w - - 0 1" \
			goal win \
			concept "Keep your king in front of the pawn and seize the opposition so Black's king is forced to yield a key 6th-rank square."] \
		queen_vs_pawn [dict create \
			title "Queen vs 7th-Rank Bishop/Center Pawn" \
			fen "8/8/8/8/8/1Q6/2pk4/K7 w - - 0 1" \
			goal win \
			concept "Use repeated checks and pins to force the enemy king in front of its own pawn, gaining a tempo each cycle to walk your king closer."] \
		rook_vs_bishop [dict create \
			title "Rook vs Bishop Defense (Safe Corner)" \
			fen "8/8/3k4/8/3K4/4B3/8/5r2 b - - 0 1" \
			goal draw \
			concept "Steer your king toward the corner of the opposite color of your bishop so stalemate and pin defenses neutralize the rook."] \
		knight_bishop_mate [dict create \
			title "Bishop & Knight Checkmate (W-Maneuver)" \
			fen "8/8/8/3k4/8/3K4/4NB2/8 w - - 0 1" \
			goal win \
			concept "Drive the lone king to the edge first, then use the knight's W-maneuver to herd it into a corner matching your bishop's color."]]
}


proc ::application::assistant::coach::sparringActive? {} {
	variable Priv
	return $Priv(sparringActive)
}


proc ::application::assistant::coach::ClearSparringHint {} {
	variable Priv
	if {$Priv(sparringHintTimer) ne ""} {
		catch { after cancel $Priv(sparringHintTimer) }
		set Priv(sparringHintTimer) {}
	}
	if {$Priv(sparringHintSq) >= 0 && [info exists ::application::board::board]} {
		catch { ::board::diagram::hilite $::application::board::board $Priv(sparringHintSq) off }
		set Priv(sparringHintSq) -1
	}
}


# Non-blocking Syzygy 7-man tablebase lookup (pumps the event loop via async
# http::geturl -command + bounded vwait; returns dict {ok 1 wdl ...} or {ok 0}).
proc ::application::assistant::coach::ProbeSyzygy {fen} {
	variable Priv
	set pieces [regexp -all {[KQRBNPkqrbnp]} [lindex [split $fen " "] 0]]
	if {$pieces > 7} { return [dict create ok 0 reason "more than 7 pieces"] }

	if {$Priv(tablebaseCmd) ne ""} {
		return [{*}$Priv(tablebaseCmd) $fen]
	}
	if {[catch {
		::ai::provider::need http
		::ai::provider::need json
		::platform::sys::tlsRegister
	}]} {
		return [dict create ok 0 reason "http/tls unavailable"]
	}
	set url "$::application::assistant::TablebaseUrl?[::http::formatQuery fen $fen]"
	set waitVar [namespace current]::_syzygyDone_[incr Priv(syzygySeq)]
	set $waitVar ""
	if {[catch {
		set tok [::http::geturl $url -timeout 5000 -binary 1 \
			-command [list apply {{var t} {
				if {[info exists $var]} { set $var $t }
			}} $waitVar]]
	} err]} {
		unset -nocomplain $waitVar
		return [dict create ok 0 reason $err]
	}
	set timer [after 5500 [list apply {{var t} {
		if {[info exists $var] && [set $var] eq ""} {
			catch { ::http::reset $t timeout }
			if {[info exists $var] && [set $var] eq ""} { set $var timeout }
		}
	}} $waitVar $tok]]
	if {[set $waitVar] eq ""} {
		vwait $waitVar
	}
	catch { after cancel $timer }
	set doneVal [set $waitVar]
	unset -nocomplain $waitVar
	if {$doneVal eq "" || $doneVal eq "timeout"} {
		catch { ::http::cleanup $tok }
		return [dict create ok 0 reason "timeout"]
	}
	set status [::http::status $tok]
	set code   [::http::ncode $tok]
	set data   [encoding convertfrom utf-8 [::http::data $tok]]
	::http::cleanup $tok
	if {$status ne "ok" || $code != 200} {
		return [dict create ok 0 reason "HTTP $code"]
	}
	if {[catch { set d [::json::json2dict $data] }]} {
		return [dict create ok 0 reason "bad json"]
	}
	if {![dict exists $d category]} {
		return [dict create ok 0 reason "missing category"]
	}
	set cat [dict get $d category]
	set catMap {win win cursed-win draw maybe-win win syzygy-win win draw draw
		blessed-loss draw loss loss maybe-loss loss syzygy-loss loss unknown unknown}
	set wdl [expr {[dict exists $catMap $cat] ? [dict get $catMap $cat] : "unknown"}]
	set checkmate [expr {[dict exists $d checkmate] && [dict get $d checkmate] eq "true"}]
	set stalemate [expr {[dict exists $d stalemate] && [dict get $d stalemate] eq "true"}]
	set dtm ""
	if {[dict exists $d dtm] && [dict get $d dtm] ni {"" null 0}} {
		set dtm [expr {(abs([dict get $d dtm]) + 1) / 2}]
	}
	set bestSan ""; set bestUci ""
	set moves [expr {[dict exists $d moves] ? [dict get $d moves] : {}}]
	if {[llength $moves]} {
		set m0 [lindex $moves 0]
		if {[dict exists $m0 san]} { set bestSan [dict get $m0 san] }
		if {[dict exists $m0 uci]} { set bestUci [dict get $m0 uci] }
	}
	return [dict create ok 1 source syzygy wdl $wdl category $cat checkmate $checkmate stalemate $stalemate dtm $dtm bestSan $bestSan bestUci $bestUci moves $moves]
}


# Unified endgame oracle: Syzygy 7-man tablebase first, seamless Stockfish fallback!
proc ::application::assistant::coach::OraclePosition {fen} {
	variable Priv
	set tb [ProbeSyzygy $fen]
	set tbUsable [expr {[dict exists $tb ok] && [dict get $tb ok]}]
	if {$tbUsable} {
		set tbWdl [expr {[dict exists $tb wdl] ? [dict get $tb wdl] : "unknown"}]
		set tbCm  [expr {[dict exists $tb checkmate] && [dict get $tb checkmate]}]
		set tbSm  [expr {[dict exists $tb stalemate] && [dict get $tb stalemate]}]
		if {$tbWdl ne "unknown" || $tbCm || $tbSm} {
			return $tb
		}
	}
	# Stockfish fallback (offline, > 7 pieces, or unknown Syzygy category)
	if {$Priv(evalCmd) eq "" && [llength [info commands ::ai::engine::available]] && ![::ai::engine::available]} {
		if {$tbUsable} { return $tb }
		return [dict create ok 0 error "no tablebase or chess engine available"]
	}
	if {[catch { EvalFen $fen 14 2 } ev]} {
		if {$tbUsable} { return $tb }
		return [dict create ok 0 error $ev]
	}
	set cpl [dict get $ev cpl]
	if {$cpl >= 180} {
		set wdl win
	} elseif {$cpl <= -180} {
		set wdl loss
	} else {
		set wdl draw
	}
	set bestUci [expr {[dict exists $ev bestMove] ? [dict get $ev bestMove] : ""}]
	set bestSan ""
	if {$bestUci ne "" && $bestUci ne "(none)"} {
		set bestSan [::gamereview::uciToSanInFen $bestUci $fen]
	}
	set isOver [expr {$bestUci eq "" || $bestUci eq "(none)"}]
	return [dict create ok 1 source stockfish wdl $wdl cpl $cpl \
		checkmate [expr {$isOver && abs($cpl) >= 9000}] \
		stalemate [expr {$isOver && abs($cpl) < 9000}] \
		dtm "" bestSan $bestSan bestUci $bestUci moves {}]
}


proc ::application::assistant::coach::FlipWdl {wdl} {
	switch -- $wdl {
		win     { return loss }
		loss    { return win }
		draw    { return draw }
		default { return unknown }
	}
}


proc ::application::assistant::coach::LoadEndgameFromDb {player} {
	lassign [::application::assistant::ActiveBase] base variant
	if {$base eq ""} { return {} }
	set numbers [CollectDbGames $base $variant "" 500]
	if {![llength $numbers]} { return {} }
	set pLow [string tolower [string trim $player]]
	set candNums {}
	foreach num $numbers {
		set t [ReadGameTags $base $variant $num]
		if {$pLow ne ""} {
			if {[string first $pLow [string tolower [dict get $t White]]] < 0
			 && [string first $pLow [string tolower [dict get $t Black]]] < 0} {
				continue
			}
		}
		lappend candNums $num
	}
	if {![llength $candNums]} { return {} }
	set ids {rook_endgame pawn_endgame opposite_bishops endgame}
	if {[llength [info commands ::ai::cql::Engine6]] && [::ai::cql::Engine6 $variant]} {
		if {![catch { ::ai::cql::Matches6 $base $variant $candNums $ids } found]} {
			foreach id $ids {
				if {[dict exists $found $id] && [llength [dict get $found $id]] >= 2} {
					lassign [dict get $found $id] gnum ply
					set openRes [OpenDbGameAtPly $base $variant $gnum $ply]
					if {[dict get $openRes ok] && [dict get $openRes fen] ne ""} {
						set t [ReadGameTags $base $variant $gnum]
						return [dict create \
							title "Your [string map {_ { }} $id] ([dict get $t White] - [dict get $t Black])" \
							fen [dict get $openRes fen] \
							concept "Apply clean endgame technique (king activity, opposition, active rook) from your own game."]
					}
				}
			}
		}
	}
	return {}
}


proc ::application::assistant::coach::StartEndgameSparring {position customFen player {overrideTitle ""} {overrideConcept ""} {overrideGoal ""}} {
	variable Priv

	# Turn off conflicting board-capture modes cleanly
	if {$Priv(drillActive)} { catch { ::application::assistant::DoCoachDrill stop auto 5 10 "" } }
	if {[llength [info commands ::gamereview::StopRetry]]} { catch { ::gamereview::StopRetry } }

	set presets [EndgamePresets]
	set title ""; set fen ""; set concept ""; set presetGoal ""; set savedPreset ""
	if {$customFen ne ""} {
		set fen $customFen
		set title "Custom Endgame Sparring"
		set concept "Convert or hold this endgame cleanly against optimal resistance."
	} elseif {$position eq "current"} {
		set fen [::scidb::pos::fen]
		set title "Current Board Endgame Sparring"
		set concept "Hold or convert the current board position against optimal resistance."
	} elseif {$position eq "from_db"} {
		if {$player eq ""} { catch { set player [string trim $::application::ai::Settings(me)] } }
		set dbEg [LoadEndgameFromDb $player]
		if {![dict size $dbEg]} {
			return "error: no endgame found in the active database for sparring. Try a built-in preset like position='lucena' or 'philidor'."
		}
		set title   [dict get $dbEg title]
		set fen     [dict get $dbEg fen]
		set concept [dict get $dbEg concept]
	} else {
		set p [dict get $presets $position]
		set savedPreset $position
		set title      [dict get $p title]
		set fen        [dict get $p fen]
		set concept    [dict get $p concept]
		set presetGoal [dict get $p goal]
	}
	if {$overrideTitle ne ""} { set title $overrideTitle }
	if {$overrideConcept ne ""} { set concept $overrideConcept }
	if {$overrideGoal ne ""} { set presetGoal $overrideGoal }

	set oracle [OraclePosition $fen]
	if {![dict get $oracle ok]} {
		return "error: could not evaluate endgame position: [dict get $oracle error]"
	}

	# Load FEN onto the board (reversible via Undo)
	if {[llength [info commands ::application::assistant::undo::snapshotGame]]} {
		catch { ::application::assistant::undo::snapshotGame "start endgame sparring" }
	}
	if {[catch { ::ai::setup::position -fen $fen }]} {
		::application::assistant::DoNewGame
		catch { ::scidb::game::setup $fen }
	}
	catch { ::application::switchTab board }
	if {[llength [info commands ::gamereview::ClearBoardArrows]]} {
		catch { ::gamereview::ClearBoardArrows }
	}

	set userColor [expr {[lindex [split $fen " "] 1] eq "b" ? "black" : "white"}]
	set goal [expr {$presetGoal ne "" ? $presetGoal : [dict get $oracle wdl]}]
	if {$goal eq "loss" || $goal eq "unknown"} { set goal draw }

	set Priv(sparringActive) 1
	set Priv(sparringState) [dict create \
		preset $savedPreset \
		title $title \
		startFen $fen \
		currentFen $fen \
		userColor $userColor \
		goal $goal \
		concept $concept \
		movesPlayed 0 \
		slips 0 \
		lastOracleFen $fen \
		lastOracle $oracle \
		source [dict get $oracle source]]

	set srcLbl [expr {[dict get $oracle source] eq "syzygy" ? "7-man Syzygy tablebase (perfect play)" : "Stockfish endgame engine"}]
	set sideLbl [string totitle $userColor]
	set lines [list \
		"Endgame Sparring Partner ACTIVE — $title" \
		"Oracle: $srcLbl | Side: $sideLbl to play | Goal: [string toupper $goal]" \
		"Position FEN: $fen" \
		"Key Concept: $concept" \
		"Coach Tip: Briefly teach the core concept above WITHOUT giving away the exact first move, and invite the player to play their move directly on the chessboard (or type it here). I will check every move against $srcLbl and play optimal resistance!"]
	return [join $lines "\n"]
}


proc ::application::assistant::coach::EvaluateAndReplySparring {san} {
	variable Priv
	if {!$Priv(sparringActive) || ![dict size $Priv(sparringState)]} {
		return [dict create ok 0 error "No endgame sparring session is active."]
	}
	if {[info exists Priv(sparringBusy)] && $Priv(sparringBusy)} {
		return [dict create ok 0 busy 1 error "Still checking your previous move."]
	}
	set Priv(sparringBusy) 1
	try {
		set st $Priv(sparringState)
		set curFen [dict get $st currentFen]
		set goal   [dict get $st goal]

		# 1. Verify move legality
		if {[catch { ::scidb::ai::moveFacts $san $curFen } facts]
		 || ![regexp {"san":"([^"]+)"} $facts -> cleanSan]
		 || ![regexp {"uci":"([^"]+)"} $facts -> userUci]
		 || ![regexp {"fenAfter":"([^"]+)"} $facts -> fenAfter]} {
			return [dict create ok 0 illegal 1 error "'$san' is not a legal move in this endgame position."]
		}

		# 2. Check exact WDL/eval BEFORE (cached when available) and AFTER user's move
		if {[dict exists $st lastOracleFen] && [dict get $st lastOracleFen] eq $curFen && [dict exists $st lastOracle]} {
			set beforeOracle [dict get $st lastOracle]
		} else {
			set beforeOracle [OraclePosition $curFen]
			if {!$Priv(sparringActive)} {
				return [dict create ok 0 error "Endgame sparring session was stopped."]
			}
		}
		set afterOracle [OraclePosition $fenAfter]
		if {!$Priv(sparringActive)} {
			return [dict create ok 0 error "Endgame sparring session was stopped."]
		}
		if {![dict get $afterOracle ok]} {
			return [dict create ok 0 error "Could not evaluate position after $cleanSan."]
		}

		# Opponent is to move in $fenAfter, so flip WDL back to user's POV!
		set userWdlAfter [FlipWdl [dict get $afterOracle wdl]]
		set slipped 0
		if {$userWdlAfter eq "unknown"} {
			set slipped 0
		} elseif {$goal eq "win" && $userWdlAfter ne "win"} {
			set slipped 1
		} elseif {$goal eq "draw" && $userWdlAfter eq "loss"} {
			set slipped 1
		}

		if {$slipped} {
			set slips [expr {[dict get $st slips] + 1}]
			dict set Priv(sparringState) slips $slips
			set oppBest [dict get $afterOracle bestSan]
			set bestUser [expr {[dict exists $beforeOracle bestSan] ? [dict get $beforeOracle bestSan] : ""}]
			set msg "Hold on! $cleanSan throws away the $goal (position becomes a $userWdlAfter)[expr {$oppBest ne "" ? " — opponent punishes with $oppBest!" : "."}] Board stayed before your slip so you can retry."
			return [dict create ok 1 preserved 0 finished 0 slipped 1 userSan $cleanSan \
				newWdl $userWdlAfter oppRefutation $oppBest bestMove $bestUser \
				source [dict get $afterOracle source] message $msg]
		}

		# Move preserved the goal! Play user's move on the board!
		ClearSparringHint
		if {[llength [info commands ::gamereview::ClearBoardArrows]]} {
			catch { ::gamereview::ClearBoardArrows }
		}
		catch { ::scidb::game::move $cleanSan; ::scidb::game::go 1 }
		set movesPlayed [expr {[dict get $st movesPlayed] + 1}]
		dict set Priv(sparringState) movesPlayed $movesPlayed
		dict set Priv(sparringState) currentFen $fenAfter

		# Check immediate game over (checkmate, stalemate, or insufficient material)
		if {[dict get $afterOracle checkmate]} {
			set Priv(sparringActive) 0
			return [dict create ok 1 preserved 1 finished 1 outcome checkmate userSan $cleanSan \
				oppSan "" message "Checkmate with $cleanSan! You converted [dict get $st title] in $movesPlayed move(s) with [dict get $st slips] slip(s)!"]
		}
		if {[dict get $afterOracle stalemate]} {
			set Priv(sparringActive) 0
			return [dict create ok 1 preserved 1 finished 1 outcome stalemate userSan $cleanSan \
				oppSan "" message "Stalemate reached after $cleanSan — draw secured!"]
		}
		if {[llength [info commands ::playengine::insufficientMaterial]]} {
			set insuff 0
			catch { set insuff [::playengine::insufficientMaterial $fenAfter] }
			if {$insuff} {
				set Priv(sparringActive) 0
				return [dict create ok 1 preserved 1 finished 1 outcome insufficient_material userSan $cleanSan \
					oppSan "" message "Draw by insufficient material after $cleanSan!"]
			}
		}

		# Play opponent's optimal resistance reply!
		set oppSan [dict get $afterOracle bestSan]
		set oppUci [dict get $afterOracle bestUci]
		set fenAfterOpp $fenAfter
		if {$oppSan ne ""} {
			if {![catch { ::scidb::ai::moveFacts $oppSan $fenAfter } oFacts]
			 && [regexp {"fenAfter":"([^"]+)"} $oFacts -> nextF]} {
				set fenAfterOpp $nextF
				catch { ::scidb::game::move $oppSan; ::scidb::game::go 1 }
				dict set Priv(sparringState) currentFen $fenAfterOpp
				dict unset Priv(sparringState) lastOracleFen
				dict unset Priv(sparringState) lastOracle
			}
		}
		catch { ::application::pgn::refresh }

		# Check whether opponent's reply ended the game (checkmate, stalemate, or insufficient material)
		set oppOver 0
		catch { set oppOver [::scidb::game::query over?] }
		if {$oppOver} {
			set oppCheck 0
			if {[llength [info commands ::playengine::inCheck]]} {
				catch { set oppCheck [::playengine::inCheck $fenAfterOpp] }
			}
			set Priv(sparringActive) 0
			if {$oppCheck} {
				return [dict create ok 1 preserved 1 finished 1 outcome checkmate_opponent userSan $cleanSan \
					oppSan $oppSan currentFen $fenAfterOpp source [dict get $afterOracle source] \
					message "Opponent replied $oppSan# — checkmate! Sparring session ended ([dict get $st title], $movesPlayed move(s), [dict get $st slips] slip(s))."]
			}
			return [dict create ok 1 preserved 1 finished 1 outcome stalemate userSan $cleanSan \
				oppSan $oppSan currentFen $fenAfterOpp source [dict get $afterOracle source] \
				message "Opponent replied $oppSan — stalemate reached! Sparring session ended."]
		}
		if {[llength [info commands ::playengine::insufficientMaterial]]} {
			set insuff 0
			catch { set insuff [::playengine::insufficientMaterial $fenAfterOpp] }
			if {$insuff} {
				set Priv(sparringActive) 0
				return [dict create ok 1 preserved 1 finished 1 outcome insufficient_material userSan $cleanSan \
					oppSan $oppSan currentFen $fenAfterOpp source [dict get $afterOracle source] \
					message "Opponent replied $oppSan — draw by insufficient material! Sparring session ended."]
			}
		}

		set dtmNote ""
		if {[dict exists $afterOracle dtm] && [dict get $afterOracle dtm] ne ""} {
			set dtmNote " (mate in [dict get $afterOracle dtm])"
		}
		set msg "Good move ($cleanSan preserves the $goal$dtmNote)! Opponent defends with $oppSan. Your turn!"
		return [dict create ok 1 preserved 1 finished 0 slipped 0 userSan $cleanSan \
			oppSan $oppSan currentFen $fenAfterOpp source [dict get $afterOracle source] message $msg]
	} finally {
		set Priv(sparringBusy) 0
	}
}


# Hook called directly by ::move::addMove when ::application::assistant::coach::sparringActive? is true!
proc ::application::assistant::coach::onSparringMove {san} {
	variable Priv
	if {!$Priv(sparringActive)} { return "" }
	set res [EvaluateAndReplySparring $san]
	if {![dict get $res ok]} {
		catch { ::application::assistant::Append info [dict get $res error] }
		return $res
	}
	catch { ::application::assistant::Append assistant [dict get $res message] }
	if {[llength [info commands ::application::assistant::AppendChips]]} {
		set chips {}
		if {![dict get $res finished]} {
			lappend chips [list "Endgame Hint" [list ::application::assistant::coach::ClickSparringAction hint]]
			lappend chips [list "Show Optimal Move" [list ::application::assistant::coach::ClickSparringAction reveal]]
			lappend chips [list "Reset Position" [list ::application::assistant::coach::ClickSparringAction reset]]
			lappend chips [list "Stop Sparring" [list ::application::assistant::coach::ClickSparringAction stop]]
		} else {
			lappend chips [list "Spar Again" [list ::application::assistant::coach::ClickSparringAction reset]]
		}
		catch { ::application::assistant::AppendChips $chips }
	}
	return $res
}


proc ::application::assistant::coach::ClickSparringAction {act} {
	set reply [::application::assistant::DoEndgameSparring $act lucena "" "" ""]
	catch { ::application::assistant::Append assistant $reply }
	return $reply
}


proc ::application::assistant::DoEndgameSparring {action position fen player move} {
	namespace upvar ::application::assistant::coach Priv CPriv

	switch -- $action {
		start {
			return [::application::assistant::coach::StartEndgameSparring $position $fen $player]
		}
		move {
			set res [::application::assistant::coach::EvaluateAndReplySparring $move]
			if {![dict get $res ok]} { return "error: [dict get $res error]" }
			return [dict get $res message]
		}
		hint {
			if {!$CPriv(sparringActive) || ![dict size $CPriv(sparringState)]} {
				return "No endgame sparring session is active."
			}
			set curFen [dict get $CPriv(sparringState) currentFen]
			set oracle [::application::assistant::coach::OraclePosition $curFen]
			if {![dict get $oracle ok] || [dict get $oracle bestUci] eq ""} {
				return "Could not compute an endgame hint for this position."
			}
			set bestUci [dict get $oracle bestUci]
			set fromSq ""
			if {[regexp -nocase {^([a-h][1-8])} $bestUci -> fromSq]} {
				::application::assistant::coach::ClearSparringHint
				if {[info exists ::application::board::board] && [llength [info commands ::board::diagram::hilite]]} {
					catch {
						set sqIdx [::board::diagram::square $fromSq]
						::board::diagram::hilite $::application::board::board $sqIdx suggested
						set CPriv(sparringHintSq) $sqIdx
						set CPriv(sparringHintTimer) [after 3500 ::application::assistant::coach::ClearSparringHint]
					}
				}
			}
			set piece [::application::assistant::coach::PieceNameOnSquare $curFen $fromSq]
			return "Endgame Hint highlighted on the board: look at your $piece on [string toupper $fromSq]. Concept reminder: [dict get $CPriv(sparringState) concept] (Coach: nudge without revealing [dict get $oracle bestSan]!)"
		}
		reveal {
			if {!$CPriv(sparringActive) || ![dict size $CPriv(sparringState)]} {
				return "No endgame sparring session is active."
			}
			set curFen [dict get $CPriv(sparringState) currentFen]
			set oracle [::application::assistant::coach::OraclePosition $curFen]
			if {![dict get $oracle ok] || [dict get $oracle bestSan] eq ""} {
				return "No optimal move available."
			}
			if {[llength [info commands ::gamereview::ShowBestArrow]]} {
				catch { ::gamereview::ShowBestArrow [dict get $oracle bestUci] }
			}
			return "Optimal move (green arrow on board, via [dict get $oracle source]): [dict get $oracle bestSan] (preserves [dict get $oracle wdl])."
		}
		reset {
			if {![dict size $CPriv(sparringState)]} {
				return "No previous endgame sparring session to reset."
			}
			set st $CPriv(sparringState)
			set preset [expr {[dict exists $st preset] ? [dict get $st preset] : ""}]
			if {$preset ne "" && [dict exists [::application::assistant::coach::EndgamePresets] $preset]} {
				return [::application::assistant::coach::StartEndgameSparring $preset "" ""]
			}
			return [::application::assistant::coach::StartEndgameSparring current [dict get $st startFen] "" \
				[dict get $st title] [dict get $st concept] [dict get $st goal]]
		}
		status {
			if {!$CPriv(sparringActive)} { return "No endgame sparring session is currently active." }
			set st $CPriv(sparringState)
			return "Endgame Sparring active: [dict get $st title] (goal: [dict get $st goal], moves played: [dict get $st movesPlayed], slips: [dict get $st slips])."
		}
		stop {
			::application::assistant::coach::ClearSparringHint
			if {[llength [info commands ::gamereview::ClearBoardArrows]]} {
				catch { ::gamereview::ClearBoardArrows }
			}
			set was $CPriv(sparringActive)
			set CPriv(sparringActive) 0
			if {!$was} { return "No endgame sparring session was running." }
			set st $CPriv(sparringState)
			return "Ended endgame sparring ([dict get $st title]: [dict get $st movesPlayed] move(s) played, [dict get $st slips] slip(s))."
		}
	}
	return "error: unknown endgame_sparring action '$action'"
}

# vi:set ts=3 sw=3:
