# ======================================================================
# ::application::assistant -- general actions, database queries, tree moves, and prep summaries
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-db
}

namespace eval ::application::assistant {}

# ----------------------------------------------------------------------
# Tool handlers: thin wrappers over the menu actions.
# ======================================================================
proc ::application::assistant::DoExplainPosition {} {
	::application::ai::analyze .application
	return "started; the assessment appears in the Report pane"
}


proc ::application::assistant::DoFindCapability {request limit} {
	return [::knowledge::FindCapability $request $limit]
}


proc ::application::assistant::DoRunAction {id arguments} {
	# Context menus toggle panes. A discovered pane operator used by the
	# assistant opens it, just like the View pane operators below.
	if {$id eq "c9.pane.notation"} {
		if {[dict size $arguments] && [dict keys $arguments] ne {object}} {
			return "error: notation pane accepts only its context object"
		}
		return [DoPane show editor]
	}
	# Discovery names the menu row; the assistant's open/show operation
	# must not inherit that row's toggle semantics.
	if {[string match menu.view.panes.* $id] && [dict exists $::action::Registry $id]} {
		if {[dict size $arguments]} { return "error: pane actions take no arguments" }
		return [DoPane show [string range $id [string length menu.view.panes.] end]]
	}
	return [::knowledge::RunAction $id $arguments]
}


proc ::application::assistant::DoNewGame {} {
	::menu::gameNew .application [::application::database::currentVariant]
	return "a new game is on the board"
}


proc ::application::assistant::DoOpenSearch {kind} {
	set base [::scidb::db::get name]
	set variant [::application::database::currentVariant]
	set open [string totitle $kind]
	::application::database::Open${open}Search .application $base $variant
	return "the $kind search dialog is open on [::util::databaseName $base no]"
}


proc ::application::assistant::DoPrintGame {} {
	set pdf [::print::game .application]
	if {$pdf eq "" || ![file isfile $pdf]} {
		return "error: the game could not be printed"
	}
	return "the game was exported for printing as $pdf"
}




proc ::application::assistant::DoExport {{filename ""} {format pgn} {overwrite 0}} {
	if {$filename ne ""} { return [::menu::WriteDatabaseFile $filename $format utf-8 $overwrite] }
	set base [::scidb::db::get name]
	set switcher [::application::database::switcherWidget]
	set ext [expr {[string length $switcher] ? [$switcher extension $base] : "sci"}]
	::export::open .application \
		-base $base \
		-variant [::application::database::currentVariant] \
		-extension $ext \
		-name [::util::databaseName $base no] \
		-view 0 \
		;
	return "the export dialog is open for [::util::databaseName $base no]; the user picks format and file"
}


proc ::application::assistant::CheckArgs_import_games {cargs} {
	set files [expr {[dict exists $cargs files] ? [dict get $cargs files] : {}}]
	if {![llength $files]} { error "files must name at least one PGN file" }
	return [dict create files $files]
}


proc ::application::assistant::CheckArgs_correspondence_games {cargs} {
	set action [Arg $cargs action]
	if {$action ni {status open}} { error "action must be status or open" }
	return [dict create action $action]
}


# Read-only: the games and whose move it is; sending a move stays the user's.
proc ::application::assistant::DoCorrespondenceGames {action} {
	if {$action eq "open"} {
		::application::corr::games::open .application
		return "the Correspondence Games dialog is open"
	}
	if {![::iccf::xfcc::configured?]} {
		return "error: no ICCF account is set up; the Correspondence Games dialog (action open) has the settings"
	}
	if {[catch { ::iccf::xfcc::getGames } games]} { return "error: $games" }
	if {![llength $games]} { return "no correspondence games on the ICCF server" }
	set mine {}
	set theirs {}
	foreach g $games {
		set colour [expr {[string is true -strict [dict get $g hasWhite]] ? "White" : "Black"}]
		set opponent [dict get $g [expr {$colour eq "White" ? "black" : "white"}]]
		set line [format "game %s: you are %s against %s, %s" [dict get $g id] $colour $opponent [dict get $g event]]
		if {[dict get $g result] ni {"" Ongoing}} {
			append line ", finished [dict get $g result]"
			lappend theirs $line
		} elseif {[string is true -strict [dict get $g myTurn]]} {
			append line [format ", YOUR MOVE, %sd %sh left" [dict get $g daysPlayer] [dict get $g hoursPlayer]]
			lappend mine $line
		} else {
			append line [format ", opponent to move (%sd %sh left for them)" [dict get $g daysOpponent] [dict get $g hoursOpponent]]
			lappend theirs $line
		}
	}
	return "[llength $mine] of [llength $games] game(s) need your move\n[join [concat $mine $theirs] \n]"
}


proc ::application::assistant::CheckArgs_find_lesson {cargs} {
	set play [expr {[dict exists $cargs play] ? [dict get $cargs play] : 0}]
	if {![string is boolean -strict $play]} { error "play must be true or false" }
	return [dict create play [string is true $play]]
}


# Every interactive entry {fen file start end label ...} Scidb knows of:
# the database's and the user's indexes, and the .cms/.scm lessons among
# the media pane's files.
proc ::application::assistant::LessonEntries {} {
	set entries {}
	foreach var {dbInteractive userInteractive} {
		if {[info exists ::application::media::Priv($var)]} {
			lappend entries {*}$::application::media::Priv($var)
		}
	}
	set paths {}
	if {[info exists ::application::media::Priv(tree)] && [winfo exists $::application::media::Priv(tree)]} {
		foreach item [::application::media::MediaRows] {
			lappend paths [lindex [$::application::media::Priv(tree) item $item -values] 2]
		}
	}
	foreach path [lsort -unique $paths] {
		if {[string tolower [file extension $path]] ne ".cms" || ![file exists $path]} { continue }
		foreach parse {SmvEntries CmsEntries} file [list "[file rootname $path].smv" $path] {
			if {![catch { array set r [::application::media::$parse $file] }]} {
				lappend entries {*}$r(entries)
			}
			array unset r
		}
	}
	return $entries
}


proc ::application::assistant::DoFindLesson {play} {
	set key [::application::media::FenKey [::scidb::pos::fen]]
	set hits {}
	foreach e [LessonEntries] {
		if {[::application::media::FenKey [lindex $e 0]] eq $key} { lappend hits $e }
	}
	if {![llength $hits]} {
		return "no video lesson covers this position (searched the database's and your own interactive media)"
	}
	set lines {}
	foreach e $hits {
		lassign $e fen file start end label
		lappend lines "[file tail $file][expr {$label ne "" ? " ($label)" : ""}]"
	}
	set reply "[llength $hits] lesson clip(s) cover this position:\n[join [lsort -unique $lines] \n]"
	if {$play} {
		lassign [lindex $hits 0] fen file start end
		::application::media::PlayMedia $file $start $end
		append reply "\nplaying [file tail $file]"
	}
	return $reply
}


proc ::application::assistant::CheckArgs_maintenance_report {cargs} {
	set tab [Arg $cargs tab]
	if {$tab ni {overview duplicates openings}} { error "tab must be overview, duplicates or openings" }
	return [dict create tab $tab]
}


proc ::application::assistant::DoImportGames {files} {
	lassign [ActiveBase] base variant
	set db [::util::databaseName $base no]
	if {[::scidb::db::get readonly? $base]} { return "error: $db is read-only" }
	if {![llength $files]} { return "error: no files named" }
	foreach file $files {
		if {![regexp -nocase {\.(pgn|pgn\.gz|zip)$} $file]} {
			return "error: '$file' is not a PGN file (.pgn, .pgn.gz or .zip)"
		}
		if {![file readable $file]} { return "error: cannot read '$file'" }
	}
	variable Priv
	set receipts {}
	foreach file $files {
		# The same file may be retried after a UI refresh failed. Within a turn,
		# keep its observed import receipt rather than appending the games again.
		set key [list $base $variant [file normalize $file] [file size $file] [file mtime $file]]
		if {$Priv(busy) && [info exists Priv(importedFiles)] && [dict exists $Priv(importedFiles) $key]} {
			lappend receipts "already imported this turn: [dict get $Priv(importedFiles) $key]; not repeated"
			continue
		}
		set before [::scidb::db::count games $base $variant]
		set failed [catch {::import::import .application $base [list $file] $::import::mc::DatabaseImport utf-8} problem]
		set added [expr {[::scidb::db::count games $base $variant] - $before}]
		set receipt "imported $added games from '[file tail $file]' into $db"
		if {$failed} {
			if {$problem eq ""} {set problem "the import window reported an error without details"}
			if {!$added} {
				if {![llength $receipts]} {return "error: $receipt; $problem"}
				return "[join $receipts \n]\nImport could not continue: $receipt; $problem. Do not repeat the files already imported."
			}
			append receipt "; import stopped after these games: $problem; do not retry this file"
		}
		if {$Priv(busy)} {dict set Priv(importedFiles) $key $receipt}
		lappend receipts $receipt
	}
	if {$base eq [::scidb::db::get name] && [catch {::application::database::refreshBase $base} problem]} {
		lappend receipts "The game-list refresh failed after import: $problem. Do not repeat the import."
	}
	return [join $receipts "\n"]
}


proc ::application::assistant::DoCompactDatabase {} {
	lassign [ActiveBase] base variant
	::application::database::Compact .application $base
	return "the compaction of [::util::databaseName $base no] was offered to the user, who confirms it in Chesswiz's dialog"
}


proc ::application::assistant::DoConvertDatabase {{format ""}} {
	lassign [ActiveBase] base variant
	::application::database::ConvertDatabase .application $base $variant $format
	return "the conversion of [::util::databaseName $base no] was started; the user picks the version and the new file in Chesswiz's dialogs"
}


proc ::application::assistant::DoMaintenanceReport {tab} {
	lassign [ActiveBase] base variant
	::application::database::OpenMaintenanceReport .application $base $variant $tab
	return "the maintenance report of [::util::databaseName $base no] is open at $tab"
}


# --- read-only queries over the board game and the active database ------

proc ::application::assistant::ActiveBase {} {
	return [list [::scidb::db::get name] [::application::database::currentVariant]]
}


proc ::application::assistant::DoCurrentGame {} {
	# the saved game unless it has unsaved changes
	set source [expr {[::scidb::game::query modified?] ? "modified" : "original"}]
	set pgn [string trim [::scidb::game::toPGN $source]]
	set reply "$pgn\n\ncurrent position: [::scidb::pos::fen]"
	# The native query reads the predecessor without moving the displayed
	# board. Give the model this fact so it evaluates the correct side.
	set key [::scidb::game::query current]
	set before [::scidb::game::query movefen $key]
	if {$before ne ""} {
		append reply "\nlast move: [::scidb::game::query move $key]"
		append reply "\nposition before last move: $before"
	}
	append reply "\n\nAttached media (use media.play_entry with title or index):"
	set index 0
	foreach entry [::mediainset::CurrentEntries] {
		lassign $entry row type title
		append reply "\n[list index [incr index] title $title type $type]"
	}
	if {!$index} { append reply " none" }
	return $reply
}


# --- moves played in the board position (the tree) -----------------------
#
# The tree is computed on a worker thread for the current board position in
# the reference base; its progress goes to the command given to tree::init:
# the tree pane's Tick once that pane is built, else ours. The C++ side calls
# that command directly, past execution traces, so with the pane the end of a
# search shows as its Tick setting the search button back to Start (done or
# interrupted alike; tree::finish tells them apart).

namespace eval ::application::assistant {
	variable TreeTimeout 60000
	array set Tree {token {} fen {} timer {} options {}}
}

proc ::application::assistant::DoPositionMoves {limit} {
	variable Tree
	variable TreeTimeout

	if {[string length $Tree(token)]} { return "error: a position search is already running" }
	if {[::scidb::game::query mainvariant?] ne "Normal"} {
		return "move statistics need standard chess"
	}

	# Without a tree database the active one becomes it, and stays: the tree
	# pane follows the switch with a search of its own, which would fail on a
	# base cleared again meanwhile.
	set base [::scidb::tree::get]
	if {![string length $base]} {
		lassign [ActiveBase] base _
		# the core refuses some bases (ChessBase formats, scratch bases), and a
		# tree subscriber may raise while the base is switched; what counts is the switch
		catch { ::scidb::tree::set $base }
		if {[::scidb::tree::get] ne $base} {
			return "error: no tree database is set, and the active database\
				[::util::databaseName $base no] cannot serve as one"
		}
	}

	set Tree(options) [TreeOptions]
	set Tree(fen) [::scidb::pos::fen]
	set Tree(limit) $limit
	set Tree(base) $base
	if {[catch { set done [::scidb::tree::update {*}$Tree(options)] }]} {
		# the tree pane was never built, so nobody receives the progress yet
		::scidb::tree::init ::application::assistant::TreeProgress {}
		if {[catch { set done [::scidb::tree::update {*}$Tree(options)] } err]} {
			return "error: $err"
		}
	}
	set Tree(token) [Later]
	if {$done} {
		after idle [namespace code TreeCollect]
	} else {
		trace add execution ::application::tree::ConfigSearchButton enter ::application::assistant::TreeButton
		set Tree(timer) [after $TreeTimeout [namespace code TreeTimedOut]]
	}
	return $Tree(token)
}


# The tree pane's settings, so its cache serves both.
proc ::application::assistant::TreeOptions {} {
	if {[info exists ::application::tree::Options(rating:type)]} {
		return [list $::application::tree::Options(rating:type) \
			[::application::tree::SearchMethod $::application::tree::Options(search:mode)] \
			$::application::tree::Options(search:variations)]
	}
	return {Elo exact 0}
}


proc ::application::assistant::TreeProgress {arg n} {
	if {$n == 255 || $n == 0} { after idle [namespace code [list TreeEnded $n]] }
}


# trace on ::application::tree::ConfigSearchButton: {ConfigSearchButton table Start|Stop}
proc ::application::assistant::TreeButton {cmd op} {
	if {[lindex $cmd 2] eq "Start"} { after idle [namespace code TreeCollect] }
}


proc ::application::assistant::TreeEnded {n} {
	variable Tree
	if {![string length $Tree(token)]} { return }
	if {$n == 0} {
		TreeDone "error: the search was interrupted (the database changed or the search was stopped)"
	} else {
		TreeCollect
	}
}


proc ::application::assistant::TreeTimedOut {} {
	variable Tree
	variable TreeTimeout
	set Tree(timer) {}
	TreeDone "error: the search in [::util::databaseName $Tree(base) no] did not finish within\
		[expr {$TreeTimeout/1000}] seconds; it goes on in the tree pane"
}


proc ::application::assistant::TreeCollect {} {
	variable Tree

	if {![string length $Tree(token)]} { return }
	if {[::scidb::pos::fen] ne $Tree(fen)} {
		TreeDone "error: the board moved during the search; ask again"
		return
	}
	if {[catch { ::scidb::tree::finish {*}$Tree(options) -sort 2 } state]} {
		TreeDone "error: $state"
		return
	}
	if {$state eq "null"} {
		TreeDone "error: the search was interrupted (the database changed or the search was stopped)"
		return
	}
	if {[catch { ::scidb::tree::describe } rows]} {
		TreeDone "error: $rows"
		return
	}
	TreeDone [FormatTree $rows $Tree(fen) $Tree(base) $Tree(limit)]
}


proc ::application::assistant::TreeCancel {} {
	variable Tree

	set Tree(token) {}
	if {[info exists Tree(timer)] && $Tree(timer) ne ""} {
		catch { after cancel $Tree(timer) }
		set Tree(timer) {}
	}
	catch { trace remove execution ::application::tree::ConfigSearchButton enter ::application::assistant::TreeButton }
	return
}


proc ::application::assistant::TreeDone {reply} {
	variable Tree

	set token $Tree(token)
	TreeCancel
	Resolve $token $reply
}


proc ::application::assistant::FormatTree {rows fen base limit} {
	set white [expr {[lindex $fen 1] eq "w"}]
	set side [expr {$white ? "White" : "Black"}]
	set total 0
	foreach row $rows { incr total [dict get $row frequency] }
	set name [::util::databaseName $base no]
	if {!$total} { return "no games in $name reach this position" }

	set rows [lsort -decreasing -command [namespace code CompareFrequency] $rows]
	set lines [list "$total games in $name reach this position; $side to move."]
	foreach row [lrange $rows 0 [expr {$limit - 1}]] {
		lassign [dict get $row result] w b d
		set n [dict get $row frequency]
		set line [format "%s: %d games (%.0f%%)" [Figurines [dict get $row move]] $n [expr {100.0*$n/$total}]]
		if {$w + $b + $d} {
			set score [expr {$white ? [Score $w $d $b] : [Score $b $d $w]}]
			append line [format ", %s scores %.0f%%, draws %.0f%%" $side $score [expr {100.0*$d/($w + $b + $d)}]]
		}
		if {[dict get $row averageRating]} { append line ", average Elo [dict get $row averageRating]" }
		if {[dict get $row lastYear]} { append line ", last played [dict get $row lastYear]" }
		if {[string length [dict get $row bestPlayer]]} {
			append line ", best player [dict get $row bestPlayer]"
			if {[dict get $row bestPlayerRating]} { append line " ([dict get $row bestPlayerRating])" }
		}
		lappend lines "  $line"
	}
	if {[llength $rows] > $limit} { lappend lines "  ... [expr {[llength $rows] - $limit}] more moves" }
	return [join $lines \n]
}


proc ::application::assistant::CompareFrequency {a b} {
	return [expr {[dict get $a frequency] - [dict get $b frequency]}]
}


proc ::application::assistant::DoDatabaseProperties {} {
	# Clipbase has properties too, although the file-database menu is hidden.
	# The assistant action is already logged and gated by runTool.
	return [::menu::DbProperties]
}


proc ::application::assistant::DoDatabaseSummary {} {
	lassign [ActiveBase] base variant
	set lines {}
	lappend lines "database: [::util::databaseName $base no] (variant $variant)"
	lappend lines "games: [::scidb::db::count games $base $variant], players: [::scidb::db::count players $base $variant]"

	set rows [lsort -integer -decreasing -index 1 [::scidb::db::ecoStats $base $variant]]
	if {![llength $rows]} { return [join $lines \n] }
	lassign {0 0 0 0} total white draws black
	foreach row $rows {
		lassign $row _ n w d b
		incr total $n; incr white $w; incr draws $d; incr black $b
	}
	lappend lines "games with an ECO code: $total -- [Results $white $draws $black]"
	lappend lines "most played openings:"
	foreach row [lrange $rows 0 9] {
		lassign $row eco n w d b
		lappend lines "  $eco [EcoName $eco $variant]: $n games -- [Results $w $d $b]"
	}
	return [join $lines \n]
}


proc ::application::assistant::DoDatabaseTrend {} {
	if {[llength [info commands ::ai::trend::narrate]] == 0} {
		return "error: the trend module is not available"
	}
	lassign [ActiveBase] base variant
	if {$base eq ""} { return "error: no active database" }
	set facts [::ai::trend::facts $base $variant]
	set token [Later]
	::ai::trend::narrate .application $facts \
		-done [namespace code [list DatabaseTrendDone $token]]
	return $token
}


proc ::application::assistant::DatabaseTrendDone {token result} {
	Resolve $token [dict get $result text]
}


proc ::application::assistant::DoSimilarGames {number limit} {
	if {[llength [info commands ::ai::similar::report]] == 0} {
		return "error: the similar-games module is not available"
	}
	lassign [ActiveBase] base variant
	if {$base eq ""} { return "error: no active database" }
	if {$number > [::scidb::db::count games $base $variant]} {
		return "error: the database has only [::scidb::db::count games $base $variant] games"
	}
	set token [Later]
	::ai::similar::report .application $base $variant [expr {$number - 1}] -limit $limit \
		-done [namespace code [list SimilarGamesDone $token]]
	return $token
}


proc ::application::assistant::SimilarGamesDone {token result} {
	Resolve $token [dict get $result text]
}


proc ::application::assistant::DoPlayerStats {name} {
	lassign [ActiveBase] base variant
	lassign [ResolvePlayer $base $variant $name] index name

	lassign [::scidb::db::get playerStats $base $variant $index] \
		dates elo games white black total openings
	lassign $dates first last
	lassign $elo eloMin eloMax
	set lines [list "$name: $games games, $first to $last"]
	if {$eloMax} { lappend lines "Elo: $eloMin to $eloMax" }
	foreach side {White Black total} stats [list $white $black $total] {
		lassign $stats win loss draw pct
		lappend lines [format "%s: %d wins, %d draws, %d losses, score %.1f%%" \
			$side $win $draw $loss [expr {$pct/100.0}]]
	}
	foreach side {White Black} rows $openings {
		if {![llength $rows]} { continue }
		lappend lines "most played with $side:"
		foreach row $rows {
			lassign $row count eco moves
			lappend lines "  $eco [EcoName $eco $variant] ($count games): [Figurines $moves]"
		}
	}
	return [join $lines \n]
}


proc ::application::assistant::DoOpeningScore {range player} {
	lassign [ActiveBase] base variant
	if {$variant ne "Normal"} { return "ECO codes exist only for standard chess, the active variant is $variant" }
	lassign $range from to
	set label [expr {$from eq $to ? "$from [EcoName $from $variant]" : "$from-$to"}]

	if {![string length $player]} {
		lassign [::scidb::db::openingScore $base $variant $from $to] games w d b
		if {!$games} { return "no games with $label" }
		return "$label: $games games -- [Results $w $d $b]"
	}

	lassign [ResolvePlayer $base $variant $player] index name
	lassign [::scidb::db::openingScore $base $variant $from $to $index] games white black
	if {!$games} { return "$name has no games with $label" }
	set lines [list "$name with $label: $games games"]
	foreach side {White Black} wdl [list $white $black] {
		lassign $wdl win draw loss
		set n [expr {$win + $draw + $loss}]
		if {!$n} { continue }
		lappend lines [format "with %s: %d wins, %d draws, %d losses, score %.1f%%" \
			$side $win $draw $loss [expr {100.0*($win + 0.5*$draw)/$n}]]
	}
	return [join $lines \n]
}


# How many lines of each colour, and how many games a line needs to count
# as one of the opponent's weak spots.
namespace eval ::application::assistant {
	variable PrepLines 8
	variable PrepWeakGames 3
	variable PrepGames 10
}

proc ::application::assistant::DoPrepareAgainst {name color} {
	variable PrepLines
	variable PrepWeakGames
	variable PrepGames

	lassign [ActiveBase] base variant
	if {$variant ne "Normal"} { return "opening preparation needs standard chess, the active variant is $variant" }
	lassign [ResolvePlayer $base $variant $name] index name
	lassign [::scidb::db::playerOpenings $base $variant $index] asWhite asBlack

	set lines [list "Preparing against $name"]
	foreach side {white black} rows [list $asWhite $asBlack] {
		if {[string length $color] && $side ne $color} { continue }
		set title [string totitle $side]
		if {![llength $rows]} {
			lappend lines "" "As $title: no games with an ECO code"
			continue
		}
		lassign {0 0 0 0} n w d l
		foreach row $rows {
			lassign $row _ g win draw loss
			incr n $g; incr w $win; incr d $draw; incr l $loss
		}
		lappend lines "" "As $title: $n games, [Wdl $w $d $l]"
		lappend lines "most played:"
		foreach row [lrange $rows 0 [expr {$PrepLines - 1}]] {
			lappend lines "  [OpeningLine $row $variant]"
		}
		# weak spots: lines they play often enough, scoring below their average
		set average [Score $w $d $l]
		set weak {}
		foreach row $rows {
			lassign $row _ g win draw loss
			if {$g >= $PrepWeakGames && [Score $win $draw $loss] < $average} { lappend weak $row }
		}
		set weak [lsort -command [namespace code CompareScore] $weak]
		if {[llength $weak]} {
			lappend lines "weakest (at least $PrepWeakGames games, below their average):"
			foreach row [lrange $weak 0 2] { lappend lines "  [OpeningLine $row $variant]" }
		}
	}

	set games [::scidb::db::playerGames $base $variant $index $PrepGames]
	if {[llength $games]} {
		lappend lines "" "latest games:"
		foreach game $games {
			lassign $game _ date side opponent elo result eco event
			set elo [expr {$elo ? " ($elo)" : ""}]
			lappend lines "  $date as $side vs $opponent$elo: $result $eco, $event"
		}
	}
	return [join $lines \n]
}


proc ::application::assistant::OpeningLine {row variant} {
	lassign $row eco games win draw loss
	return "$eco [EcoName $eco $variant]: $games games, [Wdl $win $draw $loss]"
}


proc ::application::assistant::Wdl {win draw loss} {
	return [format "+%d =%d -%d, score %.1f%%" $win $draw $loss [Score $win $draw $loss]]
}


proc ::application::assistant::Score {win draw loss} {
	set n [expr {$win + $draw + $loss}]
	return [expr {$n ? 100.0*($win + 0.5*$draw)/$n : 0.0}]
}


proc ::application::assistant::CompareScore {a b} {
	set sa [Score {*}[lrange $a 2 4]]
	set sb [Score {*}[lrange $b 2 4]]
	return [expr {$sa < $sb ? -1 : $sa > $sb}]
}
