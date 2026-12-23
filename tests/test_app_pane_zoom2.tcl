# Phase 2 pane zoom (focus follows size), docs/features/FEATURE_PANE_ZOOM.md.
package require tcltest 2.5

# This probe uses non-input pane frames as Tab stops. Cocoa requires a native
# first responder; generated frame key events do not exercise that contract.
tcltest::testConstraint frameKeyEvents [expr {[tk windowingsystem] ne "aqua"}]

namespace eval ::zoom2Test {
	variable Title "Pane"
}

proc ::zoom2Test::makePane {twm parent type uid} {
	set w [tk::frame $parent.$uid]
	return [list $w ::zoom2Test::Title 100 0 1 1 1 [expr {$uid ne "eco"}]]
}
proc ::zoom2Test::buildPane {twm w uid width height} {
	pack [ttk::label $w.content -text $uid] -fill both -expand 1
}
proc ::zoom2Test::sashes {twm} {
	update idletasks
	set result {}
	set queue [winfo children $twm]
	while {[llength $queue]} {
		set queue [lassign $queue w]
		lappend queue {*}[winfo children $w]
		if {![string match *Panedwindow [winfo class $w]]} { continue }
		set coords {}
		for {set i 0} {$i < [llength [$w panes]]-1} {incr i} {
			lappend coords [$w sash coord $i]
		}
		lappend result $w $coords
	}
	return $result
}
# board (min 300), editor and games in one horizontal panedwindow;
# eco in a second panedwindow below, to watch "other panedwindows".
proc ::zoom2Test::fixture {} {
	toplevel .z2test
	wm geometry .z2test 1000x700
	set twm [::twm::twm .z2test.layout \
		-makepane ::zoom2Test::makePane -buildpane ::zoom2Test::buildPane]
	pack $twm -fill both -expand 1
	set layout {root {-width 1000 -height 700} {
		panedwindow {-orient vert} {
			panedwindow {-orient horz} {
				frame board {-width 400 -height 400 -minwidth 300 -minheight 300}
				frame editor {-width 320 -height 400 -minwidth 100 -minheight 100}
				frame games {-width 260 -height 400 -minwidth 100 -minheight 100}
			}
			frame eco {-width 980 -height 200 -minwidth 100 -minheight 100}
		}
	}}
	$twm init $layout
	$twm load $layout
	update
	::application::focuszoom::setRatio 1.4
	set ::application::focuszoom::pinBoard 0
	set ::application::focuszoom::duration 0
	return $twm
}
proc ::zoom2Test::cleanup {twm} {
	catch {::application::focuszoom::disableFollowsSize $twm}
	catch {::application::focuszoom::disable $twm}
	catch {destroy .z2test}
	set ::application::focuszoom::pinBoard 0
	set ::application::focuszoom::duration 0
	::application::focuszoom::setRatio 1.4
	update
}
proc ::zoom2Test::widths {t} {
	set result {}
	foreach uid {board editor games} { lappend result [winfo width [$t leaf $uid]] }
	return $result
}

tcltest::test pane-zoom2-grow-ratio {click grows the pane by R, siblings shrink proportionally, other panedwindows unchanged} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enable $t
	set before [::zoom2Test::widths $t]
	set ecoBefore [winfo height [$t leaf eco]]
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	lassign $before b0 e0 g0
	lassign [::zoom2Test::widths $t] b1 e1 g1
	set R [expr {double($e1) / $e0}]
	# siblings shrink by a common factor (rounding: 1 px each)
	set fb [expr {double($b1) / $b0}]
	set fg [expr {double($g1) / $g0}]
	list [expr {abs($R - 1.4) < 0.02}] [expr {$b1 < $b0 && $g1 < $g0}] \
		[expr {abs($fb - $fg) < 0.02}] \
		[expr {$b1 + $e1 + $g1 == $b0 + $e0 + $g0}] \
		[expr {[winfo height [$t leaf eco]] == $ecoBefore}]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1 1 1 1}

tcltest::test pane-zoom2-repeat-same-pane {clicking the already grown pane does not grow it again} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enable $t
	::application::focuszoom::growPane $t [$t leaf editor]
	update
	set once [::zoom2Test::widths $t]
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	expr {$once eq [::zoom2Test::widths $t]}
} -cleanup { ::zoom2Test::cleanup $t } -result 1

tcltest::test pane-zoom2-nonzoomable {a non-zoomable pane never grows} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enable $t
	set before [::zoom2Test::sashes $t]
	::application::focuszoom::growPane $t [$t leaf eco]
	update
} -body {
	expr {$before eq [::zoom2Test::sashes $t]}
} -cleanup { ::zoom2Test::cleanup $t } -result 1

tcltest::test pane-zoom2-board-minimum {the board never goes below its minimum square size} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enable $t
	::application::focuszoom::setRatio 1.8
	::application::focuszoom::growPane $t [$t leaf editor]
	update
	::application::focuszoom::growPane $t [$t leaf games]
	update
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	set board [$t leaf board]
	list [expr {[winfo width $board] >= 300}] [expr {[winfo height $board] >= 300}]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1}

tcltest::test pane-zoom2-board-pin {a pinned board never shrinks} -setup {
	set t [::zoom2Test::fixture]
	set ::application::focuszoom::pinBoard 1
	::application::focuszoom::enable $t
	set b0 [winfo width [$t leaf board]]
	set g0 [winfo width [$t leaf games]]
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	list [expr {[winfo width [$t leaf board]] == $b0}] \
		[expr {[winfo width [$t leaf games]] < $g0}]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1}

tcltest::test pane-zoom2-restore-exact {switching the mode off restores the user's layout exactly} -setup {
	set t [::zoom2Test::fixture]
	set before [::zoom2Test::sashes $t]
	::application::focuszoom::enable $t
	::application::focuszoom::growPane $t [$t leaf editor]
	update
	::application::focuszoom::growPane $t [$t leaf board]
	update
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	::application::focuszoom::disable $t
	update
	expr {$before eq [::zoom2Test::sashes $t]}
} -cleanup { ::zoom2Test::cleanup $t } -result 1

tcltest::test pane-zoom2-ratio-clamp {the ratio is configurable inside 1.2-1.8} -body {
	list [::application::focuszoom::setRatio 2.0] \
		[::application::focuszoom::setRatio 1.05] \
		[::application::focuszoom::setRatio 1.6]
} -cleanup { ::application::focuszoom::setRatio 1.4 } -result {1.8 1.2 1.6}

tcltest::test pane-zoom2-animation {the growth animates over ~150 ms and lands on the same target} -setup {
	set a [::zoom2Test::fixture]
	::application::focuszoom::enable $a
	::application::focuszoom::growPane $a [$a leaf editor]
	update
	set instant [::zoom2Test::sashes $a]
	::zoom2Test::cleanup $a

	set b [::zoom2Test::fixture]
	::application::focuszoom::enable $b
	set ::application::focuszoom::duration 150
	set ticks [clock milliseconds]
	::application::focuszoom::growPane $b [$b leaf editor]
} -body {
	set done 0
	after 500 {set done 1}
	vwait done
	set elapsed [expr {[clock milliseconds] - $ticks}]
	list [expr {[::zoom2Test::sashes $b] eq $instant}] \
		[expr {$elapsed >= 100}] \
		[expr {$::application::focuszoom::duration == 150}]
} -cleanup { ::zoom2Test::cleanup $b } -result {1 1 1}

### real application panes ##################################################

tcltest::test pane-zoom2-off-default {off by default: a click resizes nothing} -setup {
	.application.nb select .application.nb.board
	set t [::application::twm board]
	set p [::application::openPane editor]
	update
 wm geometry .application 1200x780+0+0
 after 400 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 update
} -body {
	set before [::zoom2Test::sashes $t]
	::application::focuszoom::clicked $p
	update
	expr {$before eq [::zoom2Test::sashes $t]}
} -result 1

tcltest::test pane-zoom2-app-click {a click into a zoomable pane grows it by R} -setup {
	.application.nb select .application.nb.board
	set t [::application::twm board]
	::application::openPane editor
	set p [::application::openPane board]
	update
	set ::application::focuszoom::duration 0
	::application::focuszoom::enable $t
	set e0 [winfo width $p]
	set b0 [winfo width [$t leaf editor]]
} -body {
	::application::focuszoom::clicked $p
	update
	set e1 [winfo width $p]
	set b1 [winfo width [$t leaf editor]]
	set R [expr {double($e1) / $e0}]
	::application::focuszoom::disable $t
	update
	list [expr {$R > 1.2 && $R <= 1.8}] [expr {$b1 <= $b0}] \
		[expr {[winfo width $p] == $e0}]
} -cleanup {
	catch {::application::focuszoom::disable [::application::twm board]}
} -result {1 1 1}

tcltest::test pane-zoom2-program-focus {focus moved by the program never resizes} -setup {
	.application.nb select .application.nb.board
	set t [::application::twm board]
	set p [::application::openPane board]
	update
	set ::application::focuszoom::duration 0
	::application::focuszoom::enable $t
	set before [::zoom2Test::sashes $t]
} -body {
	# no arming key press: focusIn is a no-op
	focus $p
	::application::focuszoom::focusIn $p
	update
	set unchanged [expr {$before eq [::zoom2Test::sashes $t]}]
	# keyboard pane switch: the Tab arms the FocusIn that follows
	::application::focuszoom::keySwitch
	::application::focuszoom::focusIn $p
	update
	set grown [expr {[winfo width $p] > 0 && $before ne [::zoom2Test::sashes $t]}]
	::application::focuszoom::disable $t
	update
	list $unchanged $grown [expr {$before eq [::zoom2Test::sashes $t]}]
} -cleanup {
	catch {::application::focuszoom::disable [::application::twm board]}
} -result {1 1 1}

tcltest::test pane-zoom2-menu {the registry exposes the opt-in, the ratio and the board pin} -setup {
	.application.nb select .application.nb.board
	set ::application::focuszoom::enabled([::application::twm board]) 0
	set ::application::focuszoom::pinBoard 0
} -body {
	# Decision 003: there is no Window menu. The controls are registry
	# actions (palette/assistant) with the same behaviour as the old menu.
	catch { destroy .z2menu }
	menu .z2menu
	::menu::BuildDropdown .z2menu
	set ids {view.focus_zoom view.focus_ratio view.focus_pin view.focus_follows_size}
	set found {}
	foreach id $ids {
		set ok [expr {![catch { ::action::get $id } rec]}]
		lappend found [expr {$ok && [dict get $rec dropdown] ne ""}]
	}
	::action::invoke view.focus_zoom {}
	set toggled [::application::focuszoom::isEnabled [::application::twm board]]
	set ratios [list \
		[::application::focuszoom::setRatio 1.2] \
		[::application::focuszoom::setRatio 1.4] \
		[::application::focuszoom::setRatio 1.8] \
		[::application::focuszoom::setRatio 99]]
	::action::invoke view.focus_pin {}
	set pinned [set ::application::focuszoom::pinBoard]
	destroy .z2menu
	list $found $toggled $ratios $pinned
} -cleanup {
	catch { set ::application::focuszoom::enabled([::application::twm board]) 0 }
	set ::application::focuszoom::pinBoard 0
} -result {{1 1 1 1} 1 {1.2 1.4 1.8 1.8} 1}

foreach value {1.2 1.4 1.8 99} {
 tcltest::test pane-zoom2-ratio-$value {R is clamped; siblings stay proportional and unrelated panedwindows retain exact sashes} -setup {
  set t [::zoom2Test::fixture]
  # Three siblings with room above all minima.
  wm geometry .z2test 1400x700
  update
  set ::application::focuszoom::ratio $value
  ::application::focuszoom::enable $t
  set before [::zoom2Test::widths $t]
  set all [::zoom2Test::sashes $t]
  set node [$t leaf editor]; set pw [$t parent $node]
 } -body {
  ::application::focuszoom::growPane $t $node
  update
  lassign $before a b c
  lassign [::zoom2Test::widths $t] x y z
  set actual [expr {double($y)/$b}]
  set wanted [expr {max(1.2,min(1.8,$value))}]
  set rest $all
  dict unset rest $pw
  set after [::zoom2Test::sashes $t]
  dict unset after $pw
  puts "PANE-ZOOM ratio=$value clamped=$wanted actual=$actual sizes=$before->[::zoom2Test::widths $t] sashes=[::zoom2Test::sashes $t]"
  list [expr {abs($actual-$wanted)<0.02}] [expr {abs(double($x)/$a-double($z)/$c)<0.02}] [expr {$rest eq $after}]
 } -cleanup {::zoom2Test::cleanup $t} -result {1 1 1}
}

tcltest::test pane-zoom2-disable-during-animation {switching off cancels animation and retains byte-identical layout and sashes} -setup {
 set t [::zoom2Test::fixture]
 ::application::focuszoom::enable $t
 set before [::zoom2Test::sashes $t]
 set inspect [$t inspect]
 set ::application::focuszoom::duration 150
 ::application::focuszoom::growPane $t [$t leaf editor]
} -body {
 after 45 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 ::application::focuszoom::disable $t
 after 250 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 list [expr {$before eq [::zoom2Test::sashes $t]}] [expr {$inspect eq [$t inspect]}]
} -cleanup {::zoom2Test::cleanup $t} -result {1 1}

proc ::zoom2Test::timedPlace {cmd op} {lappend ::zoom2Test::times [clock milliseconds]}
tcltest::test pane-zoom2-duration {animation completes in about 150 ms measured on the actual sash placements} -setup {
 set t [::zoom2Test::fixture]
 ::application::focuszoom::enable $t
 set ::application::focuszoom::duration 150
 set ::zoom2Test::times {}
 trace add execution ::application::focuszoom::Place enter ::zoom2Test::timedPlace
} -body {
 set start [clock milliseconds]
 ::application::focuszoom::growPane $t [$t leaf editor]
 after 300 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 set elapsed [expr {[lindex $::zoom2Test::times end]-$start}]
 puts "PANE-ZOOM animation placementTimes=$::zoom2Test::times elapsed=$elapsed"
 expr {$elapsed >= 130 && $elapsed < 230 && [llength $::zoom2Test::times] >= 5}
} -cleanup {
 trace remove execution ::application::focuszoom::Place enter ::zoom2Test::timedPlace
 ::zoom2Test::cleanup $t
} -result 1

tcltest::test pane-zoom2-user-events {actual mouse/key events grow panes; program focus, dialogs, output and an expired Tab gesture do nothing} -constraints frameKeyEvents -setup {
 .application.nb select .application.nb.board
 ::application::reflow::reset
 wm geometry .application 1200x780+0+0
 after 400 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 set t [::application::twm board]
 set board [$t leaf board]; set editor [$t leaf editor]
 ::application::focuszoom::enable $t
 set ::application::focuszoom::duration 0
 set before [::zoom2Test::sashes $t]
 set inspect [::application::twm::inspectLayout $t]
 set changed [array get ::application::twm::Options board:layout:changed:*]
} -body {
 focus -force $editor
 update
 toplevel .z2dialog; entry .z2dialog.entry; pack .z2dialog.entry
 focus -force .z2dialog.entry
 update
 destroy .z2dialog
 ::application::updateAnalysisTitle 1 {Engine output}
 update
 set unchanged [expr {$before eq [::zoom2Test::sashes $t] && $inspect eq [::application::twm::inspectLayout $t]}]
 event generate $board <ButtonPress-1>
 update
 set clicked [expr {$before ne [::zoom2Test::sashes $t]}]
 ::application::focuszoom::disable $t
 set clickRestore [expr {$before eq [::zoom2Test::sashes $t] && $inspect eq [::application::twm::inspectLayout $t]}]
 puts "ZOOM RESTORE click before=$before after=[::zoom2Test::sashes $t] inspect=[::application::twm::inspectLayout $t]"
 ::application::focuszoom::enable $t
 focus -force $editor
 update
 # Use two production pane widgets as explicit Tk traversal stops.
 set savedTags [bindtags $editor]
 ::application::PaneZoomFocus $editor
 bind $editor <Tab> [list focus $board]
 event generate $editor <KeyPress-Tab>
 update
 set keyboard [expr {$before ne [::zoom2Test::sashes $t]}]
 bind $editor <Tab> {}
 bindtags $editor $savedTags
 ::application::focuszoom::disable $t
 set keyRestore [expr {$before eq [::zoom2Test::sashes $t] && $inspect eq [::application::twm::inspectLayout $t]}]
 puts "ZOOM RESTORE key before=$before after=[::zoom2Test::sashes $t] inspect=[::application::twm::inspectLayout $t]"
 ::application::focuszoom::enable $t
 set expiredBefore [::zoom2Test::sashes $t]
 ::application::focuszoom::keySwitch
 update
 puts "PANE-ZOOM expired key pending=$::application::focuszoom::pendingKey before=$expiredBefore intermediate=[::zoom2Test::sashes $t] original=$before"
 focus -force $board
 update
 set expired [expr {$expiredBefore eq [::zoom2Test::sashes $t]}]
 set unchangedOpt [expr {$changed eq [array get ::application::twm::Options board:layout:changed:*]}]
 puts "PANE-ZOOM user program=$unchanged click=$clicked keyboard=$keyboard expired=$expired options=$unchangedOpt"
 list $unchanged $clicked $keyboard $expired $unchangedOpt $clickRestore $keyRestore
} -cleanup {
 catch {destroy .z2dialog}
 ::application::focuszoom::disable $t
 ::application::reflow::reset
} -result {1 1 1 1 1 1 1}

tcltest::test pane-zoom2-production-minimum-pin {small-window production board keeps its minimum square size; a pin protects its actual size} -setup {
 .application.nb select .application.nb.board
 ::application::reflow::reset
 wm geometry .application 1200x780+0+0
 after 400 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
 set t [::application::twm board]
 ::application::focuszoom::enable $t
 set ::application::focuszoom::duration 0
 set ::application::focuszoom::ratio 1.8
 wm geometry .application 800x780
 after 400 {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick
} -body {
 event generate [$t leaf editor] <ButtonPress-1>
 update
 set sq $::application::board::Dim(squaresize:Normal)
 set minimum $::application::board::MinimumReserveSquare
 ::application::focuszoom::disable $t
 ::application::focuszoom::enable $t
 set ::application::focuszoom::pinBoard 1
 set size [list [winfo width [$t leaf board]] [winfo height [$t leaf board]]]
 event generate [$t leaf editor] <ButtonPress-1>
 update
 set pinned [expr {$size eq [list [winfo width [$t leaf board]] [winfo height [$t leaf board]]]}]
 puts "PANE-ZOOM production square=$sq minimum=$minimum pinned=$pinned board=$size"
 list [expr {$sq >= $minimum}] $pinned
} -cleanup {
 set ::application::focuszoom::pinBoard 0
 ::application::focuszoom::disable $t
 ::application::reflow::reset
} -result {1 1}

proc ::zoom2Test::settle {ms} {after $ms {set ::zoom2Test::tick 1}; vwait ::zoom2Test::tick; update idletasks}
proc ::zoom2Test::boardSize {t} {list [winfo width [$t leaf board]] [winfo height [$t leaf board]]}
tcltest::test pane-zoom2-007c-stale-off {VAL-PANE-007C: on at one size, resize, off without any zoom changes nothing; resize after a zoom never restores old-size sashes; a zoom at the new size restores byte-identically} -setup {
 .application.nb select .application.nb.board
 ::application::reflow::reset
 set t [::application::twm board]
 wm geometry .application 820x620+0+0
 ::zoom2Test::settle 450
 set ::application::focuszoom::duration 0
} -body {
 # 1: switch on, resize, switch off: no zoom happened, nothing moves.
 ::application::focuszoom::enable $t
 wm geometry .application 1400x900
 ::zoom2Test::settle 450
 set before [::zoom2Test::sashes $t]; set bsize [::zoom2Test::boardSize $t]
 ::application::focuszoom::disable $t
 ::zoom2Test::settle 200
 set offNoZoom [expr {$before eq [::zoom2Test::sashes $t] && $bsize eq [::zoom2Test::boardSize $t]}]
 puts "PANE-ZOOM 007C off-without-zoom board $bsize -> [::zoom2Test::boardSize $t] square $::application::board::Dim(squaresize:Normal)"
 wm geometry .application 820x620
 ::zoom2Test::settle 450
 set square [expr {$::application::board::Dim(squaresize:Normal) >= $::application::board::MinimumReserveSquare}]
 set canvas $::application::board::Vars(widget:frame)
 puts "PANE-ZOOM 007C back at 820x620 square $::application::board::Dim(squaresize:Normal) pane=[::zoom2Test::boardSize $t] canvas=[winfo geometry $canvas] reserve=$::application::board::ReserveSide"
 set edge [expr {$::application::board::Dim(border:x2) + $::application::board::Dim(gap:x) + $::application::board::Dim(stm)}]
 if {$::application::board::Dim(border:x1) < 0 || $edge > [winfo width $canvas]} {
  error "board border or material indicator clipped after resize"
 }
 wm geometry .application 1400x900
 ::zoom2Test::settle 450
 # 2: zoom at 1400x900, resize to 820x620, switch off: no stale restore.
 ::application::focuszoom::enable $t
 event generate [$t leaf editor] <ButtonPress-1>
 update
 wm geometry .application 820x620
 ::zoom2Test::settle 450
 set before2 [::zoom2Test::sashes $t]
 ::application::focuszoom::disable $t
 ::zoom2Test::settle 200
 set offAfterResize [expr {$before2 eq [::zoom2Test::sashes $t]}]
 # 3: a real zoom at the current size still restores exactly.
 wm geometry .application 1400x900
 ::zoom2Test::settle 450
 ::application::focuszoom::enable $t
 wm geometry .application 1300x860
 ::zoom2Test::settle 450
 set base [::zoom2Test::sashes $t]; set inspect [::application::twm::inspectLayout $t]
 event generate [$t leaf board] <ButtonPress-1>
 update
 set zoomed [expr {$base ne [::zoom2Test::sashes $t]}]
 ::application::focuszoom::disable $t
 set exact [expr {$base eq [::zoom2Test::sashes $t] && $inspect eq [::application::twm::inspectLayout $t]}]
 puts "PANE-ZOOM 007C offNoZoom=$offNoZoom offAfterResize=$offAfterResize square=$square zoomed=$zoomed exact=$exact"
 list $offNoZoom $offAfterResize $square $zoomed $exact
} -cleanup {
 ::application::focuszoom::disable $t
 ::application::reflow::reset
} -result {1 1 1 1 1}

### focus follows size (GAP-002, VAL-FOCUS-001) ############################

tcltest::test pane-zoom2-follows-size-off-default {focus follows size is a separate opt-in, off by default: a resize only changes the natural geometry} -setup {
	set t [::zoom2Test::fixture]
	focus -force [$t leaf editor]
	set before [::zoom2Test::widths $t]
	wm geometry .z2test 1300x700
	update
	set natural [::zoom2Test::widths $t]
	::application::focuszoom::windowResized $t
	update
} -body {
	set enabled [list [::application::focuszoom::isEnabled $t] \
		[::application::focuszoom::isFollowsSize $t]]
	list $enabled [expr {$before ne $natural}] \
		[expr {$natural eq [::zoom2Test::widths $t]}]
} -cleanup { ::zoom2Test::cleanup $t } -result {{0 0} 1 1}

tcltest::test pane-zoom2-follows-size-grow {with focus follows size on, the window resize grows the focused pane by R and shrinks its siblings} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::setRatio 1.4
	::application::focuszoom::enableFollowsSize $t
	focus -force [$t leaf editor]
	wm geometry .z2test 1300x700
	update
	set base [::zoom2Test::widths $t]
	::application::focuszoom::windowResized $t
	update
	lassign $base b0 e0 g0
	lassign [::zoom2Test::widths $t] b1 e1 g1
} -body {
	list [expr {abs(double($e1)/$e0 - 1.4) < 0.03}] \
		[expr {$b1 < $b0 && $g1 < $g0}] \
		[expr {$b1 + $e1 + $g1 == $b0 + $e0 + $g0}] \
		[expr {$b1 >= 300}]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1 1 1}

tcltest::test pane-zoom2-follows-size-focused-pane {the pane the user focused grows, not the last one the manual toggle grew} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::setRatio 1.4
	::application::focuszoom::enableFollowsSize $t
	# Grow the editor with the manual gesture, then move focus to games.
	::application::focuszoom::enable $t
	::application::focuszoom::growPane $t [$t leaf editor]
	update
	focus -force [$t leaf games]
	update
	wm geometry .z2test 1300x700
	update
	set base [::zoom2Test::widths $t]
	::application::focuszoom::windowResized $t
	update
	lassign $base b0 e0 g0
	lassign [::zoom2Test::widths $t] b1 e1 g1
} -body {
	list [expr {$g1 > $g0}] [expr {$b1 < $b0 && $e1 < $e0}]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1}

tcltest::test pane-zoom2-follows-size-restore {turning focus follows size off puts back the arrangement at the current size} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enableFollowsSize $t
	focus -force [$t leaf editor]
	wm geometry .z2test 1300x700
	update
	set base [::zoom2Test::sashes $t]
	::application::focuszoom::windowResized $t
	update
	set grown [::zoom2Test::sashes $t]
} -body {
	::application::focuszoom::disableFollowsSize $t
	update
	list [expr {$base ne $grown}] [expr {$base eq [::zoom2Test::sashes $t]}] \
		[::application::focuszoom::isFollowsSize $t]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1 0}

tcltest::test pane-zoom2-follows-size-same-size {a Configure at the size already grown from does not grow the pane again} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enableFollowsSize $t
	focus -force [$t leaf editor]
	wm geometry .z2test 1300x700
	update
	::application::focuszoom::windowResized $t
	update
	set once [::zoom2Test::sashes $t]
	::application::focuszoom::windowResized $t
	update
} -body {
	expr {$once eq [::zoom2Test::sashes $t]}
} -cleanup { ::zoom2Test::cleanup $t } -result 1

tcltest::test pane-zoom2-follows-size-manual-unchanged {the manual toggle ignores a resize on its own; the click gesture still works} -setup {
	set t [::zoom2Test::fixture]
	::application::focuszoom::enable $t
	focus -force [$t leaf editor]
	wm geometry .z2test 1300x700
	update
	set base [::zoom2Test::sashes $t]
	::application::focuszoom::windowResized $t
	update
	set afterResize [expr {$base eq [::zoom2Test::sashes $t]}]
	::application::focuszoom::growPane $t [$t leaf editor]
	update
} -body {
	list $afterResize [expr {$base ne [::zoom2Test::sashes $t]}] \
		[::application::focuszoom::isFollowsSize $t]
} -cleanup { ::zoom2Test::cleanup $t } -result {1 1 0}

tcltest::cleanupTests
