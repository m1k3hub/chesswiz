package require tcltest 2.5

namespace eval ::maintenanceTest {
	variable dir [file join $::env(HOME) "maintenance [pid]"]
	proc waitFor {condition} {
		set end [expr {[clock milliseconds]+15000}]
		while {![uplevel 1 $condition]} {
			if {[clock milliseconds] > $end} { error "Timeout waiting for $condition" }
			after 10 {set ::maintenanceTest::wake 1}
			vwait ::maintenanceTest::wake
		}
	}
	proc click {w} {
		update
		exec xdotool mousemove [expr {[winfo rootx $w]+[winfo width $w]/2}] \
			[expr {[winfo rooty $w]+[winfo height $w]/2}] click 1
		update
	}
	proc sample {n {mixed 0}} {
		variable dir
		file mkdir $dir
		set src [file join $dir games.pgn]
		set f [open $src w]
		set game {[Event "Club"]
[Site "London"]
[Date "2025.01.01"]
[Round "1"]
[White "White, Ann"]
[Black "Black, Ben"]
[Result "1-0"]
[TestTag "Extra"]

1. e4 {[%clk 0:05:00]} e5 2. Nf3 Nc6 1-0

}
		puts -nonewline $f [string repeat $game $n]
		if {$mixed} {
			puts $f [string map [list {[Round "1"]} {[Round "1"]
[Variant "Crazyhouse"]}] $game]
		}
		close $f
		::application::database::openBase .application $src no -encoding utf-8
		update
		return $src
	}
	proc cleanup {src} {
		variable dir
		destroy [::application::database::MaintenanceDialogName $src]
		foreach file [list [file join $dir games-clean collection.sci] $src] {
			if {[::scidb::db::get open? $file]} { ::application::database::closeBase .application $file }
		}
		file delete -force $dir
		update
	}
}

tcltest::test maintenance-batch-copy {real action, typed tags, exact extras, verification, collision, reopen} -setup {
	set src [::maintenanceTest::sample 3]
	set before [exec sha256sum $src]
} -body {
	::action::run menu.db.maintenance.automate
	set dlg [::application::database::MaintenanceDialogName $src]
	set w $dlg.nb.automate
	update
	set result [list [winfo ismapped $w]]
	::maintenanceTest::click $w.tags
	exec xdotool type TestTag
	update
	$w.type set Training
	::maintenanceTest::click $w.moves.playersClock
	::maintenanceTest::click $w.dedup
	::maintenanceTest::click $w.run
	::maintenanceTest::waitFor {$w.run instate !disabled}
	lappend result [$w.open instate !disabled] [string match {Games verified  1 *} [$w.status cget -text]]
	set dst [file join $::maintenanceTest::dir games-clean collection.sci]
	set digest [exec sha256sum $dst]
	::maintenanceTest::click $w.open
	lappend result [::scidb::db::count total $dst] [::scidb::db::get type $dst] \
		[::scidb::view::enumTags $dst Normal 0 {apply {args {return 0}}} {}]
	::maintenanceTest::click $w.run
	::maintenanceTest::waitFor {$w.run instate !disabled}
	lappend result [string match {*already exists*} [$w.status cget -text]] \
		[expr {$before eq [exec sha256sum $src] && $digest eq [exec sha256sum $dst]}]
	::maintenanceTest::click $dlg.actions.close
	set dlg [::menu::Invoke menu.db.maintenance.automate]
	update
	lappend result [winfo ismapped $dlg.nb.automate] [grab current]
} -cleanup {
	::maintenanceTest::cleanup $src
} -result {1 1 1 1 Training {} 1 1 1 {}}

tcltest::test maintenance-distinct-reports {similarly named PGNs keep separate reports and copy destinations} -setup {
	set src [::maintenanceTest::sample 2]
	set first [file join $::maintenanceTest::dir {Club [A].pgn}]
	set second [file join $::maintenanceTest::dir {Club_[A].pgn}]
	foreach path [list $first $second] { file copy $src $path }
} -body {
	::application::database::openBase .application $first no -encoding utf-8
	update
	set a [::menu::Invoke menu.db.maintenance.automate]
	::maintenanceTest::click $a.nb.automate.dedup
	::application::database::openBase .application $second no -encoding utf-8
	update
	set b [::menu::Invoke menu.db.maintenance.automate]
	update
	set result [list [expr {$a ne $b}] [winfo ismapped $a] [winfo ismapped $b] \
		[expr {[$b.nb.automate.out get] eq "[file rootname $second]-clean"}] \
		[$b.nb.automate.dedup instate !selected]]
	::maintenanceTest::click $b.actions.close
	lappend result [winfo ismapped $a] [$a.nb.automate.dedup instate selected] \
		[info exists ::application::database::ReportData($b,file)]
	set b [::menu::Invoke menu.db.maintenance.automate]
	update
	lappend result [winfo ismapped $b] [grab current]
} -cleanup {
	foreach path [list $first $second] {
		if {[::scidb::db::get open? $path]} { ::application::database::closeBase .application $path }
	}
	::maintenanceTest::cleanup $src
} -result {1 1 1 1 1 1 1 0 1 {}}

tcltest::test maintenance-batch-large {respond while scanning, cancel, refresh and close during row insertion} -setup {
	set src [::maintenanceTest::sample 1500]
} -body {
	upvar #0 ::application::database::ReportData rd
	set dlg [::menu::Invoke menu.db.maintenance.automate]
	set w $dlg.nb.automate
	set result [list [info exists rd($dlg,scan)]]
	set eco $rd($dlg,ecoTv)
	$eco selection set [lindex [$eco children {}] 0]
	$w.run invoke
	$w.stop invoke
	::maintenanceTest::waitFor {$w.run instate !disabled}
	lappend result [file exists $rd($dlg,out)] [$w.status cget -text]
	::maintenanceTest::waitFor {expr {![info exists rd($dlg,scan)] && ![info exists rd($dlg,fill)]}}
	lappend result [llength [$eco selection]]
	set tv $rd($dlg,dupTv)
	lappend result [llength [$tv children [lindex [$tv children {}] 0]]] \
		[$dlg.nb.duplicates.buttons.mark instate disabled]
	$dlg.actions.refresh invoke
	::maintenanceTest::waitFor {expr {![info exists rd($dlg,scan)]}}
	destroy $dlg
	update
	lappend result [array names rd $dlg,*]
} -cleanup {
	::maintenanceTest::cleanup $src
} -result {1 0 Cancelled 1 1500 1 {}}

tcltest::test maintenance-batch-script {unattended conversion with explicit corrections and reversible marking} -setup {
	set src [::maintenanceTest::sample 3]
	set script [file join $::scidb::test::app::testDir .. scripts chesswiz-maintain.tcl]
	set out [file join $::maintenanceTest::dir games-clean]
} -body {
	set report [exec [info nameofexecutable] -encoding utf-8 $script $src $out encoding utf-8 \
		version 95 names [dict create {White, Ann} {White, Anna}] moveInfo playersClock dedup 1 compact 0]
	set stats [lindex [lindex [split $report \n] end] 1]
	set dst [file join $out collection.sci]
	::application::database::openBase .application $dst no
	update
	set names [lmap row [::scidb::db::playerLinks $dst Normal] {lindex $row 0}]
	list [dict get $stats saved] [dict get $stats moveInfo] [dict get $stats renamed] \
		[expr {{White, Anna} in $names}] [lindex [::scidb::db::get stats $dst] 0]
} -cleanup {
	::maintenanceTest::cleanup $src
} -result {3 3 1 1 2}

tcltest::test maintenance-batch-variants {one native file per variant, keep unmarked copies by default} -setup {
	set src [::maintenanceTest::sample 2 1]
} -body {
	set dlg [::menu::Invoke menu.db.maintenance.automate]
	set w $dlg.nb.automate
	$w.run invoke
	::maintenanceTest::waitFor {$w.run instate !disabled}
	$w.open invoke
	update
	set counts {}
	foreach v {Normal Crazyhouse} {
		set dst [file join $::maintenanceTest::dir games-clean collection-$v.sci]
		lappend counts [::scidb::db::count games $dst $v]
		::application::database::closeBase .application $dst
	}
	set counts
} -cleanup {
	::maintenanceTest::cleanup $src
} -result {2 1}

tcltest::test maintenance-cbh {read successive short player names and convert the full CBH database} -setup {
	set folder $::maintenanceTest::dir
	file mkdir $folder
	set fixtures [file join $::scidb::test::app::testDir .. opening-report tests fixtures]
	foreach path [glob -directory $fixtures twic1639.*] { file copy $path $folder }
	set src [file join $folder twic1639.cbh]
	::application::database::openBase .application $src no
	update
} -body {
	set dlg [::menu::Invoke menu.db.maintenance.automate]
	set w $dlg.nb.automate
	$w.run invoke
	::maintenanceTest::waitFor {$w.run instate !disabled}
	$w.open invoke
	update
	set dst [file join $folder twic1639-clean collection.sci]
	list [::scidb::db::count total $src] [::scidb::db::count total $dst] [winfo ismapped $dlg]
} -cleanup {
	set dst [file join $folder twic1639-clean collection.sci]
	if {[::scidb::db::get open? $dst]} { ::application::database::closeBase .application $dst }
	::maintenanceTest::cleanup $src
} -result {8571 8571 1}

tcltest::test maintenance-resize {one floating window adjustment survives a configure burst} -body {
	for {set i 0} {$i < 100} {incr i} { ::application::WindowResized .application }
	set timers 0
	foreach id [after info] {
		if {[string match *KeepFloatingInWorkArea* [after info $id]]} { incr timers }
	}
	::maintenanceTest::waitFor {catch {after info $::application::Vars(after:floats)}}
	set timers
} -result 1

tcltest::test maintenance-lazy {hidden duplicates pause, resume on demand and select extras after insertion} -setup {
	set src [::maintenanceTest::sample 3500]
} -body {
	upvar #0 ::application::database::ReportData rd
	set dlg [::menu::Invoke menu.db.maintenance.automate]
	::maintenanceTest::waitFor {expr {![info exists rd($dlg,scan)]}}
	set tv $rd($dlg,dupTv)
	set btn $dlg.nb.duplicates.buttons.select
	set result [list [llength [$tv children {}]] [$btn instate disabled] [info exists rd($dlg,resume)]]
	::maintenanceTest::click $dlg.actions.duplicates
	::maintenanceTest::waitFor {$btn instate !disabled}
	::maintenanceTest::click $btn
	lappend result [llength [$tv selection]] [winfo ismapped $tv] [info exists rd($dlg,fill)]
	$dlg.nb select $dlg.nb.overview
	$dlg.actions.refresh invoke
	::maintenanceTest::waitFor {expr {![info exists rd($dlg,scan)]}}
	lappend result [llength [$tv children {}]]
	destroy $dlg
	update
	lappend result [array names rd $dlg,*] [grab current]
	set result
} -cleanup { ::maintenanceTest::cleanup $src } -result {0 1 1 3499 1 0 0 {} {}}

tcltest::cleanupTests
