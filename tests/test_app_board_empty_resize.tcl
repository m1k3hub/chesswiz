# The board is redrawn whenever its pane changes size, also when no game is
# open. The material and check displays then have no game to ask.
package require tcltest 2.5
source [file join [file dirname [info script]] app_wait.tcl]
::scidb::test::wait::ready

namespace eval ::scidb::test::emptyboard {
	variable errors {}
	# A failed core check has an empty message; keep where it was raised.
	proc report {msg opts} { variable errors; lappend errors [dict get $opts -errorinfo] }
	# Resize the main window as a user does and wait for the board to follow.
	proc resize {dw dh} {
		variable ::application::board::Vars
		scan [wm geometry .application] "%dx%d" w h
		set before $Vars(dimensions)
		wm geometry .application [expr {$w + $dw}]x[expr {$h + $dh}]
		::scidb::test::wait::until "\$::application::board::Vars(dimensions) ne {$before}"
		update idletasks
	}
	proc run {} {
		variable errors {}
		set previous [interp bgerror {}]
		interp bgerror {} [namespace code report]
		try {
			resize -160 -120
			resize 160 120
			::scidb::test::wait::until {!$::application::board::Rebuilding}
		} finally { interp bgerror {} $previous }
		return $errors
	}
	proc figures {} { llength [$::application::board::Vars(widget:frame) find withtag material] }
}

# Closing the notation pane releases the placeholder game that stands behind
# an empty board, so nothing at all is open until the pane comes back.
tcltest::test board-empty-resize {the board can be resized after the notation pane is closed with no game open} -body {
	::application::switchTab board
	update
	set result [::scidb::game::query open?]
	set twm [::application::twm board]
	::action::run c9.close [dict create object \
		[dict create paneUid editor twm $twm frame [$twm leaf editor]]]
	update
	lappend result [::scidb::game::query open?] [::scidb::test::emptyboard::run]
	# Turning the board round redraws the same displays.
	lappend result [catch {
		::application::board::Rotate $::application::board::Vars(widget:frame)
		::application::board::Rotate $::application::board::Vars(widget:frame)
	}]
} -cleanup {
	::application::openPane editor
	update
} -result {1 0 {} 0}

# The guard must not cost a real game its material display.
tcltest::test board-empty-resize-material {a game with uneven material still shows it after resizing} -body {
	::menu::gameNew .application
	update
	::scidb::game::clear {4k3/8/8/8/8/8/8/R3K3 w - - 0 1}
	update
	set errors [::scidb::test::emptyboard::run]
	list $errors [::scidb::test::emptyboard::figures]
} -result {{} 1}

tcltest::cleanupTests
