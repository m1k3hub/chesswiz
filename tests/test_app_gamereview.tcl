# ======================================================================
# Scidb App Test — Visual Game Review Panel & Retry My Mistakes
# (tcl/app-gamereview.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::gamereview {}

proc ::scidb::test::gamereview::isolated {body} {
	set savedOpts [array get ::gamereview::Options]
	set savedPriv [array get ::gamereview::Priv]
	set savedNI   [::dialog::nonInteractive]
	::dialog::nonInteractive 1
	set rc [catch { uplevel 1 $body } res opts]
	catch { ::gamereview::close }
	::dialog::nonInteractive $savedNI
	array unset ::gamereview::Options
	array set ::gamereview::Options $savedOpts
	array unset ::gamereview::Priv
	array set ::gamereview::Priv $savedPriv
	if {$rc} { return -options $opts $res }
	return $res
}

# 1. winPercent symmetry and clamping
tcltest::test gamereview-win-percent {winPercent is 50 at 0cp, symmetric, and bounded} -body {
	set w0   [::gamereview::winPercent 0]
	set wPos [::gamereview::winPercent 300]
	set wNeg [::gamereview::winPercent -300]
	set wHi  [::gamereview::winPercent 5000]
	list \
		[expr {abs($w0 - 50.0) < 0.001}] \
		[expr {abs(($wPos + $wNeg) - 100.0) < 0.001}] \
		[expr {$wPos > 70.0 && $wNeg < 30.0}] \
		[expr {$wHi > 95.0 && $wHi <= 100.0}]
} -result {1 1 1 1}

# 2. moveAccuracy and sideAccuracy
tcltest::test gamereview-accuracy {moveAccuracy rewards 0 loss with 100 and penalizes large drops} -body {
	set a0  [::gamereview::moveAccuracy 55.0 55.0]
	set a5  [::gamereview::moveAccuracy 55.0 50.0]
	set a25 [::gamereview::moveAccuracy 60.0 35.0]
	set avg [::gamereview::sideAccuracy [list $a0 $a5 $a25]]
	list \
		[expr {$a0 >= 99.9 && $a0 <= 100.0}] \
		[expr {$a5 > 75.0 && $a5 < 90.0}] \
		[expr {$a25 > 20.0 && $a25 < 45.0}] \
		[expr {$avg > 60.0 && $avg < 85.0}]
} -result {1 1 1 1}

# 3. classifyMove covers all 8 badges accurately
tcltest::test gamereview-classify-all-badges {classifyMove distinguishes Great, Best, Excellent, Good, Inaccuracy, Mistake, MissedWin, Blunder} -body {
	set cGreat [dict get [::gamereview::classifyMove e2e4 e2e4 150 150 220] classification]
	set cBest  [dict get [::gamereview::classifyMove e2e4 e2e4 50 50 40] classification]
	set cExc   [dict get [::gamereview::classifyMove d2d4 e2e4 50 35 15] classification]
	set cGood  [dict get [::gamereview::classifyMove c2c4 e2e4 50 10 40] classification]
	set cInac  [dict get [::gamereview::classifyMove a2a3 e2e4 50 -25 75] classification]
	set cMist  [dict get [::gamereview::classifyMove h2h4 e2e4 50 -100 150] classification]
	set cMiss  [dict get [::gamereview::classifyMove a2a3 e2e4 450 20 430] classification]
	set cBlun  [dict get [::gamereview::classifyMove g2g4 e2e4 0 -450 450] classification]
	list $cGreat $cBest $cExc $cGood $cInac $cMist $cMiss $cBlun
} -result {Great Best Excellent Good Inaccuracy Mistake MissedWin Blunder}

# 4. formatEval handles centipawns, zero, and mate scores
tcltest::test gamereview-format-eval {formatEval formats White-POV cp and mate cleanly} -body {
	list \
		[::gamereview::formatEval 0] \
		[::gamereview::formatEval 145] \
		[::gamereview::formatEval -280] \
		[::gamereview::formatEval 9960 mate 4] \
		[::gamereview::formatEval -9980 mate -2]
} -result {0.0 +1.4 -2.8 M4 -M2}

# 5. gradeRetryMove covers exact, sound, same, and worse
tcltest::test gamereview-grade-retry {gradeRetryMove grades exact, sound, same-mistake, and worse moves} -body {
	set rExact [::gamereview::gradeRetryMove e2e4 e2e4 g2g4 50 50 e4]
	set rSound [::gamereview::gradeRetryMove d2d4 e2e4 g2g4 50 30 e4]
	set rSame  [::gamereview::gradeRetryMove g2g4 e2e4 g2g4 50 -400 e4]
	set rWorse [::gamereview::gradeRetryMove f2f3 e2e4 g2g4 50 -250 e4]
	list \
		[dict get $rExact verdict]:[dict get $rExact passed] \
		[dict get $rSound verdict]:[dict get $rSound passed] \
		[dict get $rSame verdict]:[dict get $rSame passed] \
		[dict get $rWorse verdict]:[dict get $rWorse passed]
} -result {exact:1 sound:1 same:0 worse:0}

# 6. Headless single-pass analysis with stubbed evaluator on real Fool's Mate plies
tcltest::test gamereview-headless-analysis {analyzeHeadless evaluates Fool's Mate in one pass and flags Blunder} -body {
	::scidb::test::gamereview::isolated {
		set startFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
		lassign [::gamereview::sanFactsInFen f3 $startFen] _ f1
		lassign [::gamereview::sanFactsInFen e5 $f1]       _ f2
		lassign [::gamereview::sanFactsInFen g4 $f2]       _ f3
		lassign [::gamereview::sanFactsInFen Qh4# $f3]     _ f4

		set plies [list \
			[list k1 f3   $startFen] \
			[list k2 e5   $f1] \
			[list k3 g4   $f2] \
			[list k4 Qh4# $f3]]

		# Stubbed evals (from side-to-move POV for each of the 5 positions)
		set ::scidb::test::gamereview::evalMap [dict create \
			$startFen [dict create cpl 25    kind cp   value 25   bestMove e2e4 gapCp 10] \
			$f1       [dict create cpl 60    kind cp   value 60   bestMove e7e5 gapCp 20] \
			$f2       [dict create cpl -55   kind cp   value -55  bestMove e2e4 gapCp 30] \
			$f3       [dict create cpl 9990  kind mate value 1    bestMove d8h4 gapCp 9000] \
			$f4       [dict create cpl -10000 kind mate value -1  bestMove ""   gapCp 0]]

		proc ::scidb::test::gamereview::stubEval {fen} {
			return [dict get $::scidb::test::gamereview::evalMap $fen]
		}
		set ::scidb::test::gamereview::doneFlag 0
		set ::scidb::test::gamereview::payload {}
		set ::scidb::test::gamereview::progCount 0
		proc ::scidb::test::gamereview::onProg {i n r s} { incr ::scidb::test::gamereview::progCount }
		proc ::scidb::test::gamereview::onDone {p} {
			set ::scidb::test::gamereview::payload $p
			set ::scidb::test::gamereview::doneFlag 1
		}

		::gamereview::analyzeHeadless $plies ::scidb::test::gamereview::onDone \
			-evalCmd ::scidb::test::gamereview::stubEval \
			-progressCmd ::scidb::test::gamereview::onProg \
			-lastFen $f4
		set dl [expr {[clock milliseconds] + 5000}]
		while {!$::scidb::test::gamereview::doneFlag && [clock milliseconds] < $dl} {
			update
			after 10
		}

		set p $::scidb::test::gamereview::payload
		set res [dict get $p results]
		set sum [dict get $p summary]
		set plyG4 [lindex $res 2]
		set plyQh4 [lindex $res 3]
		list \
			[dict get $p ok] \
			[llength $res] \
			$::scidb::test::gamereview::progCount \
			[dict get $plyG4 classification] \
			[dict get $plyG4 bestSan] \
			[dict get $plyQh4 classification] \
			[expr {[dict get $sum blackAccuracy] > [dict get $sum whiteAccuracy]}]
	}
} -result {1 4 4 Blunder e4 Great 1}

# 7. Live Visual UI + Eval Graph + Interactive "Retry My Mistakes" via ::move::addMove
tcltest::test gamereview-ui-and-retry {UI renders eval graph/scores and Retry My Mistakes grades live board moves} -body {
	::scidb::test::gamereview::isolated {
		# Set up a fresh scratch game with Fool's Mate on the board
		::scidb::game::clear {rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1}
		update
		foreach m {f3 e5 g4 Qh4#} {
			::move::addMove menu $m
		}
		update
		set plies [::scidb::game::query mainline]
		set startFen [lindex [lindex $plies 0] 2]
		set f1       [lindex [lindex $plies 1] 2]
		set f2       [lindex [lindex $plies 2] 2]
		set f3       [lindex [lindex $plies 3] 2]
		lassign [::gamereview::sanFactsInFen Qh4# $f3] _ f4
		lassign [::gamereview::sanFactsInFen e4 $f2]   _ fAfterE4

		set ::scidb::test::gamereview::uiEvalMap [dict create \
			$startFen [dict create cpl 25     kind cp   value 25   bestMove e2e4 gapCp 10] \
			$f1       [dict create cpl 60     kind cp   value 60   bestMove e7e5 gapCp 20] \
			$f2       [dict create cpl -55    kind cp   value -55  bestMove e2e4 gapCp 30] \
			$f3       [dict create cpl 9990   kind mate value 1    bestMove d8h4 gapCp 9000] \
			$f4       [dict create cpl -10000 kind mate value -1   bestMove ""   gapCp 0] \
			$fAfterE4 [dict create cpl 55     kind cp   value 55   bestMove d7d5 gapCp 10]]

		proc ::scidb::test::gamereview::uiStubEval {fen} {
			if {[dict exists $::scidb::test::gamereview::uiEvalMap $fen]} {
				return [dict get $::scidb::test::gamereview::uiEvalMap $fen]
			}
			return [dict create cpl 300 kind cp value 300 bestMove d7d5 gapCp 20]
		}

		set ::gamereview::Priv(evalCmd) ::scidb::test::gamereview::uiStubEval
		set dlg [::gamereview::open .application -autostart 1 -side white]
		set dl [expr {[clock milliseconds] + 5000}]
		while {($::gamereview::Priv(running) || ![llength $::gamereview::Priv(results)]) && [clock milliseconds] < $dl} {
			update
			after 20
		}
		update

		set wPct [$::gamereview::Priv(pct:white) cget -text]
		set graphItems [llength [$::gamereview::Priv(canvas) find all]]
		set keyRows [llength [$::gamereview::Priv(tree) children {}]]
		set origLen [llength [::scidb::game::query mainline]]

		# Enter Retry My Mistakes mode for White's blunder (2. g4)
		::gamereview::StartRetry
		update
		set retryOn [::gamereview::retryActive?]
		# Play the SAME blunder on the board -> rejected, game not modified
		::move::addMove menu g4
		set solvedAfterSame $::gamereview::Priv(retrySolved)
		# Trigger Hint and Show Best cleanly
		::gamereview::RetryHint
		::gamereview::RetryShowBest
		# Play the BEST move (e4) on the board -> solved!
		::move::addMove menu e4
		set solvedAfterBest $::gamereview::Priv(retrySolved)
		set lenAfterRetry [llength [::scidb::game::query mainline]]
		::gamereview::RetryNext
		set retryAfterDone [::gamereview::retryActive?]
		::gamereview::close
		::scidb::game::clear {rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1}

		list \
			[string match "*%" $wPct] \
			[expr {$graphItems > 8}] \
			[expr {$keyRows >= 1}] \
			$retryOn \
			$solvedAfterSame \
			$solvedAfterBest \
			[expr {$lenAfterRetry == $origLen}] \
			$retryAfterDone
	}
} -result {1 1 1 1 0 1 1 0}

tcltest::test gamereview-annotate-owner {keep existing annotations and never apply a review to a replacement game} -body {
	::scidb::test::gamereview::isolated {
		set start {rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1}
		::scidb::game::clear $start
		::move::addMove menu f3
		set key [::scidb::game::position key]
		::scidb::game::update annotation $key {$14}
		update
		# Supply repeatable scores only. The editor, review and buttons are real.
		set ::gamereview::Priv(evalCmd) {apply {{fen} {
			if {[lindex $fen 1] eq "w"} {
				return {cpl 25 kind cp value 25 bestMove e2e4 gapCp 10}
			}
			return {cpl 650 kind cp value 650 bestMove e7e5 gapCp 20}
		}}}
		set dlg [::gamereview::open .application -autostart 1]
		set deadline [expr {[clock milliseconds]+5000}]
		update
		while {[::gamereview::running?] && [clock milliseconds] < $deadline} {
			after 20
			update
		}
		set bar $::gamereview::Priv(actsBar)
		set result [list [winfo ismapped $bar.ann]]
		$bar.ann invoke
		update
		set codes [join [::scidb::game::query annotation]]
		lappend result [expr {{$14} in $codes}] [expr {{$4} in $codes}] \
			[expr {[::scidb::game::query comment after] ne ""}]
		::scidb::game::clear $start
		::move::addMove menu d4
		update
		$bar.ann invoke
		$bar.retry invoke
		update
		lappend result [::scidb::game::count annotations] [::scidb::game::count comments] \
			[::gamereview::retryActive?] [winfo ismapped $dlg]
		::gamereview::close
		::scidb::game::clear $start
		set result
	}
} -result {1 1 1 1 0 0 0 1}

# 8. Menu registration, capability, and Assistant Tier-0 routing
tcltest::test gamereview-tier0-and-menu {menu.analysis.game_review and offline Tier-0 commands are wired} -body {
	set hasAction [dict exists $::action::Registry menu.analysis.game_review]
	set hasCap    [::capability::present gamereview]
	set m1 [::application::assistant::MatchLocalTier0 "visual game review"]
	set m2 [::application::assistant::MatchLocalTier0 "review this game"]
	set m3 [::application::assistant::MatchLocalTier0 "show eval graph"]
	set m4 [::application::assistant::MatchLocalTier0 "retry my mistakes"]
	list \
		$hasAction $hasCap \
		[dict get $m1 kind]:[dict get $m1 retry] \
		[dict get $m2 kind]:[dict get $m2 retry] \
		[dict get $m3 kind]:[dict get $m3 retry] \
		[dict get $m4 kind]:[dict get $m4 retry]
} -result {1 1 gamereview:0 gamereview:0 gamereview:0 gamereview:1}

tcltest::cleanupTests
