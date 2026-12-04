# ======================================================================
# Scidb App Test — Weekly My-Chess Checkup & Coach HTML Export
# (tcl/app-checkup.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::checkup {
	variable Dir [file join [file dirname [file normalize [info script]]] tmp-app checkup_[pid]]
}

tcltest::test checkup-analyze-games {analyzeGames computes W/D/L, colour splits, leakiest opening, priority losses, and 3-point plan} -body {
	set games [list \
		[dict create index 0 base "my.sci" white "Alice" black "Bob"   result "1-0" date "2026.11.20" eco "B90"] \
		[dict create index 1 base "my.sci" white "Alice" black "Carol" result "1-0" date "2026.11.22" eco "B90"] \
		[dict create index 2 base "my.sci" white "Dave"  black "Alice" result "1-0" date "2026.11.25" eco "C65"] \
		[dict create index 3 base "my.sci" white "Eve"   black "Alice" result "1-0" date "2026.11.28" eco "C65"] \
		[dict create index 4 base "my.sci" white "Frank" black "Alice" result "1/2-1/2" date "2026.12.01" eco "D30"] \
	]
	set rep [::checkup::analyzeGames $games "Alice"]
	set firstOp [lindex [dict get $rep openings] 0]
	set firstLoss [lindex [dict get $rep priorityLosses] 0]
	list \
		[dict get $rep totalGames] \
		[dict get $rep wins] \
		[dict get $rep draws] \
		[dict get $rep losses] \
		[dict get $rep whiteScorePct] \
		[dict get $rep blackScorePct] \
		[dict get $firstOp eco]:[dict get $firstOp side]:[dict get $firstOp score] \
		[dict get $firstLoss white]:[dict get $firstLoss date] \
		[llength [dict get $rep studyPlan]] \
		[string match "*C65*" [lindex [dict get $rep studyPlan] 0]]
} -result {5 2 1 2 100.0 16.7 C65:black:0.0 Eve:2026.11.28 3 1}

tcltest::test checkup-html-export {renderHtml and exportHtml produce a valid self-contained Coach/Student HTML report} -body {
	file mkdir $::scidb::test::checkup::Dir
	set games [list \
		[dict create index 0 base "my.sci" white "Hero<1>" black "Opp&2" result "0-1" date "2026.12.02" eco "B90"] \
		[dict create index 1 base "my.sci" white "Hero<1>" black "Opp3"  result "1-0" date "2026.12.01" eco "C50"] \
	]
	set rep [::checkup::analyzeGames $games "Hero<1>"]
	set out [file join $::scidb::test::checkup::Dir report.html]
	::checkup::exportHtml $rep $out
	set fh [open $out r]
	fconfigure $fh -encoding utf-8
	set html [read $fh]
	close $fh
	file delete -force $::scidb::test::checkup::Dir
	list \
		[string match "*<!doctype html>*" $html] \
		[string match "*Hero&lt;1&gt;*" $html] \
		[string match "*Opp&amp;2*" $html] \
		[string match "*Weekly Study Plan*" $html] \
		[string match "*chesswizapp.com*" $html] \
		[string match "*<svg *" $html]
} -result {1 1 1 1 1 1}

tcltest::test checkup-ui-and-tier0 {Checkup UI opens, populates tables, and wires menu + Assistant Tier-0} -body {
	set hasAction [dict exists $::action::Registry menu.training.checkup]
	set hasCap [::capability::present checkup]
	set m1 [::application::assistant::MatchLocalTier0 "weekly checkup"]
	set m2 [::application::assistant::MatchLocalTier0 "my chess checkup"]
	set m3 [::application::assistant::MatchLocalTier0 "study dashboard"]
	set dlg [::checkup::open .application -player "" -limit 20]
	update
	set exists [winfo exists $dlg]
	::checkup::close
	set closed [expr {![winfo exists $dlg]}]
	list $hasAction $hasCap \
		[dict get $m1 kind] [dict get $m2 kind] [dict get $m3 kind] \
		$exists $closed
} -result {1 1 checkup checkup checkup 1 1}

tcltest::test checkup-share-card-svg {renderShareCardSvg and exportShareCard produce a crisp 1200x630 shareable SVG card} -body {
	file mkdir $::scidb::test::checkup::Dir
	set games [list \
		[dict create index 0 base "my.sci" white "Hero<1>" black "Opp&2" result "1-0" date "2026.12.03" eco "B90"] \
		[dict create index 1 base "my.sci" white "Opp3"    black "Hero<1>" result "0-1" date "2026.12.04" eco "C50"] \
	]
	set rep [::checkup::analyzeGames $games "Hero<1>"]
	set out [file join $::scidb::test::checkup::Dir card.svg]
	::checkup::exportShareCard $rep $out
	set fh [open $out r]
	fconfigure $fh -encoding utf-8
	set svg [read $fh]
	close $fh
	file delete -force $::scidb::test::checkup::Dir
	list \
		[string match "*<svg *width=\"1200\" height=\"630\"*" $svg] \
		[string match "*Hero&lt;1&gt;*" $svg] \
		[string match "*100.0%*" $svg] \
		[string match "*MY CHESS CHECKUP*" $svg] \
		[string match "*chesswizapp.com*" $svg]
} -result {1 1 1 1 1}

tcltest::cleanupTests
