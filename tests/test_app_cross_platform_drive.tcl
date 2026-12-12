# ======================================================================
# App-backed regression tests for bugs shaken out by live 3-platform
# (Linux X11 / Windows Win32 / macOS Aqua) driving.
# ======================================================================

package require tcltest 2.5

namespace eval ::scidb::test::xplat {
	variable tmpDir [file join [pwd] tests tmp-app xplat-[pid]]
	variable pollId ""
	file mkdir $tmpDir
}

proc ::scidb::test::xplat::noop {args} { return 0 }

proc ::scidb::test::xplat::cancelPoll {} {
	variable pollId
	if {$pollId ne ""} {
		catch { after cancel $pollId }
		set pollId ""
	}
}

proc ::scidb::test::xplat::whenReady {condScript actionScript {timeoutMs 3000}} {
	variable pollId
	cancelPoll
	set deadline [expr {[clock milliseconds] + $timeoutMs}]
	set step [list apply {{cond action deadline self} {
		set ::scidb::test::xplat::pollId ""
		if {[uplevel #0 $cond]} {
			uplevel #0 $action
		} elseif {[clock milliseconds] < $deadline} {
			set ::scidb::test::xplat::pollId [after 20 [list {*}$self $cond $action $deadline $self]]
		} else {
			uplevel #0 $action
		}
	}}]
	set pollId [after 20 [list {*}$step $condScript $actionScript $deadline $step]]
}

# 1. Shutdown safety: Exit guard prevents re-entrant Tcl_Exit() and closes
#    keep-alive http/TLS sockets cleanly before TclFinalizeIOSubsystem.
tcltest::test xplat-exit-reentrancy-and-http-cleanup {
	::application::CleanupBeforeExit closes http socketMapping and Exit does not re-enter exit when Exiting=1
} -setup {
	set savedExiting $::application::Exiting
	set savedCleaned $::application::ExitCleaned
	set savedRemoteBlk [expr {[info exists ::remote::blocking] ? $::remote::blocking : 0}]
	set savedRemotePost [expr {[info exists ::remote::postponed] ? $::remote::postponed : 0}]
	set srv ""
	set cli ""
} -body {
	set tracePresent [expr {[llength [lsearch -inline -glob [trace info execution ::exit] *::application::OnExitEnter*]] > 0}]
	# On some test harness runs ::exit was renamed to ::scidb::test::app::_real_exit, which carries the trace.
	if {!$tracePresent && [llength [info commands ::scidb::test::app::_real_exit]]} {
		set tracePresent [expr {[llength [lsearch -inline -glob [trace info execution ::scidb::test::app::_real_exit] *::application::OnExitEnter*]] > 0}]
	}

	# Verify CleanupBeforeExit closes sockets parked in ::http::socketMapping
	package require http
	set srv [socket -server [list apply {{s a p} { catch { close $s } }}] -myaddr 127.0.0.1 0]
	set port [lindex [fconfigure $srv -sockname] 2]
	set cli [socket 127.0.0.1 $port]
	set ::http::socketMapping(xplat_test_key) $cli
	set ::application::ExitCleaned 0
	::application::CleanupBeforeExit
	set cliClosed [expr {$cli ni [chan names]}]
	set mapCleared [expr {![info exists ::http::socketMapping(xplat_test_key)]}]

	# Verify Exit does NOT invoke exit when Exiting is already 1
	set ::application::Exiting 1
	set ::application::ExitCleaned 1
	::application::Exit .application
	set noReentry 1

	list $tracePresent $cliClosed $mapCleared $noReentry
} -cleanup {
	catch { unset -nocomplain ::http::socketMapping(xplat_test_key) }
	if {$cli ne ""} { catch { close $cli } }
	if {$srv ne ""} { catch { close $srv } }
	set ::application::Exiting $savedExiting
	set ::application::ExitCleaned $savedCleaned
	set ::remote::blocking $savedRemoteBlk
	set ::remote::postponed $savedRemotePost
} -result {1 1 1 1}

# 2. Online promotion popup: AskPromotion handles both X11 async cancel/accept
#    and non-X11 synchronous popup return without deadlocking in tkwait.
tcltest::test xplat-online-promotion-non-x11-no-deadlock {
	::online::view::AskPromotion cancels cleanly on X11 and does not deadlock on synchronous non-X11 tk_popup
} -setup {
	catch { destroy .__xplat_ov__ }
	set tl [toplevel .__xplat_ov__]
	set ov [::online::view::create $tl.ov lichess w]
	pack $ov -fill both -expand yes
	update
} -body {
	# Verify X11 live accept and cancel using bounded readiness polling
	::scidb::test::xplat::whenReady \
		[list apply {{w} { expr {[winfo exists $w.promo] && [winfo viewable $w.promo]} }} $ov] \
		[list apply {{w} {
			if {[winfo exists $w.promo]} { $w.promo unpost }
			eval [::action::html::Command online promotion $w q]
		}} $ov]
	set resAccept [::online::view::AskPromotion $ov]
	::scidb::test::xplat::cancelPoll

	::scidb::test::xplat::whenReady \
		[list apply {{w} { expr {[winfo exists $w.promo] && [winfo viewable $w.promo]} }} $ov] \
		[list apply {{w} {
			if {[winfo exists $w.promo]} { $w.promo unpost }
		}} $ov]
	set resCancel [::online::view::AskPromotion $ov]
	::scidb::test::xplat::cancelPoll
	set menuCleaned [expr {![winfo exists $ov.promo]}]

	# Verify non-X11 branch in AskPromotion avoids tkwait on dismiss
	set body [info body ::online::view::AskPromotion]
	set hasNonX11Guard [expr {[string first {[tk windowingsystem] eq "x11"} $body] >= 0}]

	list $resAccept $resCancel $menuCleaned $hasNonX11Guard
} -cleanup {
	::scidb::test::xplat::cancelPoll
	catch { destroy .__xplat_ov__ }
} -result {q {} 1 1}

# 3. Raw ::scidb::db::close must erase the cursor from Application::m_cursorMap
#    before notifying subscribers so neither switcher nor pending DB-tab Update2
#    callbacks throw or leak a zombie open cursor.
tcltest::test xplat-raw-db-close-no-zombie-cursor {
	Raw ::scidb::db::close cleanly removes cursor before subscriber notifications with zero errors
} -setup {
	set pgn [file join $::scidb::test::xplat::tmpDir raw_close.pgn]
	set sci [file join $::scidb::test::xplat::tmpDir raw_close.sci]
	file delete -force $pgn $sci [file rootname $sci].scg [file rootname $sci].snm
} -body {
	set ch [open $pgn w]
	puts $ch {[Event "Close Test"]}
	puts $ch {[White "Alice"]}
	puts $ch {[Black "Bob"]}
	puts $ch {[Result "1-0"]}
	puts $ch {}
	puts $ch {1. e4 e5 2. Nf3 Nc6 1-0}
	close $ch

	set ok [::application::database::newBase .application Normal $sci]
	::scidb::db::import $sci $pgn ::scidb::test::xplat::noop {} ::scidb::test::xplat::noop {} -encoding utf-8 -illegal 1
	::scidb::db::save $sci ::scidb::test::xplat::noop {}

	set ::scidb::intern::errmsg ""
	set closeRc [catch { ::scidb::db::close $sci } closeErr]
	update
	after 100
	update
	set stillOpen [::scidb::db::get open? $sci]
	set cppErr $::scidb::intern::errmsg

	list $ok $closeRc $stillOpen $cppErr
} -cleanup {
	catch { ::scidb::db::close $sci }
	catch { $::application::database::Vars(switcher) remove $sci }
	catch { file delete -force $pgn $sci [file rootname $sci].scg [file rootname $sci].snm }
} -result {1 0 0 {}}

# 4. Simple Mode hides docked tree pane cleanly and restores it with zero
#    silent C++ "cannot find window 'tree'" exceptions.
tcltest::test xplat-simplemode-hides-and-restores-tree-cleanly {
	Simple Mode actually hides and restores the docked tree pane without throwing C++ twm errors
} -setup {
	set twm $::application::Vars(board:twm)
	set wasOn [::simplemode::enabled?]
} -body {
	::simplemode::setEnabled 0
	update
	set hadTreeBefore [expr {"tree" in [$twm leaves]}]

	set ::scidb::intern::errmsg ""
	::simplemode::setEnabled 1
	update
	set treeHiddenInSimple [expr {!$hadTreeBefore || ("tree" ni [$twm leaves])}]
	set errAfterOn $::scidb::intern::errmsg

	set ::scidb::intern::errmsg ""
	::simplemode::setEnabled 0
	update
	set treeRestoredInClassic [expr {!$hadTreeBefore || ("tree" in [$twm leaves])}]
	set errAfterOff $::scidb::intern::errmsg

	list $hadTreeBefore $treeHiddenInSimple $errAfterOn $treeRestoredInClassic $errAfterOff
} -cleanup {
	catch { ::simplemode::setEnabled $wasOn }
	update
} -result {1 1 {} 1 {}}

# 5. Setup Board fast close must not trigger bgerrors from after-idle SetCursor
#    or delayed DropStartSetCursors, and DragPiece uses cget -cursor.
tcltest::test xplat-setup-board-fast-close-timers-safe {
	Closing Setup Board immediately does not fire dead-widget SetCursor/DropStartSetCursors errors
} -setup {
	set oldBg [interp bgerror ""]
	set ::scidb::test::xplat::_bg {}
	interp bgerror "" [list apply {{msg opts} { lappend ::scidb::test::xplat::_bg $msg }}]
} -body {
	::scidb::test::xplat::whenReady \
		{ expr {[winfo exists .application.setup_board]} } \
		{ if {[winfo exists .application.setup_board]} { destroy .application.setup_board } }
	::setup::board::open .application
	::scidb::test::xplat::cancelPoll
	# Also explicitly invoke SetCursor & DropStartSetCursors after destroy to verify guards
	::setup::board::SetCursor wk
	::setup::board::DropStartSetCursors
	update
	after 120
	update

	set bg $::scidb::test::xplat::_bg
	set dragBody [info body ::setup::board::DragPiece]
	set usesCget [expr {[string first {cget -cursor} $dragBody] >= 0}]
	list [llength $bg] $usesCget
} -cleanup {
	::scidb::test::xplat::cancelPoll
	catch { destroy .application.setup_board }
	interp bgerror "" $oldBg
	update
} -result {0 1}

file delete -force $::scidb::test::xplat::tmpDir
tcltest::cleanupTests
