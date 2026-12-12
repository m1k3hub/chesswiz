# ======================================================================
# Chesswiz App Test - busy cursor propagation to nested toplevels
# ======================================================================
package require Tcl 8.5
package require tcltest 2.5
tcltest::testConstraint x11 [expr {[tk windowingsystem] eq "x11"}]

namespace eval ::scidb::test::busy_tree {

proc makeNestedToplevels {} {
	set root .application.busyTreeTest
	set nested $root.body.dialog
	set leaf $nested.content.popup
	catch {destroy $root}
	toplevel $root
	frame $root.body
	toplevel $nested
	frame $nested.content
	toplevel $leaf
	wm withdraw $root
	wm withdraw $nested
	wm withdraw $leaf
	update idletasks
	return [list $root $nested $leaf]
}

proc states {windows} {
	set result {}
	foreach w $windows {
		lappend result [::scidb::tk::busy status $w] [winfo exists $w._Busy]
	}
	return $result
}

tcltest::test busy-tree-nested-toplevels {busy cursor reaches and releases toplevels below ordinary frames} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
} -body {
	::widget::busyCursor on
	set held [states $windows]
	::widget::busyCursor off
	update
	set released [states $windows]
	list $held $released
} -cleanup {
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result {{1 1 1 1 1 1} {0 0 0 0 0 0}}

tcltest::test busy-tree-balanced-holds {nested busy operations release only at the outermost off} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
} -body {
	::widget::busyCursor on
	::widget::busyCursor on
	::widget::busyCursor off
	update
	set stillHeld [states $windows]
	::widget::busyCursor off
	update
	list $stillHeld [states $windows]
} -cleanup {
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result {{1 1 1 1 1 1} {0 0 0 0 0 0}}

tcltest::test busy-tree-ignore-subtree {the caller-selected subtree stays out of busy traversal} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
	set ignored [lindex $windows 1]
} -body {
	::widget::busyCursor $ignored on
	set held [states $windows]
	::widget::busyCursor $ignored off
	update
	list $held [states $windows]
} -cleanup {
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result {{1 1 0 0 0 0} {0 0 0 0 0 0}}

tcltest::test busy-tree-stale-ignore {a destroyed ignore path does not prevent the remaining tree from being held} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
	set ignored [lindex $windows 1]
	destroy $ignored
	update
} -body {
	::widget::busyCursor $ignored on
	set held [states [list [lindex $windows 0]]]
	::widget::busyCursor $ignored off
	update
	list $held [states [list [lindex $windows 0]]]
} -cleanup {
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result {{1 1} {0 0}}

tcltest::test busy-tree-native-traversal {production busy cursor does not recursively enter Tcl per widget} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
	set ::scidb::test::busy_tree::recursiveCalls 0
	proc ::scidb::test::busy_tree::countRecursive {args} {
		incr ::scidb::test::busy_tree::recursiveCalls
	}
	trace add execution ::widget::BusyCursor enter \
		::scidb::test::busy_tree::countRecursive
} -body {
	::widget::busyCursor on
	::widget::busyCursor off
	update
	return $::scidb::test::busy_tree::recursiveCalls
} -cleanup {
	trace remove execution ::widget::BusyCursor enter \
		::scidb::test::busy_tree::countRecursive
	rename ::scidb::test::busy_tree::countRecursive {}
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result 0

tcltest::test busy-tree-mapped-toplevels {busy cursor holds and releases actually mapped nested toplevels} -constraints {x11} -setup {
	set root .application.busyTreeMapped
	set nested $root.body.dialog
	catch {destroy $root}
	toplevel $root
	wm geometry $root 120x80+40+40
	frame $root.body
	pack $root.body -fill both -expand 1
	toplevel $nested
	wm geometry $nested 80x60+80+80
	update
	set deadline [expr {[clock milliseconds] + 2000}]
	while {(![winfo ismapped $root] || ![winfo ismapped $nested]) && [clock milliseconds] < $deadline} {
		after 20
		update
	}
	set windows [list $root $nested]
} -body {
	set mappedBefore [list [winfo ismapped $root] [winfo ismapped $nested]]
	::widget::busyCursor on
	update idletasks
	set held [states $windows]
	::widget::busyCursor off
	update
	set released [states $windows]
	list $mappedBefore $held $released
} -cleanup {
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeMapped}
	update
} -result {{1 1} {1 1 1 1} {0 0 0 0}}

tcltest::test busy-tree-ignore-root {passing root itself as ignore skips root and all descendants} -constraints {x11} -setup {
	set windows [makeNestedToplevels]
	set root [lindex $windows 0]
} -body {
	::scidb::tk::busy holdtree $root $root
	set held [states $windows]
	::scidb::tk::busy forgettree $root $root
	update
	list $held [states $windows]
} -cleanup {
	catch {::scidb::tk::busy forgettree .application.busyTreeTest}
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeTest}
	update
} -result {{0 0 0 0 0 0} {0 0 0 0 0 0}}

tcltest::test busy-tree-sibling-conflict {a failing toplevel does not abort holding sibling toplevels} -constraints {x11} -setup {
	set root .application.busyTreeConflict
	set s1 $root.s1
	set s2 $root.s2
	catch {destroy $root}
	toplevel $root
	toplevel $s1
	toplevel $s2
	# Pre-create a conflicting _Busy child so HoldBusyWindow fails on $s1.
	frame $s1._Busy
	wm withdraw $root
	wm withdraw $s1
	wm withdraw $s2
	update idletasks
} -body {
	::scidb::tk::busy holdtree $root
	set held [list \
		[::scidb::tk::busy status $root] \
		[::scidb::tk::busy status $s1] \
		[::scidb::tk::busy status $s2]]
	::scidb::tk::busy forgettree $root
	update
	set released [list \
		[::scidb::tk::busy status $root] \
		[::scidb::tk::busy status $s1] \
		[::scidb::tk::busy status $s2]]
	list $held $released
} -cleanup {
	catch {::scidb::tk::busy forgettree .application.busyTreeConflict}
	catch {::widget::busyCursor clear}
	catch {destroy .application.busyTreeConflict}
	update
} -result {{1 0 1} {0 0 0}}

tcltest::cleanupTests

} ;# namespace ::scidb::test::busy_tree
