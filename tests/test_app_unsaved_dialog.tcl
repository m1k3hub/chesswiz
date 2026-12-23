# ======================================================================
# Quitting with unsaved PGN files: the prompt must show every file name
# completely, exactly as it is spelled, with the kind of its changes.
# ======================================================================

package require tcltest 2.5
source [file join [file dirname [info script]] app_wait.tcl]
::scidb::test::wait::ready

namespace eval ::scidb::test::unsaved {
	variable dir [file normalize [file join [file dirname [info script]] tmp-app unsaved-[pid]]]
	variable Result {}
	file mkdir $dir
}

# Inspect the open prompt like a user does, then press "No".
proc ::scidb::test::unsaved::Inspect {} {
	variable Result
	set dlg [lindex [lsearch -all -inline -glob [winfo children .application] *.alert*] end]
	if {![llength $dlg]} { set Result {no dialog}; return }
	# The prompt is modal: whatever happens here, it has to be closed again.
	after 500 [list ::scidb::test::unsaved::Close $dlg]
	if {[catch { set Result [Look $dlg] } err]} { set Result "error: $err" }
}

proc ::scidb::test::unsaved::Look {dlg} {
	raise $dlg
	update
	if {[info exists ::env(UNSAVED_SHOT)]} { exec import -window [winfo id $dlg] $::env(UNSAVED_SHOT) }
	set names {}
	set clipped {}
	set images 0
	foreach lbl [winfo children $dlg.alert.embed] {
		if {[winfo width $lbl] < [winfo reqwidth $lbl]
			|| [winfo rootx $lbl] + [winfo width $lbl] > [winfo rootx $dlg] + [winfo width $dlg]} {
			lappend clipped $lbl
		}
		if {[string length [$lbl cget -image]]} {
			incr images
		} else {
			lappend names [string map {\u2002 " "} [$lbl cget -text]]
		}
	}
	return [list names [lsort $names] clipped $clipped images $images]
}

proc ::scidb::test::unsaved::Close {dlg} {
	if {[winfo exists $dlg]} { $dlg.buttonFrame.bt-no invoke }
}

tcltest::test unsaved-files-prompt {the quit prompt shows complete file names and the change icons} -setup {
	set files {}
	foreach name {a "Müller & Söhne <b>2026 games" "it's a clipboard target"} {
		set path [file join $::scidb::test::unsaved::dir $name.pgn]
		set f [open $path w]
		puts $f "\[Event \"E\"\]\n\[Result \"*\"\]\n\n1. e4 *\n"
		close $f
		::application::database::openBase .application $path 0
		::scidb::db::set readonly $path 0
		lappend files $path
	}
	update
} -body {
	::game::clipboard::clear
	::game::clipboard::copy [lindex $files 0] Normal {0}
	foreach path $files { ::game::clipboard::paste $path Normal }
	after 1500 ::scidb::test::unsaved::Inspect
	::application::shutdown
	list [winfo exists .application] $::scidb::test::unsaved::Result
} -cleanup {
	::game::clipboard::clear
	foreach path $files {
		catch { $::application::database::Vars(switcher) remove $path }
		catch { ::scidb::db::close $path }
	}
	update
} -result {1 {names {{Müller & Söhne <b>2026 games .pgn} {a .pgn} {it's a clipboard target .pgn}} clipped {} images 3}}

file delete -force $::scidb::test::unsaved::dir
