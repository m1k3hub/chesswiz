package require tcltest 2.5

namespace eval ::routineTest {
	variable root [file join $::env(HOME) "automation test [pid]"]
	variable db [file join $root sample.sci]
	variable file [file join $root games.pgn]
	variable prefs [file join $::scidb::dir::user automation.dat]
	proc setup {} {
		variable root
		variable file
		if {![string match */tmp-app/app-home $::env(HOME)]} { error "Run in the app test harness." }
		file mkdir $root
		set f [open $file w]
		puts $f {[Event "Club & Friends"]
[Site "Chesswiz"]
[Date "2026.01.01"]
[Round "1"]
[White "Alice"]
[Black "Bob"]
[Result "0-1"]

1. f3 e5 2. g4 Qh4# 0-1
}
		close $f
		set w [::action::run menu.tools.automation]
		update
		return $w
	}
	proc cleanup {} {
		variable db
		variable root
		variable file
		variable prefs
		if {![string match */tmp-app/app-home $::env(HOME)]} { return }
		set ::automation::queue {}
		::automation::stop
		catch {waitFor {expr {$::automation::active eq ""}}}
		destroy $::automation::win
		set ::automation::routines {}
		set ::automation::selected ""
		set ::automation::history {}
		::automation::arm
		set pos 0
		foreach entry [::game::gameList] {
			if {[lindex $entry 0] in [list $db $file]} {
				::application::pgn::release $pos
				::game::release $pos
				::application::pgn::select
			}
			incr pos
		}
		foreach src [list $db $file] {
			if {[::scidb::db::get open? $src]} { ::application::database::closeBase .application $src }
		}
		file delete -force $root $prefs [file join $::scidb::dir::user automation]
		update
	}
	proc waitFor {condition} {
		set end [expr {[clock milliseconds]+45000}]
		while {![uplevel 1 $condition]} {
			if {[clock milliseconds] > $end} { error "Timeout in $condition. $::automation::status" }
			after 20 {set ::routineTest::wake 1}
			vwait ::routineTest::wake
		}
	}
	proc click {w} {
		update
		exec xdotool mousemove [expr {[winfo rootx $w]+[winfo width $w]/2}] \
			[expr {[winfo rooty $w]+[winfo height $w]/2}] click 1
		update
	}
	proc choose {w key value} {
		if {$key eq "task"} {
			set values [dict keys $::automation::tasks]
		} else {
			set values [::automation::allowed $::automation::form(task)]
		}
		$w.$key current [lsearch -exact $values $value]
		event generate $w.$key <<ComboboxSelected>>
		update
	}
	proc readFile {path} {
		set f [open $path r]
		try { return [read $f] } finally { close $f }
	}
}

tcltest::test automation-schedule {real menu, weekly copy, same-day restart, pause and remove} -setup {
	set w [::routineTest::setup]
} -body {
	set before [exec sha256sum $::routineTest::file]
	set result [list [winfo ismapped $w]]
	::routineTest::click $w.title
	exec xdotool type Club
	update
	::routineTest::choose $w task maintenance
	::routineTest::choose $w trigger weekly
	set ::automation::form(day) [lindex $::automation::days [expr {[clock format [clock seconds] -format %u]-1}]]
	$w.options.source insert end $::routineTest::file
	$w.options.time delete 0 end
	$w.options.time insert end 29:30
	::routineTest::click $w.save
	lappend result [llength [$w.saved children {}]]
	$w.options.time delete 0 end
	$w.options.time insert end 00:00
	::routineTest::click $w.save
	::routineTest::waitFor {expr {[llength $::automation::history] == 1}}
	set copy [file join [lindex $::automation::history 0 4] collection.sci]
	lappend result [file isfile $copy] [expr {[exec sha256sum $::routineTest::file] eq $before}]
	::routineTest::click $w.close
	set ::automation::routines {}
	set ::automation::history {}
	set ::automation::initialized 0
	::menu::Invoke menu.tools.automation
	update
	lappend result [$w.title get] [llength $::automation::history] $::automation::active [$w.open instate !disabled]
	::routineTest::click $w.options.enabled
	::routineTest::click $w.save
	lappend result [expr {$::automation::timer eq ""}]
	::routineTest::click $w.remove
	lappend result [llength [$w.saved children {}]] [file isfile $copy] [grab current]
	set result
} -cleanup { ::routineTest::cleanup } -result {1 0 1 1 Club 1 {} 1 1 0 1 {}}

tcltest::test automation-custom {carry selected database settings to a new routine and execute them} -setup {
	set w [::routineTest::setup]
	::routineTest::click $w.close
	::application::database::openBase .application $::routineTest::file no -encoding utf-8
	update
	set dlg [::menu::Invoke menu.db.maintenance.automate]
} -body {
	set panel $dlg.nb.automate
	$panel.type set Training
	::routineTest::click $panel.moves.playersClock
	::routineTest::click $panel.schedule
	::routineTest::click $w.save
	::routineTest::click $w.run
	::routineTest::waitFor {expr {[llength $::automation::history] == 1}}
	set options [dict get $::automation::routines $::automation::selected options]
	set copy [file join [lindex $::automation::history 0 4] collection.sci]
	::application::database::openBase .application $copy no
	set result [list [winfo ismapped $w] [dict get $options moveInfo] [::scidb::db::get type $copy]]
	::application::database::closeBase .application $copy
	set result
} -cleanup {
	destroy $dlg
	::routineTest::cleanup
} -result {1 playersClock Training}

tcltest::test automation-workflow {current workspace routines are manual and report their result} -setup {
	set w [::routineTest::setup]
} -body {
	::routineTest::choose $w task workspace_preset
	$w.options.preset set database
	::routineTest::click $w.run
	list [llength [$w.trigger cget -values]] [lindex $::automation::history 0 2] \
		[string match {*Applied 'database'*} [$w.detail get 1.0 end]] [winfo ismapped $w]
} -cleanup { ::routineTest::cleanup } -result {1 Done 1 1}

tcltest::test automation-import {a real PGN import triggers maintenance exactly once} -setup {
	set w [::routineTest::setup]
	::application::database::newBase .application Normal $::routineTest::db
	update
} -body {
	::routineTest::choose $w task maintenance
	::routineTest::choose $w trigger import
	::routineTest::click $w.save
	set output [::application::assistant::DoImportGames [list $::routineTest::file]]
	::routineTest::waitFor {expr {[llength $::automation::history] > 0}}
	list [::scidb::db::count total $::routineTest::db] [llength $::automation::history] \
		[lindex $::automation::history 0 2] [file isfile [file join [lindex $::automation::history 0 4] collection.sci]]
} -cleanup { ::routineTest::cleanup } -result {1 1 Done 1}

tcltest::testConstraint routineEngine [expr {
	[llength [::ai::engine::Resolve]] && ![catch {exec python3 -c {import chess.engine, chess.svg, chess.pgn}}]
}]
tcltest::testConstraint routineMovie [expr {
	[auto_execok ffmpeg] ne "" && [auto_execok ffprobe] ne "" && [auto_execok espeak-ng] ne ""
	&& ![catch {exec python3 -c {import PIL.Image}}]
}]
tcltest::test automation-save {saving a game triggers an engine review for one player while the window is closed} \
-constraints routineEngine -setup {
	set w [::routineTest::setup]
	::application::database::newBase .application Normal $::routineTest::db
	::application::assistant::DoImportGames [list $::routineTest::file]
	::application::switchTab board
	::game::new .application -base $::routineTest::db -variant Normal -view 0 -number 0
	update
} -body {
	::routineTest::choose $w task training
	::routineTest::choose $w trigger save
	$w.options.player insert end Alice
	set ::automation::form(depth) 7
	::routineTest::click $w.save
	::routineTest::click $w.close
	set saved [::application::assistant::DoSaveGame new]
	::routineTest::waitFor {expr {[llength $::automation::history] > 0}}
	set folder [lindex $::automation::history 0 4]
	::menu::Invoke menu.tools.automation
	update
	set html [::routineTest::readFile [file join $folder study.html]]
	set review [::routineTest::readFile [file join $folder review.pgn]]
	list [string match {Saved game*} $saved] [$w.study instate !disabled] \
		[string match {*White to play*Reveal the line*} $html] [string match {*Black to play*} $html] \
		[string match {*Club &amp; Friends*} $html] [string match {*%eval*} $review] [winfo ismapped $w]
} -cleanup { ::routineTest::cleanup } -result {1 1 1 0 1 1 1}

tcltest::test automation-failure {no matching player publishes nothing and does not strand the next job} \
-constraints routineEngine -setup {
	set w [::routineTest::setup]
} -body {
	::routineTest::choose $w task analysis
	$w.options.source insert end $::routineTest::file
	$w.options.player insert end Nobody
	$w.run invoke
	$w.options.player delete 0 end
	$w.run invoke
	::routineTest::waitFor {expr {[llength $::automation::history] == 2}}
	set h $::automation::history
	list [lindex $h 1 2] [string match "No matching*" [lindex $h 1 3]] [lindex $h 1 4] \
		[lindex $h 0 2] [file exists [file join [lindex $h 0 4] review.pgn]] [$w.stop instate disabled]
} -cleanup { ::routineTest::cleanup } -result {Failed 1 {} Done 1 1}

tcltest::test automation-movie {cancel rendering, advance queue, inspect narrated combined output and reopen} \
-constraints {routineEngine routineMovie} -setup {
	set w [::routineTest::setup]
} -body {
	::routineTest::choose $w task movie
	$w.options.source insert end $::routineTest::file
	::routineTest::click $w.run
	::routineTest::waitFor {string match {*Rendering*} $::automation::status}
	::routineTest::choose $w task package
	::routineTest::click $w.options.voice
	::routineTest::click $w.run
	set result [list [llength $::automation::queue]]
	::routineTest::click $w.stop
	::routineTest::waitFor {expr {[llength $::automation::history] >= 2}}
	set folder [lindex $::automation::history 0 4]
	set streams [exec ffprobe -v error -show_entries stream=codec_name,width,height -of csv=p=0 \
		[file join $folder replay-01.mp4]]
	lappend result [lindex $::automation::history 1 2] [lindex $::automation::history 0 2] \
		[$w.play instate !disabled] [$w.study instate !disabled] \
		[string match {*h264,1920,1080*aac*} $streams] [llength [glob -directory [file dirname $folder] *]]
	set result
} -cleanup { ::routineTest::cleanup } -result {1 Cancelled Done 1 1 1 1}

proc ::routineTest::complete {w} {
	set n [llength $::automation::history]
	$w.run invoke
	waitFor {expr {[llength $::automation::history] > $n}}
	lassign [lindex $::automation::history 0] date name result message folder
	if {$result ne "Done"} { error $message }
	return [list $message $folder]
}

tcltest::testConstraint incrementalTools [expr {[auto_execok sha256sum] ne "" && [auto_execok head] ne ""}]
tcltest::test automation-incremental {verify copies, reuse, cross-boundary duplicates, edited copy and changed source} \
-constraints incrementalTools -setup {
	set w [::routineTest::setup]
	set src $::routineTest::file
} -body {
	::routineTest::choose $w task maintenance
	$w.options.source insert end $src
	set game [::routineTest::readFile $src]
	lassign [::routineTest::complete $w] first dir
	set digest [exec sha256sum [file join $dir collection.sci]]
	lassign [::routineTest::complete $w] repeat dir2
	set result [list [string match {*Reused 1 source games. Read 0 new games.*} $repeat] [expr {$dir ne $dir2}]]
	set f [open $src a]
	puts -nonewline $f $game
	puts -nonewline $f [string map {Alice Carol} $game]
	close $f
	lassign [::routineTest::complete $w] appended dir3
	lappend result [string match {*Verified 2 games. Marked 1 duplicates.*Reused 1 source games. Read 2 new games.*} $appended]
	lappend result [expr {$digest eq [exec sha256sum [file join $dir collection.sci]]}]
	set db [file join $dir3 collection.sci]
	::application::database::openBase .application $db no
	update
	set players [lmap row [::scidb::db::playerLinks $db Normal] {lindex $row 0}]
	lappend result [expr {"Alice" in $players && "Carol" in $players}] [::scidb::db::count total $db]
	::application::database::closeBase .application $db
	set edit [open [file join $dir3 collection.scg] a]
	puts $edit edited
	close $edit
	lassign [::routineTest::complete $w] rebuilt dir4
	lappend result [expr {![string match *Reused* $rebuilt]}]
	set content [string map {Alice Elisa} [::routineTest::readFile $src]]
	set f [open $src w]
	puts -nonewline $f $content
	close $f
	lassign [::routineTest::complete $w] changed dir5
	lappend result [expr {![string match *Reused* $changed]}] [expr {$content eq [::routineTest::readFile $src]}]
	set result
} -cleanup {
	if {[info exists db] && [::scidb::db::get open? $db]} { ::application::database::closeBase .application $db }
	::routineTest::cleanup
} -result {1 1 1 1 1 2 1 1 1}

tcltest::test automation-evaluations {share searches across game headers and tasks, isolate depth and tolerate corrupt storage} \
-constraints routineEngine -setup {
	set w [::routineTest::setup]
	set cache [file join $::scidb::dir::user evaluations-v1.sqlite]
	file delete $cache
} -body {
	::routineTest::choose $w task analysis
	$w.options.source insert end $::routineTest::file
	set ::automation::form(depth) 6
	lassign [::routineTest::complete $w] cold one
	set renamed [string map {Alice Elise} [::routineTest::readFile $::routineTest::file]]
	set f [open $::routineTest::file w]
	puts -nonewline $f $renamed
	close $f
	::routineTest::choose $w task training
	lassign [::routineTest::complete $w] warm two
	set original [::routineTest::readFile [file join $one review.pgn]]
	set same [expr {[string map {Alice Elise} $original] eq [::routineTest::readFile [file join $two review.pgn]]}]
	set ::automation::form(depth) 8
	lassign [::routineTest::complete $w] depth three
	set f [open $cache w]
	puts $f corrupt
	close $f
	lassign [::routineTest::complete $w] fallback four
	list [string match {*Cached evaluations  0*} $cold] [string match {*Cached evaluations  4*} $warm] \
		$same [string match {*Cached evaluations  0*} $depth] [file isfile [file join $four review.pgn]]
} -cleanup {
	file delete $cache
	::routineTest::cleanup
} -result {1 1 1 1 1}

tcltest::cleanupTests
