# ======================================================================
# Scidb App Test -- Codebase Audit Regression Suite
# Exercises live Chesswiz C++ and Tcl fixes end-to-end under Xvfb+openbox.
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::audit {
	variable tmpDir [file join [pwd] tests tmp-app audit-reg-[pid]]
	variable bgErrors {}
}

proc ::scidb::test::audit::setupDir {} {
	variable tmpDir
	file delete -force $tmpDir
	file mkdir $tmpDir
	return $tmpDir
}

proc ::scidb::test::audit::cleanupDir {} {
	variable tmpDir
	catch { file delete -force $tmpDir }
}

# 1. HTML sanitizer double-decode XSS bypass (src/html/html_sanitize.h)
tcltest::test audit-html-sanitize-double-decode {
	Double-encoded javascript: URI must not survive ::scidb::html::sanitize.
} -body {
	set res [::scidb::html::sanitize {<a href="&amp;#106;avascript:alert(1)">click</a>} ""]
	set html [dict get $res html]
	set hasJs [regexp -nocase {javascript:} $html]
	set hasRawEntity [string match {*&#106;avascript*} $html]
	list $hasJs $hasRawEntity
} -result {0 0}

# 2. PgnReader empty variation with NAG / mark (src/db/db_pgn_reader.cpp)
tcltest::test audit-pgn-empty-variation-nag {
	Importing PGN with empty variation containing NAG or mark must not crash.
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	set pgn1 "\[Event \"T\"\]\n\[Site \"?\"\]\n\[Date \"2025.01.01\"\]\n\[Round \"1\"\]\n\[White \"A\"\]\n\[Black \"B\"\]\n\[Result \"*\"\]\n\n1. e4 (\$1) *\n"
	set pgn2 "\[Event \"T\"\]\n\[Site \"?\"\]\n\[Date \"2025.01.01\"\]\n\[Round \"1\"\]\n\[White \"A\"\]\n\[Black \"B\"\]\n\[Result \"*\"\]\n\n1. e4 ({\[%csl Ge4\]}) *\n"
	set r1 [catch { ::scidb::game::import $pos $pgn1 } e1]
	set r2 [catch { ::scidb::game::import $pos $pgn2 } e2]
	list $r1 $r2
} -result {0 0}

# 3. SCI eventbase hardcoded ID 0 for first alphabetical event (src/db/sci/sci_codec.cpp)
tcltest::test audit-sci-eventbase-first-id {
	Reopening and resaving a .sci database must preserve Event IDs when alphabetical first event has flags != 0.
} -setup {
	set dir [::scidb::test::audit::setupDir]
	set db [file join $dir evtest.sci]
	set pgn [file join $dir evtest.pgn]
	set fh [open $pgn w]
	puts $fh {[Event "Beta"]}
	puts $fh {[Site "S1"]}
	puts $fh {[Date "2025.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "W1"]}
	puts $fh {[Black "B1"]}
	puts $fh {[Result "1-0"]}
	puts $fh {}
	puts $fh {1. e4 e5 1-0}
	puts $fh {}
	puts $fh {[Event "Alpha"]}
	puts $fh {[EventDate "2025.02.03"]}
	puts $fh {[Site "S2"]}
	puts $fh {[Date "2025.02.03"]}
	puts $fh {[Round "2"]}
	puts $fh {[White "W2"]}
	puts $fh {[Black "B2"]}
	puts $fh {[Result "0-1"]}
	puts $fh {}
	puts $fh {1. d4 d5 0-1}
	close $fh
} -body {
	proc ::scidb::test::audit::noop {args} { return 0 }
	::scidb::db::new $db Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $db $db
	::scidb::db::import $db $pgn ::scidb::test::audit::noop {} ::scidb::test::audit::noop {} -encoding utf-8 -illegal 1
	::scidb::db::save $db ::scidb::test::audit::noop {}
	::scidb::db::close $db

	# Reopen (readEventbase runs with Alpha alphabetically first, ID=1, flags!=0)
	::scidb::db::load $db ::scidb::test::audit::noop {} -encoding utf-8
	# Trigger another save by importing a 3rd game
	set pgn3 [file join $dir evtest3.pgn]
	set fh [open $pgn3 w]
	puts $fh {[Event "Gamma"]}
	puts $fh {[Site "S3"]}
	puts $fh {[Date "2025.03.01"]}
	puts $fh {[Round "3"]}
	puts $fh {[White "W3"]}
	puts $fh {[Black "B3"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. c4 c5 *}
	close $fh
	::scidb::db::import $db $pgn3 ::scidb::test::audit::noop {} ::scidb::test::audit::noop {} -encoding utf-8 -illegal 1
	::scidb::db::save $db ::scidb::test::audit::noop {}
	::scidb::db::close $db

	# Reopen again and verify game 1 (0-based) still has Event "Alpha"
	::scidb::db::load $db ::scidb::test::audit::noop {} -encoding utf-8
	set tmpPos [expr {$::game::MaxPosition + 1}]
	catch { ::scidb::game::release $tmpPos }
	::scidb::game::load $tmpPos $db Normal 1 ""
	set ev ""
	foreach pair [::scidb::game::tags $tmpPos] {
		if {[lindex $pair 0] eq "Event"} { set ev [lindex $pair 1] }
	}
	catch { ::scidb::game::release $tmpPos }
	::scidb::db::close $db
	set ev
} -cleanup {
	catch { ::scidb::db::close $db }
	::scidb::test::audit::cleanupDir
} -result {Alpha}

# 4. SCI correspondence clock on move 1 (src/db/sci/sci_encoder.cpp, db_time_table.cpp)
tcltest::test audit-sci-correspondence-move1 {
	Saving and reloading a .sci game with correspondence clock on move 1 must not corrupt move stream.
} -setup {
	set dir [::scidb::test::audit::setupDir]
	set db [file join $dir corr1.sci]
	set pgn [file join $dir corr1.pgn]
	set fh [open $pgn w]
	puts $fh {[Event "Corr"]}
	puts $fh {[Site "?"]}
	puts $fh {[Date "2025.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "A"]}
	puts $fh {[Black "B"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. e4 {[%cclk P28DT12H30M]} 1... e5 2. Nf3 Nc6 *}
	close $fh
} -body {
	proc ::scidb::test::audit::noop {args} { return 0 }
	::scidb::db::new $db Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $db $db
	::scidb::db::import $db $pgn ::scidb::test::audit::noop {} ::scidb::test::audit::noop {} -encoding utf-8 -illegal 1
	::scidb::db::save $db ::scidb::test::audit::noop {}
	::scidb::db::close $db

	::scidb::db::load $db ::scidb::test::audit::noop {} -encoding utf-8
	set tmpPos [expr {$::game::MaxPosition + 1}]
	catch { ::scidb::game::release $tmpPos }
	set rc [catch { ::scidb::game::load $tmpPos $db Normal 0 "" } err]
	set out ""
	if {$rc == 0} {
		set out [::scidb::game::toPGN original -position $tmpPos]
	}
	catch { ::scidb::game::release $tmpPos }
	::scidb::db::close $db
	list $rc [string match {*Nf3*} $out] [string match {*Nc6*} $out]
} -cleanup {
	catch { ::scidb::db::close $db }
	::scidb::test::audit::cleanupDir
} -result {0 1 1}

# 5. ::scidb::tk::wm uppercase subcommand must not abort (src/tk/tk_window_manager.cpp)
tcltest::test audit-tk-wm-case-insensitive {
	Uppercase decoration subcommand in ::scidb::tk::wm must not hit M_ASSERT abort.
} -constraints [list unix] -body {
	set tl .application.__audit_wm_test__
	catch { destroy $tl }
	toplevel $tl
	update idletasks
	set rc [catch { ::scidb::tk::wm Dialog $tl } err]
	destroy $tl
	set rc
} -result 0

# 6. Messagebox Escape binding on single- and multi-button dialogs (tcl/dialogs/messagebox.tcl)
tcltest::test audit-messagebox-escape {
	Escape key works on single-button and multi-button modal messageboxes without error.
} -setup {
	set savedNi [::dialog::nonInteractive]
	::dialog::nonInteractive 0
	proc ::scidb::test::audit::sendEscapeToAlert {{tries 40}} {
		set cur [lsearch -inline -glob [winfo children .application] {.application.alert*}]
		if {$cur ne "" && [winfo exists $cur] && [winfo ismapped $cur]} {
			event generate $cur <Escape>
			return
		}
		if {$tries > 0} {
			after 50 [list ::scidb::test::audit::sendEscapeToAlert [expr {$tries - 1}]]
		} elseif {$cur ne "" && [winfo exists $cur]} {
			destroy $cur
		}
	}
} -body {
	set aid1 [after 50 [list ::scidb::test::audit::sendEscapeToAlert]]
	set r1 [::dialog::alert -parent .application -type question -buttons {ok} -message "Single button test"]
	after cancel $aid1

	set aid2 [after 50 [list ::scidb::test::audit::sendEscapeToAlert]]
	set r2 [::dialog::question -parent .application -message "Multi button test"]
	after cancel $aid2

	list $r1 $r2
} -cleanup {
	::dialog::nonInteractive $savedNi
} -result {ok no}

# 7. Choosefont with +x+y geometry (tcl/dialogs/choosefont.tcl)
tcltest::test audit-choosefont-geometry-pos {
	choosefont OpenDialog with -geometry WxH+X+Y must not fail on undefined uw/uh or child destroy.
} -setup {
	proc ::scidb::test::audit::driveChoosefont {{tries 40}} {
		set dlg .application.__choosefont__
		if {[winfo exists $dlg] && [winfo ismapped $dlg] && [winfo exists $dlg.buttons.cancel]} {
			set p [tk::frame $dlg.__probe__]
			destroy $p
			set ::scidb::test::audit::cfStillMapped [info exists ::dialog::choosefont::Map(.application)]
			$dlg.buttons.cancel invoke
			return
		}
		if {$tries > 0} {
			after 50 [list ::scidb::test::audit::driveChoosefont [expr {$tries - 1}]]
		} elseif {[winfo exists $dlg]} {
			destroy $dlg
		}
	}
} -body {
	set aid [after 50 [list ::scidb::test::audit::driveChoosefont]]
	set ::scidb::test::audit::cfStillMapped 0
	set rc [catch {
		::dialog::choosefont TkTextFont -parent .application -geometry 500x350+100+100
	} err]
	after cancel $aid
	list $rc $::scidb::test::audit::cfStillMapped
} -cleanup {
	catch { destroy .application.__choosefont__ }
} -result {0 1}

# 8. ::remote::IncomingOffered malformed Tcl list (tcl/exec.tcl)
tcltest::test audit-remote-incoming-malformed {
	Malformed brace line sent to ::remote::IncomingOffered must close socket without error.
} -body {
	set ::scidb::test::audit::srvChan ""
	set srv [socket -server [list apply {{chan addr port} {
		set ::scidb::test::audit::srvChan $chan
		fconfigure $chan -blocking 0 -encoding utf-8
	}}] -myaddr 127.0.0.1 0]
	set port [lindex [fconfigure $srv -sockname] 2]
	set cli [socket 127.0.0.1 $port]
	puts $cli "foo \{bar"
	flush $cli
	update
	set rc [catch { ::remote::IncomingOffered $::scidb::test::audit::srvChan } err]
	set closed [expr {$::scidb::test::audit::srvChan ni [chan names]}]
	catch { close $cli }
	catch { close $srv }
	list $rc $closed
} -result {0 1}

# 9. ::widget::buttonSetText Help <<LanguageChanged>> & non-duplicating traces (tcl/widgets/misc.tcl)
tcltest::test audit-buttonsettext-traces {
	buttonSetText must handle Help <<LanguageChanged>> and not duplicate traces on repeated writes.
} -body {
	set f .application.__audit_btn_test__
	catch { destroy $f }
	ttk::frame $f
	set ::scidb::test::audit::btnLabel "&OK"
	set ::scidb::test::audit::hlpLabel "&Help"
	ttk::button $f.ok
	ttk::button $f.hlp
	::widget::buttonSetText $f.ok ::scidb::test::audit::btnLabel
	::widget::buttonSetText $f.hlp ::scidb::test::audit::hlpLabel
	set rc [catch { event generate $f.hlp <<LanguageChanged>> } err]
	set ::scidb::test::audit::btnLabel "&Accept"
	set ::scidb::test::audit::btnLabel "&Confirm"
	set tcount [llength [trace info variable ::scidb::test::audit::btnLabel]]
	destroy $f
	set tafter [llength [trace info variable ::scidb::test::audit::btnLabel]]
	unset -nocomplain ::scidb::test::audit::btnLabel ::scidb::test::audit::hlpLabel
	list $rc $tcount $tafter
} -result {0 1 0}

# 10. ::progress::DoCmd when .progress does not exist (tcl/progress.tcl)
tcltest::test audit-progress-destroyed-docmd {
	::progress::DoCmd callbacks must not crash if .progress was destroyed.
} -body {
	catch { destroy .progress }
	set r1 [catch { ::progress::DoCmd .application start 100 }]
	set r2 [catch { ::progress::DoCmd .application message "50% done" }]
	set r3 [catch { ::dialog::progressbar::interruptable? .progress }]
	list $r1 $r2 $r3
} -result {0 0 0}

# 11. ::database::switcher::ShowDescription on closed database (tcl/widgets/database-switcher.tcl)
tcltest::test audit-switcher-closed-db {
	ShowDescription must ignore databases that are not open.
} -body {
	set sw $::application::database::Vars(switcher)
	upvar #0 ::database::switcher::${sw}::Vars Vars
	set origBases $Vars(bases)
	set has999 [info exists Vars(map:999)]
	if {$has999} { set orig999 $Vars(map:999) }
	set idx [llength $Vars(bases)]
	lappend Vars(bases) [list 999 Normal /nonexistent/closed.sci]
	set Vars(map:999) $idx
	set rc [catch { ::database::switcher::ShowDescription $sw 999 } err]
	set Vars(bases) $origBases
	if {$has999} { set Vars(map:999) $orig999 } else { unset -nocomplain Vars(map:999) }
	set rc
} -result 0

# 12. Odd-player round-robin pairing & td.start current_round preservation (tcl/td-pair.tcl, tcl/td-model.tcl)
tcltest::test audit-td-odd-roundrobin-and-start {
	3-player round-robin pairs all rounds (including even rounds) without dict error, and td.start keeps current_round >= 1.
} -body {
	set players [list \
		[dict create id p1 name P1] \
		[dict create id p2 name P2] \
		[dict create id p3 name P3]]
	set pairings [::td::pair::RoundRobin $players 0 white {} {}]
	set rounds [lsort -unique -integer [lmap p $pairings { dict get $p round }]]
	set state [dict create system round-robin status setup rounds 3 current_round 1 players $players pairings {} colour_lot white opening {} opening_name {} revision 0 created 1700000000 updated 1700000000]
	lassign [::td::model::Apply start [dict create state $state now 1700000001] [dict create round 0]] newState res _ _
	list $rounds [dict get $newState current_round] [dict get $newState status]
} -result {{1 2 3} 1 active}

# 13. Checkup HTML report SVG x attribute (tcl/app-checkup.tcl)
tcltest::test audit-checkup-html-svg-x {
	::checkup::renderHtml must evaluate loss bar x coordinate rather than emitting literal [expr ...].
} -body {
	set rep [dict create \
		player "TestPlayer" \
		totalGames 10 wins 4 draws 2 losses 4 \
		scorePct 50.0 whiteScorePct 50.0 blackScorePct 50.0 \
		whiteGames 5 blackGames 5 \
		recentForm {W D L} \
		studyPlan {"Review endgames"} \
		openings {} priorityLosses {} \
		generatedAt "2026-12-05"]
	set html [::checkup::renderHtml $rep]
	list [string match {*\[expr*} $html] [regexp {<rect x="[0-9.]+"} $html]
} -result {0 1}

# 14. Assistant DoEditGameHeaders preserves moves (tcl/app-assistant-automate.tcl)
tcltest::test audit-assistant-edit-headers-preserves-moves {
	DoEditGameHeaders must preserve existing moves and comments when updating headers.
} -body {
	::application::pgn::ensureScratchGame
	set pos [::scidb::game::current]
	set pgn "\[Event \"Orig\"\]\n\[Site \"?\"\]\n\[Date \"2025.01.01\"\]\n\[Round \"1\"\]\n\[White \"OldW\"\]\n\[Black \"OldB\"\]\n\[Result \"*\"\]\n\n1. e4 e5 2. Nf3 Nc6 *\n"
	::scidb::game::import $pos $pgn
	set msg [::application::assistant::DoEditGameHeaders "Carlsen, Magnus" "" "" "" "" "" "" "" ""]
	set afterPgn [::scidb::game::toPGN modified]
	list [string match {*White=Carlsen, Magnus*} $msg] \
		[string match {*Carlsen, Magnus*} $afterPgn] \
		[string match {*Nf3*} $afterPgn] \
		[string match {*Nc6*} $afterPgn]
} -result {1 1 1 1}

# 15. Assistant DoSaveGame & DoStripDatabase on writable .sci database
tcltest::test audit-assistant-save-and-strip-database {
	DoSaveGame preserves game tags and DoStripDatabase strips comments cleanly.
} -setup {
	set dir [::scidb::test::audit::setupDir]
	set db [file join $dir asst_save.sci]
	::application::database::newBase .application Normal $db
	::application::database::switchToBase $db
} -body {
	::application::pgn::ensureScratchGame
	set pos [::scidb::game::current]
	set pgn "\[Event \"Audit Cup\"\]\n\[Site \"Lab\"\]\n\[Date \"2025.05.05\"\]\n\[Round \"1\"\]\n\[White \"Alice\"\]\n\[Black \"Bob\"\]\n\[Result \"1-0\"\]\n\n1. e4 {good move} e5 1-0\n"
	::scidb::game::import $pos $pgn
	set saveMsg [::application::assistant::DoSaveGame new]
	set stripMsg [::application::assistant::DoStripDatabase comments]

	# Reload game 0 and inspect tags & stripped comment
	set tmpPos [expr {$::game::MaxPosition + 1}]
	catch { ::scidb::game::release $tmpPos }
	::scidb::game::load $tmpPos $db Normal 0 ""
	set white ""
	foreach pair [::scidb::game::tags $tmpPos] {
		if {[lindex $pair 0] eq "White"} { set white [lindex $pair 1] }
	}
	set savedPos [::scidb::game::current]
	::scidb::game::switch $tmpPos
	set strippedPgn [::scidb::game::toPGN original]
	if {$savedPos >= 0} { catch { ::scidb::game::switch $savedPos } }
	catch { ::scidb::game::release $tmpPos }

	list [string match {Saved game*} $saveMsg] \
		[string match {Stripped comments*} $stripMsg] \
		$white \
		[string match {*good move*} $strippedPgn]
} -cleanup {
	catch { ::application::database::closeBase $db }
	::scidb::test::audit::cleanupDir
} -result {1 1 Alice 0}

# 16. Assistant DoManageVariation 1-based numbering (tcl/app-assistant-automate.tcl)
tcltest::test audit-assistant-manage-variation {
	DoManageVariation promotes variation #1 without off-by-one error.
} -body {
	::application::pgn::ensureScratchGame
	set pos [::scidb::game::current]
	set pgn "\[Event \"V\"\]\n\[Site \"?\"\]\n\[Date \"2025.01.01\"\]\n\[Round \"1\"\]\n\[White \"A\"\]\n\[Black \"B\"\]\n\[Result \"*\"\]\n\n1. e4 e5 (1... c5 2. Nf3) 2. Nf3 *\n"
	::scidb::game::import $pos $pgn {} {} -encoding utf-8 -variation 0
	::scidb::game::refresh $pos -immediate
	update
	::scidb::game::go start
	::scidb::game::go 1
	::scidb::game::go variation 0
	::scidb::game::go 1
	set msg [::application::assistant::DoManageVariation promote]
	set afterPgn [::scidb::game::toPGN modified]
	list [string match {Promoted variation*} $msg] [regexp {1\.\s*e4\s+c5} $afterPgn]
} -result {1 1}

# 17. Onboarding already-running summary keys (tcl/app-onboarding.tcl)
tcltest::test audit-onboarding-already-running {
	runHeadless while already running supplies full summary keys so OnAssistantSyncDone does not error.
} -body {
	set origRun $::application::onboarding::Priv(running)
	set ::application::onboarding::Priv(running) 1
	set got {}
	set rc [::application::onboarding::runHeadless {} [list set ::scidb::test::audit::onbSummary]]
	set ::application::onboarding::Priv(running) $origRun
	set s $::scidb::test::audit::onbSummary
	list $rc \
		[dict exists $s cancelled] \
		[dict exists $s reviewGame] \
		[dict exists $s myGamesBase] \
		[dict exists $s myGamesTotal] \
		[dict exists $s myGamesError]
} -result {0 1 1 1 1 1}

::tcltest::cleanupTests
return
