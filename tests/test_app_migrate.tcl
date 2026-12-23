# ======================================================================
# Scidb App Test — ChessBase / PGN Folder Migration & Master DB Auto-Sync
# (tcl/app-migrate.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::migrate {
	variable Dir [file join [file dirname [file normalize [info script]]] tmp-app migrate_[pid]]
}

proc ::scidb::test::migrate::isolated {body} {
	variable Dir
	file mkdir $Dir
	set savedOpts [array get ::migrate::Options]
	set savedNI   [::dialog::nonInteractive]
	set savedAsk  $::game::Options(askAgain:releaseAll)
	set savedAns  $::game::Options(answer:releaseAll)
	::dialog::nonInteractive 1
	set ::game::Options(askAgain:releaseAll) 0
	set ::game::Options(answer:releaseAll) yes
	set rc [catch { uplevel 1 $body } res opts]
	catch { ::migrate::close }
	::dialog::nonInteractive $savedNI
	set ::game::Options(askAgain:releaseAll) $savedAsk
	set ::game::Options(answer:releaseAll) $savedAns
	array unset ::migrate::Options
	array set ::migrate::Options $savedOpts
	if {$rc} { return -options $opts $res }
	return $res
}

tcltest::test migrate-scan-folder {scanFolder finds .cbh, .cbv, .si4, .sci, .pgn, .pgn.gz and skips sidecars} -body {
	set sub [file join $::scidb::test::migrate::Dir scan_[clock clicks]]
	file mkdir [file join $sub nested]
	foreach f {repertoire.cbh repertoire.cbg archive.cbv club.si4 games.pgn archive.pgn.gz readme.txt nested/openings.sci} {
		set fh [open [file join $sub $f] w]; puts $fh "x"; close $fh
	}
	set items [::migrate::scanFolder $sub]
	set names {}
	set kinds {}
	foreach it $items {
		lappend names [dict get $it name]
		lappend kinds [dict get $it kind]
	}
	file delete -force $sub
	list [llength $items] [lsort $names] [expr {"CBH" in $kinds && "CBV archive" in $kinds}] [expr {"repertoire.cbg" ni $names}] [expr {"readme.txt" ni $names}]
} -result {6 {archive.cbv archive.pgn.gz club.si4 games.pgn openings.sci repertoire.cbh} 1 1 1}

tcltest::test migrate-issues-to-fetch {issuesToFetch calculates incremental TWIC issues cleanly} -body {
	set avail {1666 1665 1664 1663 1662 1661}
	list \
		[::migrate::issuesToFetch $avail 0 2] \
		[::migrate::issuesToFetch $avail 1666 2] \
		[::migrate::issuesToFetch $avail 1664 2] \
		[::migrate::issuesToFetch $avail 1650 2 4] \
		[::migrate::issuesToFetch {} 1664 2]
} -result {2 0 2 4 0}

tcltest::test migrate-merge-pgns {migrateFiles merges multiple PGNs into one Chesswiz .sci database} -body {
	::scidb::test::migrate::isolated {
		set sub [file join $::scidb::test::migrate::Dir merge_[clock clicks]]
		set src [file join $sub src]
		set dst [file join $sub dst]
		file mkdir $src $dst
		set p1 [file join $src a.pgn]
		set fh [open $p1 w]
		puts $fh {[Event "Club 1"]}
		puts $fh {[White "Alpha"]}
		puts $fh {[Black "Beta"]}
		puts $fh {[Result "1-0"]}
		puts $fh ""
		puts $fh {1. e4 e5 2. Nf3 Nc6 1-0}
		close $fh
		set p2 [file join $src b.pgn]
		set fh [open $p2 w]
		puts $fh {[Event "Club 2"]}
		puts $fh {[White "Gamma"]}
		puts $fh {[Black "Delta"]}
		puts $fh {[Result "0-1"]}
		puts $fh ""
		puts $fh {1. d4 d5 2. c4 e6 0-1}
		close $fh

		set res [::migrate::migrateFiles .application [list $p1 $p2] merge $dst "Merged club.sci"]
		set target [lindex [dict get $res bases] 0]
		catch { ::application::database::CloseBase .application $target }
		file delete -force $sub
		list [dict get $res ok] [dict get $res imported] [dict get $res failed] [dict get $res gamesAdded]
	}
} -result {1 2 0 2}

tcltest::test migrate-ui-and-tier0 {Migration UI opens/scans and menu + Assistant Tier-0 commands are wired} -body {
	::scidb::test::migrate::isolated {
		set sub [file join $::scidb::test::migrate::Dir ui_[clock clicks]]
		file mkdir $sub
		set fh [open [file join $sub sample.pgn] w]; puts $fh ""; close $fh
		set hasMig [dict exists $::action::Registry menu.file.migrate]
		set hasUpd [dict exists $::action::Registry menu.tools.update_master]
		set m1 [::application::assistant::MatchLocalTier0 "migrate chessbase"]
		set m2 [::application::assistant::MatchLocalTier0 "update master database"]
		set dlg [::migrate::open .application -dir $sub]
		update
		set rows [llength [$::migrate::Priv(tree) children {}]]
		::migrate::close
		file delete -force $sub
		list $hasMig $hasUpd \
			[dict get $m1 kind]:[dict get $m1 action] \
			[dict get $m2 kind]:[dict get $m2 action] \
			$rows
	}
} -result {1 1 migrate:open migrate:master 1}

catch { file delete -force $::scidb::test::migrate::Dir }
tcltest::cleanupTests
