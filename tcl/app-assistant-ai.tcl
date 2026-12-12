# ======================================================================
# ::application::assistant -- downloads, game analysis workflows, voice, and classifier status
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-ai
}

namespace eval ::application::assistant {}

# ----------------------------------------------------------------------
# Download games from the internet (see ::application::download). The
# download runs in the background; the reply is resolved when it is done.
# ----------------------------------------------------------------------
proc ::application::assistant::DoSearchTournaments {query} {
	if {[llength [info commands ::application::download::searchBroadcasts]] == 0} {
		return "error: tournament search is not available"
	}
	set token [Later]
	if {[catch {
		::application::download::searchBroadcasts $query \
			[namespace code [list SearchTournamentsDone $token]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: $err"]
	}
	return $token
}


proc ::application::assistant::SearchTournamentsDone {token res} {
	if {![dict get $res ok]} {
		catch { Resolve $token "error: [dict get $res error]" }
		return
	}
	set items [dict get $res results]
	set q [dict get $res query]
	set fb [expr {[dict exists $res fallback] && [dict get $res fallback]}]
	if {![llength $items]} {
		catch { ResolveOrDefer $token "No Lichess Broadcast tournaments found matching \"$q\". You can still download recent master games via TWIC (download_games source=twic) or any direct PGN URL." }
		return
	}
	set lines {}
	if {$fb} {
		lappend lines "No exact broadcast matched \"[dict get $res origQuery]\" yet; closest Lichess Broadcasts for \"$q\":"
	} else {
		lappend lines "Lichess Broadcast tournaments matching \"$q\":"
	}
	foreach it $items {
		set line "- [dict get $it name] (id: [dict get $it id])"
		if {[dict get $it players] ne ""} { append line " — [dict get $it players]" }
		append line " | [dict get $it url]"
		lappend lines $line
	}
	lappend lines "Use download_games(source=\"broadcast\", broadcast=\"<id>\") to import any of these tournaments."
	catch { ResolveOrDefer $token [join $lines "\n"] }
}


proc ::application::assistant::DoDownloadGames {source issues lichess url {site Chess.com} {player ""} {months 1} {broadcast ""} {query ""}} {
	if {[llength [info commands ::application::download::run]] == 0} {
		return "error: the download module is not available"
	}
	set base [::scidb::db::get name]
	set token [Later]
	if {$source eq "tournament"} {
		if {[catch {
			::application::download::searchBroadcasts $query \
				[namespace code [list TournamentDownloadFound $token $base]]
		} err]} {
			after 0 [list ::application::assistant::Resolve $token "error: $err"]
		}
		return $token
	}
	if {[catch {
		::application::download::run $base \
			[list -source $source -issues $issues -lichess $lichess -url $url \
				-site $site -player $player -months $months -broadcast $broadcast] \
			[namespace code [list DownloadGamesDone $token $base]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: $err"]
	}
	return $token
}


proc ::application::assistant::TournamentDownloadFound {token base res} {
	if {![dict get $res ok]} {
		catch { ResolveOrDefer $token "error: [dict get $res error]" }
		return
	}
	set items [dict get $res results]
	set fb [expr {[dict exists $res fallback] && [dict get $res fallback]}]
	if {![llength $items]} {
		catch { ResolveOrDefer $token "No Lichess Broadcast tournament found matching \"[dict get $res query]\". Try download_games(source=\"twic\") for recent master events, or pass a direct PGN URL." }
		return
	}
	if {$fb} {
		# Year didn't match exactly — report closest broadcasts so the model/user can pick!
		SearchTournamentsDone $token $res
		return
	}
	set top [lindex $items 0]
	set id [dict get $top id]
	set name [dict get $top name]
	if {[catch {
		::application::download::run $base \
			[list -source broadcast -broadcast $id] \
			[namespace code [list TournamentBroadcastDone $token $base $name $id]]
	} err]} {
		catch { ResolveOrDefer $token "error: $err" }
	}
}


proc ::application::assistant::TournamentBroadcastDone {token base name id result} {
	if {[dict get $result ok]} {
		set imported [expr {[dict exists $result imported] ? [dict get $result imported] : [dict get $result files]}]
		set reply "downloaded and imported \"$name\" (Lichess broadcast $id, $imported game(s)) into [::util::databaseName $base]"
	} else {
		set reply "error downloading \"$name\": [dict get $result error]"
	}
	catch { ResolveOrDefer $token $reply }
}


proc ::application::assistant::DownloadGamesDone {token base result} {
	if {[dict get $result ok]} {
		set reply "downloaded and imported [dict get $result files] file(s) into [::util::databaseName $base]"
	} else {
		set reply "error: [dict get $result error]"
	}
	catch { ResolveOrDefer $token $reply }
	return
}


proc ::application::assistant::DoUpdatePlayerData {} {
	if {[llength [info commands ::playerdata::updateFide]] == 0} {
		return "error: updating the player data is not available"
	}
	set token [Later]
	# the confirmation above was the user's go-ahead
	if {[catch {
		::playerdata::updateFide .application -confirm 0 -done [namespace code [list PlayerDataDone $token]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: $err"]
	}
	return $token
}


proc ::application::assistant::PlayerDataDone {token result} {
	if {[dict get $result ok]} {
		set reply "installed FIDE's current rating list: [dict get $result players] players kept of [dict get $result read]"
	} else {
		set reply "error: [dict get $result error]"
	}
	catch { Resolve $token $reply }
	return
}


# Put <text> into the entry, for the voice assistant's review mode.
proc ::application::assistant::SetEntry {text} {
	variable Priv

	if {![winfo exists $Priv(entry)]} { return 0 }
	$Priv(entry) delete 0 end
	$Priv(entry) insert 0 $text
	focus $Priv(entry)
	return 1
}


# ----------------------------------------------------------------------
# Explain the result with a bounded, read-only engine pass.
# ----------------------------------------------------------------------
# Snapshot the mainline; all subsequent work uses FENs, never game navigation
# or a scratch game slot. One timed search per position, shared by neighbours.
proc ::application::assistant::DoExplainGameResult {side} {
	variable ResultPass
	if {[info exists ResultPass(token)] && $ResultPass(token) ne ""} {
		return "error: a game result analysis is already running"
	}
	if {[set err [EngineReady]] ne ""} { return $err }
	set plies [::scidb::game::query mainline]
	if {![llength $plies]} { return "error: there are no moves in this game" }
	if {[::scidb::game::query variant?] ne "Normal"} {
		return "error: quick result analysis currently supports standard chess only"
	}
	set result "*"
	foreach tag [::scidb::game::tags [::scidb::game::current]] {
		if {[lindex $tag 0] eq "Result"} { set result [lindex $tag 1] }
	}
	if {$side eq "auto"} {
		switch -- $result {
			0-1 { set side white }
			1-0 { set side black }
			default { set side both }
		}
	}
	set positions {}
	foreach ply $plies { lappend positions [lindex $ply 2] }
	lassign [lindex $plies end] _ san fen
	set facts [::scidb::ai::moveFacts $san $fen]
	if {![regexp {"fenAfter":"([^"]+)"} $facts -> last]} {
		return "error: could not read the game's final position"
	}
	lappend positions $last
	set token [Later]
	array set ResultPass [list token $token plies $plies positions $positions \
		index 0 scores {} side $side result $result \
		ms [expr {min(200, max(1, 20000 / [llength $positions]))}] \
		deadline [expr {[clock milliseconds] + 25000}]]
	after 0 [namespace code ResultPassNext]
	return $token
}

proc ::application::assistant::ResultPassNext {} {
	variable ResultPass
	if {[catch {ResultPassNextImpl} err]} {
		if {[info exists ResultPass(token)] && $ResultPass(token) ne ""} {
			ResultPassDone "Analysis stopped: $err"
		}
	}
}

proc ::application::assistant::ResultPassNextImpl {} {
	variable ResultPass
	variable Priv
	set token $ResultPass(token)
	# A cleared/closed conversation must not resume an obsolete request.
	if {![info exists Priv(pending)] || [lindex $Priv(pending) 0] ne $token} {
		set ResultPass(token) ""
		return
	}
	set i $ResultPass(index)
	if {$i >= [llength $ResultPass(positions)] || [clock milliseconds] >= $ResultPass(deadline)} {
		ResultPassDone
		return
	}
	if {$i % 10 == 0} {
		Append tool "Finding turning points: position [expr {$i + 1}] of [llength $ResultPass(positions)]..."
	}
	set fen [lindex $ResultPass(positions) $i]
	if {[catch {::ai::engine::evaluate $fen -multipv 1 -movetime $ResultPass(ms) -timeout 3000} score]} {
		ResultPassDone "Engine stopped: $score"
		return
	}
	lappend ResultPass(scores) $score
	incr ResultPass(index)
	after 1 [namespace code ResultPassNext]
}

proc ::application::assistant::ResultPassDone {{error ""}} {
	variable ResultPass
	set token $ResultPass(token)
	set ResultPass(token) ""
	if {[catch {ResultPassSummary $ResultPass(plies) $ResultPass(scores) \
		$ResultPass(side) $ResultPass(result) $ResultPass(ms)} reply]} {
		set reply "error: could not summarize the engine pass: $reply"
	}
	if {$error ne ""} { append reply "\n$error" }
	Resolve $token $reply
}

# Arithmetic only: rank drops from the mover's perspective; show actual cp
# or mate scores with an explicitly stated White perspective to the reader.
proc ::application::assistant::ResultPassSummary {plies scores side result ms} {
	variable ResultProseInstructions
	set rows {}
	set count [expr {max(0, min([llength $plies], [llength $scores] - 1))}]
	for {set i 0} {$i < $count} {incr i} {
		lassign [lindex $plies $i] key san fen
		set colour [expr {[lindex $fen 1] eq "w" ? "white" : "black"}]
		if {$side ne "both" && $colour ne $side} { continue }
		set before [lindex $scores $i]
		set after [lindex $scores [expr {$i + 1}]]
		set loss [expr {[dict get $before cpl] + [dict get $after cpl]}]
		if {$loss <= 0} { continue }
		set best [dict get $before bestMove]
		set better [EngineLine $fen [list $best] 1]
		# The played move was the recommendation: shallow searches disagree,
		# so that drop cannot substantiate a better-move claim.
		if {[catch {::scidb::ai::moveFacts $san $fen} facts]
		 || ![regexp {"uci":"([^"]+)"} $facts -> played]
		 || $best eq $played} { continue }
		set number [lindex $fen 5]
		set dots [expr {$colour eq "white" ? "." : "..."}]
		set afterFen [dict get $after fen]
		set b [EngineScore $fen [dict get $before kind] [dict get $before value]]
		set a [EngineScore $afterFen [dict get $after kind] [dict get $after value]]
		set pv [EngineLine $fen [dict get $before pv] 5]
		set bw [EvalToWords $fen [dict get $before kind] [dict get $before value] $colour]
		set aw [EvalToWords $afterFen [dict get $after kind] [dict get $after value] $colour]
		set coaching "The clearest setback in this quick look was $number$dots$san: [string totitle $colour]'s position went from $bw to $aw."
		if {$bw eq $aw} {
			set coaching "The clearest setback in this quick look was $number$dots$san, making [string totitle $colour]'s position harder to play."
		}
		if {$better ne ""} { append coaching " The engine preferred $better." }
		set wasLosing [expr {$bw in {losing {facing a forced mate} checkmated}}]
		set nowLosing [expr {$aw in {losing {facing a forced mate} checkmated}}]
		lappend rows [list $loss "$number$dots$san ($colour): evaluation $b -> $a; better was $better. Engine continuation: $pv." $coaching "$number$dots$san" [expr {!$wasLosing && $nowLosing}] $i]
	}
	set reply "Quick [::ai::engine::label] analysis: result $result; studying $side. Evaluations are in pawns from White's perspective (+ favours White, - favours Black; # means mate). Short searches of $ms ms per position are estimates."
	if {$side eq "both"} { append reply " No losing side is recorded; these are drops by either side." }
	append reply "\nAnalyzed $count of [llength $plies] plies."
	if {$count < [llength $plies]} { append reply " Partial pass: later turning points may be missing." }
	set rows [lrange [lsort -real -decreasing -index 0 $rows] 0 2]
	if {![llength $rows]} {
		append reply "\nNo clear evaluation drop with a better alternative was found in this quick pass; the result alone does not establish the cause of the loss."
	} else {
		append reply "\nLargest evaluation drops (the first is the main candidate for the turning point):"
		foreach row $rows { append reply "\n[lindex $row 1]" }
	}
	append reply "\nThe game was not modified."
	if {[llength $rows]} {
		# Keep the ranked evidence unchanged; for coaching prefer the first
		# reported move that crossed into a losing position.
		set focus [lindex $rows 0]
		set turningIndex [llength $plies]
		foreach row $rows {
			if {[lindex $row 4] && [lindex $row 5] < $turningIndex} {
				set focus $row
				set turningIndex [lindex $row 5]
			}
		}
		set coaching [lindex $focus 2]
		if {$count < [llength $plies]} {
			append coaching " This look was incomplete, so a later turning point may be missing."
		} elseif {$side eq "both"} {
			append coaching " There is no recorded loser in this game."
		} else {
			append coaching " This quick look doesn't show exactly why the move was costly."
		}
		append coaching " I can show you the position before [lindex $focus 3]."
	} else {
		set coaching "I couldn't find a clear turning point with a better alternative in this quick look."
		if {$count < [llength $plies]} {
			append coaching " The analysis was incomplete, so it may have missed the key moment."
		}
		if {$side eq "both"} { append coaching " There is no recorded loser in this game." }
		append coaching " I can take a closer look at a position you choose."
	}
	append reply "\nCoaching summary: $coaching\nPresentation instructions: $ResultProseInstructions"
	return $reply
}


# Annotate writes into the selected game; asynchronous prose drafting uses
# its own provider settings, restored before AnnotateGameDone resumes chat.
proc ::application::assistant::DoAnnotateGame {prose marks depth max_plies {from_move ""} {to_move ""}} {
	if {[llength [info commands ::ai::annotate::annotate]] == 0} {
		return "error: the annotation module is not available"
	}
	if {[::ai::annotate::running?]} {
		return "error: an annotation run is already in progress"
	}
	set token [Later]
	if {[catch {
		set started [::ai::annotate::annotate .application \
			-prose $prose -marks $marks -depth $depth -maxPlies $max_plies \
			-from [expr {$from_move eq "" ? 0 : 2 * ($from_move - 1)}] \
			-to [expr {$to_move eq "" ? "end" : 2 * $to_move - 1}] \
			-progress [namespace code AnnotationProgress] \
			-done [namespace code [list AnnotateGameDone $token]]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: $err"]
		return $token
	}
	if {!$started} { return "error: the annotation request could not start" }
	return $token
}


proc ::application::assistant::AnnotationProgress {text} {
	Append tool $text
}

proc ::application::assistant::AnnotateGameDone {token result} {
	set reply [dict get $result summary]
	if {[dict get $result written]} {
		append reply "; the game is modified -- save it to keep the comments"
	}
	catch { Resolve $token $reply }
	return
}


# ----------------------------------------------------------------------
# Opponent brief.
# ----------------------------------------------------------------------
proc ::application::assistant::DoOpponentBrief {name colour download prose} {
	variable Priv
	variable mc
	if {[llength [info commands ::ai::brief::build]] == 0} {
		return "error: the brief module is not available"
	}
	# downloading adds games to the active database: ask, as download_games does
	set note ""
	if {$download} {
		set confirm [expr {[llength $Priv(reqconfirm)] ? $Priv(reqconfirm) : $Priv(confirm)}]
		if {![{*}$confirm "download the latest TWIC games into the active database for the brief"]} {
			set download 0
			set note " (without downloading: the user declined)"
		}
	}
	::ai::brief::build .application $name -colour $colour -download $download -prose $prose
	return "brief for '$name' is being prepared$note; it appears in the Report pane"
}


# ----------------------------------------------------------------------
# Study plan and annotation fact-check.
# ----------------------------------------------------------------------
proc ::application::assistant::DoStudyPlan {player games colour depth} {
	if {[llength [info commands ::ai::studyplan::run]] == 0} {
		return "error: the study-plan module is not available"
	}
	if {[::ai::studyplan::running?]} {
		return "error: an audit is already running"
	}
	set token [Later]
	if {[catch {
		set started [::ai::studyplan::run .application -player $player -games $games \
			-colour $colour -depth $depth \
			-done [namespace code [list StudyPlanDone $token]]]
	} err]} {
		after 0 [list ::application::assistant::Resolve $token "error: $err"]
		return $token
	}
	if {!$started} { return "error: the study-plan request could not start" }
	return $token
}


proc ::application::assistant::StudyPlanDone {token result} {
	catch { Resolve $token "[dict get $result summary]; the plan is in the Report pane" }
	return
}


# ----------------------------------------------------------------------
# CQL: structure profile, training set, result check.
# ----------------------------------------------------------------------
proc ::application::assistant::DoEventTypes {player games} {
	if {[llength [info commands ::ai::event::report]] == 0} {
		return "error: the event-type module is not available"
	}
	lassign [ActiveBase] base variant
	set token [Later]
	::ai::event::profile $base $variant -player $player -games $games \
		-done [namespace code [list EventTypesDone $token]]
	return $token
}


proc ::application::assistant::EventTypesDone {token profile} {
	Resolve $token [::ai::event::ProfileText $profile]
}


proc ::application::assistant::DoDetectLanguage {text} {
	if {[llength [info commands ::ai::language::detect]] == 0} {
		return "error: the language module is not available"
	}
	set token [Later]
	::ai::language::detect $text [namespace code [list DetectLanguageDone $token]]
	return $token
}


proc ::application::assistant::DetectLanguageDone {token decision} {
	if {[dict get $decision ok]} {
		set code [dict get $decision label]
		Resolve $token "[::ai::language::Name $code] ($code, source [dict get $decision source])"
	} else {
		Resolve $token "the language could not be determined"
	}
}


proc ::application::assistant::DoDiagnoseImport {codes} {
	if {[llength [info commands ::ai::import::diagnose]] == 0} {
		return "error: the import doctor is not available"
	}
	set token [Later]
	::ai::import::diagnose $codes [namespace code [list DiagnoseImportDone $token $codes]]
	return $token
}


proc ::application::assistant::DoCommentKind {text} {
	if {[llength [info commands ::ai::comment::kind]] == 0} {
		return "error: the comment-kind module is not available"
	}
	set token [Later]
	::ai::comment::kind $text [namespace code [list CommentKindDone $token]]
	return $token
}


proc ::application::assistant::CommentKindDone {token decision} {
	if {[dict get $decision ok]} {
		set kind [dict get $decision label]
		Resolve $token "[::ai::comment::Name $kind] ($kind, source [dict get $decision source])"
	} else {
		Resolve $token "the comment's subject could not be determined"
	}
}


proc ::application::assistant::DoNoveltyLabel {fen san} {
	if {[llength [info commands ::ai::novelty::label]] == 0} {
		return "error: the novelty module is not available"
	}
	set token [Later]
	::ai::novelty::label $fen $san [namespace code [list NoveltyLabelDone $token]]
	return $token
}


proc ::application::assistant::NoveltyLabelDone {token decision} {
	if {[dict get $decision ok]} {
		set label [dict get $decision label]
		Resolve $token "[::ai::novelty::describe $label] ($label, source [dict get $decision source])"
	} else {
		Resolve $token "the move's novelty could not be determined"
	}
}


proc ::application::assistant::DiagnoseImportDone {token codes decision} {
	set text [::ai::import::Text $codes]
	if {[dict get $decision ok] && [dict get $decision label] ne ""} {
		set cat [dict get $decision label]
		append text "\nMost likely: [dict get $::ai::import::Categories $cat] (source [dict get $decision source])."
	}
	if {[string trim $text] eq ""} { set text "no import messages to diagnose" }
	Resolve $token $text
}


proc ::application::assistant::DoStructureProfile {player colour games} {
	lassign [ActiveBase] base variant
	set profile [::ai::cql::profile $base $variant $player -colour $colour -games $games]
	set text [::ai::cql::profileText $profile]
	if {$text eq ""} {
		return "none of the structure patterns occurs in 3 or more of [dict get $profile player]'s latest [dict get $profile games] games"
	}
	return $text
}


proc ::application::assistant::DoTrainingSet {pattern player max} {
	if {[::ai::cql::running?]} { return "error: a training set is already being built" }
	set args [list -player $player -max $max]
	if {$pattern ne ""} { lappend args -patterns [list $pattern] }
	set token [Later]
	if {[catch {
		::ai::cql::training .application {*}$args -done [namespace code [list TrainingSetDone $token]]
	} err]} {
		after 0 [list [namespace current]::Resolve $token "error: $err"]
	}
	return $token
}


proc ::application::assistant::TrainingSetDone {token result} {
	catch { Resolve $token [dict get $result text] }
}


proc ::application::assistant::DoCheckResults {} {
	return [::ai::cql::qualityReport .application]
}


proc ::application::assistant::DoFactCheck {} {
	if {[llength [info commands ::ai::factcheck::current]] == 0} {
		return "error: the fact-check module is not available"
	}
	return [::ai::factcheck::current .application]
}


# ----------------------------------------------------------------------
# Voice input, as the user sees it.
# ----------------------------------------------------------------------
proc ::application::assistant::DoVoiceStatus {} {
	if {[llength [info commands ::application::voice::status]] == 0} {
		return "the voice assistant is not loaded"
	}
	return [::application::voice::status]
}


proc ::application::assistant::DoTranscribeMedia {path} {
	if {[llength [info commands ::ai::transcript::transcribe]] == 0} {
		return "error: the transcript module is not available"
	}
	set token [Later]
	::ai::transcript::transcribe $path [namespace code [list TranscribeMediaDone $token]]
	return $token
}


proc ::application::assistant::TranscribeMediaDone {token result} {
	if {![dict get $result ok]} {
		Resolve $token "error: the transcription failed: [dict get $result error]"
		return
	}
	set text [dict get $result text]
	Resolve $token "[::ai::transcript::summary $text]\n\nFull transcript:\n$text"
}


# ----------------------------------------------------------------------
# The System One classifier as the user sees it: which backend, whether
# it routes simple requests, and what it decided recently.
# ----------------------------------------------------------------------
proc ::application::assistant::DoClassifierStatus {} {
	set out {}

	if {[llength [info commands ::ai::systemone::describe]]} {
		lappend out "System One decision model: [::ai::systemone::describe]"
		lappend out "  (enabled: [expr {[::ai::systemone::enabled] ? "yes" : "no — nothing is classified"}])"
	} else {
		lappend out "System One decision model: not loaded"
	}

	if {[llength [info commands ::application::assistant::RouteOrStep]]} {
		lappend out "assistant routing: [set ::application::assistant::RouteMode] \
			(route >= [set ::application::assistant::RouteThreshold], satisfied >= \
			[set ::application::assistant::SatisfiedThreshold]; modes: off, shadow, active)"
	} else {
		lappend out "assistant routing: not loaded"
	}

	lappend out "decision models in use: error triage (bug/environment/user/noise),"
	lappend out "  advisory rhetoric/coverage on generated reports, and request routing"
	lappend out "  (SCIDB_AI_ROUTE=active enables the routing fast path)."

	set log [file join [file dirname [LogFile]] route-shadow.log]
	if {[file readable $log]} {
		set ch [open $log]
		set lines [split [string trim [read $ch]] \n]
		close $ch
		set from [expr {max(0, [llength $lines] - 4)}]
		lappend out "recent routing decisions ($log):"
		foreach line [lrange $lines $from end] { lappend out "  $line" }
	} else {
		lappend out "no routing decisions logged yet; with routing in shadow mode they"
		lappend out "appear in route-shadow.log beside the error log."
	}
	return [join $out \n]
}


# The error log's path, for the diagnostics above.
proc ::application::assistant::LogFile {} {
	variable ErrorLogFile
	return $ErrorLogFile
}

# vi:set ts=3 sw=3:
