# ======================================================================
# ::gamereview -- Visual Game Review Panel (Eval Graph, Accuracy %,
# Move Classification Badges, Stockfish Coach Verdicts, and Interactive
# "Retry My Mistakes" Mode).
#
# Runs 100% locally and offline using the bundled Stockfish engine
# (::ai::engine::evaluate). Stockfish and deterministic formulas own all
# chess evaluations, accuracy percentages, move classifications, and
# retry grading; optional deeper prose explanation delegates to the
# Assistant ("Ask AI") only when the user clicks it.
#
# Public API:
#   ::gamereview::open $parent ?-autostart 1? ?-side both|white|black? ?-retry 0?
#   ::gamereview::run $parent ?-side both|white|black? ?-retry 0?
#   ::gamereview::close
#   ::gamereview::cancel
#   ::gamereview::running?
#   ::gamereview::retryActive?
#   ::gamereview::onRetryMove $san
#
# Pure/headless API (unit-tested without Stockfish or network):
#   ::gamereview::winPercent $cp
#   ::gamereview::moveAccuracy $wpBefore $wpAfter
#   ::gamereview::sideAccuracy $accuracies
#   ::gamereview::classifyMove $uci $bestUci $cpBefore $cpAfter ?gapCp?
#   ::gamereview::formatEval $cp ?kind? ?val?
#   ::gamereview::buildCoachVerdict $ply
#   ::gamereview::gradeRetryMove $userUci $bestUci $playedUci $cpBefore $userCpAfter
#   ::gamereview::computeSummary $plies
#   ::gamereview::analyzeHeadless $plies $doneCmd ?options...?
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-gamereview
}

package require Tcl 8.5

namespace eval gamereview {

namespace eval mc {
	set Title			"Visual Game Review"
	set ReviewBtn		"Review Game"
	set StopBtn			"Stop"
	set CloseBtn		"Close"
	set SideLabel		"Focus:"
	set SideBoth		"Both"
	set SideWhite		"White"
	set SideBlack		"Black"
	set WhiteAcc		"White Accuracy"
	set BlackAcc		"Black Accuracy"
	set PrevMistake		"\u25c0 Prev Mistake"
	set NextMistake		"Next Mistake \u25b6"
	set RetryBtn		"Retry My Mistakes"
	set CoachDrillBtn	"Coach Me"
	set AnnotateBtn		"Annotate Game"
	set AskAiBtn		"Ask AI"
	set FilterKey		"Key Moments"
	set FilterAll		"All Moves"
	set HintBtn			"Hint"
	set ShowBestBtn		"Show Best"
	set ExitRetryBtn	"Exit Retry"
	set NoGame			"Open or play a game with moves first, then click Review Game."
	set NoEngine		"No chess engine is available for Game Review."
	set ReadyHint		"Click any point on the evaluation graph or any move below to jump to that position."
	set Reviewing		"Analyzing move %d of %d (%s)\u2026"
	set Cancelled		"Review stopped after %d of %d moves."
	set Complete		"Review complete: %d moves analyzed (%d key moments)."
	set NoMistakes		"No mistakes or blunders found for this side — clean game!"
}

array set BadgeInfo {
	Great      {symbol "!"  color "#2563eb" fg "#ffffff" key 1}
	Best       {symbol "\u2605" color "#16a34a" fg "#ffffff" key 0}
	Excellent  {symbol "\u2713" color "#22c55e" fg "#ffffff" key 0}
	Good       {symbol "\u2022" color "#65a30d" fg "#ffffff" key 0}
	Inaccuracy {symbol "?!" color "#d97706" fg "#ffffff" key 1}
	Mistake    {symbol "?"  color "#ea580c" fg "#ffffff" key 1}
	MissedWin  {symbol "!?" color "#c026d3" fg "#ffffff" key 1}
	Blunder    {symbol "??" color "#dc2626" fg "#ffffff" key 1}
}

array set Options {
	side		both
	filter		key
	movetime	0
	depth		0
}

array set Priv {
	dialog			{}
	running			0
	cancel			0
	runId			0
	owner			{}
	plies			{}
	positions		{}
	evals			{}
	results			{}
	summary			{}
	selected		-1
	side			both
	filter			key
	gameTitle		""
	whiteName		"White"
	blackName		"Black"
	resultTag		"*"
	evalCmd			""
	doneCmd			{}
	progressCmd		{}
	autoRetry		0
	retryActive		0
	retryList		{}
	retryPos		0
	retrySolved		0
	retryAttempted	0
	retryHintTimer	{}
	retryHintSq		-1
	retryDoneThis	0
}

} ;# namespace gamereview


# ----------------------------------------------------------------------
# Pure, deterministic chess review calculations (no Tk or engine needed).
# ----------------------------------------------------------------------

proc ::gamereview::winPercent {cp} {
	if {$cp > 1000}  { set cp 1000 }
	if {$cp < -1000} { set cp -1000 }
	return [expr {50.0 + 50.0 * (2.0 / (1.0 + exp(-0.00368208 * $cp)) - 1.0)}]
}


proc ::gamereview::moveAccuracy {wpBefore wpAfter} {
	set loss [expr {$wpBefore - $wpAfter}]
	if {$loss < 0.0} { set loss 0.0 }
	set acc [expr {103.1668 * exp(-0.04354 * $loss) - 3.1669}]
	if {$acc > 100.0} { set acc 100.0 }
	if {$acc < 0.0}   { set acc 0.0 }
	return $acc
}


proc ::gamereview::sideAccuracy {accs} {
	if {![llength $accs]} { return 0.0 }
	set sum 0.0
	foreach a $accs { set sum [expr {$sum + $a}] }
	set avg [expr {$sum / double([llength $accs])}]
	if {$avg > 100.0} { set avg 100.0 }
	if {$avg < 0.0}   { set avg 0.0 }
	return [expr {round($avg * 10.0) / 10.0}]
}


# Classify one move from the mover's perspective (cpBefore & cpAfter are mover-POV).
proc ::gamereview::classifyMove {uci bestUci cpBefore cpAfter {gapCp 0}} {
	set wpBefore [winPercent $cpBefore]
	set wpAfter  [winPercent $cpAfter]
	set wpLoss   [expr {$wpBefore - $wpAfter}]
	if {$wpLoss < 0.0} { set wpLoss 0.0 }
	set cpLoss [expr {$cpBefore - $cpAfter}]
	if {$cpLoss < 0} { set cpLoss 0 }
	set acc [moveAccuracy $wpBefore $wpAfter]

	set exact [expr {$uci ne "" && $bestUci ne "" && [string tolower $uci] eq [string tolower $bestUci]}]
	if {$exact && $gapCp >= 150} {
		set class Great
	} elseif {$exact || $wpLoss < 0.5} {
		set class Best
	} elseif {$wpLoss < 2.0} {
		set class Excellent
	} elseif {$wpLoss < 5.0} {
		set class Good
	} elseif {$wpLoss < 10.0} {
		set class Inaccuracy
	} elseif {$wpLoss < 20.0} {
		set class Mistake
	} elseif {$wpBefore >= 75.0 && $wpAfter < 58.0} {
		set class MissedWin
	} else {
		set class Blunder
	}

	return [dict create \
		classification $class \
		wpBefore       $wpBefore \
		wpAfter        $wpAfter \
		wpLoss         $wpLoss \
		cpLoss         $cpLoss \
		accuracy       $acc]
}


proc ::gamereview::badgeLabel {class} {
	if {$class eq "MissedWin"} { return "Missed Win" }
	return $class
}


proc ::gamereview::badgeSymbol {class} {
	variable BadgeInfo
	if {[info exists BadgeInfo($class)]} { return [dict get $BadgeInfo($class) symbol] }
	return ""
}


proc ::gamereview::badgeColor {class} {
	variable BadgeInfo
	if {[info exists BadgeInfo($class)]} { return [dict get $BadgeInfo($class) color] }
	return "#64748b"
}


proc ::gamereview::isKeyMoment {class} {
	variable BadgeInfo
	if {[info exists BadgeInfo($class)]} { return [dict get $BadgeInfo($class) key] }
	return 0
}


proc ::gamereview::isMistakeClass {class} {
	return [expr {$class in {Inaccuracy Mistake MissedWin Blunder}}]
}


proc ::gamereview::isRetryClass {class} {
	return [expr {$class in {Mistake MissedWin Blunder}}]
}


# Format an evaluation from White's perspective (+1.4, -0.3, M4, -M2, 0.0).
proc ::gamereview::formatEval {whiteCp {kind "cp"} {whiteMateVal 0}} {
	if {$kind eq "mate" && $whiteMateVal != 0} {
		if {$whiteMateVal > 0} { return "M$whiteMateVal" }
		return "-M[expr {abs($whiteMateVal)}]"
	}
	if {abs($whiteCp) >= 9000} {
		set m [expr {max(1, (10000 - abs($whiteCp)) / 10)}]
		return [expr {$whiteCp > 0 ? "M$m" : "-M$m"}]
	}
	set pawns [expr {$whiteCp / 100.0}]
	if {abs($pawns) < 0.05} { return "0.0" }
	return [format "%+.1f" $pawns]
}


proc ::gamereview::formatMoveNum {plyIdx} {
	set num [expr {($plyIdx / 2) + 1}]
	if {$plyIdx % 2 == 0} { return "${num}." }
	return "${num}..."
}


# Deterministic, engine-grounded plain-English coaching verdict (zero hallucination).
proc ::gamereview::buildCoachVerdict {ply} {
	set mnum  [dict get $ply moveNum]
	set san   [dict get $ply san]
	set cls   [dict get $ply classification]
	set sym   [badgeSymbol $cls]
	set label [badgeLabel $cls]
	set loss  [expr {[dict get $ply cpLoss] / 100.0}]
	set bestS [expr {[dict exists $ply bestSan] && [dict get $ply bestSan] ne "" ? [dict get $ply bestSan] : [dict get $ply bestMove]}]
	set evBef [dict get $ply evalBeforeStr]
	set evAft [dict get $ply evalAfterStr]

	switch -- $cls {
		Great {
			return "$mnum $san$sym — Great find! The only move that preserves the advantage ($evAft)."
		}
		Best {
			return "$mnum $san — Stockfish's top choice ($evAft)."
		}
		Excellent {
			return "$mnum $san — Strong move, virtually equal to the engine's best ($evAft)."
		}
		Good {
			return "$mnum $san — Solid move ($evBef \u2192 $evAft). Engine slightly preferred $bestS."
		}
		Inaccuracy {
			return [format "%s %s%s — Inaccuracy (−%.1f pawns, %s \u2192 %s). Better was %s." \
				$mnum $san $sym $loss $evBef $evAft $bestS]
		}
		Mistake {
			return [format "%s %s%s — Mistake (−%.1f pawns, %s \u2192 %s). Better was %s." \
				$mnum $san $sym $loss $evBef $evAft $bestS]
		}
		MissedWin {
			return [format "%s %s%s — Missed win (%s \u2192 %s). %s kept a winning advantage." \
				$mnum $san $sym $evBef $evAft $bestS]
		}
		Blunder {
			return [format "%s %s%s — Blunder (−%.1f pawns, %s \u2192 %s). Best was %s." \
				$mnum $san $sym $loss $evBef $evAft $bestS]
		}
		default {
			return "$mnum $san ($evAft)."
		}
	}
}


# Grade a user's candidate move in "Retry My Mistakes" mode.
# cpBefore and userCpAfter are both from the mover's perspective.
proc ::gamereview::gradeRetryMove {userUci bestUci playedUci cpBefore userCpAfter {bestSan ""}} {
	set u [string tolower [string trim $userUci]]
	set b [string tolower [string trim $bestUci]]
	set p [string tolower [string trim $playedUci]]
	set showBest [expr {$bestSan ne "" ? $bestSan : $bestUci}]

	if {$u ne "" && $u eq $b} {
		return [dict create verdict exact passed 1 \
			message "Spot on! You found Stockfish's best move ($showBest)."]
	}
	if {$u ne "" && $u eq $p} {
		return [dict create verdict same passed 0 \
			message "That was the mistake played in the game — try a different idea!"]
	}
	set wpLoss [expr {[winPercent $cpBefore] - [winPercent $userCpAfter]}]
	if {$wpLoss < 0.0} { set wpLoss 0.0 }
	if {$wpLoss <= 3.0} {
		return [dict create verdict sound passed 1 \
			message "Great fix! That avoids the mistake (Stockfish's top line was $showBest)."]
	}
	set cpLoss [expr {max(0, $cpBefore - $userCpAfter) / 100.0}]
	return [dict create verdict worse passed 0 \
		message [format "Not quite — loses %.1f pawns. Try again, or click Hint / Show Best." $cpLoss]]
}


# Aggregate White/Black accuracy & badge counts across analyzed plies.
proc ::gamereview::computeSummary {results} {
	set wAccs {}
	set bAccs {}
	foreach side {white black} {
		foreach cls {Great Best Excellent Good Inaccuracy Mistake MissedWin Blunder} {
			dict set counts $side $cls 0
		}
	}
	set keyCount 0
	set mistakeCount 0
	foreach r $results {
		set side [dict get $r side]
		set cls  [dict get $r classification]
		set acc  [dict get $r accuracy]
		if {$side eq "white"} { lappend wAccs $acc } else { lappend bAccs $acc }
		dict set counts $side $cls [expr {[dict get $counts $side $cls] + 1}]
		if {[isKeyMoment $cls]} { incr keyCount }
		if {[isMistakeClass $cls]} { incr mistakeCount }
	}
	return [dict create \
		whiteAccuracy [sideAccuracy $wAccs] \
		blackAccuracy [sideAccuracy $bAccs] \
		counts        $counts \
		totalPlies    [llength $results] \
		keyMoments    $keyCount \
		mistakes      $mistakeCount]
}


# Resolve a UCI move to SAN in a given FEN without modifying the board.
proc ::gamereview::uciToSanInFen {uci fen} {
	if {$uci eq "" || $fen eq ""} { return $uci }
	if {[llength [info commands ::scidb::ai::moveFacts]]} {
		if {![catch { ::scidb::ai::moveFacts $uci $fen } facts]} {
			if {[regexp {"san":"([^"]+)"} $facts -> san]} {
				return $san
			}
		}
	}
	return $uci
}


# Resolve SAN to {uci fenAfter} in a given FEN.
proc ::gamereview::sanFactsInFen {san fen} {
	if {[llength [info commands ::scidb::ai::moveFacts]]} {
		if {![catch { ::scidb::ai::moveFacts $san $fen } facts]} {
			set uci ""
			set fenAfter ""
			regexp {"uci":"([^"]+)"} $facts -> uci
			regexp {"fenAfter":"([^"]+)"} $facts -> fenAfter
			return [list $uci $fenAfter]
		}
	}
	return [list "" ""]
}


# ----------------------------------------------------------------------
# Single-pass analysis engine (works headlessly in tests and live in UI).
# ----------------------------------------------------------------------

proc ::gamereview::running? {} {
	variable Priv
	return $Priv(running)
}


proc ::gamereview::retryActive? {} {
	variable Priv
	if {$Priv(retryActive) && ![CheckReviewGame]} { return 0 }
	return $Priv(retryActive)
}

# Move keys repeat across games. Navigation and adding notes are fine, but a
# replacement in the same editor slot must never inherit the previous review.
proc ::gamereview::CheckReviewGame {} {
	variable Priv
	if {$Priv(owner) ne "" && ![catch {::ai::annotate::Owner} current]
			&& $current eq $Priv(owner)} { return 1 }
	if {$Priv(retryActive)} { StopRetry }
	ClearBoardArrows
	SetUiStatus "The game has changed. Review the current game before continuing." 0
	return 0
}


proc ::gamereview::cancel {} {
	variable Priv
	if {$Priv(running)} {
		set Priv(cancel) 1
	}
	return
}


# Analyze a list of mainline plies ({key san fen} ...).
# Options: -evalCmd CMD -movetime MS -depth N -progressCmd CMD -lastFen FEN
proc ::gamereview::analyzeHeadless {plies doneCmd args} {
	variable Priv

	if {$Priv(running)} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create ok 0 error "a game review is already running"]
		}
		return 0
	}
	if {![llength $plies]} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create ok 0 error $mc::NoGame]
		}
		return 0
	}

	array set opts {
		-evalCmd     ""
		-owner       {}
		-movetime    0
		-depth       0
		-progressCmd {}
		-lastFen     ""
	}
	array set opts $args

	set positions {}
	set ucis {}
	foreach p $plies {
		lassign $p _ san fen
		lappend positions $fen
		lassign [sanFactsInFen $san $fen] uci _
		lappend ucis $uci
	}
	set lastFen $opts(-lastFen)
	if {$lastFen eq ""} {
		lassign [lindex $plies end] _ lastSan prevFen
		lassign [sanFactsInFen $lastSan $prevFen] _ lastFen
	}
	if {$lastFen eq ""} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create ok 0 error "could not read final position of the game"]
		}
		return 0
	}
	lappend positions $lastFen

	set nPlies [llength $plies]
	set ms $opts(-movetime)
	if {$ms <= 0 && $opts(-depth) <= 0} {
		# Adaptive budget: ~10-14s for a 40-move (80-ply) game, >=40ms & <=180ms/pos
		set ms [expr {min(180, max(40, 14000 / ($nPlies + 1)))}]
	}

	incr Priv(runId)
	set Priv(owner) $opts(-owner)
	set Priv(running) 1
	set Priv(cancel) 0
	set Priv(plies) $plies
	set Priv(ucis) $ucis
	set Priv(positions) $positions
	set Priv(evals) {}
	set Priv(results) {}
	set Priv(summary) {}
	set Priv(evalCmd) $opts(-evalCmd)
	set Priv(movetime) $ms
	set Priv(depth) $opts(-depth)
	set Priv(doneCmd) $doneCmd
	set Priv(progressCmd) $opts(-progressCmd)
	set Priv(index) 0

	after 0 [namespace code [list StepEval $Priv(runId)]]
	return 1
}


proc ::gamereview::EvalPosition {fen} {
	variable Priv
	if {$Priv(evalCmd) ne ""} {
		return [{*}$Priv(evalCmd) $fen]
	}
	if {$Priv(depth) > 0} {
		return [::ai::engine::evaluate $fen -depth $Priv(depth) -multipv 2]
	}
	return [::ai::engine::evaluate $fen -movetime $Priv(movetime) -multipv 2]
}


proc ::gamereview::StepEval {runId} {
	variable Priv

	if {$runId != $Priv(runId)} { return }
	set totalPos [llength $Priv(positions)]
	set nPlies   [llength $Priv(plies)]

	if {$Priv(cancel) || $Priv(index) >= $totalPos} {
		FinishAnalysis $runId $Priv(cancel)
		return
	}

	set idx $Priv(index)
	set fen [lindex $Priv(positions) $idx]
	if {[catch { EvalPosition $fen } ev]} {
		FinishAnalysis $runId 0 $ev
		return
	}
	lappend Priv(evals) $ev

	# Once we have eval[i] and eval[i+1], classify ply i immediately!
	if {$idx >= 1} {
		set plyIdx [expr {$idx - 1}]
		set row [BuildPlyResult $plyIdx]
		lappend Priv(results) $row
		set Priv(summary) [computeSummary $Priv(results)]
		if {[llength $Priv(progressCmd)]} {
			catch { {*}$Priv(progressCmd) $plyIdx $nPlies $row $Priv(summary) }
		}
	}

	incr Priv(index)
	after 1 [namespace code [list StepEval $runId]]
}


proc ::gamereview::BuildPlyResult {plyIdx} {
	variable Priv

	lassign [lindex $Priv(plies) $plyIdx] key san fenBefore
	set fenAfter [lindex $Priv(positions) [expr {$plyIdx + 1}]]
	set prevKey  [expr {$plyIdx > 0 ? [lindex [lindex $Priv(plies) [expr {$plyIdx - 1}]] 0] : ""}]
	set uci      [lindex $Priv(ucis) $plyIdx]
	set evBefore [lindex $Priv(evals) $plyIdx]
	set evAfter  [lindex $Priv(evals) [expr {$plyIdx + 1}]]

	# Determine side to move from FEN ("w" or "b")
	set mover [expr {[lindex [split [string trim $fenBefore]] 1] eq "b" ? "black" : "white"}]
	set sign  [expr {$mover eq "white" ? 1 : -1}]

	set cpBeforeMover [dict get $evBefore cpl]
	# evAfter is from the opponent's POV -> negate for mover's POV
	set cpAfterMover  [expr {-[dict get $evAfter cpl]}]
	set whiteCpBefore [expr {$sign * $cpBeforeMover}]
	set whiteCpAfter  [expr {$sign * $cpAfterMover}]

	set kindBefore [expr {[dict exists $evBefore kind] ? [dict get $evBefore kind] : "cp"}]
	set valBefore  [expr {[dict exists $evBefore value] ? [dict get $evBefore value] : 0}]
	set kindAfter  [expr {[dict exists $evAfter kind] ? [dict get $evAfter kind] : "cp"}]
	set valAfter   [expr {[dict exists $evAfter value] ? [dict get $evAfter value] : 0}]

	set bestUci [expr {[dict exists $evBefore bestMove] ? [dict get $evBefore bestMove] : ""}]
	set bestSan [uciToSanInFen $bestUci $fenBefore]
	set gapCp   [expr {[dict exists $evBefore gapCp] ? [dict get $evBefore gapCp] : 0}]

	set cl [classifyMove $uci $bestUci $cpBeforeMover $cpAfterMover $gapCp]

	set evBefStr [formatEval $whiteCpBefore $kindBefore [expr {$sign * $valBefore}]]
	# For evAfter, opponent's mate sign is opposite of mover's sign
	set evAftStr [formatEval $whiteCpAfter $kindAfter [expr {-$sign * $valAfter}]]

	set row [dict create \
		ply            $plyIdx \
		key            $key \
		prevKey        $prevKey \
		moveNum        [formatMoveNum $plyIdx] \
		side           $mover \
		san            $san \
		uci            $uci \
		fenBefore      $fenBefore \
		fenAfter       $fenAfter \
		bestMove       $bestUci \
		bestSan        $bestSan \
		cpBeforeMover  $cpBeforeMover \
		cpAfterMover   $cpAfterMover \
		whiteCpBefore  $whiteCpBefore \
		whiteCpAfter   $whiteCpAfter \
		evalBeforeStr  $evBefStr \
		evalAfterStr   $evAftStr \
		gapCp          $gapCp \
		classification [dict get $cl classification] \
		wpBefore       [dict get $cl wpBefore] \
		wpAfter        [dict get $cl wpAfter] \
		wpLoss         [dict get $cl wpLoss] \
		cpLoss         [dict get $cl cpLoss] \
		accuracy       [dict get $cl accuracy]]
	dict set row verdict [buildCoachVerdict $row]
	return $row
}


proc ::gamereview::FinishAnalysis {runId cancelled {errMsg ""}} {
	variable Priv

	if {$runId != $Priv(runId)} { return }
	set Priv(running) 0
	set Priv(summary) [computeSummary $Priv(results)]
	set payload [dict create \
		ok        [expr {$errMsg eq "" && !$cancelled}] \
		cancelled $cancelled \
		error     $errMsg \
		results   $Priv(results) \
		summary   $Priv(summary)]
	set done $Priv(doneCmd)
	set Priv(doneCmd) {}
	set Priv(progressCmd) {}
	if {[llength $done]} { catch { {*}$done $payload } }
}


# ----------------------------------------------------------------------
# Visual Game Review Window (Tk UI).
# ----------------------------------------------------------------------

proc ::gamereview::run {parent args} {
	return [open $parent -autostart 1 {*}$args]
}


proc ::gamereview::open {parent args} {
	variable Options
	variable Priv
	variable mc

	package require Tk 8.5

	array set opts [list \
		-autostart 1 \
		-side      $Options(side) \
		-retry     0 \
	]
	array set opts $args
	set Priv(side) $opts(-side)
	set Priv(filter) $Options(filter)
	set Priv(autoRetry) $opts(-retry)

	set dlg [winfo toplevel $parent].__gamereview__
	if {[winfo exists $dlg]} {
		wm deiconify $dlg
		raise $dlg
		if {$opts(-autostart) && !$Priv(running)} {
			after idle [namespace code StartLiveReview]
		} elseif {$opts(-retry) && [llength $Priv(results)]} {
			after idle [namespace code StartRetry]
		}
		return $dlg
	}

	set Priv(dialog) $dlg
	set Priv(selected) -1
	set Priv(retryActive) 0

	toplevel $dlg -class Scidb
	wm title $dlg $mc::Title
	wm transient $dlg [winfo toplevel $parent]
	wm withdraw $dlg
	wm protocol $dlg WM_DELETE_WINDOW [namespace code close]
	bind $dlg <Escape> [namespace code {
		if {$::gamereview::Priv(retryActive)} { ::gamereview::StopRetry } else { ::gamereview::close }
	}]

	set root [ttk::frame $dlg.root -padding {12 10 12 10}]
	pack $root -fill both -expand yes

	# --- 1. Header & Controls ---
	set hdr [ttk::frame $root.hdr]
	ttk::label $hdr.title -text $mc::Title -font {TkDefaultFont 12 bold}
	set ctrl [ttk::frame $hdr.ctrl]
	ttk::label $ctrl.ls -text $mc::SideLabel
	ttk::combobox $ctrl.side -state readonly -width 7 -values {Both White Black} \
		-textvariable [namespace current]::Priv(sideLabel)
	set Priv(sideLabel) [SideToLabel $Priv(side)]
	bind $ctrl.side <<ComboboxSelected>> [namespace code OnSideChanged]
	ttk::button $ctrl.go -text $mc::ReviewBtn -command [namespace code OnReviewBtn]
	pack $ctrl.ls $ctrl.side -side left -padx {0 6}
	pack $ctrl.go -side left
	pack $hdr.title -side left -anchor w
	pack $ctrl -side right
	pack $hdr -fill x

	set prog [ttk::frame $root.prog]
	ttk::progressbar $prog.pb -mode determinate -maximum 100 -value 0
	ttk::label $prog.lbl -text $mc::ReadyHint -anchor w
	pack $prog.pb -fill x -pady {6 2}
	pack $prog.lbl -fill x
	pack $prog -fill x

	set Priv(titleLbl) $hdr.title
	set Priv(goBtn)    $ctrl.go
	set Priv(pb)       $prog.pb
	set Priv(statusLbl) $prog.lbl

	# --- 2. Accuracy Scoreboard ---
	set score [ttk::frame $root.score]
	foreach side {white black} title [list $mc::WhiteAcc $mc::BlackAcc] {
		set card [ttk::labelframe $score.$side -text " $title " -padding {10 6}]
		ttk::label $card.pct -text "--.-%" -font {TkDefaultFont 16 bold}
		ttk::label $card.badges -text "\u2605 0   ?! 0   ? 0   ?? 0" -font {TkDefaultFont 9}
		pack $card.pct -anchor w
		pack $card.badges -anchor w -pady {2 0}
		pack $card -side left -fill x -expand yes -padx [expr {$side eq "white" ? {0 5} : {5 0}}]
		set Priv(pct:$side) $card.pct
		set Priv(badges:$side) $card.badges
	}
	pack $score -fill x -pady {6 6}

	# --- 3. Interactive Evaluation Graph ---
	set gbox [ttk::labelframe $root.gbox -text " Evaluation Graph (click to jump) " -padding {6 4}]
	set canvas [tk::canvas $gbox.c -width 540 -height 120 -background #1e293b -highlightthickness 0 -cursor hand2]
	pack $canvas -fill x -expand yes
	pack $gbox -fill x -pady {0 6}
	set Priv(canvas) $canvas
	bind $canvas <Button-1>  [namespace code { OnGraphClick %x }]
	bind $canvas <B1-Motion> [namespace code { OnGraphClick %x }]
	bind $canvas <Configure> [namespace code RedrawGraph]

	# --- 4. Coach Verdict & Retry Card ---
	set coach [ttk::labelframe $root.coach -text " Move Coach " -padding {10 8}]
	set crow1 [ttk::frame $coach.r1]
	tk::label $crow1.badge -text "  " -font {TkDefaultFont 9 bold} -padx 6 -pady 2 \
		-background #334155 -foreground #ffffff
	ttk::label $crow1.move -text "Select a move or start Review Game" -font {TkDefaultFont 10 bold}
	ttk::label $crow1.eval -text "" -font {TkDefaultFont 10 bold}
	pack $crow1.badge -side left -padx {0 8}
	pack $crow1.move -side left
	pack $crow1.eval -side right
	pack $crow1 -fill x

	ttk::label $coach.verdict -text $mc::ReadyHint -wraplength 530 -justify left
	pack $coach.verdict -anchor w -pady {6 8}

	# Normal review buttons
	set acts [ttk::frame $coach.acts]
	ttk::button $acts.prev -text $mc::PrevMistake -command [namespace code { JumpMistake -1 }]
	ttk::button $acts.next -text $mc::NextMistake -command [namespace code { JumpMistake 1 }]
	ttk::button $acts.retry -text $mc::RetryBtn -command [namespace code StartRetry]
	ttk::button $acts.coach -text $mc::CoachDrillBtn -command [namespace code OnCoachDrill]
	ttk::button $acts.ann -text $mc::AnnotateBtn -command [namespace code OnAnnotateGame]
	ttk::button $acts.ai -text $mc::AskAiBtn -command [namespace code OnAskAi]
	pack $acts.prev $acts.next -side left -padx {0 5}
	pack $acts.retry $acts.coach -side left -padx {4 5}
	pack $acts.ai $acts.ann -side right -padx {5 0}
	pack $acts -fill x

	# Retry-mode action bar (swapped in during Retry My Mistakes)
	set rbar [ttk::frame $coach.rbar]
	ttk::button $rbar.hint -text $mc::HintBtn -command [namespace code RetryHint]
	ttk::button $rbar.show -text $mc::ShowBestBtn -command [namespace code RetryShowBest]
	ttk::button $rbar.next -text $mc::NextMistake -command [namespace code RetryNext]
	ttk::button $rbar.exit -text $mc::ExitRetryBtn -command [namespace code StopRetry]
	pack $rbar.hint $rbar.show $rbar.next -side left -padx {0 6}
	pack $rbar.exit -side right

	pack $coach -fill x -pady {0 6}
	set Priv(coachFrame)   $coach
	set Priv(coachBadge)   $crow1.badge
	set Priv(coachMove)    $crow1.move
	set Priv(coachEval)    $crow1.eval
	set Priv(coachVerdict) $coach.verdict
	set Priv(actsBar)      $acts
	set Priv(retryBar)     $rbar
	set Priv(retryBtn)     $acts.retry

	# --- 5. Filterable Move Table ---
	set tblf [ttk::frame $root.tblf]
	set frow [ttk::frame $tblf.frow]
	ttk::radiobutton $frow.key -text $mc::FilterKey -value key \
		-variable [namespace current]::Priv(filter) -command [namespace code PopulateTable]
	ttk::radiobutton $frow.all -text $mc::FilterAll -value all \
		-variable [namespace current]::Priv(filter) -command [namespace code PopulateTable]
	pack $frow.key $frow.all -side left -padx {0 10}
	pack $frow -fill x -pady {0 4}

	set tvwrap [ttk::frame $tblf.wrap]
	set tv [ttk::treeview $tvwrap.tv -columns {num played verdict eval best} -show headings -height 8 -selectmode browse]
	$tv heading num     -text "Move"
	$tv heading played  -text "Played"
	$tv heading verdict -text "Verdict"
	$tv heading eval    -text "Eval"
	$tv heading best    -text "Best"
	$tv column num     -width 56  -anchor e -stretch 0
	$tv column played  -width 84  -anchor w -stretch 0
	$tv column verdict -width 135 -anchor w -stretch 1
	$tv column eval    -width 68  -anchor e -stretch 0
	$tv column best    -width 84  -anchor w -stretch 0
	$tv tag configure Blunder    -foreground #dc2626
	$tv tag configure MissedWin  -foreground #a21caf
	$tv tag configure Mistake    -foreground #c2410c
	$tv tag configure Inaccuracy -foreground #b45309
	$tv tag configure Great      -foreground #1d4ed8
	$tv tag configure Best       -foreground #15803d
	ttk::scrollbar $tvwrap.sb -orient vertical -command [list $tv yview]
	$tv configure -yscrollcommand [list $tvwrap.sb set]
	pack $tv -side left -fill both -expand yes
	pack $tvwrap.sb -side right -fill y
	pack $tvwrap -fill both -expand yes
	pack $tblf -fill both -expand yes
	set Priv(tree) $tv
	bind $tv <<TreeviewSelect>> [namespace code OnTableSelect]

	# --- Footer ---
	set foot [ttk::frame $root.foot]
	ttk::button $foot.share     -text "Share Game Card (HTML)\u2026" -command [namespace code OnShareCard]
	ttk::button $foot.publish   -text "Publish Share Link\u2026"     -command [namespace code OnPublishCard]
	ttk::button $foot.coachcard -text "AI Coach Card\u2026"          -command [namespace code OnPublishCoachCard]
	ttk::button $foot.close     -text $mc::CloseBtn -command [namespace code close]
	pack $foot.share $foot.publish $foot.coachcard -side left -padx {0 6}
	pack $foot.close -side right
	pack $foot -fill x -pady {8 0}

	RedrawGraph
	update idletasks
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
	wm deiconify $dlg

	if {$opts(-autostart)} {
		after idle [namespace code StartLiveReview]
	}
	return $dlg
}


proc ::gamereview::SideToLabel {side} {
	switch -- [string tolower $side] {
		white   { return "White" }
		black   { return "Black" }
		default { return "Both" }
	}
}


proc ::gamereview::OnSideChanged {} {
	variable Options
	variable Priv
	set Priv(side) [string tolower $Priv(sideLabel)]
	set Options(side) $Priv(side)
	PopulateTable
	UpdateRetryButtonLabel
}


proc ::gamereview::OnReviewBtn {} {
	variable Priv
	if {$Priv(running)} {
		cancel
	} else {
		StartLiveReview
	}
}


proc ::gamereview::ReadCurrentGameHeader {} {
	variable Priv
	set w "White"
	set b "Black"
	set r "*"
	if {[llength [info commands ::scidb::game::tags]]} {
		if {![catch { ::scidb::game::tags [::scidb::game::current] } tags]} {
			foreach t $tags {
				lassign $t k v
				switch -- $k {
					White  { if {$v ne ""} { set w $v } }
					Black  { if {$v ne ""} { set b $v } }
					Result { if {$v ne ""} { set r $v } }
				}
			}
		}
	}
	set Priv(whiteName) $w
	set Priv(blackName) $b
	set Priv(resultTag) $r
	set Priv(gameTitle) "$w vs $b ($r)"
}


proc ::gamereview::StartLiveReview {} {
	variable Priv
	variable mc

	if {$Priv(running)} { return }
	StopRetry
	ClearBoardArrows

	if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
		SetUiStatus $mc::NoGame 0
		return
	}
	if {$Priv(evalCmd) eq "" && [llength [info commands ::ai::engine::available]] && ![::ai::engine::available]} {
		SetUiStatus $mc::NoEngine 0
		return
	}

	ReadCurrentGameHeader
	if {[DialogExists]} {
		$Priv(titleLbl) configure -text $Priv(gameTitle)
		$Priv(goBtn) configure -text $mc::StopBtn
		$Priv(pb) configure -value 0
		$Priv(tree) delete [$Priv(tree) children {}]
		$Priv(pct:white) configure -text "--.-%"
		$Priv(pct:black) configure -text "--.-%"
	}
	set Priv(results) {}
	set Priv(selected) -1
	RedrawGraph

	set args [list -progressCmd [namespace code OnLiveProgress] -owner [::ai::annotate::Owner]]
	if {$Priv(evalCmd) ne ""} { lappend args -evalCmd $Priv(evalCmd) }
	analyzeHeadless $plies [namespace code OnLiveDone] {*}$args
}


proc ::gamereview::OnLiveProgress {plyIdx total row summary} {
	variable Priv
	variable mc

	if {![DialogExists]} { return }
	set pct [expr {int(100.0 * ($plyIdx + 1) / double(max(1, $total)))}]
	SetUiStatus [format $mc::Reviewing [expr {$plyIdx + 1}] $total [dict get $row san]] $pct
	UpdateScoreboard $summary
	RedrawGraph
	if {$Priv(filter) eq "all" || [isKeyMoment [dict get $row classification]]} {
		if {[MatchesSideFilter [dict get $row side]]} {
			InsertTableRow $row
		}
	}
}


proc ::gamereview::OnLiveDone {payload} {
	variable Priv
	variable mc

	if {![DialogExists]} { return }
	$Priv(goBtn) configure -text $mc::ReviewBtn

	set summary [dict get $payload summary]
	UpdateScoreboard $summary
	PopulateTable
	RedrawGraph
	UpdateRetryButtonLabel

	if {[dict get $payload error] ne ""} {
		SetUiStatus "Review stopped: [dict get $payload error]" 0
		return
	}
	set n [llength $Priv(results)]
	set total [llength $Priv(plies)]
	if {[dict get $payload cancelled]} {
		SetUiStatus [format $mc::Cancelled $n $total] [expr {int(100.0 * $n / double(max(1, $total)))}]
	} else {
		SetUiStatus [format $mc::Complete $n [dict get $summary keyMoments]] 100
	}

	if {$Priv(autoRetry)} {
		set Priv(autoRetry) 0
		StartRetry
		return
	}
	# Automatically highlight the first mistake (or ply 0) so the Coach Card is live!
	set mistakes [FilteredMistakeIndices]
	if {[llength $mistakes]} {
		SelectPly [lindex $mistakes 0] 1
	} elseif {$n > 0} {
		SelectPly 0 0
	}
}


proc ::gamereview::SetUiStatus {text pct} {
	variable Priv
	if {![DialogExists]} { return }
	$Priv(statusLbl) configure -text $text
	$Priv(pb) configure -value $pct
}


proc ::gamereview::UpdateScoreboard {summary} {
	variable Priv
	if {![DialogExists] || ![dict size $summary]} { return }
	foreach side {white black} key {whiteAccuracy blackAccuracy} {
		set acc [dict get $summary $key]
		$Priv(pct:$side) configure -text [format "%.1f%%" $acc]
		set c [dict get $summary counts $side]
		set best [expr {[dict get $c Best] + [dict get $c Great]}]
		set inac [dict get $c Inaccuracy]
		set mist [dict get $c Mistake]
		set blun [expr {[dict get $c Blunder] + [dict get $c MissedWin]}]
		$Priv(badges:$side) configure -text "\u2605 $best   ?! $inac   ? $mist   ?? $blun"
	}
}


proc ::gamereview::MatchesSideFilter {side} {
	variable Priv
	if {$Priv(side) eq "both"} { return 1 }
	return [expr {$Priv(side) eq $side}]
}


proc ::gamereview::PopulateTable {} {
	variable Priv
	if {![DialogExists]} { return }
	set tv $Priv(tree)
	$tv delete [$tv children {}]
	foreach row $Priv(results) {
		if {![MatchesSideFilter [dict get $row side]]} { continue }
		if {$Priv(filter) eq "key" && ![isKeyMoment [dict get $row classification]]} { continue }
		InsertTableRow $row
	}
}


proc ::gamereview::InsertTableRow {row} {
	variable Priv
	set tv $Priv(tree)
	set ply [dict get $row ply]
	set cls [dict get $row classification]
	set sym [badgeSymbol $cls]
	set verdict "$sym [badgeLabel $cls]"
	set vals [list \
		[dict get $row moveNum] \
		[dict get $row san] \
		$verdict \
		[dict get $row evalAfterStr] \
		[dict get $row bestSan]]
	set iid "p$ply"
	if {![$tv exists $iid]} {
		$tv insert {} end -id $iid -values $vals -tags [list $cls]
	}
}


proc ::gamereview::OnTableSelect {} {
	variable Priv
	if {![DialogExists] || $Priv(retryActive)} { return }
	if {[info exists Priv(selecting)] && $Priv(selecting)} { return }
	set sel [$Priv(tree) selection]
	if {![llength $sel]} { return }
	set iid [lindex $sel 0]
	if {[regexp {^p(\d+)$} $iid -> ply] && $ply != $Priv(selected)} {
		SelectPly $ply 1
	}
}


# ----------------------------------------------------------------------
# Interactive Evaluation Graph (Canvas).
# ----------------------------------------------------------------------

proc ::gamereview::EvalToY {whiteCp h} {
	set clamped [expr {max(-600.0, min(600.0, double($whiteCp)))}]
	# Map +600 -> top padding (8), 0 -> h/2, -600 -> h-8
	set pad 8.0
	set usable [expr {$h - 2.0 * $pad}]
	return [expr {$pad + $usable * (0.5 - ($clamped / 1200.0))}]
}


proc ::gamereview::RedrawGraph {} {
	variable Priv
	if {![DialogExists]} { return }
	set c $Priv(canvas)
	$c delete all

	set w [winfo width $c]
	set h [winfo height $c]
	if {$w < 40} { set w 540 }
	if {$h < 40} { set h 120 }
	set mid [expr {$h / 2.0}]

	# Subtle background split & +/-2, +/-4 pawn gridlines
	$c create rectangle 0 0 $w $mid -fill #263348 -outline ""
	$c create rectangle 0 $mid $w $h -fill #18212f -outline ""
	foreach cp {400 200 -200 -400} {
		set gy [EvalToY $cp $h]
		$c create line 0 $gy $w $gy -fill #334155 -dash {2 4}
	}
	$c create line 0 $mid $w $mid -fill #64748b -width 1
	$c create text 6 10 -text "+6" -fill #94a3b8 -anchor nw -font {TkDefaultFont 8}
	$c create text 6 [expr {$h - 8}] -text "-6" -fill #94a3b8 -anchor sw -font {TkDefaultFont 8}

	set n [llength $Priv(results)]
	if {$n == 0} {
		$c create text [expr {$w / 2.0}] $mid -text "Evaluation curve appears here as Stockfish reviews the game" \
			-fill #94a3b8 -font {TkDefaultFont 9}
		return
	}

	set padX 14.0
	set usableW [expr {max(1.0, $w - 2.0 * $padX)}]
	set denom [expr {max(1, $n - 1)}]

	set linePts {}
	set polyWhite [list $padX $mid]
	set polyBlack [list $padX $mid]

	for {set i 0} {$i < $n} {incr i} {
		set row [lindex $Priv(results) $i]
		set cp  [dict get $row whiteCpAfter]
		set x   [expr {$padX + $usableW * ($i / double($denom))}]
		set y   [EvalToY $cp $h]
		lappend linePts $x $y
		lappend polyWhite $x [expr {min($y, $mid)}]
		lappend polyBlack $x [expr {max($y, $mid)}]
	}
	set lastX [expr {$padX + $usableW}]
	lappend polyWhite $lastX $mid
	lappend polyBlack $lastX $mid

	$c create polygon {*}$polyWhite -fill #e2e8f0 -outline ""
	$c create polygon {*}$polyBlack -fill #0f172a -outline ""
	if {[llength $linePts] >= 4} {
		$c create line {*}$linePts -fill #38bdf8 -width 2 -smooth 0
	}

	# Plot key-moment dots directly on the curve
	for {set i 0} {$i < $n} {incr i} {
		set row [lindex $Priv(results) $i]
		set cls [dict get $row classification]
		if {![isKeyMoment $cls]} { continue }
		set x [expr {$padX + $usableW * ($i / double($denom))}]
		set y [EvalToY [dict get $row whiteCpAfter] $h]
		set col [badgeColor $cls]
		$c create oval [expr {$x - 4}] [expr {$y - 4}] [expr {$x + 4}] [expr {$y + 4}] \
			-fill $col -outline #ffffff -width 1
	}

	# Playhead vertical marker for currently selected ply
	if {$Priv(selected) >= 0 && $Priv(selected) < $n} {
		set sx [expr {$padX + $usableW * ($Priv(selected) / double($denom))}]
		$c create line $sx 0 $sx $h -fill #facc15 -width 2
	}
}


proc ::gamereview::OnGraphClick {x} {
	variable Priv
	if {$Priv(retryActive)} { return }
	set n [llength $Priv(results)]
	if {$n == 0} { return }
	set w [winfo width $Priv(canvas)]
	if {$w < 40} { set w 540 }
	set padX 14.0
	set usableW [expr {max(1.0, $w - 2.0 * $padX)}]
	set frac [expr {($x - $padX) / $usableW}]
	if {$frac < 0.0} { set frac 0.0 }
	if {$frac > 1.0} { set frac 1.0 }
	set idx [expr {int(round($frac * ($n - 1)))}]
	SelectPly $idx 1
}


# ----------------------------------------------------------------------
# Move selection, board jump & best-move green arrow overlay.
# ----------------------------------------------------------------------

proc ::gamereview::SelectPly {plyIdx {jumpBoard 1}} {
	variable Priv
	if {$plyIdx < 0 || $plyIdx >= [llength $Priv(results)]} { return }
	if {$jumpBoard && ![CheckReviewGame]} { return }
	set Priv(selected) $plyIdx
	set row [lindex $Priv(results) $plyIdx]

	if {[DialogExists]} {
		set cls [dict get $row classification]
		$Priv(coachBadge) configure -text "[badgeSymbol $cls] [badgeLabel $cls]" \
			-background [badgeColor $cls] -foreground #ffffff
		$Priv(coachMove) configure -text "[dict get $row moveNum] [dict get $row san]"
		$Priv(coachEval) configure -text "[dict get $row evalBeforeStr] \u2192 [dict get $row evalAfterStr]"
		$Priv(coachVerdict) configure -text [dict get $row verdict]

		set iid "p$plyIdx"
		if {[$Priv(tree) exists $iid]} {
			set Priv(selecting) 1
			if {[$Priv(tree) selection] ne [list $iid]} {
				$Priv(tree) selection set $iid
			}
			$Priv(tree) see $iid
			set Priv(selecting) 0
		}
		RedrawGraph
	}

	if {$jumpBoard} {
		set key [dict get $row key]
		catch { ::application::switchTab board }
		catch { ::scidb::game::go key $key }
		# Draw Stockfish's best move arrow (non-destructive) when user didn't play best!
		if {[isMistakeClass [dict get $row classification]]} {
			ShowBestArrow [dict get $row bestMove] [dict get $row uci]
		} else {
			ClearBoardArrows
		}
	}
}


proc ::gamereview::ShowBestArrow {bestUci {playedUci ""}} {
	set marks {}
	if {[regexp -nocase {^([a-h][1-8])([a-h][1-8])} $bestUci -> f t]} {
		lappend marks "m,arrow,$f,$t,green"
	}
	if {$playedUci ne "" && $playedUci ne $bestUci
	 && [regexp -nocase {^([a-h][1-8])([a-h][1-8])} $playedUci -> pf pt]} {
		lappend marks "m,arrow,$pf,$pt,red"
	}
	if {[info exists ::application::board::board] && [llength [info commands ::board::diagram::updateMarks]]} {
		catch { ::board::diagram::updateMarks $::application::board::board $marks }
	}
}


proc ::gamereview::ClearBoardArrows {} {
	if {[info exists ::application::board::board] && [llength [info commands ::board::diagram::updateMarks]]} {
		catch { ::board::diagram::updateMarks $::application::board::board {} }
	}
}


proc ::gamereview::FilteredMistakeIndices {{retryOnly 0}} {
	variable Priv
	set out {}
	foreach row $Priv(results) {
		if {![MatchesSideFilter [dict get $row side]]} { continue }
		set cls [dict get $row classification]
		if {$retryOnly ? [isRetryClass $cls] : [isMistakeClass $cls]} {
			lappend out [dict get $row ply]
		}
	}
	return $out
}


proc ::gamereview::JumpMistake {dir} {
	variable Priv
	set list [FilteredMistakeIndices 0]
	if {![llength $list]} {
		SetUiStatus $mc::NoMistakes 100
		return
	}
	set cur $Priv(selected)
	if {$dir > 0} {
		foreach idx $list {
			if {$idx > $cur} { SelectPly $idx 1; return }
		}
		SelectPly [lindex $list 0] 1
	} else {
		foreach idx [lreverse $list] {
			if {$idx < $cur} { SelectPly $idx 1; return }
		}
		SelectPly [lindex $list end] 1
	}
}


proc ::gamereview::UpdateRetryButtonLabel {} {
	variable Priv
	variable mc
	if {![DialogExists]} { return }
	set rlist [FilteredMistakeIndices 1]
	if {![llength $rlist]} { set rlist [FilteredMistakeIndices 0] }
	set n [llength $rlist]
	$Priv(retryBtn) configure -text "$mc::RetryBtn ($n)" \
		-state [expr {$n > 0 ? "normal" : "disabled"}]
}


# ----------------------------------------------------------------------
# Interactive "Retry My Mistakes" Mode.
# ----------------------------------------------------------------------

proc ::gamereview::StartRetry {} {
	variable Priv
	variable mc

	if {$Priv(running)} { return }
	if {[llength $Priv(results)] && ![CheckReviewGame]} { return }
	set list [FilteredMistakeIndices 1]
	if {![llength $list]} { set list [FilteredMistakeIndices 0] }
	if {![llength $list]} {
		SetUiStatus $mc::NoMistakes 100
		return
	}
	set Priv(retryActive) 1
	set Priv(retryList) $list
	set Priv(retryPos) 0
	set Priv(retrySolved) 0
	set Priv(retryAttempted) 0

	if {[DialogExists]} {
		pack forget $Priv(actsBar)
		pack $Priv(retryBar) -fill x
	}
	LoadRetryItem 0
}


proc ::gamereview::LoadRetryItem {pos} {
	variable Priv

	ClearRetryHint
	ClearBoardArrows
	set total [llength $Priv(retryList)]
	if {$pos >= $total} {
		set msg "Retry complete! You fixed $Priv(retrySolved) of $total mistake(s)."
		StopRetry
		if {[DialogExists]} {
			$Priv(coachBadge) configure -text "\u2605 Done" -background #16a34a
			$Priv(coachMove) configure -text "Retry Session Complete"
			$Priv(coachEval) configure -text "$Priv(retrySolved)/$total"
			$Priv(coachVerdict) configure -text $msg
		}
		return
	}

	set Priv(retryPos) $pos
	set Priv(retryDoneThis) 0
	set plyIdx [lindex $Priv(retryList) $pos]
	set row [lindex $Priv(results) $plyIdx]
	set Priv(selected) $plyIdx

	# Step the board RIGHT BEFORE the mistake so the user can play a better move!
	set prevKey [dict get $row prevKey]
	catch { ::application::switchTab board }
	if {$prevKey eq ""} {
		catch { ::scidb::game::go -1 start }
	} else {
		catch { ::scidb::game::go key $prevKey }
	}

	if {[DialogExists]} {
		set sideLbl [string totitle [dict get $row side]]
		$Priv(coachBadge) configure -text "Retry [expr {$pos + 1}]/$total" -background #2563eb
		$Priv(coachMove) configure -text "Move [dict get $row moveNum] ($sideLbl to play)"
		$Priv(coachEval) configure -text "Score: $Priv(retrySolved)/$total"
		$Priv(coachVerdict) configure -text "In the game you played [dict get $row san] ([badgeSymbol [dict get $row classification]]). Play a better move directly on the board!"
		RedrawGraph
	}
}


# Hook called by ::move::addMove when ::gamereview::retryActive? is true.
proc ::gamereview::onRetryMove {san} {
	variable Priv

	if {!$Priv(retryActive)} { return }
	set plyIdx [lindex $Priv(retryList) $Priv(retryPos)]
	set row [lindex $Priv(results) $plyIdx]
	set fenBefore [dict get $row fenBefore]
	lassign [sanFactsInFen $san $fenBefore] userUci fenAfter

	set bestUci   [dict get $row bestMove]
	set bestSan   [dict get $row bestSan]
	set playedUci [dict get $row uci]
	set cpBefore  [dict get $row cpBeforeMover]

	# Evaluate the user's retried position if it isn't the exact best/played move
	set userCpAfter $cpBefore
	set evalFailed 0
	if {$userUci eq ""} {
		set evalFailed 1
	} elseif {[string tolower $userUci] ne [string tolower $bestUci]
	 && [string tolower $userUci] ne [string tolower $playedUci]} {
		if {$fenAfter eq "" || [catch { EvalPosition $fenAfter } ev]} {
			set evalFailed 1
		} else {
			set userCpAfter [expr {-[dict get $ev cpl]}]
		}
	}

	if {$evalFailed} {
		set grade [dict create passed 0 cpl -1 message "Could not evaluate move — try again."]
	} else {
		set grade [gradeRetryMove $userUci $bestUci $playedUci $cpBefore $userCpAfter $bestSan]
	}
	set passed [dict get $grade passed]
	set msg    [dict get $grade message]

	if {$passed && !$Priv(retryDoneThis)} {
		set Priv(retryDoneThis) 1
		incr Priv(retrySolved)
		ShowBestArrow $userUci
	}
	incr Priv(retryAttempted)

	if {[DialogExists]} {
		set total [llength $Priv(retryList)]
		set col [expr {$passed ? "#16a34a" : "#ea580c"}]
		$Priv(coachBadge) configure -text [expr {$passed ? "\u2713 Solved!" : "Try Again"}] -background $col
		$Priv(coachEval) configure -text "Score: $Priv(retrySolved)/$total"
		$Priv(coachVerdict) configure -text $msg
	}
	return $grade
}


proc ::gamereview::RetryHint {} {
	variable Priv
	if {![retryActive?]} { return }
	set plyIdx [lindex $Priv(retryList) $Priv(retryPos)]
	set row [lindex $Priv(results) $plyIdx]
	set bestUci [dict get $row bestMove]
	if {[regexp -nocase {^([a-h][1-8])} $bestUci -> fromSq]} {
		ClearRetryHint
		if {[info exists ::application::board::board] && [llength [info commands ::board::diagram::hilite]]} {
			catch {
				set sqIdx [::board::diagram::square $fromSq]
				::board::diagram::hilite $::application::board::board $sqIdx suggested
				set Priv(retryHintSq) $sqIdx
				set Priv(retryHintTimer) [after 2500 [namespace code ClearRetryHint]]
			}
		}
		if {[DialogExists]} {
			$Priv(coachVerdict) configure -text "Hint: look for a move with the piece on [string toupper $fromSq]!"
		}
	}
}


proc ::gamereview::ClearRetryHint {} {
	variable Priv
	if {$Priv(retryHintTimer) ne ""} {
		catch { after cancel $Priv(retryHintTimer) }
		set Priv(retryHintTimer) {}
	}
	if {$Priv(retryHintSq) >= 0 && [info exists ::application::board::board]} {
		catch { ::board::diagram::hilite $::application::board::board $Priv(retryHintSq) off }
		set Priv(retryHintSq) -1
	}
}


proc ::gamereview::RetryShowBest {} {
	variable Priv
	if {![retryActive?]} { return }
	set plyIdx [lindex $Priv(retryList) $Priv(retryPos)]
	set row [lindex $Priv(results) $plyIdx]
	ShowBestArrow [dict get $row bestMove]
	if {[DialogExists]} {
		$Priv(coachVerdict) configure -text "Stockfish's best move was [dict get $row bestSan] (shown with green arrow). Click Next Mistake to continue."
	}
}


proc ::gamereview::RetryNext {} {
	variable Priv
	if {![retryActive?]} { return }
	LoadRetryItem [expr {$Priv(retryPos) + 1}]
}


proc ::gamereview::StopRetry {} {
	variable Priv
	ClearRetryHint
	if {!$Priv(retryActive)} { return }
	set Priv(retryActive) 0
	if {[DialogExists]} {
		pack forget $Priv(retryBar)
		pack $Priv(actsBar) -fill x
	}
}


# ----------------------------------------------------------------------
# Optional deeper actions: Write marks into PGN & Ask Assistant.
# ----------------------------------------------------------------------

proc ::gamereview::OnAnnotateGame {} {
	variable Priv
	if {![llength $Priv(results)] || ![CheckReviewGame]} { return }
	set savedKey ""
	catch { set savedKey [::scidb::game::position key] }
	array set nagCode {! {$1} ? {$2} !! {$3} ?? {$4} !? {$5} ?! {$6}}
	set written 0
	foreach row $Priv(results) {
		set cls [dict get $row classification]
		if {![isKeyMoment $cls]} { continue }
		set key [dict get $row key]
		if {[catch { ::scidb::game::go key $key }]} { continue }
		set nag [badgeSymbol $cls]
		set didWrite 0
		if {[info exists nagCode($nag)]} {
			if {![catch {
				set existing [join [::scidb::game::query annotation]]
				::scidb::game::update annotation $key [::ai::annotate::mergeNags $existing $nagCode($nag)]
			}]} {
				set didWrite 1
			}
		}
		if {![catch { ::scidb::game::update addcomment $key after [dict get $row verdict] }]} {
			set didWrite 1
		}
		if {$didWrite} { incr written }
	}
	if {$savedKey ne ""} {
		catch { ::scidb::game::go key $savedKey }
	}
	catch { ::application::pgn::refresh }
	SetUiStatus "Annotated $written key moment(s) directly in the game notation." 100
}


proc ::gamereview::OnShareCard {} {
	variable Priv
	if {[llength $Priv(results)] && ![CheckReviewGame]} { return }
	if {[llength [info commands ::share::exportCurrentGame]]} {
		set path [::share::exportCurrentGame $Priv(dialog) $Priv(results) $Priv(summary)]
		if {$path ne ""} {
			SetUiStatus "Exported interactive HTML Game Card to [file tail $path]." 100
		}
	}
}


proc ::gamereview::OnPublishCard {} {
	variable Priv
	if {[llength $Priv(results)] && ![CheckReviewGame]} { return }
	if {[llength [info commands ::share::publishCurrentGame]]} {
		SetUiStatus "Publishing shareable Game Card\u2026" 100
		::share::publishCurrentGame $Priv(dialog) $Priv(results) $Priv(summary) \
			-doneCmd [namespace code OnPublishCardDone]
	}
}


proc ::gamereview::OnPublishCardDone {reply} {
	if {[dict exists $reply ok] && [dict get $reply ok] && [dict exists $reply url]} {
		SetUiStatus "Published & copied link: [dict get $reply url]" 100
	} else {
		set err [expr {[dict exists $reply error] ? [dict get $reply error] : "cancelled"}]
		SetUiStatus "Publish skipped: $err" 100
	}
}


proc ::gamereview::OnAskAi {} {
	variable Priv
	if {$Priv(selected) < 0 || $Priv(selected) >= [llength $Priv(results)]} { return }
	if {![CheckReviewGame]} { return }
	set row [lindex $Priv(results) $Priv(selected)]
	set prompt "Explain why [dict get $row moveNum] [dict get $row san] was a [badgeLabel [dict get $row classification]] instead of [dict get $row bestSan]."
	if {[llength [info commands ::application::assistant::show]]} {
		catch { ::application::assistant::show }
	}
	if {[llength [info commands ::application::assistant::ask]]} {
		catch { ::application::assistant::ask $prompt }
	}
}


proc ::gamereview::OnCoachDrill {} {
	variable Priv
	if {[llength $Priv(results)] && ![CheckReviewGame]} { return }
	if {[llength [info commands ::application::assistant::coach::startFromReview]]} {
		::application::assistant::coach::startFromReview $Priv(side)
	}
}


proc ::gamereview::OnPublishCoachCard {} {
	variable Priv
	if {[llength $Priv(results)] && ![CheckReviewGame]} { return }
	if {[llength [info commands ::application::assistant::show]]} {
		catch { ::application::assistant::show }
	}
	set modelOk [expr {[llength [info commands ::application::assistant::ModelConfigured?]]
		&& [::application::assistant::ModelConfigured?]}]
	if {$modelOk && [llength [info commands ::application::assistant::ask]]} {
		::application::assistant::ask "Review this game like a sharp, friendly chess coach: write a headline, a brief Coach's Takeaway, add human notes on the 3-4 biggest turning points, and publish a Coach-Annotated Share Card link."
	} else {
		OnPublishCard
	}
}


# ----------------------------------------------------------------------
# Lifecycle & Persistence.
# ----------------------------------------------------------------------

proc ::gamereview::DialogExists {} {
	variable Priv
	return [expr {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)]}]
}


proc ::gamereview::close {} {
	variable Priv
	cancel
	StopRetry
	ClearBoardArrows
	if {[DialogExists]} {
		destroy $Priv(dialog)
	}
	set Priv(dialog) {}
}


proc ::gamereview::WriteOptions {chan} {
	::options::writeItem $chan [namespace current]::Options
}

if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::gamereview::WriteOptions
}

# vi:set ts=3 sw=3:
