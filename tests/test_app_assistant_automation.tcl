# ======================================================================
# Scidb App Test — Assistant Foolproof UX, Workflows & Full-App Automation
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5
source [file join [file dirname [info script]] app_actions_support.tcl]
::scidb::test::actions::ready

namespace eval ::scidb::test::auto {
	variable TmpDir [file join [file dirname [file normalize [info script]]] tmp-app cw-auto-[pid]]
	file mkdir $TmpDir
}

# 1. All new automation tools & workflow runner are exposed in toolsJson
tcltest::test auto-tools-exposed {all new automation tools and run_workflow are exposed in toolsJson} -body {
	set tj [::application::assistant::toolsJson]
	set missing {}
	foreach t {
		assistant_undo run_workflow play_engine run_engine_match
		play_moves annotate_move manage_variation edit_game_headers save_game
		open_book book_moves repertoire_progress start_repertoire_drill
		create_database export_games_direct strip_database deduplicate_database
		media_control board3d_control configure_ui import_lichess_study
		td_status td_create_event td_register_player td_pair_round
		td_enter_result td_standings td_export_trf
	} {
		if {[string first "\"name\":\"$t\"" $tj] < 0} { lappend missing $t }
	}
	set missing
} -result {}

# 2. Offline-first Tier-0 local matcher
tcltest::test auto-tier0-offline-matcher {MatchLocalTier0 matches safe local commands and rejects negated ones} -body {
	list \
		[::application::assistant::CanHandleLocally "undo"] \
		[::application::assistant::CanHandleLocally "flip board"] \
		[::application::assistant::CanHandleLocally "dark mode"] \
		[::application::assistant::CanHandleLocally "show 3d board"] \
		[::application::assistant::CanHandleLocally "workspace analysis"] \
		[::application::assistant::CanHandleLocally "study the Najdorf"] \
		[::application::assistant::CanHandleLocally "drill my repertoire"] \
		[::application::assistant::CanHandleLocally "What is the best move here?"] \
		[::application::assistant::CanHandleLocally "do not flip board"] \
		[::application::assistant::CanHandleLocally "tell me a story about chess history"]
} -result {1 1 1 1 1 1 1 1 0 0}

# 3. Stop / Cancel resets busy state and drops stale async replies
tcltest::test auto-cancel-drops-stale-reply {cancel stops a busy turn and stale OnReply callbacks are ignored} -setup {
	::application::assistant::show
	::application::assistant::clear
	set savedPriv [array get ::application::assistant::Priv]
} -body {
	set oldGen $::application::assistant::TurnGen
	::application::assistant::SetBusy 1
	set stopDuring [$::application::assistant::Priv(stop) cget -state]
	set cancelled [::application::assistant::cancel]
	set busyAfter $::application::assistant::Priv(busy)
	set stopAfter [$::application::assistant::Priv(stop) cget -state]
	set msgCountBefore [llength $::application::assistant::Priv(messages)]
	# Simulate a stale reply from before cancel
	::application::assistant::OnReply 0 $oldGen [dict create ok 1 message [dict create content "STALE REPLY"]]
	set msgCountAfter [llength $::application::assistant::Priv(messages)]
	list $stopDuring $cancelled $busyAfter $stopAfter [expr {$msgCountBefore == $msgCountAfter}]
} -cleanup {
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
	::application::assistant::SetBusy 0
} -result {normal 1 0 disabled 1}

# 4. Interactive transcript links, clarify chips & offline guidance chips
tcltest::test auto-interactive-transcript {transcript decorates #game links, Nearest links, and embedded chips} -setup {
	::application::assistant::show
	::application::assistant::clear
} -body {
	::application::assistant::Append assistant "Found game #12. Nearest: New Game (new_game)."
	set ranges [$::application::assistant::Priv(text) tag ranges link]
	set bar [::application::assistant::AppendChips [list [list "Test Chip" {expr 1}]]]
	::application::assistant::ShowOfflineGuidance "something needing llm"
	list [expr {[llength $ranges] >= 4}] [winfo exists $bar]
} -cleanup {
	catch { ::application::assistant::clear }
	catch { wm withdraw .assistant }
} -result {1 1}

# 5. Game editing (play_moves, annotate_move, manage_variation, edit_game_headers) + Undo
tcltest::test auto-game-edit-and-undo {play_moves, annotate_move, manage_variation, headers, and assistant_undo work end-to-end} -setup {
	::application::assistant::undo::clear
	::scidb::game::new 8
	::scidb::game::switch 8
} -body {
	set startFen [::scidb::pos::fen]
	set rPlay [::application::assistant::runTool play_moves {moves {1. e4 e5 2. Nf3 Nc6}}]
	set afterPlayFen [::scidb::pos::fen]
	set rAnn [::application::assistant::runTool annotate_move {comment {Solid developing move} nag ! arrow f3e5 square d5 color green}]
	set rHdr [::application::assistant::runTool edit_game_headers {white {Alpha, Alice} black {Beta, Bob} event {Club Cup} result 1-0}]
	set rVar [::application::assistant::runTool manage_variation {action strip_comments}]
	# Undo strip_comments, edit_game_headers, annotate_move, play_moves
	set u1 [::application::assistant::runTool assistant_undo {}]
	set u2 [::application::assistant::runTool assistant_undo {}]
	set u3 [::application::assistant::runTool assistant_undo {}]
	set u4 [::application::assistant::runTool assistant_undo {}]
	set restoredFen [::scidb::pos::fen]
	list \
		[string match "Played e4 e5 Nf3 Nc6*" $rPlay] \
		[expr {$afterPlayFen ne $startFen}] \
		[string match "Annotated current move:*" $rAnn] \
		[string match "Updated game headers:*Alpha, Alice*" $rHdr] \
		[string match "Stripped all comments*" $rVar] \
		[string match "Undid:*" $u1] \
		[string match "Undid:*" $u4] \
		[expr {[lindex [split $restoredFen] 0] eq [lindex [split $startFen] 0]}]
} -cleanup {
	catch { ::scidb::game::release 8 }
	::application::assistant::undo::clear
} -result {1 1 1 1 1 1 1 1}

# 6. UI configuration + Undo (board flip & theme)
tcltest::test auto-configure-ui-and-undo {configure_ui flips board and assistant_undo restores it} -setup {
	::application::assistant::undo::clear
	set origFlip [::application::board::rotated?]
} -body {
	set bad [::application::assistant::runTool configure_ui {flip_board sideways}]
	if {![string match error:* $bad] || [::application::board::rotated?] != $origFlip} {
		error "invalid orientation should leave the board unchanged"
	}
	set want [expr {!$origFlip}]
	set r1 [::application::assistant::runTool configure_ui [dict create flip_board $want]]
	set afterFlip [::application::board::rotated?]
	set r2 [::application::assistant::runTool assistant_undo {}]
	set backFlip [::application::board::rotated?]
	list [string match "Updated interface:*" $r1] [expr {$afterFlip == $want}] [string match "Undid:*" $r2] [expr {$backFlip == $origFlip}]
} -cleanup {
	if {[::application::board::rotated?] != $origFlip} { catch { ::action::run board-flip } }
	::application::assistant::undo::clear
} -result {1 1 1 1}

# 7. Create DB + Save Game + Direct Export (PGN/HTML) + Overwrite Guard
tcltest::test auto-create-save-export {create_database, save_game, and export_games_direct work end-to-end} -setup {
	set savedConfirm $::application::assistant::Priv(confirm)
	set savedBulk $::action::BulkHook
	proc ::scidb::test::auto::yes {args} { return 1 }
	set ::application::assistant::Priv(confirm) ::scidb::test::auto::yes
	set ::action::BulkHook ::scidb::test::auto::yes
	set dbPath [file join $::scidb::test::auto::TmpDir auto_test.sci]
	set pgnOut [file join $::scidb::test::auto::TmpDir out.pgn]
	set htmlOut [file join $::scidb::test::auto::TmpDir out.html]
	file delete -force $dbPath [file rootname $dbPath].scg [file rootname $dbPath].scn $pgnOut $htmlOut
} -body {
	set rCreate [::application::assistant::runTool create_database [dict create path $dbPath type MyGames]]
	::scidb::game::new 8
	::scidb::game::switch 8
	::application::assistant::runTool play_moves {moves {1. d4 d5 2. c4 e6}}
	::application::assistant::runTool edit_game_headers {white {Carlsen, Magnus} black {Nakamura, Hikaru} event {Test}}
	set rSave [::application::assistant::runTool save_game {mode new}]
	set rExpPgn [::application::assistant::runTool export_games_direct [dict create filename $pgnOut format pgn scope database]]
	set rNoOverwrite [::application::assistant::runTool export_games_direct [dict create filename $pgnOut format pgn scope database overwrite 0]]
	set rExpHtml [::application::assistant::runTool export_games_direct [dict create filename $htmlOut format html scope database]]
	list \
		[string match "Created and selected new database*" $rCreate] \
		[string match "Saved game*" $rSave] \
		[file exists $pgnOut] \
		[string match "error: file already exists*" $rNoOverwrite] \
		[file exists $htmlOut] \
		[string match "*Exported*" $rExpPgn]
} -cleanup {
	catch { ::scidb::game::release 8 }
	catch { $::application::database::Vars(switcher) remove $dbPath }
	catch { ::scidb::db::close $dbPath }
	set ::application::assistant::Priv(confirm) $savedConfirm
	set ::action::BulkHook $savedBulk
	catch { rename ::scidb::test::auto::yes {} }
} -result {1 1 1 1 1 1}

# 8. Code-owned deterministic workflows (workspace_preset, study_opening, confirm-decline)
tcltest::test auto-workflows-deterministic {run_workflow executes workspace_preset and study_opening deterministically and honors decline} -setup {
	set savedConfirm $::application::assistant::Priv(confirm)
	proc ::scidb::test::auto::no {args} { return 0 }
	set ::application::assistant::Priv(confirm) ::scidb::test::auto::no
} -body {
	set rPreset [::application::assistant::runTool run_workflow {workflow workspace_preset preset study}]
	set rStudy [::application::assistant::runTool run_workflow {workflow study_opening opening Najdorf}]
	set rDecline [::application::assistant::runTool run_workflow {workflow import_and_clean source twic}]
	list \
		[string match "Workflow 'workspace_preset' complete*" $rPreset] \
		[string match "*Workflow 'study_opening'*" $rStudy] \
		[string match "*declined:*" $rDecline]
} -cleanup {
	set ::application::assistant::Priv(confirm) $savedConfirm
	catch { rename ::scidb::test::auto::no {} }
} -result {1 1 1}

# 9. Media control, 3D Board control, Lichess study guard
tcltest::test auto-media-3d-lichess {media_control, board3d_control, and import_lichess_study guard work cleanly} -body {
	set rMed [::application::assistant::runTool media_control {action status}]
	set r3dShow [::application::assistant::runTool board3d_control {action show camera top}]
	set isOpen3d [::board3d::isOpen]
	set r3dHide [::application::assistant::runTool board3d_control {action hide}]
	set isClosed3d [expr {![::board3d::isOpen]}]
	set savedConfirm $::application::assistant::Priv(confirm)
	set savedBulk $::action::BulkHook
	proc ::scidb::test::auto::yes2 {args} { return 1 }
	set ::application::assistant::Priv(confirm) ::scidb::test::auto::yes2
	set ::action::BulkHook ::scidb::test::auto::yes2
	set rBadStudy [::application::assistant::runTool import_lichess_study {study {not-a-valid-study-url}}]
	set ::application::assistant::Priv(confirm) $savedConfirm
	set ::action::BulkHook $savedBulk
	catch { rename ::scidb::test::auto::yes2 {} }
	list \
		[string match "Media*" $rMed] \
		[string match "3D board:*" $r3dShow] \
		$isOpen3d \
		$isClosed3d \
		[string match "error: expected a Lichess study URL*" $rBadStudy]
} -result {1 1 1 1 1}

# 10. Tournament Director full conversational Swiss lifecycle
tcltest::test auto-td-swiss-lifecycle {td_create_event -> td_register_player -> td_pair_round -> td_enter_result -> td_standings -> td_export_trf} -setup {
	set pgnTd [file join $::scidb::test::auto::TmpDir td_export.pgn]
	file delete -force $pgnTd
} -body {
	set rCreate [::application::assistant::runTool td_create_event {name {Assistant Swiss Test} system swiss kind human rounds 3 players {Alice Bob Carol Dave}}]
	set rStatus [::application::assistant::runTool td_status {}]
	set rPair [::application::assistant::runTool td_pair_round {round 1}]
	set rRes1 [::application::assistant::runTool td_enter_result {round 1 board 1 result 1-0}]
	set rRes2 [::application::assistant::runTool td_enter_result {round 1 board 2 result 1/2-1/2}]
	set rStand [::application::assistant::runTool td_standings {}]
	set rExp [::application::assistant::runTool td_export_trf [dict create filename $pgnTd format pgn overwrite 1]]
	list \
		[string match "Created swiss tournament*" $rCreate] \
		[string match "Tournament status:*" $rStatus] \
		[string match "Paired round 1*" $rPair] \
		[string match "Recorded Round 1 Board 1 result: 1-0*" $rRes1] \
		[string match "Recorded Round 1 Board 2 result: 1/2-1/2*" $rRes2] \
		[expr {[string length $rStand] > 10}] \
		[file exists $pgnTd]
} -result {1 1 1 1 1 1 1}

# 11. Play vs Engine immediate start (no setup dialog dead-end)
tcltest::test auto-play-engine-direct {play_engine starts a live game immediately against the default engine} -body {
	set rPlay [::application::assistant::runTool play_engine {color white time_control 5+3 elo 1500}]
	set running [expr {[info exists ::playengine::Priv(engine)] && $::playengine::Priv(engine) ne ""}]
	catch { ::playengine::Finish }
	list [string match "Started game against*" $rPlay] $running
} -result {1 1}

catch { ::playengine::Finish }
catch { ::board3d::closeViewer }
catch { ::td::ui::Close }
catch { ::application::assistant::panel::Hide }
foreach w [winfo children .] {
	if {$w eq ".application"} { continue }
	if {![catch { wm state $w } st] && $st eq "normal"} {
		catch { destroy $w }
	}
}
catch { ::application::assistant::undo::clear }
file delete -force $::scidb::test::auto::TmpDir
tcltest::cleanupTests
