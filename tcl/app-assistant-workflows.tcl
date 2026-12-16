# ======================================================================
# ::application::assistant -- Sprint 2: Pre-Flight Auto-Repair &
# Code-Owned Deterministic Multi-Step Workflow Runner (run_workflow).
#
# Per Jev / Chesswiz architecture: deterministic code owns workflow
# sequencing, retries, progress, cancellation, and precondition repair.
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-workflows
}

package require Tcl 8.5

namespace eval application {
namespace eval assistant {

namespace eval preflight {}

namespace eval workflow {
	variable Active 0
	variable Cancelled 0
	variable Gen 0
	variable State {}
	variable Pending {}
}

} ;# namespace assistant
} ;# namespace application


# ----------------------------------------------------------------------
# Pre-flight auto-repair helpers (resolve paths, active DB, read-only DB,
# ambiguous player names, missing user identity).
# ----------------------------------------------------------------------
proc ::application::assistant::preflight::resolvePath {raw} {
	set p [string trim $raw "\"' "]
	if {$p eq ""} { return "" }
	if {[file exists $p]} { return [file normalize $p] }
	if {[string match "~*" $p]} {
		if {![catch { set exp [file normalize $p] }] && [file exists $exp]} { return $exp }
	}
	# Search common user folders when given a bare or relative filename
	set dirs {}
	if {[info exists ::env(HOME)]} {
		lappend dirs [file join $::env(HOME) Downloads] \
			[file join $::env(HOME) Desktop] \
			[file join $::env(HOME) Documents] \
			$::env(HOME)
	}
	if {[info exists ::env(USERPROFILE)]} {
		lappend dirs [file join $::env(USERPROFILE) Downloads] \
			[file join $::env(USERPROFILE) Desktop] \
			[file join $::env(USERPROFILE) Documents]
	}
	if {[info exists ::scidb::dir::user]} { lappend dirs $::scidb::dir::user }
	foreach d $dirs {
		set cand [file join $d $p]
		if {[file exists $cand]} { return [file normalize $cand] }
	}
	return $p
}


# Ensure an active non-empty database is selected; if none is active but one
# real database is open, select it automatically. Otherwise emit 1-click chips.
proc ::application::assistant::preflight::ensureDatabase {{needWritable 0}} {
	lassign [::application::assistant::ActiveBase] base variant
	if {$base eq ""} {
		# Try switching to the first open non-clipbase database automatically
		set open {}
		catch {
			set switcher [::application::database::switcherWidget]
			if {$switcher ne "" && [winfo exists $switcher]} {
				set open [$switcher bases]
			}
		}
		set clip ""
		catch { set clip [::scidb::db::get clipbase name] }
		foreach b $open {
			if {$b ne $clip} {
				catch { ::application::database::switchToBase $b }
				lassign [::application::assistant::ActiveBase] base variant
				if {$base ne ""} break
			}
		}
	}
	if {$base eq ""} {
		if {[llength [info commands ::application::assistant::AppendChips]]} {
			set chips [list [list "Open Database\u2026" [list ::application::assistant::ClickRunAction menu.file.open]]]
			set sample ""
			catch { set sample [file join $::scidb::dir::share sample "Sample games.sci"] }
			if {$sample ne "" && [file exists $sample]} {
				lappend chips [list "Open Sample Games" [list ::application::assistant::RunFollowup "open sample games" open_database [dict create path $sample]]]
			}
			catch { ::application::assistant::AppendChips $chips }
		}
		return [dict create ok 0 error "no database is open; open a database first"]
	}
	if {$needWritable} {
		set ro 0
		catch { set ro [::scidb::db::get readonly? $base] }
		if {$ro} {
			return [dict create ok 0 readonly 1 base $base variant $variant \
				error "the active database '[::util::databaseName $base no]' is read-only; create or switch to a writable .sci database first"]
		}
	}
	return [dict create ok 1 base $base variant $variant]
}


# Offer 1-click player disambiguation chips whenever a player lookup returns
# multiple candidates ("several players match ...").
proc ::application::assistant::preflight::offerPlayerDisambiguation {reply tool cargs key} {
	if {![regexp -nocase {several players match|multiple players|candidates:} $reply]} { return 0 }
	set names {}
	foreach line [split $reply \n] {
		if {[regexp {^\s*[-*•]?\s*([A-Z][^(\n:]{2,50})} $line -> cand]} {
			set cand [string trim $cand " ,;:"]
			if {$cand ne "" && ![string match -nocase "*match*" $cand] && $cand ni $names} {
				lappend names $cand
			}
		}
		if {[llength $names] >= 4} break
	}
	if {[llength $names] < 2} { return 0 }
	set chips {}
	foreach n $names {
		set nextArgs $cargs
		dict set nextArgs $key $n
		lappend chips [list $n [list ::application::assistant::RunFollowup "$tool ($n)" $tool $nextArgs]]
	}
	if {[llength [info commands ::application::assistant::AppendChips]]} {
		catch { ::application::assistant::AppendChips $chips }
	}
	return 1
}


# ----------------------------------------------------------------------
# Code-owned deterministic workflow runner.
# Runs multi-step workflows in Tcl code without spending an LLM round trip
# per step, with live progress, up-front single confirmation when any step
# writes/downloads, partial-result preservation, and instant cancellation.
# ----------------------------------------------------------------------
proc ::application::assistant::workflow::cancel {} {
	variable Active
	variable Cancelled
	variable Gen
	variable Pending
	if {!$Active && ![dict size $Pending]} { return 0 }
	set Cancelled 1
	incr Gen
	set Active 0
	set st $Pending
	set Pending {}
	if {[dict size $st] && [dict exists $st outerToken]} {
		set wf [expr {[dict exists $st workflow] ? [dict get $st workflow] : "workflow"}]
		set outer [dict get $st outerToken]
		if {$outer ne ""} {
			catch { ::application::assistant::Resolve $outer "Workflow '$wf' cancelled by user." }
		}
	}
	return 1
}


proc ::application::assistant::workflow::BuildSteps {workflow params me} {
	set p [dict create \
		name "" colour "" games 10 pattern "" opening "" after "" \
		engine "" time_control "10+2" elo 1600 color "white" \
		engine1 "" engine2 "" match_games 4 \
		source "" path "" format "pgn" filename "" overwrite 0 \
		repertoire "" preset "analysis" event ""]
	dict for {k v} $params {
		if {$v ne ""} { dict set p $k $v }
	}
	set steps {}
	switch -- $workflow {
		prepare {
			set name [dict get $p name]
			if {$name eq ""} { error "workflow 'prepare' needs 'name' (opponent name)" }
			set col [string tolower [dict get $p colour]]
			set side [expr {$col eq "" ? "any" : $col}]
			set steps [list \
				[list "Player statistics" player_stats [dict create name $name]] \
				[list "Opening weak lines" prepare_against [dict create name $name {*}[expr {$col ne "" ? [list color $col] : {}}]]] \
				[list "Opponent brief" opponent_brief [dict create name $name prose 0 {*}[expr {$col ne "" ? [list colour $col] : {}}]]] \
				[list "Preparation report" open_view [dict create kind prep_report name $name]] \
				[list "Search opponent games" search_games [dict create player $name color $side]] \
				[list "Display games in list" show_search {}]]
		}
		review {
			if {$me eq ""} { error "workflow 'review' needs your name first (tell me 'I am <Your Name>' or call remember_me)" }
			set g [dict get $p games]
			set steps [list \
				[list "Your record" player_stats [dict create name $me]] \
				[list "Engine audit & study plan" study_plan [dict create player $me games $g]] \
				[list "Find your games" search_games [dict create player $me]] \
				[list "Display your games" show_search {}]]
		}
		repertoire {
			if {$me eq ""} { error "workflow 'repertoire' needs your name first (call remember_me)" }
			set col [string tolower [dict get $p colour]]
			set steps [list \
				[list "Check repertoire vs practice" repertoire_check [dict create player $me {*}[expr {$col ne "" ? [list color $col] : {}}]]] \
				[list "Open repertoire report" open_view [dict create kind repertoire_report]]]
		}
		train {
			set args [dict create max [dict get $p games]]
			if {$me ne ""} { dict set args player $me }
			if {[dict get $p pattern] ne ""} { dict set args pattern [dict get $p pattern] }
			set steps [list [list "Generate puzzle training set" training_set $args]]
		}
		study_opening {
			set op [dict get $p opening]
			if {$op eq ""} { set op [dict get $p name] }
			if {$op eq ""} { error "workflow 'study_opening' needs 'opening' (e.g. 'Najdorf', 'Caro-Kann')" }
			set lineArgs [dict create name $op]
			if {[dict get $p after] ne ""} { dict set lineArgs after [dict get $p after] }
			set steps [list \
				[list "Set up $op on board" _setup_opening $lineArgs] \
				[list "Opening tree statistics" position_moves [dict create limit 8]] \
				[list "Open Opening Report" open_view [dict create kind opening_report]] \
				[list "Check video lessons" find_lesson [dict create play 0]]]
		}
		play_match {
			set args [dict create color [dict get $p color] time_control [dict get $p time_control] elo [dict get $p elo]]
			if {[dict get $p engine] ne ""} { dict set args engine [dict get $p engine] }
			set steps [list [list "Start game vs engine" play_engine $args]]
		}
		engine_match {
			set args [dict create games [dict get $p match_games] time_control [dict get $p time_control]]
			if {[dict get $p engine1] ne ""} { dict set args engine1 [dict get $p engine1] }
			if {[dict get $p engine2] ne ""} { dict set args engine2 [dict get $p engine2] }
			if {[dict get $p opening] ne ""} { dict set args opening [dict get $p opening] }
			set steps [list [list "Run engine match" run_engine_match $args]]
		}
		import_and_clean {
			set src [dict get $p path]
			if {$src eq ""} { set src [dict get $p source] }
			if {$src eq ""} { error "workflow 'import_and_clean' needs 'path' (PGN file) or 'source' (twic)" }
			if {[string tolower $src] eq "twic"} {
				lappend steps [list "Download latest TWIC" download_games [dict create source twic issues 1]]
			} else {
				set resolved [::application::assistant::preflight::resolvePath $src]
				lappend steps [list "Import $resolved" import_games [dict create files [list $resolved]]]
			}
			lappend steps \
				[list "Check game results" check_results {}] \
				[list "Open maintenance overview" maintenance_report [dict create tab overview]]
		}
		publish_games {
			set fn [dict get $p filename]
			if {$fn eq ""} { set fn [dict get $p path] }
			if {$fn eq ""} { error "workflow 'publish_games' needs 'filename' (output file path)" }
			set fmt [string tolower [dict get $p format]]
			if {$fmt ni {pgn html pdf}} { set fmt pgn }
			if {[dict get $p name] ne ""} {
				lappend steps \
					[list "Search games of [dict get $p name]" search_games [dict create player [dict get $p name]]] \
					[list "Filter game list" show_search {}]
			}
			lappend steps [list "Export to $fn ($fmt)" export_games_direct \
				[dict create filename $fn format $fmt scope list overwrite [dict get $p overwrite]]]
		}
		drill_repertoire {
			set args {}
			if {[dict get $p repertoire] ne ""} { dict set args repertoire [dict get $p repertoire] }
			if {[dict get $p colour] ne ""} { dict set args color [dict get $p colour] }
			set steps [list \
				[list "Repertoire progress" repertoire_progress $args] \
				[list "Start repertoire drill" start_repertoire_drill $args]]
		}
		td_round {
			set args {}
			if {[dict get $p event] ne ""} { dict set args event [dict get $p event] }
			if {[dict get $p path] ne ""} { dict set args path [dict get $p path] }
			set steps [list \
				[list "Tournament status" td_status $args] \
				[list "Pair next Swiss round" td_pair_round $args] \
				[list "Standings" td_standings $args]]
		}
		workspace_preset {
			set preset [string tolower [dict get $p preset]]
			if {$preset eq ""} { set preset analysis }
			set steps [list [list "Apply '$preset' workspace" _workspace_preset [dict create preset $preset]]]
		}
		default {
			error "unknown workflow '$workflow'; choose one of: prepare, review, repertoire, train, study_opening, play_match, engine_match, import_and_clean, publish_games, drill_repertoire, td_round, workspace_preset"
		}
	}
	return $steps
}


proc ::application::assistant::workflow::NeedsConfirm {steps} {
	foreach step $steps {
		lassign $step _ tool _
		if {[string index $tool 0] eq "_"} continue
		if {[dict exists $::action::Registry $tool]} {
			set rec [::action::get $tool]
			if {[dict get $rec confirm] || [dict get $rec bulk]} { return 1 }
		}
	}
	return 0
}


proc ::application::assistant::workflow::RunInternalStep {tool stepArgs} {
	switch -- $tool {
		_setup_opening {
			set name [dict get $stepArgs name]
			set after [expr {[dict exists $stepArgs after] ? [dict get $stepArgs after] : ""}]
			set moves ""
			if {[llength [info commands ::commandline::OpeningMoves]]} {
				catch { set moves [::commandline::OpeningMoves [dict create opening $name after $after]] }
			}
			if {$moves eq ""} {
				set line [::application::assistant::DoOpeningLine $name $after]
				if {[string match "error:*" $line]} { return $line }
				if {[regexp -line {^\s*(?:1\.\s*\S+.*)$} $line mline]} {
					set moves [string trim $mline]
				} else {
					return $line
				}
			}
			::application::assistant::undo::snapshotGame "set up $name"
			return [::application::assistant::DoSetPosition "" $moves]
		}
		_workspace_preset {
			set preset [dict get $stepArgs preset]
			::application::assistant::undo::snapshotLayout "workspace preset $preset"
			switch -- $preset {
				analysis {
					::application::switchTab board
					catch { ::application::assistant::DoPane show board }
					catch { ::application::assistant::DoPane show editor }
					catch { ::application::assistant::DoPane show analysis }
					return "Applied 'analysis' workspace (board + notation + analysis pane)."
				}
				study {
					::application::switchTab board
					catch { ::application::assistant::DoPane show board }
					catch { ::application::assistant::DoPane show editor }
					catch { ::application::assistant::DoPane show tree }
					catch { ::application::assistant::DoPane show report }
					return "Applied 'study' workspace (board + notation + opening tree + report)."
				}
				database {
					::application::switchTab database
					return "Applied 'database' workspace."
				}
				media {
					::application::switchTab board
					catch { ::application::assistant::DoPane show board }
					catch { ::application::assistant::DoPane show media }
					return "Applied 'media' workspace (board + media pane)."
				}
				3d {
					::application::switchTab board
					return [::application::assistant::DoBoard3dControl show "" "" ""]
				}
				td {
					if {[dict exists $::action::Registry td.workspace]} {
						::action::run td.workspace
						return "Opened Tournament Director workspace."
					}
					return "error: Tournament Director module is unavailable"
				}
				minimal {
					::application::switchTab board
					catch { ::application::assistant::DoPane hide tree }
					catch { ::application::assistant::DoPane hide report }
					catch { ::application::assistant::DoPane hide media }
					return "Applied 'minimal' workspace (board + notation)."
				}
				default {
					return "error: preset must be analysis, study, database, media, 3d, td or minimal"
				}
			}
		}
	}
	return "error: unknown internal workflow step '$tool'"
}


proc ::application::assistant::workflow::run {workflow params {waitForSteps 0}} {
	variable Active
	variable Cancelled
	variable Gen
	variable ::application::assistant::Priv

	if {$Active} { error "Another workflow is running." }
	set me ""
	catch { set me [string trim $::application::ai::Settings(me)] }
	set steps [BuildSteps $workflow $params $me]
	set total [llength $steps]

	# Single up-front confirmation if any step is confirm/bulk
	set approved 0
	if {[NeedsConfirm $steps]} {
		set summary {}
		set idx 0
		foreach s $steps {
			lappend summary "[incr idx]. [lindex $s 0]"
		}
		set prompt "Run workflow '$workflow' ($total steps)?\n[join $summary \n]"
		set ask [expr {[llength $Priv(reqconfirm)] ? $Priv(reqconfirm) : $Priv(confirm)}]
		set answer 0
		if {[catch { {*}$ask $prompt } answer]} { set answer 0 }
		if {$answer ne "yes" && $answer ne "1"} {
			return "declined: workflow '$workflow' was cancelled before running any step."
		}
		set approved 1
	}

	set Active 1
	set Cancelled 0
	set myGen [incr Gen]
	return [RunSteps $workflow $steps 0 $total $myGen $approved {} "" $waitForSteps]
}


proc ::application::assistant::workflow::RunSteps {workflow steps idx total myGen approved report outerToken {waitForSteps 0}} {
	variable Active
	variable Cancelled
	variable Gen
	variable Pending

	set stopped 0
	set stepNo $idx

	for {set i $idx} {$i < $total} {incr i} {
		if {$Cancelled || $myGen != $Gen} {
			lappend report "Stopped at step $stepNo/$total (cancelled by user)."
			set stopped 1
			break
		}
		set s [lindex $steps $i]
		incr stepNo
		lassign $s label tool cargs
		if {[llength [info commands ::application::assistant::SetProgress]]} {
			::application::assistant::SetProgress "Workflow $workflow ($stepNo/$total): $label\u2026"
		}
		if {[string index $tool 0] eq "_"} {
			set rc [catch { set res [RunInternalStep $tool $cargs] } err]
			if {$rc} { set res "error: $err" }
		} else {
			set stepApproval {}
			if {$approved && [dict exists $::application::assistant::Actions $tool]} {
				if {![catch { set chk [::application::assistant::CheckArgs $tool $cargs] }]} {
					set stepApproval [list $tool $chk]
				}
			} elseif {$approved} {
				set stepApproval [list $tool $cargs]
			}
			set res [::application::assistant::runTool $tool $cargs $stepApproval]
		}

		if {[string match "\x00later:*" $res]} {
			if {$Cancelled || $myGen != $Gen} {
				lappend report "Stopped at step $stepNo/$total (cancelled by user)."
				set stopped 1
				break
			}
			set asyncCapable [expr {[info exists ::application::assistant::Priv(busy)] && $::application::assistant::Priv(busy)}]
			if {$asyncCapable || $waitForSteps || $outerToken ne ""} {
				set token [expr {$outerToken ne "" ? $outerToken : [::application::assistant::Later]}]
				set Pending [dict create \
					innerToken $res outerToken $token workflow $workflow \
					steps $steps nextIdx [expr {$i + 1}] stepNo $stepNo total $total \
					label $label myGen $myGen approved $approved report $report]
				return $token
			}
			lappend report "\[running\] $stepNo/$total $label (background job started)"
			continue
		}
		if {[string match "error:*" $res] || [string match "declined*" $res]} {
			lappend report "\[x\] $stepNo/$total $label: $res"
			set stopped 1
			break
		}
		set firstLine [string trim [lindex [split $res \n] 0]]
		if {[string length $firstLine] > 140} { set firstLine "[string range $firstLine 0 139]\u2026" }
		if {$firstLine eq ""} { set firstLine "done" }
		lappend report "\[ok\] $stepNo/$total $label: $firstLine"
	}

	if {$Cancelled || $myGen != $Gen} {
		if {$myGen == $Gen} {
			set Active 0
			set Pending {}
		}
		set finalReply "Workflow '$workflow' paused ($stepNo/$total steps):\n[join $report \n]"
		if {$outerToken ne ""} {
			::application::assistant::Resolve $outerToken $finalReply
			return $outerToken
		}
		return $finalReply
	}
	set Active 0
	set Pending {}
	set header [expr {$stopped
		? "Workflow '$workflow' paused ($stepNo/$total steps):"
		: "Workflow '$workflow' complete ($total/$total steps):"}]
	set finalReply "$header\n[join $report \n]"
	if {$outerToken ne ""} {
		::application::assistant::Resolve $outerToken $finalReply
		return $outerToken
	}
	return $finalReply
}


proc ::application::assistant::workflow::ResolveLater {token reply} {
	variable Active
	variable Cancelled
	variable Gen
	variable Pending
	if {![dict size $Pending] || [dict get $Pending innerToken] ne $token} { return 0 }
	set st $Pending
	set Pending {}
	set outerToken [dict get $st outerToken]
	set workflow   [dict get $st workflow]
	set steps      [dict get $st steps]
	set nextIdx    [dict get $st nextIdx]
	set stepNo     [dict get $st stepNo]
	set total      [dict get $st total]
	set label      [dict get $st label]
	set myGen      [dict get $st myGen]
	set approved   [dict get $st approved]
	set report     [dict get $st report]

	if {$Cancelled || $myGen != $Gen} {
		return 1
	}

	if {[string match "error:*" $reply] || [string match "declined*" $reply]} {
		lappend report "\[x\] $stepNo/$total $label: $reply"
		set Active 0
		::application::assistant::Resolve $outerToken \
			"Workflow '$workflow' paused ($stepNo/$total steps):\n[join $report \n]"
		return 1
	}
	set firstLine [string trim [lindex [split $reply \n] 0]]
	if {[string length $firstLine] > 140} { set firstLine "[string range $firstLine 0 139]\u2026" }
	if {$firstLine eq ""} { set firstLine "done" }
	lappend report "\[ok\] $stepNo/$total $label: $firstLine"
	RunSteps $workflow $steps $nextIdx $total $myGen $approved $report $outerToken
	return 1
}


proc ::application::assistant::CheckArgs_run_workflow {cargs} {
	set wf [Arg $cargs workflow]
	set allowed {prepare review repertoire train study_opening play_match engine_match import_and_clean publish_games drill_repertoire td_round workspace_preset}
	if {$wf ni $allowed} { error "workflow must be one of: [join $allowed {, }]" }
	set out [dict create workflow $wf]
	foreach {k def} {
		name "" colour "" games 10 pattern "" opening "" after ""
		engine "" time_control "10+2" elo 1600 color "white"
		engine1 "" engine2 "" match_games 4 source "" path "" format "pgn"
		filename "" overwrite 0 repertoire "" preset "analysis" event ""
	} {
		set v [OptArg $cargs $k $def]
		if {$k eq "overwrite"} { set v [expr {[string is true -strict $v] ? 1 : 0}] }
		dict set out $k $v
	}
	return $out
}


proc ::application::assistant::DoRunWorkflow {workflow name colour games pattern opening after engine time_control elo color engine1 engine2 match_games source path format filename overwrite repertoire preset event} {
	set params [dict create \
		name $name colour $colour games $games pattern $pattern \
		opening $opening after $after engine $engine time_control $time_control \
		elo $elo color $color engine1 $engine1 engine2 $engine2 match_games $match_games \
		source $source path $path format $format filename $filename overwrite $overwrite \
		repertoire $repertoire preset $preset event $event]
	return [::application::assistant::workflow::run $workflow $params]
}

# vi:set ts=3 sw=3:
