# ======================================================================
# ::application::assistant -- chess engines, online tablebases, direct engine queries, and diagnostics
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-engine
}

namespace eval ::application::assistant {}

# --- diagnostics --------------------------------------------------------

# ----------------------------------------------------------------------
# Chess engines: the engine list of ::engine (bundled with Scidb or added
# by the user) and the analysis panes of ::application::analysis. A pane
# is named by the number in its title (1 = "Analysis", 2 = "Analysis (2)"),
# which is not the pane's internal analysis number.
# ======================================================================

# The name of the engine <text> means: its exact name, or the only engine
# whose name or version contains it.
# The engine used when none is named: the user's default analysis engine,
# else the first one.
proc ::application::assistant::DefaultEngine {} {
	set names [lmap e $::engine::Engines { dict get $e Name }]
	if {![llength $names]} { error "no engine is installed; add one with add_engine" }
	set i -1
	catch { set i [lsearch -exact $names [::application::analysis::defaultEngine]] }
	return [lindex $names [expr {$i >= 0 ? $i : 0}]]
}


proc ::application::assistant::EngineNamed {text} {
	set text [string trim $text]
	set names [lmap e $::engine::Engines { dict get $e Name }]
	if {![llength $names]} { error "no engine is installed; add one with add_engine" }
	set i [lsearch -nocase -exact $names $text]
	if {$i >= 0} { return [lindex $names $i] }
	set matches {}
	foreach e $::engine::Engines {
		if {   [string match -nocase *$text* [dict get $e Name]]
			 || ([dict exists $e Identifier] && [string match -nocase *$text* [dict get $e Identifier]])} {
			lappend matches [dict get $e Name]
		}
	}
	switch [llength $matches] {
		0 { error "no engine matches '$text'; the engines are: [join $names {, }]" }
		1 { return [lindex $matches 0] }
	}
	error "'$text' matches several engines: [join $matches {, }]; give the exact name"
}


# The analysis number of the pane titled with <label>.
proc ::application::assistant::PaneNumber {label} {
	if {![string is integer -strict $label]
		|| ![info exists ::application::MapTerminalToAnalysis($label)]} {
		set open [lsort -integer [array names ::application::MapTerminalToAnalysis]]
		if {![llength $open]} { error "no analysis pane is open" }
		error "no analysis pane $label; open are: [join $open {, }]"
	}
	return $::application::MapTerminalToAnalysis($label)
}


proc ::application::assistant::PaneLabel {number} {
	return [::application::mapToTerminalNumber $number]
}


# Analysis numbers of the open panes, in title order.
proc ::application::assistant::Panes {} {
	set labels [lsort -integer [array names ::application::MapTerminalToAnalysis]]
	return [lmap l $labels { set ::application::MapTerminalToAnalysis($l) }]
}


proc ::application::assistant::RunningPanes {} {
	return [lmap n [Panes] { if {![::engine::active? $n]} continue; set n }]
}


proc ::application::assistant::EngineEntry {name} {
	set index [::engine::FindIndex $name]
	if {$index == -1} { error "no engine named '$name'" }
	return [dict merge $::engine::EmptyEngine [lindex $::engine::Engines $index]]
}


# The protocol Scidb talks to engine <e> (an EngineEntry), and its features.
proc ::application::assistant::EngineFeatures {e} {
	set protocol [dict get $e Protocol]
	set protocol [expr {"UCI" in $protocol ? "UCI" : [lindex $protocol 0]}]
	return [list $protocol [dict get $e Features:$protocol]]
}


proc ::application::assistant::DoListEngines {} {
	set lines {}
	foreach entry $::engine::Engines {
		set e [dict merge $::engine::EmptyEngine $entry]
		lassign [EngineFeatures $e] protocol features
		set line "[dict get $e Name]:"
		if {[dict get $e Identifier] ne "" && [dict get $e Identifier] ne [dict get $e Name]} {
			append line " [dict get $e Identifier],"
		}
		append line [expr {[dict get $e UserDefined] ? " added by the user" : " bundled with Chesswiz"}]
		append line ", [join [dict get $e Protocol] /]"
		if {[llength [dict get $e Variants]]} { append line ", variants [join [dict get $e Variants] /]" }
		foreach {key label} {Elo Elo CCRL CCRL} {
			if {[dict get $e $key] > 0} { append line ", $label [dict get $e $key]" }
		}
		if {![dict exists $features analyze]} { append line ", cannot analyse" }
		foreach {key label unit} {threads threads "" smp threads "" hashSize hash " MB"} {
			if {[dict exists $features $key] && [llength [dict get $features $key]] == 2} {
				append line ", $label [join [dict get $features $key] -]$unit"
			}
		}
		if {[dict exists $features multiPV]} { append line ", up to [dict get $features multiPV] lines" }
		append line ", program [dict get $e Command]"
		if {![file executable [dict get $e Command]]} { append line " (MISSING)" }
		lappend lines $line
	}
	if {![llength $lines]} { set lines [list "No engine is installed; add one with add_engine."] }

	set panes {}
	foreach number [Panes] {
		set label [PaneLabel $number]
		if {[::engine::active? $number]} {
			set n [llength [::application::analysis::lines $number]]
			lappend panes "pane $label: [::engine::engineName $number] is analysing ($n lines so far)"
		} else {
			lappend panes "pane $label: no engine"
		}
	}
	if {![llength $panes]} { set panes [list "no analysis pane is open"] }
	return "Engines:\n[join $lines \n]\n\nAnalysis panes:\n[join $panes \n]"
}


# What the common UCI options (Stockfish's names) do and when to change them,
# shown next to each option engine_options lists.
set ::application::assistant::EngineOptionGuide {
	Threads {CPU threads to search with; more is stronger and faster. About the machine's cores minus one for analysis}
	Hash {memory for the search table in MB; 256-2048 for analysis, more for long runs. Must be a power of two on some engines}
	{Clear Hash} {a button: forget what the engine learned, so a new analysis starts fresh}
	Ponder {think on the opponent's time in games; no effect on analysis}
	MultiPV {how many best lines to show; 1 is strongest, 3-5 to compare candidate moves}
	{Skill Level} {0-20, 20 is full strength; lower makes it play weaker moves on purpose (for practice games). UCI_LimitStrength with UCI_Elo is the more accurate way}
	UCI_LimitStrength {true makes the engine play at the rating in UCI_Elo instead of full strength (for practice games)}
	UCI_Elo {the playing strength when UCI_LimitStrength is true, roughly a rating (Stockfish: 1320-3190)}
	UCI_ShowWDL {also report win/draw/loss chances per line}
	UCI_Chess960 {the engine plays Chess960 castling; set automatically for Chess960 games}
	{Move Overhead} {milliseconds kept in reserve per move for lag in timed games}
	nodestime {play by node counts instead of the clock (testing only); leave 0}
	SyzygyPath {folder(s) with Syzygy endgame tablebases (separate several with :); with them endgames of up to 7 pieces are played and scored perfectly}
	SyzygyProbeDepth {minimum depth before tablebases are probed; raise it if the tablebases are on a slow disk}
	Syzygy50MoveRule {count the 50-move rule in tablebase results; false scores "won but past 50 moves" as a win}
	SyzygyProbeLimit {probe tablebases only with this many pieces or fewer}
	EvalFile {the neural network file the engine evaluates with; leave the default}
	NumaPolicy {how threads are spread over processors on big machines; leave auto}
	{Debug Log File} {write the engine's input and output to this file, for debugging}
}


proc ::application::assistant::DoEngineOptions {engine profile} {
	lassign [::engine::profileOptions $engine $profile] protocol kind options
	if {$kind eq "script"} {
		return "$engine ($protocol) is set up by this script in profile '$profile':\n[join $options \n]"
	}
	set profiles [lmap {p _} [dict get [EngineEntry $engine] Profiles:$protocol] { set p }]
	set lines [list "$engine ($protocol), profile '$profile' (profiles: [join $profiles {, }]):"]
	foreach opt $options {
		lassign $opt name type value dflt var max
		switch $type {
			spin		{ set range "whole number $var-$max" }
			check		{ set range "true/false" }
			combo		{ set range "one of [join [::engine::SplitComboEntries $var] {, }]" }
			default	{ set range $type }
		}
		set line "$name = $value ($range"
		if {$dflt ne $value} { append line ", default $dflt" }
		append line ")"
		if {[dict exists $::application::assistant::EngineOptionGuide $name]} {
			append line ": [dict get $::application::assistant::EngineOptionGuide $name]"
		}
		lappend lines $line
	}
	if {![llength $options]} { lappend lines "(no options)" }
	return [join $lines \n]
}


proc ::application::assistant::DoOpenPlayEngine {color} {
	::playengine::open .application
	if {$::playengine::Priv(active)} {
		return "Play Against Engine is open with the existing game still in progress."
	}
	if {$color ne ""} { set ::playengine::Priv(dlg:color) $color }
	return "Play Against Engine is open with the user's colour set to $::playengine::Priv(dlg:color). Press Start in the dialog to begin."
}


proc ::application::assistant::DoStartEngine {engine pane lines threads hash} {
	set settings {}
	foreach key {lines threads hash} {
		if {[set $key] ne ""} { dict set settings $key [set $key] }
	}
	set number [expr {$pane ne "" ? [PaneNumber $pane] : ""}]
	set number [::application::analysis::startEngine $engine $number $settings]
	namespace upvar ::engine::$number Vars Vars
	namespace upvar ::application::analysis::$number Options Options
	set n [expr {$Options(engine:singlePV) ? 1 : $Options(engine:multiPV)}]
	return "$engine is analysing the board position in analysis pane [PaneLabel $number]: $n lines,\
		$Vars(current:cores) threads, $Vars(current:memory) MB hash, profile '$Vars(current:profile)'.\
		It follows the board. Read its lines with engine_analysis."
}


# --- Syzygy tablebases online (Lichess) -------------------------------------

set ::application::assistant::TablebaseUrl https://tablebase.lichess.ovh/standard


proc ::application::assistant::DoTablebase {fen} {
	if {$fen eq ""} { set fen [::scidb::pos::fen] }
	set pieces [regexp -all {[KQRBNPkqrbnp]} [lindex $fen 0]]
	if {$pieces > 7} { return "error: the tablebases cover at most 7 pieces; this position has $pieces" }
	if {[catch {
		::ai::provider::need http
		::ai::provider::need json
		::platform::sys::tlsRegister
	} err]} { return "error: $err" }
	set token [Later]
	set url "$::application::assistant::TablebaseUrl?[::http::formatQuery fen $fen]"
	if {[catch {
		::http::geturl $url -timeout 15000 -binary 1 \
			-command [namespace code [list TablebaseDone $token $fen]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: the tablebase is not reachable ($err)"]
	}
	return $token
}


# A category of the tablebase reply in words; <flip> for a move's entry,
# which is from the opponent's side.
proc ::application::assistant::TablebaseWord {category {flip 0}} {
	if {$flip} {
		set category [dict get {win loss loss win cursed-win blessed-loss blessed-loss cursed-win
			maybe-win maybe-loss maybe-loss maybe-win syzygy-win syzygy-loss syzygy-loss syzygy-win
			draw draw unknown unknown} $category]
	}
	return [dict get {win wins loss loses draw draws
		cursed-win "wins, but only after the 50-move rule (a draw in practice)"
		blessed-loss "loses, but the 50-move rule saves it (a draw in practice)"
		maybe-win "probably wins" maybe-loss "probably loses"
		syzygy-win wins syzygy-loss loses unknown "unknown"} $category]
}


proc ::application::assistant::TablebaseDone {token fen http} {
	set status [::http::status $http]
	set code [::http::ncode $http]
	set data [encoding convertfrom utf-8 [::http::data $http]]
	::http::cleanup $http
	if {$status ne "ok" || $code != 200} {
		Resolve $token "error: the tablebase did not answer (HTTP $code $status)"
		return
	}
	if {[catch {
		set d [::json::json2dict $data]
		set side [expr {[lindex $fen 1] eq "b" ? "Black" : "White"}]
		set reply "Syzygy tablebase (Lichess), perfect play: $side to move [TablebaseWord [dict get $d category]]"
		if {[dict get $d checkmate] eq "true"} { set reply "Syzygy tablebase: $side is checkmated" }
		if {[dict get $d stalemate] eq "true"} { set reply "Syzygy tablebase: stalemate" }
		if {[dict exists $d dtm] && [dict get $d dtm] ni {"" null 0}} {
			set n [expr {(abs([dict get $d dtm]) + 1) / 2}]
			append reply ", mate in $n [expr {$n == 1 ? "move" : "moves"}]"
		}
		append reply "."
		set groups {}
		foreach m [dict get $d moves] {
			set word [TablebaseWord [dict get $m category] 1]
			set san [dict get $m san]
			if {[dict exists $m dtm] && [dict get $m dtm] ni {"" null 0}} {
				append san " (mate in [expr {(abs([dict get $m dtm]) + 1) / 2}])"
			}
			dict lappend groups $word $san
		}
		dict for {word moves} $groups {
			set more [expr {[llength $moves] > 8 ? " and [expr {[llength $moves] - 8}] more" : ""}]
			append reply "\nMoves that [string map {wins win loses lose draws draw} [lindex $word 0]][string range $word [string length [lindex $word 0]] end]: [join [lrange $moves 0 7] {, }]$more"
		}
	} err]} {
		Resolve $token "error: unreadable tablebase reply ($err)"
		return
	}
	Resolve $token $reply
}


# --- Stockfish asked directly (::ai::engine, no analysis pane) -------------

proc ::application::assistant::EngineReady {} {
	if {![llength [info commands ::ai::engine::evaluate]]} { return "error: the engine module is not available" }
	if {![::ai::engine::available]} { return "error: no UCI chess engine is set up (add one in the engine dictionary)" }
	return ""
}


# A score for people: pawns from White's side, or #n for a mate.
proc ::application::assistant::EngineScore {fen kind value} {
	# the engine scores for the side to move
	set sign [expr {[lindex $fen 1] eq "b" ? -1 : 1}]
	if {$kind eq "mate"} { return "#[expr {$sign * $value}]" }
	return [format %+.2f [expr {$sign * $value / 100.0}]]
}


# Convert a side-to-move engine score to words for the requested player.
# Bands describe an estimated advantage, never a claim about material lost.
proc ::application::assistant::EvalToWords {fen kind value {side white}} {
	set stm [expr {[lindex $fen 1] eq "b" ? "black" : "white"}]
	set score [expr {$stm eq $side ? $value : -$value}]
	if {$kind eq "mate"} {
		# UCI mate 0 means the side to move is already checkmated.
		if {$value == 0} { return [expr {$stm eq $side ? "checkmated" : "giving checkmate"}] }
		return [expr {$score > 0 ? "winning with a forced mate" : "facing a forced mate"}]
	}
	set magnitude [expr {abs($score)}]
	if {$magnitude < 50} { return "roughly equal" }
	if {$magnitude < 150} { return [expr {$score > 0 ? "slightly better" : "slightly worse"}] }
	if {$magnitude < 300} { return [expr {$score > 0 ? "clearly better" : "clearly worse"}] }
	return [expr {$score > 0 ? "winning" : "losing"}]
}

# Use the summary generated from the original scores, rather than exposing
# the numeric evidence when the model returns an empty or failed final turn.
proc ::application::assistant::ResultFactsProse {facts} {
	foreach line [split $facts "\n"] {
		if {[string match "Coaching summary: *" $line]} {
			return [string range $line [string length "Coaching summary: "] end]
		}
	}
	return "I couldn't find a turning point from this quick look. I can try the analysis again."
}

# UCI moves from <fen> as numbered SAN ("12.Nf3 Nc6 13.d4"), at most <max>.
proc ::application::assistant::EngineLine {fen uciMoves {max 10}} {
	set out {}
	set side [lindex $fen 1]
	set number [lindex $fen 5]
	if {![string is integer -strict $number]} { set number 1 }
	set first 1
	foreach uci [lrange $uciMoves 0 [expr {$max - 1}]] {
		if {[catch { ::scidb::ai::moveFacts $uci $fen } facts]
		 || ![regexp {"san":"([^"]+)"} $facts -> san]
		 || ![regexp {"fenAfter":"([^"]+)"} $facts -> next]} { break }
		if {$side eq "w"} {
			lappend out "$number.$san"
		} elseif {$first} {
			lappend out "$number...$san"
		} else {
			lappend out $san
		}
		if {$side eq "b"} { incr number }
		set side [expr {$side eq "w" ? "b" : "w"}]
		set fen $next
		set first 0
	}
	return [join $out " "]
}


# The engine's best moves go straight onto the board. A visible analysis
# engine is started when none runs, so the user sees what it thinks; the
# moves themselves come from the assistant's own engine (::ai::engine), one
# search per half-move, and stop at mate or stalemate.
proc ::application::assistant::DoEnginePlay {moves depth} {
	if {[set err [EngineReady]] ne ""} { return $err }
	if {![llength [RunningPanes]]} {
		catch { DoStartEngine [DefaultEngine] "" "" "" "" }
	}
	set played {}
	for {set i 0} {$i < $moves} {incr i} {
		set fen [::scidb::pos::fen]
		if {[catch { ::ai::engine::evaluate $fen -depth $depth -multipv 1 } e]} {
			if {![llength $played]} { return "error: [::ai::engine::label] could not search the position: $e" }
			break
		}
		set uci [dict get $e bestMove]
		if {$uci eq "" || $uci eq "(none)"} break
		set san [::playengine::uciToSan $uci]
		if {$san eq "" || [catch { ::scidb::game::move $san; ::scidb::game::go 1 }]} break
		set side [lindex $fen 1]
		set number [lindex $fen 5]
		# not expr: it would read "1.e4" as the number 10000.0
		if {$side eq "w"} { lappend played "$number.$san" } else { lappend played "$number...$san" }
	}
	if {![llength $played]} { return "The engine has no move here: the game is over (mate or stalemate)." }
	return "[::ai::engine::label] played [join $played { }] on the board."
}

proc ::application::assistant::DoEngineEvaluate {fen lines depth} {
	if {[set err [EngineReady]] ne ""} { return $err }
	if {$fen eq ""} { set fen [::scidb::pos::fen] }
	if {[catch { ::ai::engine::evaluate $fen -depth $depth -multipv $lines } e]} {
		return "error: [::ai::engine::label] could not evaluate the position: $e"
	}
	set out [list "[::ai::engine::label], depth $depth, position $fen:"]
	set i 0
	foreach line [dict get $e multipv] {
		set score [EngineScore $fen [dict get $line kind] [dict get $line value]]
		lappend out "[incr i]) $score [EngineLine $fen [dict get $line pv]]"
	}
	return [join $out \n]
}


proc ::application::assistant::DoEngineCheckMove {move fen depth} {
	if {[set err [EngineReady]] ne ""} { return $err }
	if {$fen eq ""} { set fen [::scidb::pos::fen] }
	if {[catch { ::ai::engine::classify $fen $move -depth $depth } c]} {
		return "error: $c"
	}
	set class [string tolower [dict get $c classification]]
	set loss [format %.2f [expr {[dict get $c cpLoss] / 100.0}]]
	set best [EngineLine $fen [list [dict get $c bestMove]] 1]
	set what [dict get {best "the best move" excellent excellent good good
		inaccuracy "an inaccuracy" mistake "a mistake" blunder "a blunder"} $class]
	set reply "[::ai::engine::label], depth $depth: $move is $what"
	if {$class ne "best" && $loss >= 0.1} {
		append reply " (it loses $loss pawns; best was $best)"
	} elseif {$class ne "best"} {
		append reply " (about as good as the best move, $best)"
	}
	if {[dict get $c onlyMove]} { append reply "; the best move was the only good one" }
	return "$reply."
}


proc ::application::assistant::DoEngineAnalysis {pane seconds} {
	set numbers [expr {$pane ne "" ? [list [PaneNumber $pane]] : [RunningPanes]}]
	if {![llength [lmap n $numbers { if {![::engine::active? $n]} continue; set n }]]} {
		return "No engine is running[expr {$pane ne "" ? " in analysis pane $pane" : ""}]. Start one with start_engine."
	}
	if {$seconds == 0} { return [EngineReport $numbers] }
	set token [Later]
	after [expr {$seconds*1000}] [list ::application::assistant::EngineReportLater $token $numbers]
	return $token
}


proc ::application::assistant::EngineReportLater {token numbers} {
	if {[catch { EngineReport $numbers } reply]} { set reply "error: $reply" }
	Resolve $token $reply
}


proc ::application::assistant::EngineReport {numbers} {
	set out [list "Board position: [::scidb::pos::fen]"]
	foreach number $numbers {
		set label [PaneLabel $number]
		if {![::application::analysis::exists? $number] || ![::engine::active? $number]} {
			lappend out "Pane $label: no engine running."
			continue
		}
		set rows [::application::analysis::lines $number]
		set head "Pane $label, [::engine::engineName $number]"
		if {![llength $rows]} {
			lappend out "$head: no lines yet (just started, or paused)."
			continue
		}
		set depth 0
		foreach row $rows { set depth [expr {max($depth, [lindex $row 2])}] }
		lappend out "$head, depth $depth:"
		set i 0
		foreach row $rows {
			lassign $row score mate depth seldepth time nodes nps tbhits pv
			if {$mate} {
				set eval [expr {$mate > 0 ? "#$mate" : "-#[expr {-$mate}]"}]
			} else {
				set eval [format %+.2f [expr {$score/100.0}]]
			}
			set moves [lrange [split [string trim $pv]] 0 23]
			lappend out "  [incr i]. $eval (depth $depth) [join $moves { }]"
		}
	}
	lappend out "Scores are in pawns from White's side; #n: White mates in n, -#n: Black mates in n."
	return [join $out \n]
}


proc ::application::assistant::DoStopEngine {pane} {
	set number [PaneNumber $pane]
	set name [::engine::engineName $number]
	::application::analysis::stopEngine $number
	return "Stopped $name in analysis pane $pane; the pane stays open."
}


proc ::application::assistant::DoSetEngineOption {engine option value profile} {
	::engine::setOption $engine $option $value $profile
	set restarted {}
	foreach number [RunningPanes] {
		namespace upvar ::engine::$number Vars Vars
		if {$Vars(engine:name) ne $engine || $Vars(current:profile) ne $profile} { continue }
		::application::analysis::startAnalysis $number
		lappend restarted [PaneLabel $number]
	}
	set reply "Set $option of $engine (profile '$profile') to $value; saved."
	if {[llength $restarted]} { append reply " Restarted it in analysis pane [join $restarted {, }]." }
	return $reply
}


proc ::application::assistant::DoSetEngineThreads {engine threads} {
	set value [::engine::SetThreads $engine $threads]
	set restarted {}
	foreach number [RunningPanes] {
		if {[::engine::engineName $number] eq $engine} { lappend restarted [PaneLabel $number] }
	}
	set reply "Set $engine to use $value threads; saved."
	if {[llength $restarted]} { append reply " Restarted it in analysis pane [join $restarted {, }]." }
	return $reply
}


proc ::application::assistant::DoAddEngine {path} {
	set name [::engine::install $path]
	set e [EngineEntry $name]
	return "Added $name ([dict get $e Identifier], [join [dict get $e Protocol] /]) from $path.\
		Start it with start_engine."
}


proc ::application::assistant::DoRemoveEngine {engine} {
	::engine::remove $engine
	return "Removed $engine from the engine list; its program is still on disk."
}


proc ::application::assistant::DoAppState {} {
	variable ::application::ai::Config
	variable Priv

	set lines {}
	lappend lines "tcl [info patchlevel], tk [package present Tk], windowing [tk windowingsystem]"
	lappend lines "ai: $Config(provider) $Config(model), debug mode $Priv(debug)"
	catch { lappend lines "tab: [lindex [split [.application.nb select] .] end]" }

	set base [::scidb::db::get name]
	set variant [::application::database::currentVariant]
	lappend lines "active database: $base (variant $variant)"
	catch { lappend lines "games in database: [::scidb::db::count games $base $variant]" }
	catch { lappend lines "current position: [::scidb::pos::fen]" }
	catch {
		set pos [::scidb::game::current]
		foreach pair [::scidb::game::tags $pos] { set tags([lindex $pair 0]) [lindex $pair 1] }
		set header {}
		foreach tag {White Black Event Date Result} {
			if {[info exists tags($tag)]} { lappend header "$tag=$tags($tag)" }
		}
		lappend lines "current game (slot $pos): [join $header {, }]"
	}
	catch {
		set twm [::application::twm board]
		lappend lines "board panes: [join [$twm leaves] {, }]"
		set floats {}
		foreach w [::scidb::tk::twm floats $twm] { lappend floats {*}[::scidb::tk::twm leaves $twm $w] }
		if {[llength $floats]} { lappend lines "undocked: [join $floats {, }]" }
	}
	return [join $lines \n]
}


# --- error capture ------------------------------------------------------
# Every error the app reports is recorded, whatever reports it; the app's
# own handling is unchanged.

proc ::application::assistant::RecordError {source message {detail ""}} {
	variable Errors
	variable MaxErrors

	set message [string trim $message]
	if {![string length $message]} { return }
	set now [clock seconds]
	lappend Errors [list [clock format $now -format %T] $source $message $detail]
	if {[llength $Errors] > $MaxErrors} { set Errors [lrange $Errors end-[expr {$MaxErrors - 1}] end] }
	# the log must never become an error of its own
	catch { WriteErrorLog $now $source $message $detail }
	catch { ::application::triage::schedule }
}


proc ::application::assistant::WriteErrorLog {now source message detail} {
	variable ErrorLogFile
	variable MaxErrorLogSize

	if {![string length $ErrorLogFile]} { return }
	file mkdir [file dirname $ErrorLogFile]
	if {[file exists $ErrorLogFile] && [file size $ErrorLogFile] > $MaxErrorLogSize} {
		file rename -force $ErrorLogFile $ErrorLogFile.1
	}
	# one header line per entry; further lines are indented, so the file stays parseable
	set rest [lassign [split $message \n] first]
	set entry "[clock format $now -format {%Y-%m-%d %T}] \[$source\] $first\n"
	foreach line [concat $rest [split [string trim $detail] \n]] {
		if {[string length $line]} { append entry "    " $line \n }
	}
	set fh [open $ErrorLogFile a]
	fconfigure $fh -encoding utf-8
	puts -nonewline $fh $entry
	close $fh
}


# trace on ::scidb::bgerror: {::scidb::bgerror message options}
proc ::application::assistant::TraceBgError {cmd op} {
	# what ::scidb::bgerror itself ignores or only keeps for its next call
	if {[string match {*selection doesn't exist*} [lindex $cmd 1]]} { return }
	if {[info exists ::errorCode] && $::errorCode eq "SCIDB INTERMEDIATE"} { return }
	set opts [lindex $cmd 2]
	set stack [expr {[dict exists $opts -errorinfo] ? [dict get $opts -errorinfo] : $::errorInfo}]
	RecordError background [lindex $cmd 1] $stack
}


# trace on ::log::Print: {Print type show ?callee? message}
proc ::application::assistant::TraceLog {cmd op} {
	set args [lassign $cmd _ type _]
	if {$type ne "Error"} { return }
	switch [llength $args] {
		1 { set message [lindex $args 0]; set callee "" }
		2 { lassign $args callee message }
		default { set message $args; set callee "" }
	}
	# a message may be a list of {text tags} runs
	if {[string index $message 0] eq "\{" && ![catch { join [lmap run $message { lindex $run 0 }] "" } plain]} {
		set message $plain
	}
	if {[string length $callee]} { set message "\[$callee\] $message" }
	RecordError log $message
}


# trace on ::dialog::alert: {alert -option value ...}
proc ::application::assistant::TraceAlert {cmd op} {
	set opts [lrange $cmd 1 end]
	if {[llength $opts] % 2 || ![dict exists $opts -type] || [dict get $opts -type] ne "error"} { return }
	set detail [expr {[dict exists $opts -detail] ? [dict get $opts -detail] : ""}]
	RecordError dialog [expr {[dict exists $opts -message] ? [dict get $opts -message] : ""}] $detail
}


apply {{} {
	foreach {command handler} {
		::scidb::bgerror	TraceBgError
		::log::Print		TraceLog
		::dialog::alert	TraceAlert
	} {
		if {[llength [info commands $command]]} {
			trace add execution $command enter ::application::assistant::$handler
		}
	}
}}


proc ::application::assistant::DoRecentErrors {count} {
	variable Errors

	if {![llength $Errors]} { return "no errors in this session" }
	set out {}
	foreach e [lrange $Errors end-[expr {$count - 1}] end] {
		lassign $e time source message detail
		lappend out [string trimright "\[$time\] $source: $message\n$detail"]
	}
	return [join $out "\n\n"]
}


proc ::application::assistant::DoToolLog {count} {
	variable ToolLog

	if {![llength $ToolLog]} { return "no tool calls in this session" }
	set out {}
	foreach entry [lrange $ToolLog end-[expr {$count - 1}] end] {
		lassign $entry time name cargs asked outcome reply
		set target $name
		if {$name eq "run_action" && [dict exists $cargs id]} { set target [dict get $cargs id] }
		if {$target in {find_capability run_job}} {
			# Diagnostic history must not launder a provider-only plan into
			# the final reply. Keep the invocation outcome, not its payload.
			lappend out "\[$time\] $name: $outcome (internal planning)"
			continue
		}
		set confirmed [expr {$asked ? ", asked the user" : ""}]
		lappend out "\[$time\] $name [list $cargs]$confirmed: $outcome -- $reply"
	}
	return [join $out \n]
}


proc ::application::assistant::DoTriage {} {
	if {![string length $::application::assistant::ErrorLogFile]} { return "the error log is switched off" }
	if {$::application::triage::Priv(running)} { return "a triage is already running" }
	set n [llength [::application::triage::pending]]
	if {!$n} { return "no new errors to triage" }
	::application::triage::run -done [namespace code TriageDone]
	return "started triage of $n new error group(s); the result is posted here when it is done"
}


proc ::application::assistant::TriageDone {result} {
	if {[dict get $result ok]} {
		set text "Triage: [dict get $result summary]"
	} else {
		set text "Triage failed: [dict get $result error]"
	}
	Append assistant $text
	# The next request knows about it too -- unless one is running, whose tool
	# calls and results must stay together, or the history has no system
	# prompt yet.
	variable Priv
	if {!$Priv(busy) && [llength $Priv(messages)]} {
		lappend Priv(messages) [dict create role assistant content $text]
	}
}


proc ::application::assistant::DoListIssues {} {
	set issues [::application::triage::issues]
	if {![llength $issues]} { return "no issues" }
	return [join [lmap i $issues { lassign $i id severity summary file; set _ "$id ($severity) $summary -- $file" }] \n]
}


proc ::application::assistant::DoHandoff {issue} {
	return [::application::triage::handoff $issue]
}


proc ::application::assistant::DoListProcs {pattern} {
	if {![string match ::* $pattern]} { return "error: use a fully qualified pattern, e.g. ::application::*" }
	set names [lsort [info procs $pattern]]
	# [info procs] does not recurse into child namespaces of a pattern
	if {![llength $names]} {
		set ns [namespace qualifiers $pattern]
		if {[namespace exists $ns]} {
			foreach child [namespace children $ns] {
				lappend names {*}[info procs ${child}::*]
			}
			set names [lsort [lsearch -all -inline -glob $names $pattern]]
		}
	}
	if {![llength $names]} { return "no procedures match $pattern" }
	return [join $names \n]
}


proc ::application::assistant::DoProcSource {name} {
	if {![llength [info procs $name]]} {
		if {[llength [info commands $name]]} { return "$name is a C command, its source is not available" }
		return "error: no procedure $name"
	}
	set args {}
	foreach arg [info args $name] {
		if {[info default $name $arg value]} { lappend args [list $arg $value] } else { lappend args $arg }
	}
	return "proc $name [list $args] {[info body $name]}"
}


proc ::application::assistant::DoReadVariable {name pattern} {
	if {[array exists $name]} {
		set out {}
		foreach key [lsort [array names $name $pattern]] {
			lappend out "$key = [set ${name}($key)]"
		}
		if {![llength $out]} { return "array $name has no elements matching $pattern" }
		return [join $out \n]
	}
	if {![info exists $name]} { return "error: no variable $name" }
	return [set $name]
}


proc ::application::assistant::DoUiState {} { return [::application::diagnose::uiState] }
proc ::application::assistant::DoTimers {} { return [::application::diagnose::timersAndChannels] }
proc ::application::assistant::DoLoopHealth {} { return [::application::diagnose::loopHealth] }
proc ::application::assistant::DoMediaState {} { return [::application::diagnose::mediaState] }
proc ::application::assistant::DoChildProcesses {} { return [::application::diagnose::children] }
proc ::application::assistant::DoHangDumps {count} { return [::application::diagnose::hangDumps $count] }
proc ::application::assistant::DoReleaseGrab {window} { return [::application::diagnose::releaseGrab $window] }
proc ::application::assistant::DoCancelTimer {id} { return [::application::diagnose::cancelTimer $id] }


proc ::application::assistant::DoEvalTcl {script} {
	if {[catch { uplevel #0 $script } result opts]} {
		return "error: $result\n[dict get $opts -errorinfo]"
	}
	return "result: $result"
}


proc ::application::assistant::DoSwitchTab {tab} {
	::application::switchTab $tab
	return "switched to the $tab tab"
}


proc ::application::assistant::DoListDatabases {} {
	set current [::scidb::db::get name]
	set switcher [::application::database::switcherWidget]
	set bases [expr {[string length $switcher] ? [$switcher bases] : [list $current]}]
	set lines {}
	foreach base $bases {
		set mark [expr {$base eq $current ? " (active)" : ""}]
		lappend lines "[::util::databaseName $base no]$mark: $base"
	}
	return [join $lines \n]
}


proc ::application::assistant::DoDiscover {} {
	::application::database::discover::open .application
	return "the discovery dialog is open"
}


proc ::application::assistant::DoOpenDatabase {path} {
	set ok [::application::database::openBase .application $path yes \
		-encoding $::encoding::autoEncoding -switchToBase 1]
	return [expr {$ok ? "opened $path" : "could not open $path"}]
}


proc ::application::assistant::DoInstallFonts {} {
	if {![llength [info procs ::font::installChessBaseFonts]]} {
		return "font installation is not available on this system"
	}
	::font::installChessBaseFonts .application
	return "the font installer ran"
}
