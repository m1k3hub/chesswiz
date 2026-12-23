# ======================================================================
# App test: Ctrl+C and Ctrl+V in the game list, typed as a user does
# ======================================================================
# The keys go to the focused table, not to the procs behind them, so a
# binding that never fires fails here.
# ======================================================================

package require tcltest 2.5
source [file join [file dirname [info script]] app_actions_support.tcl]
::scidb::test::actions::ready

namespace eval ::scidb::test::listkeys {}

proc ::scidb::test::listkeys::pgn {file prefix games} {
	set f [open $file w]
	for {set i 0} {$i < $games} {incr i} {
		puts $f "\[Event \"$prefix\"\]\n\[White \"$prefix White $i\"\]\n\[Black \"$prefix Black\"\]\n\[Result \"1-0\"\]\n\n1. e4 e5 2. Nf3 1-0\n"
	}
	close $f
	return $file
}

proc ::scidb::test::listkeys::show {base} {
	::application::database::switchToBase $base
	::application::switchTab database
	update
	set manager $::application::database::Vars(games).twm
	set path [set ::application::database::games::${manager}::Priv(table)]
	return [::scrolledtable::table $path]
}

proc ::scidb::test::listkeys::clickRow {table {row 0}} {
	for {set y 2} {$y < [winfo height $table.t]} {incr y 2} {
		if {[lindex [::table::identify $table 80 $y] 0] eq $row} { break }
	}
	event generate $table.t <Motion> -warp 1 -x 80 -y $y
	update
	event generate $table.t <ButtonPress-1> -time [expr {[clock milliseconds] & 0x7fffffff}] -x 80 -y $y
	event generate $table.t <ButtonRelease-1> -time [expr {[clock milliseconds] & 0x7fffffff}] -x 80 -y $y
	update
}

proc ::scidb::test::listkeys::key {table seq} {
	if {[::focus] ne "$table.t"} { ::focus -force $table.t; update }
	event generate $table.t $seq
	update
}

# The texts of the message cards on screen.
proc ::scidb::test::listkeys::cards {} {
	update
	set texts {}
	foreach card [winfo children $::dialog::notice::Holder] {
		if {[winfo ismapped $card.text]} { lappend texts [$card.text cget -text] }
	}
	return $texts
}

proc ::scidb::test::listkeys::clearCards {} {
	while {[llength $::dialog::notice::Cards]} { ::dialog::notice::Drop }
	update
}

set ::scidb::test::listkeys::src [::scidb::test::listkeys::pgn [file join $::env(HOME) keys-src.pgn] Source 3]
set ::scidb::test::listkeys::dst [::scidb::test::listkeys::pgn [file join $::env(HOME) keys-dst.pgn] Target 1]
foreach file [list $::scidb::test::listkeys::src $::scidb::test::listkeys::dst] {
	::application::database::openBase .application $file no
}
update

tcltest::test game-list-key-copy {a click only outlines a game, and Ctrl+C remembers that one} -body {
	::game::clipboard::clear
	set src $::scidb::test::listkeys::src
	set table [::scidb::test::listkeys::show $src]
	set result {}
	foreach row {0 2 1} {
		::scidb::test::listkeys::clickRow $table $row
		lappend result [llength [$table.t selection get]]
		::scidb::test::listkeys::key $table <Control-c>
		lappend result [expr {[::game::clipboard::entries] eq [list [list $src Normal [list $row]]]}]
	}
	set result
} -result {0 1 0 1 0 1}

tcltest::test game-list-key-paste {Ctrl+V adds the copied game to a writable PGN database} -body {
	set dst $::scidb::test::listkeys::dst
	set table [::scidb::test::listkeys::show $dst]
	::scidb::db::set readonly $dst 0
	::scidb::test::listkeys::clickRow $table
	::scidb::test::listkeys::key $table <Control-v>
	set why [::game::clipboard::reason $dst Normal]
	list [::scidb::db::count games $dst Normal] $why \
		[expr {"Source White 1" in [::scidb::db::get gameInfo 1 0 $dst Normal]}]
} -result {2 {} 1}

tcltest::test game-list-key-paste-refused {Ctrl+V shows why it cannot paste} -body {
	set dst $::scidb::test::listkeys::dst
	set table [::scidb::test::listkeys::show $dst]
	set before [::scidb::db::count games $dst Normal]
	set result {}
	::scidb::test::listkeys::clearCards
	::game::clipboard::clear
	::scidb::test::listkeys::key $table <Control-v>
	lappend result [expr {[::scidb::test::listkeys::cards] eq [list $::game::clipboard::mc::NothingToPaste]}]
	::scidb::test::listkeys::clearCards
	::game::clipboard::copy $::scidb::test::listkeys::src Normal {0}
	::scidb::db::set readonly $dst 1
	::scidb::test::listkeys::key $table <Control-v>
	set why [format $::game::clipboard::mc::ReadOnly [::util::databaseName $dst]]
	lappend result [expr {[::scidb::test::listkeys::cards] eq [list $why]}]
	if {[info exists ::env(LISTKEYS_SHOT)]} { exec import -window root $::env(LISTKEYS_SHOT) }
	lappend result [expr {[::scidb::db::count games $dst Normal] - $before}]
} -cleanup {
	::scidb::db::set readonly $dst 0
	::scidb::test::listkeys::clearCards
} -result {1 1 0}

tcltest::test game-list-key-paste-declined {Ctrl+V stays quiet when the user cancels it} -setup {
	set hook $::action::BulkHook
	set asked 0
	set ::action::BulkHook {apply {{what} { incr ::asked; return 0 }}}
} -body {
	set dst $::scidb::test::listkeys::dst
	set table [::scidb::test::listkeys::show $dst]
	set before [::scidb::db::count games $dst Normal]
	::scidb::test::listkeys::clearCards
	::game::clipboard::copy $::scidb::test::listkeys::src Normal {0 1}
	::scidb::test::listkeys::key $table <Control-v>
	list $asked [::scidb::test::listkeys::cards] [expr {[::scidb::db::count games $dst Normal] - $before}]
} -cleanup {
	set ::action::BulkHook $hook
} -result {1 {} 0}

::tcltest::cleanupTests
