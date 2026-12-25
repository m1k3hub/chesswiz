# A new user's board uses the theme named by ::board::currentTheme; its file
# asks for the Merida Staunton set, which must exist and draw. Set
# CHESSWIZ_STAUNTON_SHOT to a file to also save a screenshot of the board.
package require tcltest 2.5

tcltest::test default-theme-staunton {the default theme asks for Merida Staunton} -body {
	set f [open [file join [file dirname [file normalize [info script]]] .. tcl themes Walnut.dat]]
	set style [lindex [read $f] 2]
	close $f
	set name [dict get $style piece-set]
	list [dict get $style identifier] $name [lindex [::board::pieceset::lookup $name] 0]
} -result {Walnut|1792400001000|yellow.color|chesswiz {Merida Staunton} {Merida Staunton}}

tcltest::test staunton-pieces {all twelve pieces and their masks are defined} -body {
	set missing {}
	foreach c {w b} {
		foreach p {k q r b n p} {
			foreach key [list $c$p $c$p,mask] {
				if {![info exists ::truetype_MeridaStaunton($key)]} { lappend missing $key }
			}
		}
	}
	set missing
} -result {}

tcltest::test staunton-only-pawn-differs {every other piece is Merida's own} -body {
	set changed {}
	foreach {key data} [array get ::truetype_Merida] {
		if {[string match sample* $key]} { continue }
		if {$::truetype_MeridaStaunton($key) ne $data} { lappend changed $key }
	}
	lsort $changed
} -result {bp bp,exterior bp,interior bp,mask wp wp,exterior wp,mask}

tcltest::test staunton-draws {the board switches to Merida Staunton and back} -body {
	set old $::board::theme::style(piece-set)
	::board::setPieceSet {Merida Staunton}
	update
	set now $::board::theme::style(piece-set)
	if {[info exists ::env(CHESSWIZ_STAUNTON_SHOT)]} {
		catch { .application.nb select .application.nb.board }
		after 800; update
		catch {exec import -window root $::env(CHESSWIZ_STAUNTON_SHOT)}
	}
	::board::setPieceSet $old
	update
	list $now [expr {$::board::theme::style(piece-set) eq $old}]
} -result {{Merida Staunton} 1}

tcltest::cleanupTests
