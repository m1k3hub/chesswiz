# ======================================================================
# ::application::assistant -- Sprint 3: Full-App End-to-End Automation
#
# Replaces dialog dead-ends and unexposed actions with clean, validated,
# undoable, pre-flight-checked assistant tools spanning:
#   - Play vs Engine & Engine-vs-Engine matches
#   - Game/Variation/Annotation/Header editing & direct Save
#   - Opening Books (open & probe)
#   - Repertoire Trainer (progress & live drill start)
#   - Database Creation, Direct Export (PGN/HTML/PDF), Strip & Dedupe
#   - Media playback control, 3D Board control, Workspace/UI config
#   - Lichess Study import
#   - Tournament Director (TD) Swiss & Round-Robin automation
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-automate
}

package require Tcl 8.5

namespace eval application {
namespace eval assistant {

variable ActiveBookHandle ""
variable ActiveBookPath ""
variable TdAutoSerial 0

# Register new Sprint 2 & Sprint 3 tools in Actions BEFORE app-assistant-jobs.tcl
# runs the single ::action::register generator loop.
dict set Actions run_workflow {
	0 0 "run the '%s' workflow"
	"Execute a multi-step Chesswiz workflow deterministically in code with live progress and a single up-front confirmation if any step writes or downloads. Workflows: prepare (opponent stats + weak lines + brief + prep report + game list), review (your record + study plan + game list), repertoire (check + report), train (tactical puzzles), study_opening (setup + tree + opening report + video lessons), play_match (start Play Against Engine), engine_match (run engine match), import_and_clean (import PGN/TWIC + check results + maintenance), publish_games (filter + export PGN/HTML/PDF), drill_repertoire (progress + start drill), td_round (status + pair Swiss round + standings), workspace_preset (analysis|study|database|media|3d|td|minimal)."
	{{"type":"object","properties":{"workflow":{"type":"string","enum":["prepare","review","repertoire","train","study_opening","play_match","engine_match","import_and_clean","publish_games","drill_repertoire","td_round","workspace_preset"]},"name":{"type":"string"},"colour":{"type":"string","enum":["white","black"]},"games":{"type":"integer"},"pattern":{"type":"string"},"opening":{"type":"string"},"after":{"type":"string"},"engine":{"type":"string"},"time_control":{"type":"string"},"elo":{"type":"integer"},"color":{"type":"string","enum":["white","black","random"]},"engine1":{"type":"string"},"engine2":{"type":"string"},"match_games":{"type":"integer"},"source":{"type":"string"},"path":{"type":"string"},"format":{"type":"string","enum":["pgn","html","pdf"]},"filename":{"type":"string"},"overwrite":{"type":"boolean"},"repertoire":{"type":"string"},"preset":{"type":"string","enum":["analysis","study","database","media","3d","td","minimal"]},"event":{"type":"string"}},"required":["workflow"]}}
	::application::assistant::DoRunWorkflow
}

dict set Actions play_engine {
	0 0 "start a game against %s as %s"
	"Start a live Play Against Engine game immediately on the board without stopping at the setup dialog. 'engine' defaults to the default analysis engine; 'color' is white, black or random; 'time_control' is 'M+I' (default '10+2', '0' for untimed); 'elo' sets target strength (600-3200, default 1600) unless 'full' is true."
	{{"type":"object","properties":{"engine":{"type":"string"},"color":{"type":"string","enum":["white","black","random"]},"time_control":{"type":"string"},"elo":{"type":"integer"},"full":{"type":"boolean"}}}}
	::application::assistant::DoPlayEngine
}

dict set Actions run_engine_match {
	0 0 "run an engine match (%s games)"
	"Create and start an automated engine-vs-engine match or double round-robin tournament. 'engine1' and 'engine2' default to the first configured engines; 'games' is rounds/games (default 4, max 20); 'time_control' defaults to '3+2'; 'opening' optionally starts from a named opening."
	{{"type":"object","properties":{"engine1":{"type":"string"},"engine2":{"type":"string"},"games":{"type":"integer"},"time_control":{"type":"string"},"opening":{"type":"string"}}}}
	::application::assistant::DoRunEngineMatch
}

dict set Actions play_moves {
	0 0 "play moves %s on the board"
	"Play one or more SAN moves on the current board game (e.g. 'Nf3 Nc6 Bb5'). With as_variation true, starts a new variation from the current position instead of continuing the mainline. Reversible via Undo."
	{{"type":"object","properties":{"moves":{"type":"string","description":"SAN moves separated by spaces"},"as_variation":{"type":"boolean"}},"required":["moves"]}}
	::application::assistant::DoPlayMoves
}

dict set Actions annotate_move {
	0 0 "annotate the current move"
	"Add or update a comment, NAG symbol (!, ?, !!, ??, !?, ?!, +-, =, etc.), or board arrow/square mark (e.g. 'g:f3e5' green arrow, 'r:d5' red square) on the current move of the board game. Reversible via Undo."
	{{"type":"object","properties":{"comment":{"type":"string"},"nag":{"type":"string"},"position":{"type":"string","enum":["post","pre"]},"arrow":{"type":"string","description":"from-to squares like 'f3e5'"},"square":{"type":"string","description":"square like 'd5'"},"color":{"type":"string","enum":["green","red","yellow","blue"]}}}}
	::application::assistant::DoAnnotateMove
}

dict set Actions manage_variation {
	0 0 "edit game variations (%s)"
	"Manage variations and annotations on the current board game: promote (promote current variation), delete (remove current variation), first (move variation first), truncate (strip moves after current position), strip_comments, strip_variations, strip_nags, strip_marks. Reversible via Undo."
	{{"type":"object","properties":{"action":{"type":"string","enum":["promote","delete","first","truncate","strip_comments","strip_variations","strip_nags","strip_marks"]}},"required":["action"]}}
	::application::assistant::DoManageVariation
}

dict set Actions edit_game_headers {
	0 0 "update game headers"
	"Update one or more PGN header tags (White, Black, Event, Site, Date, Round, Result, WhiteElo, BlackElo) on the current board game. Reversible via Undo."
	{{"type":"object","properties":{"white":{"type":"string"},"black":{"type":"string"},"event":{"type":"string"},"site":{"type":"string"},"date":{"type":"string"},"round":{"type":"string"},"result":{"type":"string","enum":["1-0","0-1","1/2-1/2","*"]},"white_elo":{"type":"integer"},"black_elo":{"type":"integer"}}}}
	::application::assistant::DoEditGameHeaders
}

dict set Actions save_game {
	0 0 "save the current game (%s)"
	"Save the current board game into the active writable database. mode 'new' appends a new game; mode 'replace' overwrites the game's original slot in its database."
	{{"type":"object","properties":{"mode":{"type":"string","enum":["new","replace"]}}}}
	::application::assistant::DoSaveGame
}

dict set Actions open_book {
	0 0 "open opening book %s"
	"Open a Polyglot (.bin), CTG (.ctg), or Arena (.abk) opening book file and make it active for book_moves lookups. Optionally opens the Book Editor dialog."
	{{"type":"object","properties":{"path":{"type":"string"},"open_editor":{"type":"boolean"}},"required":["path"]}}
	::application::assistant::DoOpenBook
}

dict set Actions book_moves {
	0 0 "probe opening book moves"
	"List the moves and weights in the open opening book (or a specified book path) for the current board position or a supplied FEN."
	{{"type":"object","properties":{"path":{"type":"string"},"fen":{"type":"string"}}}}
	::application::assistant::DoBookMoves
}

dict set Actions repertoire_progress {
	0 0 "report repertoire training progress"
	"Report spaced-repetition progress (total lines, due today, mastered, weak lines) for an open opening repertoire database."
	{{"type":"object","properties":{"repertoire":{"type":"string"},"color":{"type":"string","enum":["white","black"]}}}}
	::application::assistant::DoRepertoireProgress
}

dict set Actions start_repertoire_drill {
	0 0 "start repertoire drill"
	"Open the Repertoire Trainer and begin drilling an open repertoire database immediately."
	{{"type":"object","properties":{"repertoire":{"type":"string"},"color":{"type":"string","enum":["white","black"]}}}}
	::application::assistant::DoStartRepertoireDrill
}

dict set Actions create_database {
	1 0 "create new database %s"
	"Create a new writable Scidb (.sci) database at 'path' (or in the Chesswiz user directory if given a bare name) and switch to it. type defaults to 'Unspecific' (or Openings, OpeningsWhite, OpeningsBlack, Tournament, MyGames)."
	{{"type":"object","properties":{"path":{"type":"string"},"type":{"type":"string","enum":["Unspecific","Openings","OpeningsWhite","OpeningsBlack","Tournament","MyGames","Endgames","Tactics"]}},"required":["path"]}}
	::application::assistant::DoCreateDatabase
}

dict set Actions export_games_direct {
	0 0 "export %s to %s (%s)"
	"Export games directly to a file without opening the export dialog. scope: 'list' (current filtered game list) or 'database' (all games); format: pgn, html, or pdf. Existing files require overwrite true."
	{{"type":"object","properties":{"filename":{"type":"string"},"format":{"type":"string","enum":["pgn","html","pdf"]},"scope":{"type":"string","enum":["list","database"]},"overwrite":{"type":"boolean"}},"required":["filename"]}}
	::application::assistant::DoExportGamesDirect
}

dict set Actions strip_database {
	1 0 "strip %s from the active database"
	"Bulk-strip comments, variations, annotations/NAGs, or marks from the active writable database after user confirmation."
	{{"type":"object","properties":{"what":{"type":"string","enum":["comments","variations","annotations","marks"]}},"required":["what"]}}
	::application::assistant::DoStripDatabase
}

dict set Actions deduplicate_database {
	0 0 "scan the active database for duplicates"
	"Scan the active database for duplicate games and open the Maintenance Duplicates view so the user can review or delete duplicates safely."
	{{"type":"object","properties":{}}}
	::application::assistant::DoDeduplicateDatabase
}

dict set Actions media_control {
	0 0 "control media playback (%s)"
	"Control the embedded Media player: play, pause, stop, seek (to seconds), volume (0-100), play_entry (1-based index of attached game media), or status."
	{{"type":"object","properties":{"action":{"type":"string","enum":["play","pause","stop","seek","volume","play_entry","status"]},"seconds":{"type":"number"},"volume":{"type":"integer"},"index":{"type":"integer"}},"required":["action"]}}
	::application::assistant::DoMediaControl
}

dict set Actions board3d_control {
	0 0 "control 3D board (%s)"
	"Show, hide, or configure the 3D chess board: camera preset (white, black, top, left, right), board theme, and piece style (realistic3d, vector, photos, glyphs)."
	{{"type":"object","properties":{"action":{"type":"string","enum":["show","hide","configure"]},"camera":{"type":"string","enum":["white","black","top","left","right"]},"theme":{"type":"string"},"pieces":{"type":"string","enum":["realistic3d","vector","photos","glyphs"]}},"required":["action"]}}
	::application::assistant::DoBoard3dControl
}

dict set Actions configure_ui {
	0 0 "configure interface settings"
	"Change Chesswiz interface settings immediately (reversible via Undo): dark_mode (true/false), theme name, flip_board (true/false), font_delta (-3 to +3 steps)."
	{{"type":"object","properties":{"dark_mode":{"type":"boolean"},"theme":{"type":"string"},"flip_board":{"type":"boolean"},"font_delta":{"type":"integer"}}}}
	::application::assistant::DoConfigureUi
}

dict set Actions import_lichess_study {
	1 0 "import Lichess study %s"
	"Download and import a public Lichess study by URL or 8-character study ID into the active writable database."
	{{"type":"object","properties":{"study":{"type":"string","description":"Lichess study URL or 8-character ID"}},"required":["study"]}}
	::application::assistant::DoImportLichessStudy
}

dict set Actions td_status {
	0 0 "report Tournament Director event status"
	"Show the current Tournament Director event's revision, round, player count, pairing status, and undo/redo availability."
	{{"type":"object","properties":{"path":{"type":"string"},"event":{"type":"string"}}}}
	::application::assistant::DoTdStatus
}

dict set Actions td_create_event {
	0 0 "create tournament '%s'"
	"Create a Tournament Director Swiss or Round-Robin tournament for human or engine players automatically handling revision and idempotency."
	{{"type":"object","properties":{"name":{"type":"string"},"system":{"type":"string","enum":["swiss","round-robin","double-round-robin"]},"kind":{"type":"string","enum":["human","engine"]},"rounds":{"type":"integer"},"players":{"type":"array","items":{"type":"string"}},"time_control":{"type":"string"},"opening":{"type":"string"}},"required":["name"]}}
	::application::assistant::DoTdCreateEvent
}

dict set Actions td_register_player {
	0 0 "register players in the tournament"
	"Register one or more players (with optional rating) into the active Tournament Director event."
	{{"type":"object","properties":{"players":{"type":"array","items":{"type":"string"}},"rating":{"type":"integer"},"path":{"type":"string"},"event":{"type":"string"}},"required":["players"]}}
	::application::assistant::DoTdRegisterPlayer
}

dict set Actions td_pair_round {
	0 0 "pair tournament round"
	"Pair the next (or specified) round in the active Tournament Director event using Dutch Swiss or Berger pairings and verify compliance."
	{{"type":"object","properties":{"round":{"type":"integer"},"path":{"type":"string"},"event":{"type":"string"}}}}
	::application::assistant::DoTdPairRound
}

dict set Actions td_enter_result {
	0 0 "enter tournament result %s"
	"Record a game result (1-0, 0-1, 1/2-1/2, 0-0) for a board/round in the active Tournament Director event."
	{{"type":"object","properties":{"round":{"type":"integer"},"board":{"type":"integer"},"result":{"type":"string","enum":["1-0","0-1","1/2-1/2","0-0"]},"path":{"type":"string"},"event":{"type":"string"}},"required":["round","board","result"]}}
	::application::assistant::DoTdEnterResult
}

dict set Actions td_standings {
	0 0 "show tournament standings"
	"Compute exact FIDE C.07 tournament standings and tiebreak breakdowns for the active Tournament Director event."
	{{"type":"object","properties":{"path":{"type":"string"},"event":{"type":"string"}}}}
	::application::assistant::DoTdStandings
}

dict set Actions td_export_trf {
	0 0 "export tournament to %s (%s)"
	"Export the active Tournament Director event to PGN, HTML crosstable, or FIDE TRF16/TRF26 rating report."
	{{"type":"object","properties":{"filename":{"type":"string"},"format":{"type":"string","enum":["pgn","html","trf16","trf26"]},"overwrite":{"type":"boolean"},"path":{"type":"string"},"event":{"type":"string"}},"required":["filename"]}}
	::application::assistant::DoTdExportTrf
}

} ;# namespace assistant
} ;# namespace application


# ----------------------------------------------------------------------
# Play vs Engine & Engine Match
# ----------------------------------------------------------------------
proc ::application::assistant::DoPlayEngine {engine color time_control elo full} {
	if {$engine eq ""} { set engine [DefaultEngine] } else { set engine [EngineNamed $engine] }
	if {$color eq ""} { set color white }
	set minutes 10; set increment 2
	if {$time_control ne ""} {
		if {[regexp {^(\d+)\+(\d+)$} $time_control -> m inc]} {
			set minutes $m; set increment $inc
		} elseif {[string is integer -strict $time_control] && $time_control >= 0} {
			set minutes $time_control; set increment 0
		} else {
			return "error: time_control must be like '10+2', '5+0', or '0' (untimed)"
		}
	}
	if {$elo eq ""} { set elo 1600 }
	if {$full eq ""} { set full 0 }
	::application::switchTab board
	set spec [list -engine $engine -color $color -minutes $minutes -increment $increment -elo $elo -full $full]
	if {[catch { ::playengine::StartGame $spec } err]} {
		return "error: could not start Play Against Engine: $err"
	}
	set strength [expr {$full ? "full strength" : "Elo $elo"}]
	set tcLabel [expr {$minutes == 0 ? "untimed" : "${minutes}+${increment}"}]
	return "Started game against $engine ($strength, $tcLabel): you play $color."
}


proc ::application::assistant::DoRunEngineMatch {engine1 engine2 games time_control opening} {
	if {$games eq ""} { set games 4 }
	if {$time_control eq ""} { set time_control 3+2 }
	set engines {}
	if {$engine1 ne ""} { lappend engines [EngineNamed $engine1] }
	if {$engine2 ne ""} { lappend engines [EngineNamed $engine2] }
	set id "match-[pid]-[clock milliseconds]-[incr ::application::assistant::TdAutoSerial]"
	set args [dict create \
		name "Engine Match" \
		kind engine \
		system [expr {$games > 2 ? "double-round-robin" : "round-robin"}] \
		engine_count [expr {[llength $engines] >= 2 ? [llength $engines] : 2}] \
		engines $engines \
		time_control $time_control \
		opening $opening \
		expected_revision 0 \
		idempotency $id \
		commit 0]
	if {[llength [info commands ::td::store::DefaultPath]]} {
		dict set args path [::td::store::DefaultPath "Engine Match" $id]
	}
	if {[catch { ::action::run td.create $args } prev]} {
		return "error: engine match preview failed: $prev"
	}
	dict set args commit 1
	if {[catch { set res [::action::run td.create $args] } err]} {
		return "error: could not start engine match: $err"
	}
	catch { ::action::run td.workspace [dict create operation open tab standings] }
	return "Engine match started ($time_control[expr {$opening ne "" ? ", $opening" : ""}]). Details: $res"
}


# ----------------------------------------------------------------------
# Game, Variation, Annotation & Header Editing
# ----------------------------------------------------------------------
proc ::application::assistant::DoPlayMoves {moves as_variation} {
	set tokens [regexp -all -inline {\S+} [string trim $moves]]
	# Strip move numbers ("1.", "12...", "3.e4" -> "e4")
	set clean {}
	foreach t $tokens {
		if {[regexp {^\d+\.+$} $t]} continue
		regsub {^\d+\.+} $t {} t
		set t [string trim $t ".,;"]
		if {$t ne ""} { lappend clean $t }
	}
	if {![llength $clean]} { return "error: no moves found in '$moves'" }

	set played {}
	set first 1
	foreach san $clean {
		if {$first && $as_variation} {
			if {[catch { ::scidb::game::variation new $san } err]} {
				return "error: illegal variation move '$san': $err"
			}
			set first 0
		} else {
			if {[catch { ::scidb::game::move $san } err]} {
				return "error: illegal move '$san' (after [join $played { }]): $err"
			}
			catch { ::scidb::game::go 1 }
			set first 0
		}
		lappend played $san
	}
	catch { ::application::pgn::refresh }
	set fen ""
	catch { set fen [::scidb::pos::fen] }
	return "Played [join $played { }][expr {$as_variation ? { (as variation)} : {}}].\nFEN: $fen"
}


proc ::application::assistant::DoAnnotateMove {comment nag position arrow square color} {
	set key ""
	if {[catch { set key [::scidb::game::query current] }] || $key eq ""} {
		return "error: no active game position to annotate"
	}
	if {$position eq ""} { set position post }
	if {$color eq ""} { set color green }
	set done {}
	if {$comment ne ""} {
		set cpos [expr {$position eq "pre" ? "b" : "a"}]
		if {[catch { ::scidb::game::update comment $key $cpos $comment } err]} {
			return "error: could not set comment: $err"
		}
		lappend done "comment set"
	}
	if {$nag ne ""} {
		array set nagMap {
			! {$1} ? {$2} !! {$3} ?? {$4} !? {$5} ?! {$6}
			= {$10} += {$14} =+ {$15} +- {$18} -+ {$19}
		}
		set code $nag
		if {[info exists nagMap($nag)]} {
			set code $nagMap($nag)
		} elseif {[string is integer -strict $nag]} {
			set code "\$$nag"
		}
		if {[catch { ::scidb::game::update annotation $key $code } err]} {
			return "error: could not set NAG '$nag': $err"
		}
		lappend done "NAG '$nag' set"
	}
	if {$arrow ne ""} {
		if {![regexp -nocase {^([a-h])([1-8])[- ]?([a-h])([1-8])$} $arrow -> f1 r1 f2 r2]} {
			return "error: arrow must be two squares like 'f3e5'"
		}
		set i1 [expr {($r1 - 1) * 8 + ([scan [string tolower $f1] %c] - 97)}]
		set i2 [expr {($r2 - 1) * 8 + ([scan [string tolower $f2] %c] - 97)}]
		if {[catch { ::scidb::game::update marks $key arrow $color $i1 $i2 } err]} {
			return "error: could not add arrow: $err"
		}
		lappend done "$color arrow [string tolower ${f1}${r1}]->[string tolower ${f2}${r2}]"
	}
	if {$square ne ""} {
		if {![regexp -nocase {^([a-h])([1-8])$} $square -> f1 r1]} {
			return "error: square must be a1..h8"
		}
		set i1 [expr {($r1 - 1) * 8 + ([scan [string tolower $f1] %c] - 97)}]
		if {[catch { ::scidb::game::update marks $key full $color $i1 $i1 } err]} {
			return "error: could not mark square: $err"
		}
		lappend done "$color square [string tolower ${f1}${r1}]"
	}
	if {![llength $done]} {
		return "error: specify at least one of comment, nag, arrow, or square"
	}
	catch { ::application::pgn::refresh }
	return "Annotated current move: [join $done {, }]."
}


proc ::application::assistant::DoManageVariation {action} {
	switch -- $action {
		promote {
			set v [::scidb::game::variation current]
			if {$v <= 0} { return "error: already on the mainline (not inside a variation)" }
			set v [::scidb::game::variation leave]
			::scidb::game::variation promote $v
			set msg "Promoted variation #$v."
		}
		delete {
			set v [::scidb::game::variation current]
			if {$v <= 0} { return "error: already on the mainline; move into a variation to delete it" }
			set v [::scidb::game::variation leave]
			::scidb::game::variation remove $v
			set msg "Deleted variation #$v."
		}
		first {
			set v [::scidb::game::variation current]
			if {$v <= 0} { return "error: already on the mainline" }
			set v [::scidb::game::variation leave]
			::scidb::game::variation first $v
			set msg "Moved variation #$v to first."
		}
		truncate {
			::scidb::game::strip truncate
			set msg "Truncated remaining moves after current position."
		}
		strip_comments {
			::scidb::game::strip comments
			set msg "Stripped all comments from the current game."
		}
		strip_variations {
			::scidb::game::strip variations
			set msg "Stripped all variations from the current game."
		}
		strip_nags {
			::scidb::game::strip annotations
			set msg "Stripped all NAG annotations from the current game."
		}
		strip_marks {
			::scidb::game::strip marks
			set msg "Stripped all board marks/arrows from the current game."
		}
		default {
			return "error: unknown variation action '$action'"
		}
	}
	catch { ::application::pgn::refresh }
	return $msg
}


proc ::application::assistant::DoEditGameHeaders {white black event site date round result white_elo black_elo} {
	set pos [::scidb::game::current]
	if {$pos < 0} { return "error: no game is open on the board" }
	set tags {}
	catch { set tags [::scidb::game::tags $pos] }
	set tagDict [dict create]
	foreach pair $tags {
		dict set tagDict [lindex $pair 0] [lindex $pair 1]
	}
	set changed {}
	foreach {k tagName} {
		white White black Black event Event site Site date Date
		round Round result Result white_elo WhiteElo black_elo BlackElo
	} {
		set val [set $k]
		if {$val ne ""} {
			dict set tagDict $tagName $val
			lappend changed "$tagName=$val"
		}
	}
	if {![llength $changed]} { return "error: provide at least one header field to update" }
	set pgn ""
	set which [expr {[::scidb::game::query modified?] ? "modified" : "original"}]
	if {[catch { set pgn [::scidb::game::toPGN $which] } err] || [string trim $pgn] eq ""} {
		return "error: could not read current game PGN: $err"
	}
	# Replace or prepend headers cleanly and re-import into the current slot
	set savedKey ""
	catch { set savedKey [::scidb::game::position key] }
	regsub -all -line {^\[[^\]]+\]\s*\n?} $pgn "" body
	set hdrLines {}
	dict for {tk tv} $tagDict {
		set esc [string map [list \\ \\\\ \" \\\"] $tv]
		lappend hdrLines "\[$tk \"$esc\"\]"
	}
	set fullPgn "[join $hdrLines \n]\n\n[string trim $body]\n"
	if {[catch { ::scidb::game::import $pos $fullPgn {} {} -encoding utf-8 -variation 0 } err]} {
		return "error: could not update headers: $err"
	}
	catch { ::scidb::game::refresh $pos -immediate }
	if {$savedKey ne ""} {
		catch { ::scidb::game::go key $savedKey }
	}
	catch { ::application::pgn::refresh }
	return "Updated game headers: [join $changed {, }]."
}


proc ::application::assistant::SaveLogSink {args} { return }

proc ::application::assistant::DoSaveGame {mode} {
	if {$mode eq ""} { set mode new }
	set pf [::application::assistant::preflight::ensureDatabase 1]
	if {![dict get $pf ok]} { return "error: [dict get $pf error]" }
	set base [dict get $pf base]
	set variant [dict get $pf variant]
	set pos [::scidb::game::current]
	if {$pos < 0} { return "error: no game is open on the board" }
	set tags {}
	catch { set tags [::scidb::game::tags $pos] }
	set td [dict create Event ? Site ? Date ????.\?\?.\?\? Round ? White ? Black ? Result *]
	foreach pair $tags {
		if {[llength $pair] == 2} {
			lassign $pair k v
			dict set td $k $v
		}
	}
	set replace [expr {$mode eq "replace" ? 1 : 0}]
	if {[catch {
		set ok [::scidb::game::save $base $variant $td {} {} ::application::assistant::SaveLogSink {} -replace $replace]
	} err]} {
		return "error: could not save game: $err"
	}
	if {!$ok} { return "error: save rejected by database '$base'" }
	if {[catch { ::scidb::db::get unsaved? $base } unsaved] == 0 && $unsaved} {
		catch { ::scidb::db::save $base ::application::assistant::SaveLogSink {} }
	}
	catch { ::application::database::refreshBase $base }
	return "Saved game ([expr {$replace ? {replaced existing} : {added new}}]) in [::util::databaseName $base no]."
}


# ----------------------------------------------------------------------
# Opening Books
# ----------------------------------------------------------------------
proc ::application::assistant::DoOpenBook {path open_editor} {
	variable ActiveBookHandle
	variable ActiveBookPath
	set resolved [::application::assistant::preflight::resolvePath $path]
	if {![file isfile $resolved]} { return "error: opening book not found: $resolved" }
	if {$ActiveBookHandle ne ""} { catch { ::scidb::book::close $ActiveBookHandle } }
	if {[catch { set h [::scidb::book::open $resolved] } err]} {
		return "error: could not open book '$resolved': $err"
	}
	set ActiveBookHandle $h
	set ActiveBookPath $resolved
	set n 0
	catch { set n [::scidb::book::count $h] }
	if {$open_editor && [llength [info commands ::book::openEditor]]} {
		catch { ::book::openEditor .application }
	}
	return "Opened opening book '[file tail $resolved]' ($n entries)."
}


proc ::application::assistant::DoBookMoves {path fen} {
	variable ActiveBookHandle
	variable ActiveBookPath
	set h $ActiveBookHandle
	set owned 0
	if {$path ne ""} {
		set resolved [::application::assistant::preflight::resolvePath $path]
		if {![file isfile $resolved]} { return "error: opening book not found: $resolved" }
		if {[catch { set h [::scidb::book::open $resolved] } err]} {
			return "error: could not open book: $err"
		}
		set owned 1
	} elseif {$h eq ""} {
		return "error: no opening book is open; call open_book with a .bin/.ctg/.abk path first"
	}
	if {$fen eq ""} {
		if {[catch { set fen [::scidb::pos::fen] } err]} {
			if {$owned} { catch { ::scidb::book::close $h } }
			return "error: no board position available: $err"
		}
	}
	if {[catch { set moves [::scidb::book::probe $h $fen] } err]} {
		if {$owned} { catch { ::scidb::book::close $h } }
		return "error: book probe failed: $err"
	}
	if {$owned} { catch { ::scidb::book::close $h } }
	if {![llength $moves]} { return "No opening book moves found for this position." }
	set totalW 0
	foreach m $moves {
		if {[dict exists $m weight]} { incr totalW [dict get $m weight] }
	}
	set lines {}
	foreach m $moves {
		set san [expr {[dict exists $m san] ? [dict get $m san] : [lindex $m 0]}]
		set w [expr {[dict exists $m weight] ? [dict get $m weight] : [lindex $m 1]}]
		set pct [expr {$totalW > 0 ? [format %.1f [expr {100.0 * $w / $totalW}]] : "0.0"}]
		lappend lines "  $san (weight $w, ${pct}%)"
	}
	set label [expr {$path ne "" ? [file tail $path] : [file tail $ActiveBookPath]}]
	return "Book moves in $label ([llength $moves]):\n[join $lines \n]"
}


# ----------------------------------------------------------------------
# Repertoire Trainer
# ----------------------------------------------------------------------
proc ::application::assistant::OpenBaseList {} {
	set switcher ""
	catch { set switcher [::application::database::switcherWidget] }
	if {$switcher eq "" || ![winfo exists $switcher]} { return {} }
	set bases {}
	catch { set bases [$switcher bases] }
	return $bases
}


proc ::application::assistant::DoRepertoireProgress {repertoire color} {
	if {![llength [info commands ::reptrainer::loadDeck]]} {
		return "error: Repertoire Trainer is unavailable"
	}
	set base ""
	if {$repertoire ne ""} {
		foreach b [OpenBaseList] {
			if {[string match -nocase "*$repertoire*" [file tail $b]]} { set base $b; break }
		}
	}
	if {$base eq ""} { lassign [ActiveBase] base _ }
	if {$base eq ""} { return "error: no repertoire database is open" }
	set deckPath [::reptrainer::deckFile $base]
	set deck {}
	catch { set deck [::reptrainer::loadDeck $deckPath] }
	set cards [expr {[dict exists $deck cards] ? [dict get $deck cards] : {}}]
	set sideLetter ""
	if {$color eq "white"} { set sideLetter "w" }
	if {$color eq "black"} { set sideLetter "b" }
	set total 0
	set now [clock seconds]
	set due 0; set weak 0; set mastered 0
	dict for {_ card} $cards {
		if {$sideLetter ne "" && [dict exists $card fen]} {
			if {[lindex [dict get $card fen] 1] ne $sideLetter} continue
		}
		incr total
		set nextDue [expr {[dict exists $card due] ? [dict get $card due] : 0}]
		set ease [expr {[dict exists $card ease] ? [dict get $card ease] : 250}]
		set reps [expr {[dict exists $card reps] ? [dict get $card reps] : 0}]
		if {$nextDue <= $now} { incr due }
		if {$ease < 200} { incr weak }
		if {$reps >= 3 && $ease >= 220} { incr mastered }
	}
	return "Repertoire '[::util::databaseName $base no]'[expr {$color ne "" ? " ($color)" : ""}]: $total card(s), $due due now, $mastered mastered, $weak weak."
}


proc ::application::assistant::DoStartRepertoireDrill {repertoire color} {
	if {![llength [info commands ::reptrainer::open]]} {
		return "error: Repertoire Trainer is unavailable"
	}
	if {$repertoire ne ""} {
		foreach b [OpenBaseList] {
			if {[string match -nocase "*$repertoire*" [file tail $b]]} {
				catch { ::application::database::switchToBase $b }
				break
			}
		}
	}
	::reptrainer::open .application
	if {$color in {white black}} {
		set ::reptrainer::Vars(sideChoice) $color
	}
	if {[llength [info commands ::reptrainer::StartFromDialog]]} {
		catch { ::reptrainer::StartFromDialog }
	}
	return "Repertoire Trainer opened[expr {$color ne "" ? " for $color" : ""}]."
}


# ----------------------------------------------------------------------
# Database Creation, Direct Export & Maintenance
# ----------------------------------------------------------------------
proc ::application::assistant::DoCreateDatabase {path type} {
	if {$type eq ""} { set type Unspecific }
	set p [string trim $path "\"' "]
	if {![string match *.sci [string tolower $p]]} { append p ".sci" }
	if {[file pathtype $p] eq "relative"} {
		set baseDir [expr {[info exists ::scidb::dir::user] ? $::scidb::dir::user : [pwd]}]
		set p [file join $baseDir $p]
	}
	set p [file normalize $p]
	if {[file exists $p]} { return "error: database already exists: $p" }
	file mkdir [file dirname $p]
	if {[catch { set ok [::application::database::newBase .application Normal $p] } err]} {
		return "error: could not create database '$p': $err"
	}
	if {!$ok} {
		return "error: could not create database '$p'"
	}
	if {$type ne "Unspecific"} {
		catch { ::scidb::db::set type $p [::application::database::lookupType $type] }
	}
	catch { ::scidb::db::save $p ::menu::OperationCallback {} }
	return "Created and selected new database '$p' (type: $type)."
}


proc ::application::assistant::DoExportGamesDirect {filename format scope overwrite} {
	if {$format eq ""} { set format pgn }
	if {$scope eq ""} { set scope list }
	if {$overwrite eq ""} { set overwrite 0 }
	set pf [::application::assistant::preflight::ensureDatabase 0]
	if {![dict get $pf ok]} { return "error: [dict get $pf error]" }
	set out [file normalize $filename]
	if {[file exists $out] && !$overwrite} {
		return "error: file already exists: $out (set overwrite true to replace)"
	}
	file mkdir [file dirname $out]
	if {[catch { set msg [::commandline::Export [dict create filename $out format $format scope $scope] $overwrite] } err]} {
		return "error: export failed: $err"
	}
	return "$msg ($scope, format: $format)."
}


proc ::application::assistant::DoStripDatabase {what} {
	set pf [::application::assistant::preflight::ensureDatabase 1]
	if {![dict get $pf ok]} { return "error: [dict get $pf error]" }
	set base [dict get $pf base]
	set variant [dict get $pf variant]
	set count 0
	catch { set count [::scidb::db::count games $base $variant] }
	if {$count == 0} {
		return "Stripped $what from [::util::databaseName $base no] (0 games)."
	}
	set savedPos [::scidb::game::current]
	set tmpPos [expr {$::game::MaxPosition + 1}]
	set stripped 0
	try {
		for {set idx 0} {$idx < $count} {incr idx} {
			catch { ::scidb::game::release $tmpPos }
			::scidb::game::load $tmpPos $base $variant $idx ""
			::scidb::game::switch $tmpPos
			::scidb::game::strip $what
			if {[::scidb::game::query modified?]} {
				set tags {}
				catch { set tags [::scidb::game::tags $tmpPos] }
				set td [dict create Event ? Site ? Date ????.\?\?.\?\? Round ? White ? Black ? Result *]
				foreach pair $tags {
					if {[llength $pair] == 2} {
						lassign $pair k v
						dict set td $k $v
					}
				}
				::scidb::game::save $base $variant $td {} {} ::application::assistant::SaveLogSink {} -replace 1
				incr stripped
			}
		}
		if {[catch { ::scidb::db::get unsaved? $base } unsaved] == 0 && $unsaved} {
			catch { ::scidb::db::save $base ::application::assistant::SaveLogSink {} }
		}
	} on error {err} {
		return "error: strip '$what' failed: $err"
	} finally {
		catch { ::scidb::game::release $tmpPos }
		if {$savedPos >= 0} {
			catch { ::scidb::game::switch $savedPos }
		}
	}
	catch { ::application::database::refreshBase $base }
	return "Stripped $what from [::util::databaseName $base no] ($stripped/$count games updated)."
}


proc ::application::assistant::DoDeduplicateDatabase {} {
	set pf [::application::assistant::preflight::ensureDatabase 0]
	if {![dict get $pf ok]} { return "error: [dict get $pf error]" }
	return [DoMaintenanceReport duplicates]
}


# ----------------------------------------------------------------------
# Media, 3D Board & UI Configuration
# ----------------------------------------------------------------------
proc ::application::assistant::DoMediaControl {action seconds volume index} {
	switch -- $action {
		status {
			if {[llength [info commands ::media::mpv::state]]} {
				set st [::media::mpv::state]
				set t [::media::mpv::time]
				set d [::media::mpv::duration]
				set v [::media::mpv::volume]
				return "Media state: $st (time=${t}s / duration=${d}s, volume=${v}%)"
			}
			return "Media backend unavailable."
		}
		play  { catch { ::media::mpv::play };  return "Media playback resumed." }
		pause { catch { ::media::mpv::pause }; return "Media playback paused." }
		stop  {
			if {[dict exists $::action::Registry media.stop]} {
				catch { ::action::run media.stop }
			} else {
				catch { ::media::mpv::stop }
			}
			return "Media playback stopped."
		}
		seek {
			if {$seconds eq "" || ![string is double -strict $seconds] || $seconds < 0} {
				return "error: seek requires non-negative seconds"
			}
			catch { ::media::mpv::seek [expr {int($seconds * 1000)}] }
			return "Seeked media to ${seconds}s."
		}
		volume {
			if {$volume eq "" || ![string is integer -strict $volume] || $volume < 0 || $volume > 100} {
				return "error: volume must be 0-100"
			}
			catch { ::media::mpv::setVolume $volume }
			return "Set media volume to ${volume}%."
		}
		play_entry {
			if {$index eq "" || ![string is integer -strict $index] || $index < 1} {
				return "error: play_entry requires a 1-based index"
			}
			if {[dict exists $::action::Registry media.play_entry]} {
				return [::action::run media.play_entry [dict create index $index]]
			}
			return "error: media.play_entry action unavailable"
		}
		default { return "error: unknown media action '$action'" }
	}
}


proc ::application::assistant::DoBoard3dControl {action camera theme pieces} {
	if {![llength [info commands ::board3d::openViewer]]} {
		return "error: 3D board module is unavailable"
	}
	set notes {}
	switch -- $action {
		show {
			::board3d::openViewer .application
			lappend notes "3D board opened"
		}
		hide {
			catch { ::board3d::closeViewer }
			return "3D board closed."
		}
		configure {
			if {![::board3d::isOpen]} { ::board3d::openViewer .application }
		}
		default { return "error: action must be show, hide, or configure" }
	}
	if {$camera ne "" && [llength [info commands ::board3d::viewerPreset]]} {
		catch { ::board3d::viewerPreset $camera }
		lappend notes "camera=$camera"
	}
	if {$theme ne "" && [dict exists $::action::Registry board3d.theme]} {
		catch { ::action::run board3d.theme [dict create name $theme] }
		lappend notes "theme=$theme"
	}
	if {$pieces ne "" && [dict exists $::action::Registry board3d.pieces]} {
		catch { ::action::run board3d.pieces [dict create style $pieces] }
		lappend notes "pieces=$pieces"
	}
	return "3D board: [join $notes {, }]."
}


proc ::application::assistant::DoConfigureUi {dark_mode theme flip_board font_delta} {
	set applied {}
	if {$theme ne "" && [llength [info commands ::theme::setTheme]]} {
		if {[catch { ::theme::setTheme $theme } err]} { return "error: invalid theme '$theme': $err" }
		lappend applied "theme=$theme"
	} elseif {$dark_mode ne "" && [llength [info commands ::theme::setTheme]]} {
		set lightTarget [expr {"modern" in [ttk::style theme names] ? "modern" : "clam"}]
		set target [expr {[string is true -strict $dark_mode] ? "dark" : $lightTarget}]
		catch { ::theme::setTheme $target }
		catch { set ::menu::Theme $target }
		lappend applied [expr {[string is true -strict $dark_mode] ? "dark mode" : "light mode"}]
	}
	if {$flip_board ne ""} {
		set want [expr {[string is true -strict $flip_board] ? 1 : 0}]
		set cur 0
		catch { set cur [::application::board::rotated?] }
		if {$cur != $want} {
			catch { ::action::run board-flip }
		}
		lappend applied [expr {$want ? "board flipped (Black bottom)" : "board unflipped (White bottom)"}]
	}
	if {$font_delta ne "" && [string is integer -strict $font_delta] && $font_delta != 0} {
		set steps [expr {min(3, abs($font_delta))}]
		set aid [expr {$font_delta > 0 ? "menu.view.font_inc" : "menu.view.font_dec"}]
		for {set i 0} {$i < $steps} {incr i} {
			catch { ::action::run $aid }
		}
		lappend applied "font [expr {$font_delta > 0 ? "+$steps" : "-$steps"}]"
	}
	if {![llength $applied]} { return "error: specify dark_mode, theme, flip_board, or font_delta" }
	return "Updated interface: [join $applied {, }]."
}


# ----------------------------------------------------------------------
# Lichess Study Import
# ----------------------------------------------------------------------
proc ::application::assistant::DoImportLichessStudy {study} {
	set raw [string trim $study]
	set id ""
	if {[regexp {lichess\.org/study/([A-Za-z0-9]{8})} $raw -> m]} {
		set id $m
	} elseif {[regexp {^[A-Za-z0-9]{8}$} $raw]} {
		set id $raw
	} else {
		return "error: expected a Lichess study URL or 8-character study ID (got '$raw')"
	}
	set pf [::application::assistant::preflight::ensureDatabase 1]
	if {![dict get $pf ok]} { return "error: [dict get $pf error]" }
	set url "https://lichess.org/api/study/${id}.pgn"
	return [DoDownloadGames url 1 "" $url]
}


# ----------------------------------------------------------------------
# Tournament Director (TD) Conversational Wrappers
# Automatically resolve active event path, current revision, and unique
# idempotency keys so users and models never have to manage them by hand.
# ----------------------------------------------------------------------
proc ::application::assistant::TdIdem {tag} {
	variable TdAutoSerial
	return "asst-$tag-[pid]-[clock milliseconds]-[incr TdAutoSerial]"
}

proc ::application::assistant::TdCurrentRev {path event} {
	set st [::td::actions::Status [dict create path $path event $event]]
	if {[dict exists $st revision]} { return [dict get $st revision] }
	return 0
}

proc ::application::assistant::DoTdStatus {path event} {
	if {![llength [info commands ::td::actions::Status]]} { return "error: Tournament Director unavailable" }
	if {[catch { set st [::td::actions::Status [dict create path $path event $event]] } err]} {
		return "error: $err"
	}
	return "Tournament status: $st"
}

proc ::application::assistant::TdRunAction {actionId tdArgs} {
	if {[catch { set res [::action::run $actionId $tdArgs] } err]} {
		return [list 0 "error: $err"]
	}
	if {[string match "error:*" $res] || [string match "declined*" $res]} {
		return [list 0 $res]
	}
	return [list 1 $res]
}

proc ::application::assistant::DoTdCreateEvent {name system kind rounds players time_control opening} {
	if {![llength [info commands ::td::actions::Create]]} { return "error: Tournament Director unavailable" }
	if {$system eq ""} { set system swiss }
	if {$kind eq ""} { set kind human }
	if {$rounds eq ""} { set rounds 5 }
	if {$time_control eq ""} { set time_control 15+10 }
	set id [TdIdem create]
	set path [::td::store::DefaultPath $name $id]
	set tdArgs [dict create \
		name $name path $path event "" system $system kind $kind \
		rounds $rounds players $players time_control $time_control opening $opening \
		start [expr {$kind eq "engine" ? 1 : 0}] \
		expected_revision 0 idempotency $id commit 0]
	lassign [TdRunAction td.create $tdArgs] ok prev
	if {!$ok} { return $prev }
	dict set tdArgs commit 1
	lassign [TdRunAction td.create $tdArgs] ok res
	if {!$ok} { return $res }
	return "Created $system tournament '$name' ($kind, $rounds rounds) at $path.\n$res"
}

proc ::application::assistant::DoTdRegisterPlayer {players rating path event} {
	if {![llength [info commands ::td::actions::Run]]} { return "error: Tournament Director unavailable" }
	if {[catch { set rev [TdCurrentRev $path $event] } err]} { return "error: $err" }
	if {$rating eq ""} { set rating 0 }
	set id [TdIdem reg]
	set tdArgs [dict create path $path event $event players $players rating $rating \
		expected_revision $rev idempotency $id commit 0]
	lassign [TdRunAction td.register $tdArgs] ok prev
	if {!$ok} { return $prev }
	dict set tdArgs commit 1
	lassign [TdRunAction td.register $tdArgs] ok res
	if {!$ok} { return $res }
	return "Registered [llength $players] player(s): [join $players {, }].\n$res"
}

proc ::application::assistant::DoTdPairRound {round path event} {
	if {![llength [info commands ::td::actions::Run]]} { return "error: Tournament Director unavailable" }
	if {[catch { set rev [TdCurrentRev $path $event] } err]} { return "error: $err" }
	if {$round eq ""} { set round 0 }
	set id [TdIdem pair]
	set tdArgs [dict create path $path event $event round $round expected_revision $rev idempotency $id commit 0]
	lassign [TdRunAction td.pair_round $tdArgs] ok prev
	if {!$ok} { return $prev }
	dict set tdArgs commit 1
	lassign [TdRunAction td.pair_round $tdArgs] ok res
	if {!$ok} { return $res }
	return "Paired round [expr {$round > 0 ? $round : {next}}].\n$res"
}

proc ::application::assistant::DoTdEnterResult {round board result path event} {
	if {![llength [info commands ::td::actions::Run]]} { return "error: Tournament Director unavailable" }
	if {[catch { set rev [TdCurrentRev $path $event] } err]} { return "error: $err" }
	# Tournament Director pairings use 0-based board indices internally while
	# users and the assistant schema speak in 1-based board numbers.
	set tdBoard [expr {$board - 1}]
	set id [TdIdem res]
	set tdArgs [dict create path $path event $event round $round board $tdBoard result $result \
		expected_revision $rev idempotency $id commit 0]
	lassign [TdRunAction td.enter_result $tdArgs] ok prev
	if {!$ok} { return $prev }
	dict set tdArgs commit 1
	lassign [TdRunAction td.enter_result $tdArgs] ok res
	if {!$ok} { return $res }
	return "Recorded Round $round Board $board result: $result.\n$res"
}

proc ::application::assistant::DoTdStandings {path event} {
	if {![llength [info commands ::td::actions::Standings]]} { return "error: Tournament Director unavailable" }
	if {[catch { set st [::td::actions::Standings [dict create path $path event $event]] } err]} {
		return "error: $err"
	}
	if {[dict exists $st text]} { return [dict get $st text] }
	return $st
}

proc ::application::assistant::DoTdExportTrf {filename format overwrite path event} {
	if {![llength [info commands ::td::actions::Export]]} { return "error: Tournament Director unavailable" }
	if {$format eq ""} { set format trf16 }
	if {$overwrite eq ""} { set overwrite 0 }
	set out [file normalize $filename]
	set tdArgs [dict create path $path event $event filename $out format $format overwrite $overwrite]
	lassign [TdRunAction td.export $tdArgs] ok res
	if {!$ok} { return $res }
	return "Exported tournament ($format) to $out.\n$res"
}


# ----------------------------------------------------------------------
# Argument validators / normalizers (auto-discovered by CheckArgs)
# ----------------------------------------------------------------------
proc ::application::assistant::CheckArgs_play_engine {cargs} {
	set engine [OptArg $cargs engine ""]
	set color [string tolower [OptArg $cargs color white]]
	if {$color ni {white black random}} { error "color must be white, black, or random" }
	set tc [OptArg $cargs time_control "10+2"]
	set elo [OptArg $cargs elo 1600]
	if {![string is integer -strict $elo] || $elo < 600 || $elo > 3200} { error "elo must be 600 to 3200" }
	set full [expr {[string is true -strict [OptArg $cargs full 0]] ? 1 : 0}]
	return [dict create engine $engine color $color time_control $tc elo $elo full $full]
}

proc ::application::assistant::CheckArgs_run_engine_match {cargs} {
	set e1 [OptArg $cargs engine1 ""]
	set e2 [OptArg $cargs engine2 ""]
	set games [OptArg $cargs games 4]
	if {![string is integer -strict $games] || $games < 1 || $games > 20} { error "games must be 1 to 20" }
	set tc [OptArg $cargs time_control "3+2"]
	set opening [OptArg $cargs opening ""]
	return [dict create engine1 $e1 engine2 $e2 games $games time_control $tc opening $opening]
}

proc ::application::assistant::CheckArgs_play_moves {cargs} {
	set moves [string trim [Arg $cargs moves]]
	if {$moves eq ""} { error "moves must not be empty" }
	set asVar [expr {[string is true -strict [OptArg $cargs as_variation 0]] ? 1 : 0}]
	return [dict create moves $moves as_variation $asVar]
}

proc ::application::assistant::CheckArgs_annotate_move {cargs} {
	set comment [OptArg $cargs comment ""]
	set nag [OptArg $cargs nag ""]
	set pos [string tolower [OptArg $cargs position post]]
	if {$pos ni {post pre}} { error "position must be post or pre" }
	set arrow [OptArg $cargs arrow ""]
	set sq [OptArg $cargs square ""]
	set color [string tolower [OptArg $cargs color green]]
	if {$color ni {green red yellow blue}} { error "color must be green, red, yellow, or blue" }
	return [dict create comment $comment nag $nag position $pos arrow $arrow square $sq color $color]
}

proc ::application::assistant::CheckArgs_manage_variation {cargs} {
	set action [string tolower [Arg $cargs action]]
	if {$action ni {promote delete first truncate strip_comments strip_variations strip_nags strip_marks}} {
		error "invalid variation action '$action'"
	}
	return [dict create action $action]
}

proc ::application::assistant::CheckArgs_edit_game_headers {cargs} {
	set out [dict create]
	foreach k {white black event site date round result white_elo black_elo} {
		dict set out $k [OptArg $cargs $k ""]
	}
	return $out
}

proc ::application::assistant::CheckArgs_save_game {cargs} {
	set mode [string tolower [OptArg $cargs mode new]]
	if {$mode ni {new replace}} { error "mode must be new or replace" }
	return [dict create mode $mode]
}

proc ::application::assistant::CheckArgs_open_book {cargs} {
	set path [string trim [Arg $cargs path]]
	set openEd [expr {[string is true -strict [OptArg $cargs open_editor 0]] ? 1 : 0}]
	return [dict create path $path open_editor $openEd]
}

proc ::application::assistant::CheckArgs_book_moves {cargs} {
	return [dict create path [OptArg $cargs path ""] fen [OptArg $cargs fen ""]]
}

proc ::application::assistant::CheckArgs_repertoire_progress {cargs} {
	return [dict create repertoire [OptArg $cargs repertoire ""] color [string tolower [OptArg $cargs color ""]]]
}

proc ::application::assistant::CheckArgs_start_repertoire_drill {cargs} {
	return [dict create repertoire [OptArg $cargs repertoire ""] color [string tolower [OptArg $cargs color ""]]]
}

proc ::application::assistant::CheckArgs_create_database {cargs} {
	set path [string trim [Arg $cargs path]]
	if {$path eq ""} { error "path must not be empty" }
	set type [OptArg $cargs type Unspecific]
	return [dict create path $path type $type]
}

proc ::application::assistant::CheckArgs_export_games_direct {cargs} {
	set fn [string trim [Arg $cargs filename]]
	if {$fn eq ""} { error "filename must not be empty" }
	set fmt [string tolower [OptArg $cargs format pgn]]
	if {$fmt ni {pgn html pdf}} { error "format must be pgn, html, or pdf" }
	set scope [string tolower [OptArg $cargs scope list]]
	if {$scope ni {list database}} { error "scope must be list or database" }
	set ov [expr {[string is true -strict [OptArg $cargs overwrite 0]] ? 1 : 0}]
	return [dict create filename $fn format $fmt scope $scope overwrite $ov]
}

proc ::application::assistant::CheckArgs_strip_database {cargs} {
	set what [string tolower [Arg $cargs what]]
	if {$what ni {comments variations annotations marks}} { error "what must be comments, variations, annotations, or marks" }
	return [dict create what $what]
}

proc ::application::assistant::CheckArgs_deduplicate_database {cargs} { return {} }

proc ::application::assistant::CheckArgs_media_control {cargs} {
	set action [string tolower [Arg $cargs action]]
	if {$action ni {play pause stop seek volume play_entry status}} { error "invalid media action '$action'" }
	return [dict create action $action seconds [OptArg $cargs seconds ""] volume [OptArg $cargs volume ""] index [OptArg $cargs index ""]]
}

proc ::application::assistant::CheckArgs_board3d_control {cargs} {
	set action [string tolower [Arg $cargs action]]
	if {$action ni {show hide configure}} { error "action must be show, hide, or configure" }
	return [dict create action $action camera [string tolower [OptArg $cargs camera ""]] theme [OptArg $cargs theme ""] pieces [string tolower [OptArg $cargs pieces ""]]]
}

proc ::application::assistant::CheckArgs_configure_ui {cargs} {
	# Match the registry's boolean normalization. An omitted option must
	# remain distinct from an explicit request to turn it off.
	foreach key {dark_mode flip_board} {
		if {![dict exists $cargs $key]} { continue }
		set value [dict get $cargs $key]
		if {![string is boolean -strict $value]} { error "$key must be a boolean" }
		dict set cargs $key [string is true -strict $value]
	}
	return [dict create dark_mode [OptArg $cargs dark_mode ""] theme [OptArg $cargs theme ""] flip_board [OptArg $cargs flip_board ""] font_delta [OptArg $cargs font_delta ""]]
}

proc ::application::assistant::CheckArgs_import_lichess_study {cargs} {
	set study [string trim [Arg $cargs study]]
	if {$study eq ""} { error "study must not be empty" }
	return [dict create study $study]
}

proc ::application::assistant::CheckArgs_td_status {cargs} {
	return [dict create path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

proc ::application::assistant::CheckArgs_td_create_event {cargs} {
	set name [string trim [Arg $cargs name]]
	if {$name eq ""} { error "name must not be empty" }
	set players [expr {[dict exists $cargs players] ? [dict get $cargs players] : {}}]
	return [dict create name $name system [string tolower [OptArg $cargs system swiss]] \
		kind [string tolower [OptArg $cargs kind human]] rounds [OptArg $cargs rounds 5] \
		players $players time_control [OptArg $cargs time_control "15+10"] opening [OptArg $cargs opening ""]]
}

proc ::application::assistant::CheckArgs_td_register_player {cargs} {
	set players [Arg $cargs players]
	if {![llength $players]} { error "players must not be empty" }
	return [dict create players $players rating [OptArg $cargs rating 0] path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

proc ::application::assistant::CheckArgs_td_pair_round {cargs} {
	return [dict create round [OptArg $cargs round 0] path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

proc ::application::assistant::CheckArgs_td_enter_result {cargs} {
	set round [Arg $cargs round]
	set board [Arg $cargs board]
	set result [Arg $cargs result]
	if {$result ni {1-0 0-1 1/2-1/2 0-0}} { error "result must be 1-0, 0-1, 1/2-1/2, or 0-0" }
	return [dict create round $round board $board result $result path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

proc ::application::assistant::CheckArgs_td_standings {cargs} {
	return [dict create path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

proc ::application::assistant::CheckArgs_td_export_trf {cargs} {
	set fn [string trim [Arg $cargs filename]]
	if {$fn eq ""} { error "filename must not be empty" }
	set ov [expr {[string is true -strict [OptArg $cargs overwrite 0]] ? 1 : 0}]
	return [dict create filename $fn format [string tolower [OptArg $cargs format trf16]] overwrite $ov \
		path [OptArg $cargs path ""] event [OptArg $cargs event ""]]
}

# vi:set ts=3 sw=3:
