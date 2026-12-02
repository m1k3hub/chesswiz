# ======================================================================
# ::application::assistant -- database search, CQL6 patterns, position finder, views, and repertoire check
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-search
}

namespace eval ::application::assistant {}

# --- search -----------------------------------------------------------
#
# The model fills in fixed fields; BuildQuery turns them into Scidb's search
# language (tcl_search.cpp), so no query text of the model's reaches it.

namespace eval ::application::assistant {
	variable SearchGames 10
	variable LastSearch {}
	variable LastSearchCriteria {}
}

proc ::application::assistant::DoSearchGames {criteria} {
	variable SearchGames
	variable LastSearch
	variable LastSearchCriteria

	lassign [ActiveBase] base variant
	lassign [BuildQuery $base $variant $criteria] query summary
	set view [::scidb::view::new $base $variant unused unused unused unused master slave]
	set rc [catch {
		lassign [SearchView $base $variant $view $criteria] query summary count
		set games {}
		for {set row 0} {$row < min($count, $SearchGames)} {incr row} {
			set number [::scidb::db::get gameNumber $base $variant $row $view]
			lappend games "#[expr {$number + 1}] [GameLine $number $base $variant]"
		}
	} err opts]
	catch { ::scidb::view::close $base $variant $view }
	if {$rc} { return -options $opts $err }

	set LastSearch [list $base $variant $query $summary]
	set LastSearchCriteria $criteria
	set lines [list "searched [::util::databaseName $base no] for: $summary" "$count [expr {$count == 1 ? "game" : "games"}] found"]
	if {$count} {
		lappend lines "first [llength $games] (game list unchanged; call show_search to display these matches):"
		foreach game $games { lappend lines "  $game" }
	}
	return [join $lines \n]
}


proc ::application::assistant::DoShowSearch {} {
	variable LastSearch
	variable LastSearchCriteria

	if {![llength $LastSearch]} { return "error: there is no search to show; call search_games first" }
	ForgetMatchPositions
	lassign $LastSearch base variant query summary
	if {$base ne [lindex [ActiveBase] 0]} {
		return "error: the last search was in [::util::databaseName $base no], which is no longer the active database"
	}
	if {$LastSearchCriteria ne ""} {
		SearchView $base $variant 0 $LastSearchCriteria
	} else { ::scidb::view::search $base $variant 0 null none $query }
	::application::switchTab database
	return "the game list shows the [::scidb::view::count games $base $variant 0] games of: $summary"
}


proc ::application::assistant::DoClearSearch {} {
	ForgetMatchPositions
	lassign [ActiveBase] base variant
	::scidb::view::search $base $variant 0 reset none
	return "the game list shows all [::scidb::view::count games $base $variant 0] games again"
}


# {query summary} for checked criteria.
proc ::application::assistant::BuildQuery {base variant criteria {includePattern 1}} {
	dict with criteria {}
	set common {}
	set summary {}

	if {$player ne ""} {
		lassign [ResolvePlayer $base $variant $player] index player
		set names [PlayerSpellings $base $variant $index $player]
		set other ""
		set otherNames {}
		if {$opponent ne ""} {
			lassign [ResolvePlayer $base $variant $opponent] otherIndex other
			set otherNames [PlayerSpellings $base $variant $otherIndex $other]
		}
		set sides {}
		foreach side {white black} {
			if {$color ne "any" && $color ne $side} { continue }
			set otherSide [expr {$side eq "white" ? "black" : "white"}]
			# resolved names are exact; a plain pattern (no wildcards) matches
			# exactly; every spelling of the player counts
			set terms [list [Combine OR [lmap n $names { list playername $side [GlobQuote $n] }]]]
			if {$other ne ""} {
				lappend terms [Combine OR [lmap n $otherNames { list playername $otherSide [GlobQuote $n] }]]
			}
			set won [expr {$side eq "white" ? "1-0" : "0-1"}]
			set lost [expr {$side eq "white" ? "0-1" : "1-0"}]
			switch -- $result {
				win  { lappend terms [list result $won] }
				loss { lappend terms [list result $lost] }
				draw { lappend terms [list result 1/2-1/2] }
			}
			lappend sides [Combine AND $terms]
		}
		lappend common [Combine OR $sides]
		set text "games of $player"
		if {[llength $names] > 1} {
			append text " (also as [join [lrange $names 1 3] {, }][expr {[llength $names] > 4 ? ", ..." : ""}])"
		}
		if {$color ne "any"} { append text " with $color" }
		if {$other ne ""} { append text " against $other" }
		if {$result ne ""} { append text ", [dict get {win won draw drawn loss lost} $result]" }
		lappend summary $text
	} elseif {$result ne ""} {
		lappend common [list result $result]
		lappend summary "result $result"
	}
	if {$eco ne ""} {
		lassign $eco ecoFrom ecoTo
		lappend common [list ecorange $ecoFrom $ecoTo]
		lappend summary [expr {$ecoFrom eq $ecoTo ? "ECO $ecoFrom" : "ECO $ecoFrom-$ecoTo"}]
	}
	if {$from ne "" || $to ne ""} {
		lappend common [list date [expr {$from ne "" ? $from : 1}] [expr {$to ne "" ? $to : 9999}]]
		if {$from eq ""} {
			lappend summary "until $to"
		} elseif {$to eq ""} {
			lappend summary "from $from"
		} else {
			lappend summary "from $from to $to"
		}
	}
	if {$event ne ""} {
		lappend common [list eventname [EventPattern $event]]
		lappend summary "event matching '$event'"
	}
	if {[info exists site] && $site ne ""} {
		lappend common [list sitename [EventPattern $site]]
		lappend summary "site matching '$site'"
	}
	if {$min_elo ne ""} {
		lappend common [list rating Elo average $min_elo-4000]
		lappend summary "average Elo at least $min_elo"
	}
	# (criteria saved before this field existed have no both_min_elo)
	if {[info exists both_min_elo] && $both_min_elo ne ""} {
		lappend common [list rating Elo both $both_min_elo-4000 $both_min_elo-4000]
		lappend summary "both players rated at least $both_min_elo"
	}
	# a position pattern last: its games are decoded, so the terms above
	# narrow them first
	if {[info exists pattern] && $pattern ne ""} {
		set p [::ai::search::pattern $pattern]
		# CQL 6.2-only patterns have no legacy template (SearchView refuses them
		# where CQL 6.2 cannot run)
		if {$includePattern && [dict get $p cql] ne ""} { lappend common [list cql [dict get $p cql]] }
		lappend summary "with [dict get $p label]"
	}
	return [list [Combine AND $common] [join $summary {; }]]
}

# Validated fields narrow the view first. The model supplies a library id;
# only application-owned templates reach the native CQL 6.2 engine.
proc ::application::assistant::SearchView {base variant view criteria {callback {}} {guard {}}} {
    set use6 [expr {$variant eq "Normal" && [dict exists $criteria pattern]
        && [dict get $criteria pattern] ne "" && [llength [info commands ::scidb::cql6::search]]
        && [::scidb::cql6::version] ne "cql6 stub 6.2"}]
    if {!$use6 && [dict exists $criteria pattern] && [dict get $criteria pattern] ne ""
        && [dict get [::ai::search::pattern [dict get $criteria pattern]] cql] eq ""} {
        error "the pattern '[dict get $criteria pattern]' can only be searched in standard chess databases"
    }
    lassign [BuildQuery $base $variant $criteria [expr {!$use6}]] query summary
    if {$query eq "AND"} {
        ::scidb::view::search $base $variant $view reset none
    } else { ::scidb::view::search $base $variant $view null none $query }
    if {$use6} {
        set finished [list ::application::assistant::PatternSearchFinished $base $variant $view $query $summary]
        if {$callback ne ""} {
            return [PatternRun $base $variant $view [dict get $criteria pattern] [list {*}$finished $callback $guard]]
        }
        # Assistant tools keep their return-value contract while the nested event
        # loop services GUI timers and native snapshot requests.
        variable PatternWaitSerial
        variable PatternWait
        if {![info exists PatternWaitSerial]} {set PatternWaitSerial 0}
        set token [incr PatternWaitSerial]
        PatternRun $base $variant $view [dict get $criteria pattern] \
            [list {*}$finished [list ::application::assistant::PatternSearchWait $token] {}]
        vwait [namespace current]::PatternWait($token)
        set result $PatternWait($token)
        unset PatternWait($token)
        if {![dict get $result ok]} {error [dict get $result error]}
        return [list $query $summary [dict get $result count]]
    }
    if {$callback ne ""} {
        after idle [list ::application::assistant::PatternSearchNotify $callback $guard \
            [dict create ok 1 query $query summary $summary count [::scidb::view::count games $base $variant $view]]]
        return {}
    }
    return [list $query $summary [::scidb::view::count games $base $variant $view]]
}

# Library pattern <id> over <view>: from the database's pattern index when it
# has a valid one; by updating an out-of-date index; on a big database whose
# view the other terms leave large, by building the index (all patterns in
# one pass cost about one scan); otherwise by scanning the view. <done> gets the CQL result either way.
# Returns the CQL job, "" when the index answers.
proc ::application::assistant::PatternRun {base variant view id done} {
    if {[llength [info commands ::ai::patternIndex::has]]} {
        if {[::ai::patternIndex::has $base $variant $id]} {
            after 0 [list ::application::assistant::PatternIndexed $base $variant $view $id $done [dict create ok 1]]
            return ""
        }
        # an out-of-date index is brought up to date (seconds for added games)
        if {[::ai::patternIndex::updatable $base $variant]
         || ([::ai::patternIndex::wanted $base $variant]
          && 2 * [::scidb::view::count games $base $variant $view] >= [::scidb::db::count games $base $variant])} {
            set job [::ai::patternIndex::build $base $variant \
                [list ::application::assistant::PatternIndexed $base $variant $view $id $done]]
            if {$job ne ""} { return $job }
        }
    }
    return [::scidb::cql6::search $base $variant [::ai::search::pattern6 $id] -view $view -compact 1 -command $done]
}
proc ::application::assistant::PatternIndexed {base variant view id done built} {
    if {[dict exists $built cancelled] && [dict get $built cancelled]} {
        uplevel #0 [list {*}$done [dict create ok 1 cancelled 1 matches {}]]
    } elseif {[dict get $built ok] && [::ai::patternIndex::has $base $variant $id]} {
        uplevel #0 [list {*}$done [dict create ok 1 cancelled 0 matches [::ai::patternIndex::lookup $base $variant $id]]]
    } else {
        ::scidb::cql6::search $base $variant [::ai::search::pattern6 $id] -view $view -compact 1 -command $done
    }
}
proc ::application::assistant::PatternSearchWait {token result} {
    variable PatternWait
    set PatternWait($token) $result
}
proc ::application::assistant::PatternSearchNotify {callback guard result} {
    if {$guard ne "" && ![uplevel #0 $guard]} {return}
    uplevel #0 [list {*}$callback $result]
}
proc ::application::assistant::PatternSearchFinished {base variant view query summary callback guard result} {
    if {$guard ne "" && ![uplevel #0 $guard]} {return}
    if {![dict get $result ok]} {
        set answer [dict create ok 0 error [dict get $result error]]
    } elseif {[dict get $result cancelled]} {
        set answer [dict create ok 0 error "Pattern search cancelled"]
    } elseif {[catch {
        set games [lmap {game ply} [dict get $result matches] {set game}]
        # an indexed answer covers the whole database: keep the view's games
        set count [::scidb::view::setGames $base $variant $view $games -intersect]
    } error]} {set answer [dict create ok 0 error $error]} else {
        set answer [dict create ok 1 query $query summary $summary count $count]
    }
    PatternSearchNotify $callback {} $answer
}


proc ::application::assistant::GlobQuote {text} {
	return [string map {* \\* ? \\? [ \\[ ] \\]} $text]
}


# One term stays itself; AND/OR need two or more.
proc ::application::assistant::Combine {op terms} {
	if {[llength $terms] == 1} { return [lindex $terms 0] }
	return [list $op {*}$terms]
}


proc ::application::assistant::GameLine {index base variant} {
	foreach pair [::scidb::db::get tags $index $base $variant] { dict set tags {*}$pair }
	foreach tag {Date White Black Result ECO Event} {
		set $tag [expr {[dict exists $tags $tag] ? [dict get $tags $tag] : "?"}]
	}
	return "$Date $White - $Black $Result $ECO, $Event"
}


# --- position finder (docs/ai/ASSISTANT_COVERAGE_MAP.md §5) ----------------------

# The header fields of a position search, checked as search_games checks
# them; {} when none is given.
proc ::application::assistant::HeaderCriteria {cargs} {
	set header [dict create pattern ""]
	foreach key {player color result opponent eco from to event min_elo both_min_elo} {
		if {[dict exists $cargs $key] && [string trim [dict get $cargs $key]] ni {"" any}} {
			dict set header $key [dict get $cargs $key]
		}
	}
	if {[dict size $header] == 1} { return {} }
	return [dict get [CheckArgs search_games $header] criteria]
}

namespace eval ::application::assistant {
	# {base variant {game ply ...}} of the last find_positions call
	variable LastPositions {}
	# {request cql fens} of the last find_positions call
	variable LastFind {}
	variable PositionSamples 3
	variable PositionsShown 10
	# milliseconds before a search stops with what it found
	variable ProbeBudget 30000
	variable SearchBudget 600000
}


proc ::application::assistant::DoFindPositions {request cql mode criteria} {
	variable Priv

	# models know little CQL; the reference makes the scripts right
	if {![info exists Priv(cqlHelp)] || !$Priv(cqlHelp)} {
		return "error: call cql_help first and write the script from its reference and examples; then call find_positions again"
	}
	# the tool description asks for the pattern expression only: add the header the parser needs
	if {![regexp {^\s*cql\s*\(} $cql]} { set cql "cql() $cql" }
	return [FindPositions $request $cql $mode $criteria]
}


# Positions like the one on the board: the application writes the script
# (tcl/ai-similar-positions.tcl), so no reference is needed.
proc ::application::assistant::DoFindSimilar {aspects tolerance colours mode criteria} {
	if {![llength [info commands ::ai::similar::script]]} {
		return "error: finding similar positions is not available in this build"
	}
	set fen [::scidb::pos::fen]
	set opts [list -aspects $aspects -tolerance $tolerance -colours $colours]
	if {[catch { ::ai::similar::script $fen {*}$opts } cql]} { return "error: $cql" }
	set what [::ai::similar::describe $fen {*}$opts]
	# the game on the board matches itself; leave it out
	set exclude -1
	catch {
		lassign [::scidb::game::link?] linkBase linkVariant linkIndex
		if {$linkBase eq [lindex [ActiveBase] 0] && $linkIndex >= 0} { set exclude $linkIndex }
	}
	set loosen "nothing else matches: offer a looser search, e.g. tolerance 1 or 2, or fewer aspects (pawns alone)"
	return [FindPositions "positions like the one on the board: $what" $cql $mode $criteria $exclude $loosen]
}


# <exclude> is a game index left out of the results (-1: none); <loosen>
# is what to tell the model when nothing matches.
proc ::application::assistant::FindPositions {request cql mode criteria {exclude -1} {loosen ""}} {
	variable PositionSamples
	variable ProbeBudget
	variable SearchBudget

	if {![llength [info commands ::scidb::cql6::search]] || [::scidb::cql6::version] eq "cql6 stub 6.2"} {
		return "error: the CQL 6.2 engine is not available in this build"
	}
	lassign [ActiveBase] base variant
	set view [::scidb::view::new $base $variant unused unused unused unused master slave]
	set summary "all games"
	if {[catch {
		if {[llength $criteria]} {
			lassign [BuildQuery $base $variant $criteria 0] query summary
			::scidb::view::search $base $variant $view null none $query
		} else {
			::scidb::view::search $base $variant $view reset none
		}
	} err]} {
		catch { ::scidb::view::close $base $variant $view }
		return "error: $err"
	}
	set narrowed [::scidb::view::count games $base $variant $view]
	if {$narrowed == 0} {
		catch { ::scidb::view::close $base $variant $view }
		return "no games of [::util::databaseName $base no] match the header fields ($summary); nothing was searched"
	}

	set token [Later]
	set sample [expr {$mode eq "sample"}]
	::ai::positions::search $base $variant $view $cql \
		[namespace code [list PositionsDone $token $base $variant $view $mode $request $cql $summary $narrowed $exclude $loosen]] \
		-max [expr {$sample ? $PositionSamples + ($exclude >= 0) : 0}] -budget [expr {$sample ? $ProbeBudget : $SearchBudget}]
	return $token
}


proc ::application::assistant::PositionsDone {token base variant view mode request cql summary narrowed exclude loosen result} {
	variable LastPositions
	variable PositionsShown

	catch { ::scidb::view::close $base $variant $view }
	if {![dict get $result ok]} {
		Resolve $token "error: CQL 6.2 did not run the script: [dict get $result error]\nFix the script and call find_positions again."
		return
	}
	variable LastFind
	set pairs {}
	foreach {game ply} [dict get $result matches] {
		if {$game != $exclude} { lappend pairs $game $ply }
	}
	variable PositionSamples
	if {$mode eq "sample"} { set pairs [lrange $pairs 0 [expr {2 * $PositionSamples - 1}]] }
	set complete [dict get $result complete]
	set LastPositions [list $base $variant $pairs]
	set found [expr {[llength $pairs] / 2}]
	set where "[::util::databaseName $base no], $summary ($narrowed games)"

	if {$mode eq "all"} {
		set games [lsort -integer -unique [lmap {game ply} $pairs { set game }]]
		if {[catch {
			::scidb::view::search $base $variant 0 reset none
			set count [::scidb::view::setGames $base $variant 0 $games]
			# a double-click in the game list opens a game at its match
			catch { ::gamestable::setPositionLookup ::application::assistant::MatchPosition }
			::application::switchTab database
		} err]} {
			Resolve $token "error: $err"
			return
		}
		set lines [list "searched $where for: $request" \
			"$count games with a matching position[expr {$complete ? "" : " (the search stopped early; there may be more)"}][expr {$exclude >= 0 ? " (the game on the board left out)" : ""}]" \
			"the game list shows them; a double-click opens a game at the matching position, and open_position N puts the Nth on the board there"]
	} else {
		set lines [list "searched $where for: $request"]
		if {!$found} {
			lappend lines [expr {$complete ? "no position matches" : "no match within the time limit; the script may be too strict or match nothing"}]
			if {$loosen ne ""} { lappend lines $loosen }
		} else {
			lappend lines "sample positions (the user sees them as diagrams in the Report pane):"
		}
	}

	set samples {}
	set i 0
	foreach {game ply} $pairs {
		if {[incr i] > $PositionsShown} { break }
		if {[catch { ::ai::positions::position $base $variant $game $ply } pos]} {
			lappend lines "  $i. game [expr {$game + 1}]: $pos"
			continue
		}
		set line [GameLine $game $base $variant]
		set at [expr {[dict get $pos move] ne "" ? "after [dict get $pos move]" : "at the start"}]
		lappend lines "  $i. $line, $at; FEN [dict get $pos fen]"
		lappend samples [list $line $at [dict get $pos fen]]
	}
	set LastFind [list $request $cql [lmap s $samples { lindex $s 2 }]]
	if {$mode eq "sample" && $found} {
		lappend lines "these are the positions the script matched, not yet confirmed to be what was asked for: do not say they show it. Ask the user to look at the diagrams and say whether they are what they meant; if not, fix the script. Call again with mode all only after the user agrees."
		catch { ShowPositions $request $cql $where $samples }
	}
	Resolve $token [join $lines \n]
}


# The game list's position lookup while it shows a find_positions result:
# the FEN of <number>'s first match, or "" (open at the start).
proc ::application::assistant::MatchPosition {base variant number} {
	variable LastPositions
	if {![llength $LastPositions]} { return "" }
	lassign $LastPositions lastBase lastVariant pairs
	if {$base ne $lastBase || $variant ne $lastVariant} { return "" }
	foreach {game ply} $pairs {
		if {$game == $number} {
			return [dict get [::ai::positions::position $base $variant $game $ply] fen]
		}
	}
	return ""
}


proc ::application::assistant::ForgetMatchPositions {} {
	catch { ::gamestable::setPositionLookup {} }
}


# The sample positions as diagrams, with the script, in the Report pane.
proc ::application::assistant::ShowPositions {request cql where samples} {
	set esc {& &amp; < &lt; > &gt; \" &quot;}
	set html "<html><body><h2>[string map $esc $request]</h2>"
	append html "<p>Searched $where with this position pattern script:</p><pre>[string map $esc $cql]</pre>"
	set n 0
	foreach sample $samples {
		lassign $sample line at fen
		set caption "[string map $esc $line], $at"
		if {[llength [info commands ::ai::diagram::html]]} {
			append html [::ai::diagram::html $fen -caption $caption]
		} else {
			append html "<p>$caption<br><tt>$fen</tt></p>"
		}
		# a click puts the game on the board at this position (app-report.tcl)
		append html "<p><a href=\"scidb-ai:open_position?index=[incr n]\">Open at this position</a></p>"
	}
	append html "</body></html>"
	::application::ai::showReport .application "Positions" $html
}


proc ::application::assistant::DoCqlHelp {} {
	variable Priv
	set Priv(cqlHelp) 1
	if {[llength [info commands ::ai::positions::patterns]]} {
		set own [::ai::positions::patterns]
		if {[llength $own]} {
			append mine "\n\nThe user's saved patterns (scripts the user has accepted):"
			foreach p $own {
				append mine "\n\nRequest: [dict get $p request] (saved as '[dict get $p name]')\n[dict get $p cql]"
			}
		}
	}
	if {[llength [info commands ::ai::cqlref::card]]} {
		set text [::ai::cqlref::card]
		foreach example [::ai::cqlref::examples] {
			lassign $example id request cql
			append text "\n\nRequest: $request\n$cql"
		}
		if {[info exists mine]} { append text $mine }
		return $text
	}
	# the vetted library as worked examples when the card is not there
	set text "Position pattern search: a script starts with cql() and is a filter run on every position; a game matches when some position passes."
	foreach id [::ai::search::patternIds] {
		set p [::ai::search::pattern $id]
		append text "\n\nRequest: [dict get $p description]\n[::ai::search::pattern6 $id]"
	}
	if {[info exists mine]} { append text $mine }
	return $text
}


proc ::application::assistant::DoSavePattern {name} {
	variable LastFind
	if {![llength $LastFind]} { return "error: there is no position search to save; call find_positions first" }
	lassign $LastFind request cql fens
	set n [::ai::positions::savePattern $name $request $cql $fens]
	return "saved as '$name'; the user now has $n saved pattern[expr {$n == 1 ? "" : "s"}]"
}


proc ::application::assistant::DoSaveWorkingSet {name} {
	lassign [ActiveBase] base variant
	if {[::scidb::view::count games $base $variant 0] == 0} { return "error: the game list shows no games" }
	if {$name eq ""} { set name selection }
	if {![::application::database::SaveFilteredViewAsWorkingSet .application $base $variant 0 assistant $name]} {
		return "the user did not save the working set"
	}
	return "the working set is saved next to [::util::databaseName $base no] and open in the database switcher"
}


proc ::application::assistant::DoAddToRepertoire {repertoire} {
	set variant [::application::database::currentVariant]
	set bases [::application::database::repertoireBases 0 $variant]
	if {![llength $bases]} {
		return "error: no writable repertoire database is open. Open one, or set a database's type with Database > Maintenance > Change Icon (choose an Openings type)."
	}
	if {$repertoire ne ""} {
		set bases [lmap b $bases { if {[string match -nocase "*$repertoire*" [::util::databaseName $b no]]} { set b } else continue }]
		if {![llength $bases]} { return "error: no open repertoire database matches '$repertoire'" }
	}
	if {[llength $bases] > 1} {
		return "error: several repertoires are open ([join [lmap b $bases { ::util::databaseName $b no }] {, }]); say which"
	}
	set base [lindex $bases 0]
	::application::database::saveCurrentLineToRepertoire .application $base
	return "the line is being added to [::util::databaseName $base no]; Chesswiz's save dialog shows it"
}


# Scidb's reports and dialogs, opened for the user (phase 3: the features
# that sit deep in right-click menus).
proc ::application::assistant::DoOpenView {kind name event} {
	lassign [ActiveBase] base variant
	set db [::util::databaseName $base no]
	switch -- $kind {
		player_card {
			lassign [ResolvePlayer $base $variant $name] index name
			lassign [FirstGame $base $variant [list playername white [GlobQuote $name]] \
				[list playername black [GlobQuote $name]]] game side
			if {$game < 0} { return "error: no game of $name in $db" }
			::playercard::show $base $variant $game $side
			return "the player card of $name is open"
		}
		prep_report {
			lassign [ResolvePlayer $base $variant $name] index name
			::application::database::player::OpenPrepReport .application $base $variant $index
			return "the preparation report on $name is open (its Dossier button opens the opponent dossier)"
		}
		crosstable {
			set view [::scidb::view::new $base $variant unused unused unused unused master slave]
			::scidb::view::search $base $variant $view null none [list eventname [EventPattern $event]]
			if {[::scidb::view::count games $base $variant $view] == 0} {
				catch { ::scidb::view::close $base $variant $view }
				return "error: no event matching '$event' in $db"
			}
			# the table keeps its own view; this one only names the event
			::crosstable::open .application $base $variant 0 $view game
			set title [lindex [::scidb::db::fetch eventInfo [::scidb::db::get gameNumber $base $variant 0 $view] $base $variant -card] 0]
			return "the crosstable of $title is open"
		}
		event_report {
			if {![llength [info commands ::ai::eventreport::report]]} {
				return "error: the event report is not available in this build"
			}
			set view [::scidb::view::new $base $variant unused unused unused unused master slave]
			set rc [catch {
				::scidb::view::search $base $variant $view null none [list eventname [EventPattern $event]]
				if {[::scidb::view::count games $base $variant $view] == 0} {
					error "no event matching '$event' in $db"
				}
				set title [lindex [::scidb::db::fetch eventInfo [::scidb::db::get gameNumber $base $variant 0 $view] $base $variant -card] 0]
				# reads the standings now; the narrative is written in the background
				::ai::eventreport::report .application $base $variant $view
			} err]
			catch { ::scidb::view::close $base $variant $view }
			if {$rc} { return "error: $err" }
			return "the report on $title (standings, leaders, upsets, told from the results) is opening in the Report pane"
		}
		opening_report {
			::application::database::ShowOpeningReport .application
			return "the opening report of the position on the board is open"
		}
		opening_prep {
			::application::database::ShowEcoStats .application $base $variant
			return "opening preparation for $db is open"
		}
		repertoire_report {
			if {[catch { ::application::database::OpenRepertoireReport .application $base $variant } err]} {
				return "error: $err"
			}
			return "the repertoire report of $db is open"
		}
		duplicates {
			::application::database::ShowDuplicates .application $base $variant
			return "the duplicate search for $db is open"
		}
		trend {
			if {[llength [info commands ::ai::trend::report]] == 0} {
				return "error: the trend report is not available in this build"
			}
			::ai::trend::report .application
			return "the opening trends of $db are opening in the Report pane"
		}
	}
}


# A name pattern for part of an event name.
proc ::application::assistant::EventPattern {text} {
	return "*[string trim $text]*"
}


# The first game matching one of <queries> (view search terms) and the side
# the first query that matched names: {index white|black}, or {-1 {}}.
proc ::application::assistant::FirstGame {base variant args} {
	set view [::scidb::view::new $base $variant unused unused unused unused master slave]
	set found {-1 {}}
	foreach query $args side {white black} {
		::scidb::view::search $base $variant $view null none $query
		if {[::scidb::view::count games $base $variant $view] > 0} {
			set found [list [::scidb::db::get gameNumber $base $variant 0 $view] $side]
			break
		}
	}
	catch { ::scidb::view::close $base $variant $view }
	return $found
}


# Compare ordered move tokens, not an unordered bag of squares. Move numbers,
# checks and annotations may differ; extra, reordered or invented moves may not.
proc ::application::assistant::MoveTokens {text} {
	regsub -all {\[[^\]\n]*\]|\{[^\}]*\}|;[^\n]*} $text { } text
	regsub -all {\m\d+\.(?:\.\.)?} $text { } text
	set tokens {}
	foreach word [regexp -all -inline {[^\s,]+} $text] {
		set word [string trim $word { .!?+#()}]
		if {[regexp {^(?:[KQRBN]?[a-h]?[1-8]?x?[a-h][1-8](?:=[QRBN])?|[a-h][1-8][a-h][1-8][qrbn]?|[O0]-[O0](?:-[O0])?)$} $word]} {
			lappend tokens [string map {0 O} $word]
		} else {
			# Preserve boundaries: prose cannot join separate move sequences.
			lappend tokens |
		}
	}
	return $tokens
}

proc ::application::assistant::MovesHaveSource {moves} {
	variable Priv
	if {[string trim $moves] eq ""} {return 1}
	set wanted [MoveTokens $moves]
	if {![llength $wanted] || "|" in $wanted} {return 0}
	set sources {}
	if {[info exists Priv(messages)]} {
		foreach message [lreverse $Priv(messages)] {
			set role [dict get $message role]
			if {$role in {user tool} && [dict exists $message content]} {
				lappend sources [dict get $message content]
			}
			if {$role eq "user"} break
		}
	}
	# Read directly, without inserting a new tool result or changing the game.
	catch {lappend sources [::scidb::game::toPGN modified -position [::scidb::game::current]]}
	# Unsaved scratch games need not be exportable. The native mainline query
	# also reads their moves without navigating the visible board.
	catch {
		set mainline {}
		foreach ply [::scidb::game::query mainline] {lappend mainline [lindex $ply 1]}
		lappend sources [join $mainline " "]
	}
	foreach source $sources {
		set available [MoveTokens $source]
		set length [llength $wanted]
		for {set i 0} {$i + $length <= [llength $available]} {incr i} {
			if {[lrange $available $i [expr {$i + $length - 1}]] eq $wanted} {return 1}
		}
	}
	return 0
}

proc ::application::assistant::FenHaveSource {fen} {
	variable Priv
	if {[string trim $fen] eq ""} {return 1}
	set sources [list [::scidb::pos::fen]]
	foreach position [::game::usedPositions?] {
		catch {lappend sources [::scidb::game::fen $position]}
		catch {lappend sources [::scidb::game::toPGN modified -position $position]}
	}
	if {[info exists Priv(messages)]} {
		foreach message [lreverse $Priv(messages)] {
			set role [dict get $message role]
			if {$role in {user tool} && [dict exists $message content]} {lappend sources [dict get $message content]}
			if {$role eq "user"} break
		}
	}
	catch {lappend sources [::scidb::game::toPGN modified -position [::scidb::game::current]]}
	foreach source $sources {
		if {[string first [string trim $fen] $source] >= 0} {return 1}
	}
	return 0
}

# A named opening's moves come from the ECO table, never from the model:
# the best line is the shortest one whose name has every word and whose
# moves reach 'after' (so "Najdorf, 6.Bg5" stops at 6.Bg5, not deep in a
# sideline). Moves in the name ("Najdorf 6.Bg5") count as 'after' too.
proc ::application::assistant::DoOpeningLine {name after} {
	set words {}
	foreach word [regexp -all -inline {[^\s,;:()]+} $name] {
		if {[llength [MoveTokens $word]] == 1 && [MoveTokens $word] ne "|"} {
			append after " $word"
		} elseif {[string tolower $word] ni {the a an of after with line variation defence defense opening}
				&& [string length $word] > 1} {
			lappend words $word
		}
	}
	if {![llength $words]} { error "give the opening's name, e.g. Najdorf" }
	if {[catch {::scidb::ai::ecoLines $words} rows]} { error "the opening table is not available: $rows" }
	if {![llength $rows]} {
		return "Chesswiz's opening table has no opening named \"[join $words]\"."
	}
	set wanted [MoveTokens $after]
	set best {}
	foreach row $rows {
		lassign $row code label moves
		set tokens [MoveTokens $moves]
		set at -1
		if {[llength $wanted]} {
			set n [llength $wanted]
			for {set i 0} {$i + $n <= [llength $tokens]} {incr i} {
				if {[lrange $tokens $i [expr {$i + $n - 1}]] eq $wanted} { set at $i; break }
			}
			if {$at < 0} continue
		}
		lappend best [list [llength $tokens] [string length $label] $code $label $moves]
	}
	if {![llength $best]} {
		return "No line of \"[join $words]\" in Chesswiz's opening table reaches [string trim $after]."
	}
	# lsort is stable: shortest line first, the shorter name among equals
	set best [lsort -integer -index 0 [lsort -integer -index 1 $best]]
	lassign [lindex $best 0] - - code label moves
	set out "$code $label: $moves"
	set others {}
	foreach row [lrange $best 1 end] {
		lassign $row - - c l m
		if {$m eq $moves} continue
		lappend others "$c $l: $m"
		if {[llength $others] == 4} break
	}
	if {[llength $others]} { append out "\nLonger lines in the table:\n[join $others \n]" }
	return $out
}

proc ::application::assistant::DoSetPosition {fen {moves ""}} {
	variable Priv
	set trusted [expr {[info exists Priv(scriptPosition)] && $Priv(scriptPosition)}]
	if {!$trusted && ![MovesHaveSource $moves]} {
		return -code error -errorcode {CHESSWIZ MOVES PROVENANCE} "moves must come from you or the database"
	}
	if {![llength [info commands ::ai::setup::position]]} {
		return "error: setting up a position is not available in this build"
	}
	if {[catch { ::ai::setup::position -fen $fen -moves $moves } result]} {
		return "error: $result; the board is unchanged"
	}
	::application::switchTab board
	set sans [dict get $result sans]
	set after [expr {[llength $sans] ? " after [llength $sans] half-moves (last [lindex $sans end])" : ""}]
	return "a new game is on the board$after; position [dict get $result fen]"
}


proc ::application::assistant::DoPane {action pane} {
	if {$action in {show hide}} {
		set shown [::menu::PaneChecked $pane]
		if {$action eq "show"} {
			if {![::menu::PaneOpenable $pane]} { return "error: [::menu::PaneReason $pane]" }
			# openPane raises/un-collapses an existing leaf without destroying
			# it. Presence alone does not mean a tab or collapsed pane is visible.
			set frame [::application::openPane [::menu::PaneLayoutUid $pane]]
			if {$frame eq ""} { return "error: the $pane pane could not be shown" }
			return "the $pane pane is [expr {$shown ? {already shown} : {shown}}]"
		}
		if {!$shown} { return "the $pane pane is already hidden" }
		set r [::menu::TogglePaneId $pane]
		if {[string match error:* $r]} { return $r }
		if {[::menu::PaneChecked $pane]} { return "error: the $pane pane could not be hidden" }
		return "the $pane pane is hidden"
	}
	::application::switchTab board
	set twm [::application::twm board]
	set frame [$twm leaf $pane]
	set floating {}
	# every floating window (the twm's own "floats" lists the hidden ones only);
	# undocking a pane twice crashes the twm, so this must be exact
	foreach w [::scidb::tk::twm floats $twm] {
		if {$pane in [::scidb::tk::twm leaves $twm $w]} {
			set floating $w
		}
	}
	if {$action in {maximise restore}} {
		if {$floating ne ""} { return "error: the $pane pane is a separate window; dock it first" }
		set frame [$twm leaf $pane]
		if {$action eq "restore"} {
			$twm zoom ""
			return "the board layout is restored"
		}
		if {[$twm zoomed] eq $frame} { return "the $pane pane is already maximised" }
		::application::TogglePaneZoom $frame $twm
		update
		if {[$twm zoomed] eq $frame} { return "the $pane pane is maximised" }
		return "error: the $pane pane cannot be maximised"
	}
	if {$action eq "dock"} {
		if {$floating eq ""} { return "the $pane pane is already docked in the main window" }
		::twm::Dock $twm $floating
		return "the $pane pane is docked in the main window"
	}
	if {$floating ne ""} { return "the $pane pane is already a separate window" }
	if {![$twm isundockable $pane]} { return "error: the $pane pane cannot be undocked" }
	::twm::Undock $twm $frame
	return "the $pane pane is now a separate window"
}


proc ::application::assistant::DoGotoMove {move after} {
	set ply [expr {2 * ($move - 1) + ($after eq "white" ? 1 : $after eq "black" ? 2 : 0)}]
	set plies [::scidb::game::query mainline]
	if {$ply > [llength $plies]} { return "error: requested move is beyond the current game's main line" }
	if {$ply == 0} {
		::scidb::game::go start
	} else {
		::scidb::game::go key [lindex $plies [expr {$ply - 1}] 0]
	}
	::application::switchTab board
	return [expr {$after eq "" ? "current game is before move $move" : "current game is after [string totitle $after]'s move $move"}]
}

proc ::application::assistant::DoOpenGame {number move after {player ""}} {
	lassign [ActiveBase] base variant
	if {$number eq ""} {
		if {[catch { LatestGame $base $variant $player } number]} { return "error: $number" }
	}
	set count [::scidb::db::count games $base $variant]
	if {$number > $count} { return "error: [::util::databaseName $base no] has $count games" }
	set index [expr {$number - 1}]
	::game::new .application -base $base -variant $variant -number $index
	set where "at the start"
	if {$move ne ""} {
		set ply [expr {2 * ($move - 1) + ($after eq "white" ? 1 : $after eq "black" ? 2 : 0)}]
		set plies [::scidb::game::query mainline]
		if {$ply > [llength $plies]} {
			return "error: game $number has only [expr {([llength $plies] + 1) / 2}] moves; it is on the board at the start"
		}
		# the key of a ply is the position after it
		if {$ply > 0} { ::scidb::game::go key [lindex $plies [expr {$ply - 1}] 0] }
		set where [expr {$after eq "" ? "before move $move" : "after [string totitle $after]'s move $move"}]
	}
	::application::switchTab board
	return "game $number ([GameLine $index $base $variant]) is on the board, $where"
}


# The number of <player>'s most recent game by date (the last in the
# database among games of the same date).
proc ::application::assistant::LatestGame {base variant player} {
	lassign [ResolvePlayer $base $variant $player] _ name
	set criteria [dict get [CheckArgs search_games [dict create player $name]] criteria]
	lassign [BuildQuery $base $variant $criteria] query
	set view [::scidb::view::new $base $variant unused unused unused unused master slave]
	set best ""
	set bestDate ""
	set rc [catch {
		::scidb::view::search $base $variant $view null none $query
		set count [::scidb::view::count games $base $variant $view]
		for {set row 0} {$row < $count} {incr row} {
			set number [::scidb::db::get gameNumber $base $variant $row $view]
			set date ""
			foreach pair [::scidb::db::get tags $number $base $variant] {
				if {[lindex $pair 0] eq "Date"} { set date [lindex $pair 1] ; break }
			}
			# "????.??.??" sorts first; ties go to the later game
			if {$best eq "" || [string compare $date $bestDate] >= 0} {
				set best $number
				set bestDate $date
			}
		}
	} err]
	catch { ::scidb::view::close $base $variant $view }
	if {$rc} { error $err }
	if {$best eq ""} { error "no games of $name in [::util::databaseName $base no]" }
	# gameNumber is 0-based, the tools count from 1
	return [expr {$best + 1}]
}


proc ::application::assistant::DoOpenPosition {index} {
	variable LastPositions

	if {![llength $LastPositions]} { return "error: there is no find_positions result; call find_positions first" }
	lassign $LastPositions base variant pairs
	if {$index > [llength $pairs] / 2} { return "error: the last search found [expr {[llength $pairs] / 2}] positions" }
	set game [lindex $pairs [expr {2 * ($index - 1)}]]
	set ply [lindex $pairs [expr {2 * ($index - 1) + 1}]]
	::game::new .application -base $base -variant $variant -number $game
	# A previously open game may still be at its last visited move.
	::scidb::game::go start
	set plies [::scidb::game::query mainline]
	if {$ply > 0 && $ply <= [llength $plies]} {
		# the key of a ply is the position after it
		::scidb::game::go key [lindex $plies [expr {$ply - 1}] 0]
	}
	::application::switchTab board
	return "game [expr {$game + 1}] ([GameLine $game $base $variant]) is on the board at the position"
}


# --- repertoire check, by ECO code --------------------------------------

namespace eval ::application::assistant {
	variable RepLines 8
}

proc ::application::assistant::DoRepertoireCheck {repertoire player color} {
	variable PrepWeakGames
	variable RepLines

	lassign [ActiveBase] base variant
	if {$variant ne "Normal"} { return "the repertoire check needs standard chess, the active variant is $variant" }
	set rep [FindRepertoire $repertoire]
	set type [::scidb::db::get type $rep]
	set side [dict get {OpeningsWhite white OpeningsBlack black Openings ""} $type]
	if {[string length $color]} { set side $color }
	if {![string length $side]} {
		error "[::util::databaseName $rep no] holds both colours: say which side to check (color)"
	}

	# the repertoire's lines by ECO code
	array set lines {}
	foreach row [::scidb::db::ecoStats $rep $variant] {
		lassign $row eco n
		if {$eco ne "?"} { set lines([string range $eco 0 2]) $n }
	}
	if {![array size lines]} { return "[::util::databaseName $rep no] has no games with an ECO code" }

	# practice, from the repertoire's side: {eco games win draw loss}
	if {[string length $player]} {
		lassign [ResolvePlayer $base $variant $player] index who
		lassign [::scidb::db::playerOpenings $base $variant $index] asWhite asBlack
		set rows [expr {$side eq "white" ? $asWhite : $asBlack}]
		set source "$who's games as [string totitle $side]"
	} else {
		if {$base eq $rep} { error "the repertoire is the active database: open the games to check it against, or name a player" }
		set rows {}
		foreach row [::scidb::db::ecoStats $base $variant] {
			lassign $row eco n w d b
			if {$eco eq "?"} { continue }
			lappend rows [expr {$side eq "white" ? [list $eco $n $w $d $b] : [list $eco $n $b $d $w]}]
		}
		set rows [lsort -integer -decreasing -index 1 $rows]
		set source "all games, from [string totitle $side]'s side"
	}

	lassign {0 0 0 0} n w d l
	foreach row $rows {
		lassign $row _ g win draw loss
		incr n $g; incr w $win; incr d $draw; incr l $loss
	}
	set out [list "Repertoire [::util::databaseName $rep no] ([string totitle $side]): [array size lines] ECO codes"]
	lappend out "Checked against $source in [::util::databaseName $base no]: $n games, [Wdl $w $d $l]"
	if {!$n} { return [join $out \n] }
	set average [Score $w $d $l]

	set weak {}
	set gaps {}
	set reached {}
	foreach row $rows {
		lassign $row eco g win draw loss
		if {[info exists lines($eco)]} {
			lappend reached $eco
			if {$g >= $PrepWeakGames && [Score $win $draw $loss] < $average} { lappend weak $row }
		} elseif {$g >= $PrepWeakGames} {
			lappend gaps $row
		}
	}
	set weak [lsort -command [namespace code CompareScore] $weak]

	lappend out "" "Covered, but scoring below the average of [format %.1f $average]%:"
	if {[llength $weak]} {
		foreach row [lrange $weak 0 [expr {$RepLines - 1}]] { lappend out "  [OpeningLine $row $variant]" }
	} else {
		lappend out "  none (with at least $PrepWeakGames games)"
	}
	lappend out "" "Not covered, but reached in at least $PrepWeakGames games:"
	if {[llength $gaps]} {
		foreach row [lrange $gaps 0 [expr {$RepLines - 1}]] { lappend out "  [OpeningLine $row $variant]" }
		if {[llength $gaps] > $RepLines} { lappend out "  ... [expr {[llength $gaps] - $RepLines}] more" }
	} else {
		lappend out "  none"
	}
	set unused [lsort [lmap eco [array names lines] { if {$eco in $reached} continue; set eco }]]
	lappend out "" "In the repertoire, never reached:"
	if {[llength $unused]} {
		foreach eco [lrange $unused 0 [expr {2*$RepLines - 1}]] { lappend out "  $eco [EcoName $eco $variant]" }
		if {[llength $unused] > 2*$RepLines} { lappend out "  ... [expr {[llength $unused] - 2*$RepLines}] more" }
	} else {
		lappend out "  none"
	}
	lappend out "" "(ECO codes only: one code spans many lines, so this finds regions to look at, not moves.)"
	return [join $out \n]
}


# The open repertoire database meant by <text>, or the only one.
proc ::application::assistant::FindRepertoire {text} {
	set bases {}
	foreach base [::scidb::tree::list] {
		if {[catch { ::scidb::db::get type $base } type]} { continue }
		if {$type in {Openings OpeningsWhite OpeningsBlack}} { lappend bases $base }
	}
	if {![llength $bases]} {
		error "no repertoire is open: open a database of type Openings, Openings White or Openings Black"
	}
	if {[string length $text]} {
		set bases [lmap b $bases {
			if {[string first [string tolower $text] [string tolower [::util::databaseName $b no]]] < 0} continue
			set b
		}]
		if {![llength $bases]} { error "no open repertoire matches '$text'" }
	}
	if {[llength $bases] > 1} {
		error "several repertoires are open, say which: [join [lmap b $bases { ::util::databaseName $b no }] {, }]"
	}
	return [lindex $bases 0]
}


# Returns {index name} of the player meant by <text>: an exact (case-insensitive)
# name, or the only one containing it. Otherwise the candidates are raised, so
# the model can ask again with an exact name.
proc ::application::assistant::ResolvePlayer {base variant text} {
	set found [::scidb::db::findPlayers $base $variant $text 11]
	foreach row $found {
		if {[string equal -nocase [lindex $row 1] $text]} { return [lrange $row 0 1] }
	}
	# spellings of one player ("Ivanchuk, Vassily", "Ivanchuk, V") are one
	# candidate: the one with the most games stands for them (BuildQuery
	# searches them all)
	set seen {}
	set rows {}
	foreach row $found {
		set identity [lindex $row 4]
		if {$identity ne ""} {
			if {[dict exists $seen $identity]} { continue }
			dict set seen $identity 1
		}
		lappend rows $row
	}
	set found $rows
	if {[llength $found] == 1} { return [lrange [lindex $found 0] 0 1] }
	if {![llength $found]} { error "no player matching '$text' in [::util::databaseName $base no]" }

	# Several candidates: the database already found them, so let the
	# classifier pick which one the text names and copy that row
	# (pre-parsed value extraction, never generation). On any abstention the
	# error below is today's behaviour.
	set picked [::application::assistant::SelectPlayer $text $found]
	if {$picked ne ""} { return $picked }

	set names {}
	foreach row [lrange $found 0 9] {
		lassign $row _ name games
		lappend names "$name ($games games)"
	}
	if {[llength $found] > 10} { lappend names "..." }
	error "several players match '$text', call again with one exact name: [join $names {; }]"
}


# The database's spellings of player <index> (<name>), linked to one entry of
# the rating lists; <name> alone when there is no such command or link.
proc ::application::assistant::PlayerSpellings {base variant index name} {
	if {[catch { ::scidb::db::playerSpellings $base $variant $index } names] || ![llength $names]} {
		return [list $name]
	}
	# the resolved name first
	return [linsert [lsearch -all -inline -not -exact $names $name] 0 $name]
}


# The classifier picks which database candidate the request names, from the
# rows ::scidb::db::findPlayers already returned. Returns the {index name}
# row, or "" when it cannot (no classifier, low confidence, or "none"). The
# candidate names ARE the choice options, so the pick is always a real
# database entry. The gate is 0.75, not 0.6: on a labelled set
# (docs/ai/TYPESAFE_COOKBOOK_REVIEW.md), 0.75 commits every disambiguating query at
# 100% accuracy and abstains on every ambiguous bare surname, where 0.6
# committed a guess; any abstention falls back to the error below.
proc ::application::assistant::SelectPlayer {text found} {
	if {[llength [info commands ::ai::systemone::chooseSync]] == 0} { return "" }

	set criteria {}
	foreach row $found {
		lassign $row _ name games
		dict set criteria $name "the database player [list $name] ($games games)"
	}
	dict set criteria none "the text does not name any of these players"

	set question [dict create type choice \
		instructions "Which database player does the request name? Answer none if it names no player." \
		criteria $criteria]

	set label [::ai::systemone::chooseSync player $text $question -threshold 0.75]
	if {$label eq "" || $label eq "none"} { return "" }
	foreach row $found {
		if {[lindex $row 1] eq $label} { return [lrange $row 0 1] }
	}
	return ""
}


proc ::application::assistant::EcoName {eco variant} {
	set parts [lassign [::scidb::misc::lookup opening $eco $variant] long short]
	set name [::mc::translateEco [expr {[string length $short] ? $short : $long}]]
	foreach part $parts {
		if {[string length $part]} { append name ", " [::mc::translateEco $part] }
	}
	return $name
}


proc ::application::assistant::Results {white draws black} {
	set n [expr {$white + $draws + $black}]
	if {!$n} { return "no results" }
	return [format "white wins %d, draws %d, black wins %d (white scores %.1f%%)" \
		$white $draws $black [expr {100.0*($white + 0.5*$draws)/$n}]]
}


# SAN with piece letters: the model reads "Nf3" better than the figurine "♘f3".
proc ::application::assistant::Figurines {moves} {
	return [string map {\u2654 K \u2655 Q \u2656 R \u2657 B \u2658 N \u265a K \u265b Q \u265c R \u265d B \u265e N} $moves]
}
