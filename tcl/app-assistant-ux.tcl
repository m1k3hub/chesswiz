# ======================================================================
# ::application::assistant -- foolproof UX, Undo journal, Cancel/Stop,
# offline-first Tier-0 execution, and interactive transcript chips.
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-ux
}

package require Tcl 8.5
package require Tk 8.5

namespace eval application {
namespace eval assistant {

namespace eval mc {
	set Stop			"Stop"
	set Stopped			"Stopped."
	set Undo			"Undo"
	set UndoEmpty		"Nothing to undo from the assistant."
	set ConnectModel	"Connect AI Model\u2026"
	set OfflineHint		"No AI model is connected yet, so open-ended requests cannot run. Built-in commands, engine checks, opening setup and database queries still work offline right now:"
}

namespace eval undo {
	variable Stack {}
	variable MaxEntries 20
	variable Serial 0
}

variable ChipSerial 0
variable LinkSerial 0
variable TurnGen 0

} ;# namespace assistant
} ;# namespace application


# ----------------------------------------------------------------------
# Undo / rollback journal for reversible assistant operations.
# ----------------------------------------------------------------------
proc ::application::assistant::undo::clear {} {
	variable Stack {}
	return
}


proc ::application::assistant::undo::canUndo {} {
	variable Stack
	return [expr {[llength $Stack] > 0}]
}


proc ::application::assistant::undo::count {} {
	variable Stack
	return [llength $Stack]
}


proc ::application::assistant::undo::lastLabel {} {
	variable Stack
	if {![llength $Stack]} { return "" }
	return [dict get [lindex $Stack end] label]
}


proc ::application::assistant::undo::record {kind label restoreScript} {
	variable Stack
	variable MaxEntries
	variable Serial

	if {$restoreScript eq ""} { return "" }
	set id "undo-[incr Serial]"
	lappend Stack [dict create \
		id $id \
		time [clock format [clock seconds] -format %T] \
		kind $kind \
		label $label \
		restore $restoreScript]
	if {[llength $Stack] > $MaxEntries} {
		set Stack [lrange $Stack end-[expr {$MaxEntries - 1}] end]
	}
	set ::application::assistant::Priv(turnUndoId) $id
	set ::application::assistant::Priv(turnUndoLabel) $label
	return $id
}


proc ::application::assistant::undo::ImportLog {args} {}


# Capture the current board game + move position before a game-editing tool runs.
proc ::application::assistant::undo::snapshotGame {label} {
	set pos -1
	set key ""
	set pgn ""
	if {[catch { set pos [::scidb::game::current] }] || $pos < 0} { return "" }
	catch { set key [::scidb::game::query current] }
	set src modified
	catch {
		if {![::scidb::game::query modified?]} { set src original }
	}
	if {[catch { set pgn [::scidb::game::toPGN $src] }] || [string trim $pgn] eq ""} {
		# Fall back to FEN if PGN export is unavailable
		set fen ""
		catch { set fen [::scidb::pos::fen] }
		if {$fen eq ""} { return "" }
		return [record game $label [list ::application::assistant::undo::RestoreFen $pos $fen]]
	}
	return [record game $label [list ::application::assistant::undo::RestoreGame $pos $pgn $key]]
}


proc ::application::assistant::undo::RestoreFen {pos fen} {
	catch { ::scidb::game::switch $pos }
	catch { ::ai::setup::position -fen $fen }
	catch { ::application::switchTab board }
	return
}


proc ::application::assistant::undo::RestoreGame {pos pgn key} {
	if {[catch { ::scidb::game::switch $pos }]} {
		catch { ::scidb::game::new $pos }
		catch { ::scidb::game::switch $pos }
	}
	if {[llength [info commands ::scidb::game::import]]} {
		catch {
			::scidb::game::import $pos $pgn ::application::assistant::undo::ImportLog {} \
				-encoding utf-8 -variation 0
		}
	} elseif {[llength [info commands ::ai::setup::position]]} {
		# Extract FEN or SAN moves from PGN if direct import isn't available
		set fen ""
		if {[regexp {\[FEN\s+"([^"]+)"\]} $pgn -> f]} { set fen $f }
		regsub -all {\[[^\]]*\]} $pgn " " body
		regsub -all {\x7b[^\x7d]*\x7d} $body " " body
		regsub -all {\([^)]*\)} $body " " body
		regsub -all {(?:1-0|0-1|1/2-1/2|\*)\s*$} $body "" body
		set body [string trim $body]
		if {$fen ne "" && $body ne ""} {
			catch { ::ai::setup::position -fen $fen -moves $body }
		} elseif {$fen ne ""} {
			catch { ::ai::setup::position -fen $fen }
		} elseif {$body ne ""} {
			catch { ::ai::setup::position -moves $body }
		} else {
			catch { ::scidb::game::new }
		}
	}
	if {$key ne ""} {
		if {[string is integer -strict $key] && $key >= 0} {
			catch { ::scidb::game::go start }
			if {$key > 0} { catch { ::scidb::game::go $key } }
		} else {
			catch { ::scidb::game::go key $key }
		}
	}
	catch { ::scidb::game::refresh -immediate }
	catch { ::application::pgn::refresh }
	return
}


# Capture active tab and board layout before a tab/pane change.
proc ::application::assistant::undo::snapshotLayout {label} {
	set tab ""
	catch { set tab [::application::activeTab] }
	set layout ""
	set twm ""
	catch {
		set twm $::application::Vars(board:twm)
		if {[winfo exists $twm]} { set layout [::application::twm::inspectLayout $twm] }
	}
	if {$tab eq "" && $layout eq ""} { return "" }
	return [record layout $label [list ::application::assistant::undo::RestoreLayout $tab $twm $layout]]
}


proc ::application::assistant::undo::RestoreLayout {tab twm layout} {
	if {$layout ne "" && $twm ne "" && [winfo exists $twm]} {
		catch { $twm load $layout }
		catch { update idletasks }
	}
	if {$tab ne ""} {
		catch { ::application::switchTab $tab }
	}
	return
}


# Capture theme/dark/flip state before a UI preference change.
proc ::application::assistant::undo::snapshotUi {label} {
	set theme ""
	catch { set theme [::theme::currentTheme] }
	set flipped -1
	catch { set flipped [::application::board::rotated?] }
	return [record ui $label [list ::application::assistant::undo::RestoreUi $theme $flipped]]
}


proc ::application::assistant::undo::RestoreUi {theme flipped} {
	if {$theme ne "" && [llength [info commands ::theme::setTheme]]} {
		catch { ::theme::setTheme $theme }
	}
	if {$flipped >= 0 && [llength [info commands ::application::board::rotated?]]} {
		set now [::application::board::rotated?]
		if {$now != $flipped} {
			catch { ::action::run board-flip }
		}
	}
	return
}


# Capture active filter before filtering the game list.
proc ::application::assistant::undo::snapshotFilter {label} {
	return [record filter $label [list ::application::assistant::DoClearSearch]]
}


proc ::application::assistant::undo::apply {{targetId ""}} {
	variable Stack
	if {![llength $Stack]} {
		return "error: $::application::assistant::mc::UndoEmpty"
	}
	set idx [expr {[llength $Stack] - 1}]
	if {$targetId ne ""} {
		set found -1
		for {set i [expr {[llength $Stack] - 1}]} {$i >= 0} {incr i -1} {
			if {[dict get [lindex $Stack $i] id] eq $targetId} { set found $i; break }
		}
		if {$found < 0} {
			return "error: that change was already undone or expired"
		}
		set idx $found
	}
	set entry [lindex $Stack $idx]
	set Stack [lreplace $Stack $idx $idx]
	set label [dict get $entry label]
	set script [dict get $entry restore]
	if {[catch { uplevel #0 $script } err]} {
		return "error: could not undo '$label': $err"
	}
	return "Undid: $label"
}


proc ::application::assistant::DoAssistantUndo {} {
	return [::application::assistant::undo::apply]
}


# ----------------------------------------------------------------------
# Live progress & Cancel / Stop button support.
# ----------------------------------------------------------------------
proc ::application::assistant::SetProgress {text} {
	variable Priv
	if {[info exists Priv(status)] && $Priv(status) ne "" && [winfo exists $Priv(status)]} {
		catch { $Priv(status) configure -text $text }
		catch { update idletasks }
	}
	return
}


proc ::application::assistant::cancel {} {
	variable Priv
	variable TurnGen
	variable mc

	if {!$Priv(busy)} { return 0 }
	incr TurnGen
	if {[info exists Priv(routeGen)]} { incr Priv(routeGen) }
	if {[llength [info commands ::application::assistant::CancelRouteTimer]]} {
		catch { CancelRouteTimer }
	}
	set Priv(routeWait) 0
	set Priv(pending) {}
	set Priv(plan) {}
	set Priv(planConfirmed) 0
	set ::action::PlanGate 0
	if {[info exists Priv(replyTimeout)]} {
		catch { ::ai::provider::configure -timeout $Priv(replyTimeout) }
		unset -nocomplain Priv(replyTimeout)
	}
	# Abort in-flight network/engine/workflow work cleanly
	if {[llength [info commands ::ai::provider::cancelAll]]} {
		catch { ::ai::provider::cancelAll }
	}
	if {[llength [info commands ::ai::engine::kill]]} {
		catch { ::ai::engine::kill }
	}
	if {[llength [info commands ::application::assistant::workflow::cancel]]} {
		catch { ::application::assistant::workflow::cancel }
	}
	if {[llength [info commands ::application::assistant::TreeCancel]]} {
		catch { ::application::assistant::TreeCancel }
	}
	Append info $mc::Stopped
	SetBusy 0
	set observer $Priv(observer)
	set Priv(observer) {}
	set Priv(reqconfirm) {}
	if {[llength $observer]} { catch { {*}$observer error cancelled } }
	return 1
}


# ----------------------------------------------------------------------
# Interactive transcript: clickable #game links, Nearest action links,
# embedded action/disambiguation/undo/next-step chips.
# ----------------------------------------------------------------------
proc ::application::assistant::ConfigureLinkTags {text} {
	if {![winfo exists $text]} { return }
	set isDark [expr {[namespace exists ::theme] && [info procs ::theme::isDark] ne "" && [::theme::isDark]}]
	set fg [expr {$isDark ? "#58a6ff" : "#0b5cad"}]
	$text tag configure link -foreground $fg -underline 1
	$text tag bind link <Enter> [list $text configure -cursor hand2]
	$text tag bind link <Leave> [list $text configure -cursor ""]
}


proc ::application::assistant::DecorateAssistantLine {text startIdx endIdx raw} {
	variable LinkSerial
	if {![winfo exists $text]} { return }
	ConfigureLinkTags $text

	# 1. Clickable game references (#123) -> opens that game on the board
	set pos 0
	while {[regexp -indices -start $pos {(?:#|game\s+#?)([1-9][0-9]*)} $raw match numRange]} {
		lassign $match m0 m1
		lassign $numRange n0 n1
		set gnum [string range $raw $n0 $n1]
		set tname "link_g_[incr LinkSerial]"
		$text tag add link "$startIdx + $m0 chars" "$startIdx + [expr {$m1 + 1}] chars"
		$text tag add $tname "$startIdx + $m0 chars" "$startIdx + [expr {$m1 + 1}] chars"
		$text tag bind $tname <ButtonRelease-1> [list ::application::assistant::ClickOpenGame $gnum]
		set pos [expr {$m1 + 1}]
	}

	# 2. Clickable Nearest action ids in BoundsDecline: "Label (action_id)"
	if {[string first "Nearest:" $raw] >= 0} {
		set pos [string first "Nearest:" $raw]
		while {[regexp -indices -start $pos {\(([A-Za-z0-9_.:-]+)\)} $raw match idRange]} {
			lassign $match m0 m1
			lassign $idRange i0 i1
			set aid [string range $raw $i0 $i1]
			if {[dict exists $::action::Registry $aid]} {
				set tname "link_a_[incr LinkSerial]"
				$text tag add link "$startIdx + $m0 chars" "$startIdx + [expr {$m1 + 1}] chars"
				$text tag add $tname "$startIdx + $m0 chars" "$startIdx + [expr {$m1 + 1}] chars"
				$text tag bind $tname <ButtonRelease-1> [list ::application::assistant::ClickRunAction $aid]
			}
			set pos [expr {$m1 + 1}]
		}
	}
}


proc ::application::assistant::ClickOpenGame {num} {
	if {[catch { set reply [DoOpenGame $num "" ""] } err]} {
		Append error "Could not open game #$num: $err"
		return
	}
	if {[string match "error:*" $reply]} {
		Append error $reply
	} else {
		Append info "Opened game #$num."
	}
}


proc ::application::assistant::ClickRunAction {id} {
	if {![dict exists $::action::Registry $id]} { return }
	set rc [catch { set res [::action::run $id] } err]
	if {$rc} {
		Append error "Action '$id' failed: $err"
	} elseif {[string match "error:*" $res] || [string match "declined*" $res]} {
		Append info $res
	} elseif {$res ne ""} {
		Append info $res
	}
}


# Render a row of compact clickable chips right inside the transcript.
# <chips> is a list of {label command} pairs.
proc ::application::assistant::AppendChips {chips} {
	variable Priv
	variable ChipSerial

	if {![llength $chips]} { return }
	if {![info exists Priv(text)] || $Priv(text) eq "" || ![winfo exists $Priv(text)]} { return }
	set text $Priv(text)
	set bar [ttk::frame $text.chips_[incr ChipSerial]]
	set i 0
	foreach chip $chips {
		lassign $chip label cmd
		set b [ttk::button $bar.b[incr i] -text $label -style Toolbutton -command $cmd]
		pack $b -side left -padx {0 4} -pady 1
	}
	$text configure -state normal
	$text window create end -window $bar -padx 4 -pady 2
	$text insert end "\n" info
	$text configure -state disabled
	$text see end
	return $bar
}


# Render 1-click chips for route disambiguation candidates (ClarifyRouted).
proc ::application::assistant::RenderClarifyChips {candInvocations} {
	set chips {}
	foreach inv $candInvocations {
		set label [expr {[dict exists $inv label] && [dict get $inv label] ne ""
			? [dict get $inv label] : [dict get $inv id]}]
		set name [dict get $inv name]
		set cargs [dict get $inv cargs]
		lappend chips [list $label [list ::application::assistant::PickClarifyChip $name $cargs $label]]
	}
	AppendChips $chips
}


proc ::application::assistant::PickClarifyChip {name cargs label} {
	variable Priv
	if {$Priv(busy)} { return }
	set Priv(routeClarify) {}
	Append user $label
	SetBusy 1
	SetProgress "Running $label\u2026"
	if {[catch {
		set Priv(turnTools) 0
		set Priv(turnResults) {}
		set Priv(turnFactResults) {}
		set Priv(turnFactPositions) {}
		set Priv(internalReplies) {}
		set Priv(turnRefusal) ""
		set Priv(prohibitedAnalysis) 0
		set Priv(userDeclinedPlan) 0
		set Priv(resultFacts) ""
		set Priv(lastRequest) $label
		DeliverRouted $name $cargs 1
	} err]} {
		Finish [dict create ok 0 error $err] 1
	}
}


# Build smart post-turn chips (Undo + contextual next steps).
proc ::application::assistant::PostTurnChips {} {
	variable Priv
	set chips {}

	# 0. One-click Continue chip whenever a long multi-step turn gracefully wrapped up at maxRounds
	if {[info exists Priv(hitRoundLimit)] && $Priv(hitRoundLimit)} {
		set Priv(hitRoundLimit) 0
		lappend chips [list "Continue" [list ::application::assistant::QuickAsk "Continue where you left off."]]
	}

	# 1. One-click Undo chip whenever this turn recorded a reversible change
	if {[info exists Priv(turnUndoId)] && $Priv(turnUndoId) ne ""} {
		set uid $Priv(turnUndoId)
		set ulabel $Priv(turnUndoLabel)
		set Priv(turnUndoId) ""
		set Priv(turnUndoLabel) ""
		lappend chips [list "Undo: $ulabel" [list ::application::assistant::ClickUndo $uid]]
	}

	# 2. Contextual next-step chips based on the last tool that ran in this turn
	set lastTool ""
	for {set i [expr {[llength $Priv(messages)] - 1}]} {$i >= 0} {incr i -1} {
		set m [lindex $Priv(messages) $i]
		if {[dict get $m role] eq "user"} break
		if {[dict get $m role] eq "tool" && [dict exists $m tool_name]} {
			set tn [dict get $m tool_name]
			if {$tn ni {find_capability run_job}} { set lastTool $tn; break }
		}
	}
	switch -- $lastTool {
		search_games {
			lappend chips [list "Show in game list" [list ::application::assistant::RunFollowup "show all matches in the game list" show_search {}]]
			lappend chips [list "Clear filter" [list ::application::assistant::RunFollowup "clear filter" clear_search {}]]
		}
		engine_evaluate - engine_check_move {
			lappend chips [list "Play best move" [list ::application::assistant::RunFollowup "let the engine play 1 move" engine_play {moves 1}]]
			lappend chips [list "Open Analysis pane" [list ::application::assistant::RunFollowup "start engine analysis" start_engine {}]]
		}
		what_if {
			lappend chips [list "Play refutation on board" [list ::application::assistant::coach::ClickWhatIfChip refutation]]
			lappend chips [list "Show best line on board" [list ::application::assistant::coach::ClickWhatIfChip best]]
		}
		coach_drill {
			if {[llength [info commands ::application::assistant::coach::drillActive?]]
			 && [::application::assistant::coach::drillActive?]} {
				lappend chips [list "Socratic Hint" [list ::application::assistant::coach::ClickDrillAction hint]]
				lappend chips [list "Show Best Move" [list ::application::assistant::coach::ClickDrillAction reveal]]
				lappend chips [list "Next Blunder \u25b6" [list ::application::assistant::coach::ClickDrillAction next]]
				lappend chips [list "End Drill" [list ::application::assistant::coach::ClickDrillAction stop]]
			}
		}
		publish_coach_card {
			if {[info exists ::application::assistant::coach::Priv(lastCardUrl)]
			 && $::application::assistant::coach::Priv(lastCardUrl) ne ""} {
				set u $::application::assistant::coach::Priv(lastCardUrl)
				lappend chips [list "Open Share Card" [list ::share::OpenUrl $u]]
				lappend chips [list "Copy Share Link" [list apply {{url} {catch {clipboard clear; clipboard append -- $url}; ::application::assistant::Append info "Copied $url to clipboard."}} $u]]
			}
		}
		tournament_companion {
			if {[info exists ::application::assistant::coach::Priv(lastTournament)]
			 && [dict size $::application::assistant::coach::Priv(lastTournament)]
			 && [llength [dict get $::application::assistant::coach::Priv(lastTournament) games]] >= 2} {
				lappend chips [list "Open #2 Wildest Game" [list ::application::assistant::coach::ClickTournamentChip 1]]
			}
			lappend chips [list "Explain Turning Points" [list ::application::assistant::QuickAsk "Where did this game turn? Walk me through the key moments."]]
			lappend chips [list "Publish Coach Card" [list ::application::assistant::QuickAsk "Review this game like a witty IM coach, comment on the 3 key moments, and publish a Share Link."]]
		}
		model_game_finder {
			if {[info exists ::application::assistant::coach::Priv(lastModels)]
			 && [dict size $::application::assistant::coach::Priv(lastModels)]
			 && [llength [dict get $::application::assistant::coach::Priv(lastModels) models]] >= 2} {
				lappend chips [list "Next Model Game" [list ::application::assistant::coach::ClickNextModelChip]]
			}
			lappend chips [list "Check Position Moves" [list ::application::assistant::RunFollowup "moves played from this position" position_moves {}]]
			lappend chips [list "Coach Me on This Game" [list ::application::assistant::coach::startFromReview]]
		}
		repertoire_builder {
			if {[info exists ::application::assistant::coach::Priv(lastRepertoire)]
			 && [dict size $::application::assistant::coach::Priv(lastRepertoire)]} {
				lappend chips [list "Save to Repertoire" [list ::application::assistant::coach::ClickSaveRepertoireChip]]
			}
			lappend chips [list "Start Repertoire Drill" [list ::application::assistant::RunFollowup "start repertoire drill" start_repertoire_drill {}]]
			lappend chips [list "Check Position Moves" [list ::application::assistant::RunFollowup "moves played from this position" position_moves {}]]
		}
		endgame_sparring {
			if {[llength [info commands ::application::assistant::coach::sparringActive?]]
			 && [::application::assistant::coach::sparringActive?]} {
				lappend chips [list "Endgame Hint" [list ::application::assistant::coach::ClickSparringAction hint]]
				lappend chips [list "Show Optimal Move" [list ::application::assistant::coach::ClickSparringAction reveal]]
				lappend chips [list "Reset Position" [list ::application::assistant::coach::ClickSparringAction reset]]
				lappend chips [list "Stop Sparring" [list ::application::assistant::coach::ClickSparringAction stop]]
			}
		}
		open_game {
			lappend chips [list "Where did it go wrong?" [list ::application::assistant::QuickAsk "Where did it go wrong in this game?"]]
			lappend chips [list "Explain position" [list ::application::assistant::QuickAsk "Explain this position"]]
		}
		play_moves - annotate_move - set_position {
			lappend chips [list "Evaluate position" [list ::application::assistant::RunFollowup "evaluate this position" engine_evaluate {}]]
			lappend chips [list "Save game" [list ::application::assistant::ClickRunAction game-save]]
		}
		database_summary - list_open_databases {
			lappend chips [list "Opening trends" [list ::application::assistant::RunFollowup "opening trends" open_view {kind trend}]]
			lappend chips [list "Maintenance report" [list ::application::assistant::RunFollowup "maintenance report" maintenance_report {tab overview}]]
		}
	}
	if {[llength $chips]} {
		AppendChips [lrange $chips 0 3]
	}
}


proc ::application::assistant::ClickUndo {uid} {
	set res [::application::assistant::undo::apply $uid]
	if {[string match "error:*" $res]} {
		Append error $res
	} else {
		Append info $res
	}
}


proc ::application::assistant::RunFollowup {label tool cargs} {
	variable Priv
	if {$Priv(busy)} { return }
	Append user $label
	SetBusy 1
	SetProgress "$label\u2026"
	set Priv(turnTools) 0
	set Priv(turnResults) {}
	set Priv(turnFactResults) {}
	set Priv(turnFactPositions) {}
	set Priv(internalReplies) {}
	set Priv(turnRefusal) ""
	set Priv(prohibitedAnalysis) 0
	set Priv(userDeclinedPlan) 0
	set Priv(resultFacts) ""
	set Priv(lastRequest) $label
	if {[catch { DeliverRouted $tool $cargs 1 } err]} {
		Finish [dict create ok 0 error $err] 1
	}
}


proc ::application::assistant::QuickAsk {request} {
	if {$::application::assistant::Priv(busy)} { return }
	ask $request
}


# ----------------------------------------------------------------------
# Offline-first Tier-0 deterministic command matcher.
# Handles zero-API requests instantaneously BEFORE requiring cloudReady:
#   - undo / revert
#   - quick safe local intents (flip board, dark/light mode, 3D board, stop engine, clear)
#   - complete ::commandline::Suggest grammar matches (51 offline commands!)
#   - chess judgment questions (engine-first, never needs LLM)
#   - whole-window font sizing
# ----------------------------------------------------------------------
proc ::application::assistant::MatchLocalTier0 {request} {
	set req [string trim $request]
	if {$req eq ""} { return {} }
	set low [string tolower [string trimright $req ".!? "]]

	# Do not shortcut negated requests
	if {[regexp {\m(?:do\s+not|don'?t|never|without)\M} $low]} { return {} }

	# 1. Undo last assistant action
	if {[regexp {^(?:please\s+)?(?:undo(?:\s+(?:that|last|last\s+action|last\s+change))?|revert(?:\s+(?:that|last))?)$} $low]} {
		return [dict create kind tool name assistant_undo cargs {}]
	}

	# 2. Quick unambiguous workspace/board commands
	switch -regexp -- $low {
		{^(?:please\s+)?flip(?:\s+the)?\s+board$} {
			return [dict create kind tool name run_action cargs [dict create id board-flip]]
		}
		{^(?:please\s+)?(?:clear(?:\s+the)?\s+(?:chat|conversation|assistant)|start\s+over)$} {
			return [dict create kind clear]
		}
		{^(?:please\s+)?(?:switch\s+to\s+|enable\s+|turn\s+on\s+)?dark\s+(?:mode|theme)$} {
			return [dict create kind tool name configure_ui cargs [dict create dark_mode 1]]
		}
		{^(?:please\s+)?(?:switch\s+to\s+|enable\s+|turn\s+on\s+)?light\s+(?:mode|theme)$} {
			return [dict create kind tool name configure_ui cargs [dict create dark_mode 0]]
		}
		{^(?:please\s+)?(?:switch\s+to\s+|enable\s+|use\s+)?modern\s+(?:mode|theme|light)$} {
			return [dict create kind tool name configure_ui cargs [dict create theme modern]]
		}
		{^(?:please\s+)?(?:switch\s+to\s+|enable\s+|enter\s+)?(?:simple|focus)\s+mode$} {
			if {[llength [info commands ::simplemode::setEnabled]]} {
				return [dict create kind simplemode enabled 1]
			}
		}
		{^(?:please\s+)?(?:switch\s+to\s+|exit\s+simple\s+mode|classic\s+mode|full\s+mode)$} {
			if {[llength [info commands ::simplemode::setEnabled]]} {
				return [dict create kind simplemode enabled 0]
			}
		}
		{^(?:please\s+)?(?:show|open|enable|start)\s+(?:the\s+)?3d\s+board$} {
			return [dict create kind tool name board3d_control cargs [dict create action show]]
		}
		{^(?:please\s+)?(?:hide|close|disable|stop)\s+(?:the\s+)?3d\s+board$} {
			return [dict create kind tool name board3d_control cargs [dict create action hide]]
		}
		{^(?:please\s+)?stop(?:\s+(?:the\s+)?engine)?$} {
			return [dict create kind tool name stop_engine cargs {}]
		}
		{^(?:please\s+)?(?:clear(?:\s+the)?\s+(?:search|filter)|show\s+all\s+games)$} {
			return [dict create kind tool name clear_search cargs {}]
		}
		{^(?:please\s+)?(?:pause|resume|play|stop)\s+(?:the\s+)?(?:media|video|audio)$} {
			regexp {(pause|resume|play|stop)} $low -> act
			if {$act eq "resume"} { set act play }
			return [dict create kind tool name media_control cargs [dict create action $act]]
		}
		{^(?:please\s+)?(?:workspace|layout)\s+(?:preset\s+)?(analysis|study|database|media|3d|td|minimal)$} {
			regexp {(analysis|study|database|media|3d|td|minimal)$} $low -> preset
			return [dict create kind tool name run_workflow cargs [dict create workflow workspace_preset preset $preset]]
		}
		{^(?:please\s+)?drill(?:\s+my)?\s+repertoire$} {
			return [dict create kind tool name run_workflow cargs [dict create workflow drill_repertoire]]
		}
		{^(?:please\s+)?(?:open\s+)?(?:quick\s+setup|setup\s+wizard|onboarding|connect\s+(?:my\s+)?(?:account|lichess|chess\.com))$} {
			if {[llength [info commands ::application::onboarding::open]]} {
				return [dict create kind onboarding action open]
			}
		}
		{^(?:please\s+)?(?:sync|update|refresh)\s+my\s+games$} {
			if {[llength [info commands ::application::onboarding::syncFromAssistant]]} {
				return [dict create kind onboarding action sync]
			}
		}
		{^(?:please\s+)?review\s+my\s+(?:last|latest)\s+(?:game|loss)$} {
			if {[llength [info commands ::application::onboarding::reviewLastGame]]} {
				set preferLoss [expr {[string match "*loss" $low] ? 1 : 0}]
				return [dict create kind onboarding action review_last preferLoss $preferLoss]
			}
		}
		{^(?:please\s+)?(?:open\s+|start\s+|run\s+|show\s+)?(?:visual\s+game\s+review|game\s+review|review\s+this\s+game|eval(?:uation)?\s+graph)$} {
			if {[llength [info commands ::gamereview::run]]} {
				return [dict create kind gamereview action run retry 0]
			}
		}
		{^(?:please\s+)?retry\s+(?:my\s+)?mistakes$} {
			if {[llength [info commands ::gamereview::run]]} {
				return [dict create kind gamereview action run retry 1]
			}
		}
		{^(?:please\s+)?(?:open\s+|run\s+|show\s+)?(?:my\s+)?(?:weekly\s+)?(?:chess\s+)?(?:checkup|study\s+dashboard)$} {
			if {[llength [info commands ::checkup::open]]} {
				return [dict create kind checkup]
			}
		}
		{^(?:please\s+)?(?:migrate|import)\s+(?:my\s+)?(?:chessbase|pgn\s+folder|databases?)$} {
			if {[llength [info commands ::migrate::open]]} {
				return [dict create kind migrate action open]
			}
		}
		{^(?:please\s+)?(?:update|refresh|sync)\s+(?:my\s+|the\s+)?(?:master\s+(?:database|db|games)|twic)$} {
			if {[llength [info commands ::migrate::updateMasterFromAssistant]]} {
				return [dict create kind migrate action master]
			}
		}
		{^(?:please\s+)?(?:share|export)\s+(?:this\s+game|game\s+card|interactive\s+game\s+card)$} {
			if {[llength [info commands ::share::exportCurrentGame]]} {
				return [dict create kind share action card]
			}
		}
		{^(?:please\s+)?check\s+for\s+updates?$} {
			if {[llength [info commands ::share::checkUpdates]]} {
				return [dict create kind share action updates]
			}
		}
	}
	if {[regexp -nocase {^(?:please\s+)?study(?:\s+the)?\s+([A-Za-z][A-Za-z0-9'\'' -]{2,40})$} $req -> op]} {
		set op [string trim $op ".!? "]
		if {![regexp -nocase {\m(?:plan|games?|lichess)\M} $op]} {
			return [dict create kind tool name run_workflow cargs [dict create workflow study_opening opening $op]]
		}
	}

	# 3. Deterministic engine chess judgment ("what's the best move?", "is Nf3 a blunder?")
	if {[llength [info commands ::application::assistant::RouteChessJudgment]]} {
		set engCall [RouteChessJudgment $req]
		if {[llength $engCall]} {
			lassign $engCall engName engArgs
			return [dict create kind engine name $engName cargs $engArgs]
		}
	}

	# 4. Deterministic font sizing
	if {[llength [info commands ::application::assistant::RouteFontSize]]} {
		set fa [RouteFontSize $req]
		if {$fa ne ""} {
			return [dict create kind tool name run_action cargs [dict create id $fa]]
		}
	}

	# 5. Complete, unambiguous ::commandline grammar match (offline 51 commands!)
	if {[llength [info commands ::commandline::Suggest]]} {
		if {![catch { set cands [::commandline::Suggest $req] }] && [llength $cands] >= 1} {
			set top [lindex $cands 0]
			if {![dict exists $top palette]
			 && [dict exists $top missing] && [llength [dict get $top missing]] == 0
			 && [dict exists $top action] && [dict get $top action] ne ""} {
				# Guard against weak partial matches: require full match or unique complete hit
				set complete {}
				foreach c $cands {
					if {![dict exists $c palette] && [dict exists $c missing] && [llength [dict get $c missing]] == 0} {
						lappend complete $c
					}
				}
				if {[llength $complete] == 1} {
					return [dict create kind commandline row $top]
				}
			}
		}
	}

	return {}
}


proc ::application::assistant::CanHandleLocally {request} {
	return [expr {[dict size [MatchLocalTier0 $request]] > 0}]
}


proc ::application::assistant::FinishLocalTier0 {text {role assistant}} {
	variable Priv
	if {$text ne ""} {
		if {$role eq "assistant"} {
			lappend Priv(messages) [dict create role assistant content $text]
		}
		Append $role $text
	}
	SetBusy 0
	set observer [expr {[info exists Priv(observer)] ? $Priv(observer) : {}}]
	set Priv(observer) {}
	set Priv(reqconfirm) {}
	set Priv(pending) {}
	set Priv(plan) {}
	set Priv(planConfirmed) 0
	set ::action::PlanGate 0
	if {[llength $observer]} { catch { {*}$observer reply $text } }
}


# Execute a Tier-0 local match inside the assistant turn lifecycle.
# Returns 1 if handled, 0 otherwise.
proc ::application::assistant::ExecuteLocalTier0 {request} {
	variable Priv

	set hit [MatchLocalTier0 $request]
	if {![dict size $hit]} { return 0 }

	switch -- [dict get $hit kind] {
		clear {
			SetBusy 0
			clear
			FinishLocalTier0 ""
			return 1
		}
		onboarding {
			set act [dict get $hit action]
			switch -- $act {
				open {
					::application::onboarding::open .application
					FinishLocalTier0 "Opened Quick Setup & Sync so you can connect Lichess/Chess.com or a starter master database."
				}
				sync {
					set msg [::application::onboarding::syncFromAssistant]
					FinishLocalTier0 $msg
				}
				review_last {
					set pl [expr {[dict exists $hit preferLoss] ? [dict get $hit preferLoss] : 0}]
					set res [::application::onboarding::reviewLastGame "" "" $pl]
					if {[dict get $res ok]} {
						FinishLocalTier0 "Opening [dict get $res label] in Visual Game Review\u2026"
					} else {
						FinishLocalTier0 [dict get $res error] info
						if {[llength [info commands ::application::onboarding::open]]} {
							AppendChips [list [list "Connect Lichess / Chess.com\u2026" [list ::application::onboarding::open .application]]]
						}
					}
				}
			}
			return 1
		}
		gamereview {
			set retry [expr {[dict exists $hit retry] ? [dict get $hit retry] : 0}]
			::gamereview::run .application -retry $retry
			if {$retry} {
				FinishLocalTier0 "Opened Visual Game Review in Retry My Mistakes mode."
			} else {
				FinishLocalTier0 "Opened Visual Game Review for the current game."
			}
			return 1
		}
		simplemode {
			set on [dict get $hit enabled]
			::simplemode::setEnabled $on
			if {$on} {
				FinishLocalTier0 "Switched to Simple Mode (Board + Assistant + quick actions). Say 'classic mode' anytime to restore all panes."
			} else {
				FinishLocalTier0 "Restored Classic Mode with all workspace panes."
			}
			return 1
		}
		checkup {
			::checkup::open .application
			FinishLocalTier0 "Opened My Chess Checkup — review your opening scorecard, priority losses, weekly study plan, and exportable Coach HTML report."
			return 1
		}
		migrate {
			if {[dict get $hit action] eq "master"} {
				set msg [::migrate::updateMasterFromAssistant]
				FinishLocalTier0 $msg
			} else {
				::migrate::open .application
				FinishLocalTier0 "Opened the ChessBase & PGN Migration Wizard — choose your folder to discover and import databases."
			}
			return 1
		}
		share {
			if {[dict get $hit action] eq "updates"} {
				::share::checkUpdates .application
				FinishLocalTier0 "Checking GitHub for the latest Chesswiz release\u2026"
			} else {
				set revResults {}
				set revSummary {}
				if {![catch { set plies [::scidb::game::query mainline] }]
				 && [llength [info commands ::application::assistant::coach::CachedReviewMatches]]
				 && [::application::assistant::coach::CachedReviewMatches $plies]} {
					set revResults $::gamereview::Priv(results)
					set revSummary $::gamereview::Priv(summary)
				}
				set out [::share::exportCurrentGame .application $revResults $revSummary]
				if {$out ne ""} {
					FinishLocalTier0 "Exported interactive HTML Game Card to [file tail $out]."
				} else {
					FinishLocalTier0 ""
				}
			}
			return 1
		}
		engine {
			set name [dict get $hit name]
			set cargs [dict get $hit cargs]
			SetProgress "Asking chess engine\u2026"
			set Priv(factContract) [list $request $name]
			DeliverRouted $name $cargs 1
			return 1
		}
		tool {
			set name [dict get $hit name]
			set cargs [dict get $hit cargs]
			if {![dict exists $::action::Registry $name]} { return 0 }
			SetProgress "Running $name\u2026"
			DeliverRouted $name $cargs 1
			return 1
		}
		commandline {
			set row [dict get $hit row]
			set actionId [dict get $row action]
			set label [expr {[dict exists $row label] ? [dict get $row label] : $actionId}]
			SetProgress "Running $label\u2026"
			if {[catch { set reply [::commandline::Run $row] } err]} {
				set reply "error: $err"
			}
			if {[string match "\x00later:*" $reply]} {
				Append tool "$actionId: (working...)"
				set Priv(pending) [list $reply 1 $actionId {} {} 1]
				return 1
			}
			if {[string match "error:*" $reply]} {
				Finish [dict create ok 0 error [string range $reply 7 end] toolError 0] 1
				return 1
			}
			if {$reply eq ""} { set reply "Done: $label." }
			set Priv(turnTools) 1
			lappend Priv(turnResults) $reply
			lappend Priv(messages) [dict create role assistant content "" tool_calls \
				[list [dict create function [dict create name $actionId arguments [dict get $row args]]]]]
			DeliverRoutedReply $actionId $reply 1
			return 1
		}
	}
	return 0
}


# Helpful inline offline response (instead of a blocking modal dialog) when no AI
# provider is configured and the request isn't handled by Tier-0 offline commands.
proc ::application::assistant::ShowOfflineGuidance {request} {
	variable mc

	Append user $request
	Append info $mc::OfflineHint
	set chips [list \
		[list $mc::ConnectModel [list ::application::ai::models::show .application]] \
		[list "Best move here" [list ::application::assistant::QuickAsk "What is the best move here?"]] \
		[list "Database summary" [list ::application::assistant::QuickAsk "database summary"]] \
		[list "Keyboard shortcuts" [list ::application::assistant::ClickRunAction menu.edit.keyboard]]]
	AppendChips $chips
	return
}


# Check whether an AI provider is ready without popping a blocking modal dialog.
proc ::application::assistant::ModelConfigured? {} {
	if {![info exists ::application::ai::Config(provider)]} { return 0 }
	set prov $::application::ai::Config(provider)
	if {$prov eq "stub" || $prov eq "ollama"} { return 1 }
	if {[llength [info commands ::ai::provider::apiKey]]} {
		set key ""
		catch { set key [::ai::provider::apiKey $prov] }
		if {$key ne ""} { return 1 }
	}
	if {[info exists ::ai::provider::Config(keys)] && [dict exists $::ai::provider::Config(keys) $prov]
	 && [dict get $::ai::provider::Config(keys) $prov] ne ""} {
		return 1
	}
	return 0
}

# vi:set ts=3 sw=3:
