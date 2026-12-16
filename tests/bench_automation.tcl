# Opt-in benchmark. Run under the app-tcl harness with -file bench_automation.tcl.
package require tcltest 2.5

namespace eval ::automationBench {
	variable timer ""
	variable root [file join $::env(HOME) "automation-benchmark-[pid]"]
	variable source [file join $root club.pgn]
	variable game {[Event "The knight on f3"]
[Site "Chesswiz"]
[Date "2026.12.16"]
[Round "1"]
[White "Reed, Leo"]
[Black "Lane, Anna"]
[Result "0-1"]

1. e4 e5 2. Nf3 Nc6 3. Bc4 Nd4 4. Nxe5 Qg5 5. Nxf7 Qxg2 6. Rf1 Qxe4+ 7. Be2 Nf3# 0-1
}

	proc setup {} {
		variable root
		variable source
		variable game
		if {![string match */tmp-app/app-home $::env(HOME)]} { error "Use the isolated app-tcl runner." }
		file mkdir $root
		set f [open $source w]
		for {set i 0} {$i < 12000} {incr i} {
			puts $f [string map [list "Reed, Leo" "Reed, Leo [expr {$i % 6000}]"] $game]
		}
		close $f
		foreach {name n} {analysis 5 movie 1} {
			set f [open [file join $root $name.pgn] w]
			puts -nonewline $f [string repeat "$game\n" $n]
			close $f
		}
		wm geometry .application 1750x960+10+30
		::application::database::openBase .application $source no -encoding utf-8
		update
	}

	proc pulse {} {
		variable last
		variable gap
		variable timer
		set now [clock milliseconds]
		set gap [expr {max($gap, $now-$last)}]
		set last $now
		set timer [after 15 ::automationBench::pulse]
	}

	proc measure {label action pending} {
		variable last
		variable gap
		variable timer
		set gap 0
		set last [set start [clock milliseconds]]
		pulse
		try {
			uplevel 1 $action
			while {[uplevel 1 $pending]} {
				if {[clock milliseconds] - $start > 120000} { error "$label timed out" }
				after 5 {set ::automationBench::wake 1}
				vwait ::automationBench::wake
			}
			set finish [clock milliseconds]
			puts [list BENCH $label elapsed_ms [expr {$finish-$start}] max_gap_ms [expr {max($gap,$finish-$last)}]]
		} finally { after cancel $timer }
	}

	proc run {} {
		variable source
		variable root
		variable game
		upvar #0 ::application::database::ReportData rd
		for {set i 0} {$i < 3} {incr i} {
			measure report {
				if {!$i} {
					set dlg [::menu::Invoke menu.db.maintenance.automate]
				} else { $dlg.actions.refresh invoke }
			} {expr {[info exists rd($dlg,scan)] || [info exists rd($dlg,fill)]}}
			if {[dict get $rd($dlg,data) duplicateGroups] != 10} { error "Incorrect duplicate groups" }
		}
		destroy $dlg
		::application::database::closeBase .application $source
		set w [::menu::Invoke menu.tools.automation]
		foreach task {maintenance maintenance append analysis analysis analysis movie movie} {
			$w.new invoke
			set kind $task
			if {$task eq "append"} {
				set f [open $source a]
				puts $f $game
				puts $f $game
				close $f
				set kind maintenance
			}
			$w.task current [lsearch -exact [dict keys $::automation::tasks] $kind]
			event generate $w.task <<ComboboxSelected>>
			set ::automation::form(source) [expr {$kind eq "maintenance" ? $source : [file join $root $kind.pgn]}]
			set ::automation::form(output) [file join $root results]
			set ::automation::form(depth) 10
			set ::automation::form(games) 5
			set ::automation::form(voice) 1
			update
			set n [llength $::automation::history]
			measure $task {$w.run invoke} {expr {$::automation::active ne "" || [llength $::automation::queue]}}
			lassign [lindex $::automation::history 0] when name state summary folder
			if {[llength $::automation::history] <= $n || $state ne "Done"} { error $::automation::status }
			puts $summary
			switch $kind {
				maintenance {
					set count [expr {$task eq "append" ? 6001 : 6000}]
					if {![string match "Verified $count games.*" $summary]} { error $summary }
				}
				analysis {
					if {![file isfile [file join $folder review.pgn]]} { error "Missing review" }
				}
				movie {
					set stream [exec ffprobe -v error -select_streams v:0 -show_entries stream=width,height,avg_frame_rate \
						-of csv=p=0 [file join $folder replay-01.mp4]]
					if {$stream ne "1920,1080,30/1"} { error $stream }
				}
			}
		}
		return ok
	}

	proc cleanup {} {
		variable source
		destroy $::automation::win [::application::database::MaintenanceDialogName $source]
		if {[::scidb::db::get open? $source]} { ::application::database::closeBase .application $source }
	}
}

tcltest::test automation-benchmark {local timings and basic output checks} -setup {
	::automationBench::setup
} -body {
	::automationBench::run
} -cleanup {
	::automationBench::cleanup
} -result ok
tcltest::cleanupTests
