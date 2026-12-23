# ======================================================================
# Damaged or unusual input, driven through the real application: a PGN
# file with NUL bytes, a truncated game file, malformed FENs in the
# position setup dialog, and keys which do not belong to the game.
# ======================================================================

package require tcltest 2.5
source [file join [file dirname [info script]] app_wait.tcl]
::scidb::test::wait::ready

namespace eval ::scidb::test::damaged {
	variable dir [file normalize [file join [file dirname [info script]] tmp-app damaged-[pid]]]
	variable errors {}
	file mkdir $dir
}

proc ::scidb::test::damaged::nop {args} { return 0 }

proc ::scidb::test::damaged::WritePgn {path games} {
	set f [open $path wb]
	puts -nonewline $f [join $games "\n"]
	close $f
}

proc ::scidb::test::damaged::Game {white text} {
	return "\[Event \"Damaged\"\]\n\[White \"$white\"\]\n\[Black \"B\"\]\n\[Result \"*\"\]\n\n$text *\n"
}

# names of the players of White, as the game list shows them
proc ::scidb::test::damaged::ListedWhite {base names} {
	set twm [::application::twm games]
	set table [set ::application::database::games::${twm}::Priv(table)]
	set tree [::scrolledtable::tablePath $table]
	set found {}
	foreach item [$tree item children root] {
		set text [$tree item text $item]
		foreach name $names {
			if {[string match "*$name*" $text]} { lappend found $name }
		}
	}
	return $found
}

tcltest::test damaged-pgn-nul {games after a NUL byte are listed and playable} -setup {
	set pgn [file join $::scidb::test::damaged::dir nul.pgn]
	::scidb::test::damaged::WritePgn $pgn [list \
		[::scidb::test::damaged::Game First "1. e4 e5"] \
		"\0" \
		[::scidb::test::damaged::Game Second "1. d4 {a\0b} d5"] \
		[::scidb::test::damaged::Game Third "1. c4 c5 2. Nc3"]]
	set slot -1
} -body {
	::application::database::openBase .application $pgn 0
	::application::switchTab database
	::scidb::test::wait::until {[llength [::scidb::test::damaged::ListedWhite $pgn {First Second Third}]] == 3}
	set listed [::scidb::test::damaged::ListedWhite $pgn {First Second Third}]

	::application::switchTab board
	set slot [::game::new .application -base $pgn -variant Normal -number 2]
	::scidb::game::go -1 start
	set canvas [::board::diagram::canvas $::application::board::board]
	focus -force $canvas
	update
	foreach _ {1 2 3} { event generate $canvas <KeyPress-Right> }
	update
	list $listed [lindex [::scidb::game::fen] 0]
} -cleanup {
	if {$slot >= 0} {
		::application::pgn::release $slot
		::game::release $slot
	}
	catch { $::application::database::Vars(switcher) remove $pgn }
	catch { ::scidb::db::close $pgn }
	update
} -result {{First Second Third} rnbqkbnr/pp1ppppp/8/2p5/2P5/2N5/PP1PPPPP/R1BQKBNR}

tcltest::test damaged-sci-truncated {a truncated game file still opens; the readable games load} -setup {
	set pgn [file join $::scidb::test::damaged::dir trunc.pgn]
	set sci [file join $::scidb::test::damaged::dir trunc.sci]
	set copy [file join $::scidb::test::damaged::dir copy.sci]
	set games {}
	for {set i 0} {$i < 50} {incr i} {
		lappend games [::scidb::test::damaged::Game Player$i "1. e4 {some comment $i} e5"]
	}
	::scidb::test::damaged::WritePgn $pgn $games
	::scidb::db::open $pgn ::scidb::test::damaged::nop {} ::scidb::test::damaged::nop {}
	::scidb::db::new $sci Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $sci $sci
	::scidb::db::copy $pgn $sci {} ::scidb::test::damaged::nop {} ::scidb::test::damaged::nop {}
	::scidb::db::save $sci ::scidb::test::damaged::nop {}
	::scidb::db::close $sci
	::scidb::db::close $pgn
	set f [open [file rootname $sci].scg r+b]
	chan truncate $f [expr {[file size [file rootname $sci].scg]/2}]
	close $f
	set slot -1
} -body {
	::application::database::openBase .application $sci 0
	set count [::scidb::db::count games $sci Normal]
	::application::switchTab board
	set slot [::game::new .application -base $sci -variant Normal -number 0]
	::scidb::game::go -1 end
	update
	set fen [lindex [::scidb::game::fen] 0]
	# only the games inside of the file can be copied, the others are counted as rejected
	::scidb::db::new $copy Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $copy $copy
	::scidb::db::copy $sci $copy {} ::scidb::test::damaged::nop {} ::scidb::test::damaged::nop {}
	set copied [::scidb::db::count games $copy Normal]
	::scidb::db::close $copy
	list $count $fen [expr {$copied > 10 && $copied < 40 ? "partial" : $copied}]
} -cleanup {
	if {$slot >= 0} {
		::application::pgn::release $slot
		::game::release $slot
	}
	catch { $::application::database::Vars(switcher) remove $sci }
	catch { ::scidb::db::close $sci }
	update
} -result {50 rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR partial}

# Types FENs into the (modal) setup dialog; the script runs from the event loop
# while the dialog waits.
proc ::scidb::test::damaged::DriveSetup {fens} {
	variable result {}
	variable errors {}
	rename ::dialog::error [namespace current]::realError
	proc ::dialog::error {args} { lappend ::scidb::test::damaged::errors [dict get $args -message] }
	after 300 [list [namespace current]::TypeFens $fens]
	set rc [catch { ::setup::board::open .application } msg opts]
	rename ::dialog::error {}
	rename [namespace current]::realError ::dialog::error
	return -options $opts $result
}

proc ::scidb::test::damaged::TypeFens {fens} {
	variable result
	variable errors
	set dlg .application.setup_board
	if {[catch {
		set entry $::setup::board::Vars(combo)
		foreach fen $fens {
			set errors {}
			set before [::board::diagram::data $::setup::board::Vars(board)]
			focus -force $entry
			update
			$entry delete 0 end
			$entry insert 0 $fen
			focus -force $dlg.cancel
			update
			set after [::board::diagram::data $::setup::board::Vars(board)]
			lappend result [list [llength $errors] [expr {$before ne $after}]]
		}
	} msg]} { lappend result "failed: $msg" }
	if {[winfo exists $dlg]} { $dlg.cancel invoke }
}

tcltest::test damaged-fen-dialog {the setup dialog rejects malformed FENs and keeps its board} -setup {
	::util::source setup-board
} -body {
	# rank too long, rank too short, overlapping ranks, too few ranks; then a valid one
	::scidb::test::damaged::DriveSetup {
		{4k3/8/8/8/8/8/8/4K4 w - - 0 1}
		{4k3/7/8/8/8/8/8/4K3 w - - 0 1}
		{4k3/8/245/8/8/8/8/4K3 w - - 0 1}
		{4k3/8/8/8/8/8/4K3 w - - 0 1}
		{4k3/8/8/8/8/8/4P3/4K3 w - - 0 1}
	}
} -cleanup {
	update
} -result {{1 0} {1 0} {1 0} {1 0} {0 1}}

# After a new start position the PGN pane still shows the previous game for a moment;
# entering a bracket or a mark then asked for a key of this game, and the app crashed.
tcltest::test damaged-stale-key {keys of a previous game are harmless} -body {
	set result {}
	foreach key {m-0.90 m-0.90.3.91 m-0.1.7.2} {
		lappend result [::scidb::game::variation folded? $key]
		::scidb::game::variation fold $key 1
		lappend result [llength [::scidb::game::query marks $key]]
		lappend result [expr {[catch { ::scidb::game::go key $key }] in {0 1}}]
	}
	return $result
} -result {0 0 1 0 0 1 0 0 1}

file delete -force $::scidb::test::damaged::dir
tcltest::cleanupTests
