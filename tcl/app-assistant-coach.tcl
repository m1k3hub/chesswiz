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
		evalCmd			""
		postCmd			""
	}
}

# Register the 3 new full-power coaching tools in Actions BEFORE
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
		catch { ::board::diagram::unhilite $::application::board::board $Priv(drillHintSq) suggested }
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
	 && [string tolower $userUci] ne [string tolower $playedUci]
	 && $fenAfter ne ""} {
		if {![catch { EvalFen $fenAfter 12 1 } ev]} {
			set userCpAfter [expr {-[dict get $ev cpl]}]
			if {[dict exists $ev multipv] && [llength [dict get $ev multipv]]} {
				set pv [dict get [lindex [dict get $ev multipv] 0] pv]
				set refLine [PvToNumberedSan $fenAfter $pv 4]
			}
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
		::application::assistant::Resolve $token "error: could not review game for drill: [dict get $payload error]"
		return
	}
	set results [dict get $payload results]
	set reply [BeginDrillWithResults $results $side $maxItems]
	::application::assistant::Resolve $token $reply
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
	set written 0
	dict for {ply txt} $notesByPly {
		if {$ply < 0 || $ply >= [llength $plies]} continue
		set key [lindex [lindex $plies $ply] 0]
		if {$key ne ""} {
			if {![catch { ::scidb::game::update addcomment $key after $txt }]} {
				incr written
			}
		}
	}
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
	if {$run_review && ($CPriv(evalCmd) ne "" || ([llength [info commands ::ai::engine::available?]] && [::ai::engine::available?]))} {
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
		if {$existingToken ne ""} { return "error: $err" }
		::application::assistant::Resolve $token "error: $err"
	}
	return $token
}


proc ::application::assistant::coach::OnCardPublished {token accNote noteCount written reply} {
	variable Priv
	if {[dict exists $reply ok] && [dict get $reply ok] && [dict exists $reply url] && [dict get $reply url] ne ""} {
		set url [dict get $reply url]
		set Priv(lastCardUrl) $url
		set msg "Published Coach-Annotated Game Card & copied to clipboard: $url$accNote — includes $noteCount coach note(s)[expr {$written ? " ($written saved into game notation)" : ""}]."
		::application::assistant::Resolve $token $msg
	} else {
		set err [expr {[dict exists $reply error] && [dict get $reply error] ne "" ? [dict get $reply error] : "unknown error"}]
		::application::assistant::Resolve $token "error: could not publish Coach Game Card: $err"
	}
}

# vi:set ts=3 sw=3:
