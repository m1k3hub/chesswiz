# ======================================================================
# ::checkup -- "Weekly My-Chess Checkup" Closed-Loop Training Dashboard
# & Shareable Coach / Student HTML Report.
#
# Ties a player's own games directly into concrete training actions:
#   1. Optional 1-click Sync from Lichess / Chess.com (reuses onboarding).
#   2. Deterministic scorecard over the player's latest N games:
#      - Overall W / D / L, Score %, White vs Black split, recent form.
#      - Best & Leakiest Openings grouped by ECO & colour.
#      - Priority Losses ready for 1-click Visual Game Review + Retry.
#      - Concrete 3-point Weekly Study Plan.
#   3. 1-click standalone Coach / Student HTML Report export (inline CSS
#      + SVG bars, zero external dependencies).
#
# Public API:
#   ::checkup::open $parent ?-player NAME? ?-limit N?
#   ::checkup::close
#   ::checkup::analyzeGames $games $player
#   ::checkup::scanDatabase $base $player ?limit?
#   ::checkup::renderHtml $report
#   ::checkup::exportHtml $report $filepath
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-checkup
}

package require Tcl 8.5

namespace eval checkup {

namespace eval mc {
	set Title			"My Chess Checkup"
	set Subtitle		"Turn your recent games into a concrete weekly training plan."
	set PlayerLabel		"Player:"
	set GamesLabel		"Latest games:"
	set RefreshBtn		"Refresh"
	set SyncBtn			"Sync Online"
	set ExportBtn		"Export HTML Report\u2026"
	set ReviewLossBtn	"Visual Review Selected Game"
	set DrillRepBtn		"Drill Repertoire"
	set EndgameBtn		"Train Endgames"
	set CloseBtn		"Close"
	set NoGames			"No games found for this player/database yet. Connect Lichess/Chess.com or open a database first."
}

array set Options {
	limit 30
}

array set Priv {
	dialog		{}
	base		""
	player		""
	limit		30
	report		{}
}

} ;# namespace checkup


# ----------------------------------------------------------------------
# Pure, deterministic checkup analytics (UI-free, unit-tested).
# ----------------------------------------------------------------------

proc ::checkup::PlayerMatches {tagName userName} {
	set a [string tolower [string trim $tagName]]
	set b [string tolower [string trim $userName]]
	if {$b eq ""} { return 1 }
	if {$a eq ""} { return 0 }
	return [expr {$a eq $b || [string first $b $a] >= 0}]
}


proc ::checkup::DateKey {d} {
	if {[llength [info commands ::application::onboarding::parseDateKey]]} {
		return [::application::onboarding::parseDateKey $d]
	}
	if {[regexp {^(\d{4})\.(\d{1,2}|\?\?)\.(\d{1,2}|\?\?)} [string trim $d] -> y m day]} {
		set yi [scan $y %d]
		set mi [expr {$m eq "??" ? 0 : [scan $m %d]}]
		set di [expr {$day eq "??" ? 0 : [scan $day %d]}]
		return [expr {$yi * 10000 + $mi * 100 + $di}]
	}
	return 0
}


proc ::checkup::CompareNewest {a b} {
	set da [lindex $a 0]
	set db [lindex $b 0]
	if {$da != $db} { return [expr {$da > $db ? -1 : 1}] }
	set ia [lindex $a 1]
	set ib [lindex $b 1]
	if {$ia != $ib} { return [expr {$ia > $ib ? -1 : 1}] }
	return 0
}


proc ::checkup::ScorePct {w d l} {
	set tot [expr {$w + $d + $l}]
	if {$tot <= 0} { return 0.0 }
	return [expr {round(1000.0 * ($w + 0.5 * $d) / double($tot)) / 10.0}]
}


# Analyze a list of game dicts ({index white black result date eco event base})
# for $player (or White's perspective across all games when $player is "").
proc ::checkup::analyzeGames {games {player ""}} {
	set p [string trim $player]
	set keyed {}
	foreach g $games {
		set w [expr {[dict exists $g white] ? [dict get $g white] : ""}]
		set b [expr {[dict exists $g black] ? [dict get $g black] : ""}]
		if {$p ne "" && ![PlayerMatches $w $p] && ![PlayerMatches $b $p]} {
			continue
		}
		set idx [expr {[dict exists $g index] ? [dict get $g index] : 0}]
		set dk  [DateKey [expr {[dict exists $g date] ? [dict get $g date] : ""}]]
		lappend keyed [list $dk $idx $g]
	}
	set sorted [lsort -command [namespace current]::CompareNewest $keyed]

	set totW 0; set totD 0; set totL 0
	set wW 0; set wD 0; set wL 0
	set bW 0; set bD 0; set bL 0
	set form {}
	set losses {}
	array set opStats {}

	foreach item $sorted {
		set g [lindex $item 2]
		set white [expr {[dict exists $g white] ? [dict get $g white] : "?"}]
		set black [expr {[dict exists $g black] ? [dict get $g black] : "?"}]
		set res   [string trim [expr {[dict exists $g result] ? [dict get $g result] : "*"}]]
		set eco   [string trim [expr {[dict exists $g eco] ? [dict get $g eco] : ""}]]
		if {$eco eq ""} { set eco "—" }

		if {$p ne ""} {
			set side [expr {[PlayerMatches $white $p] ? "white" : "black"}]
		} else {
			set side "white"
		}

		set outcome ""
		switch -- $res {
			1-0     { set outcome [expr {$side eq "white" ? "W" : "L"}] }
			0-1     { set outcome [expr {$side eq "white" ? "L" : "W"}] }
			1/2-1/2 { set outcome "D" }
			default { continue }
		}

		if {$outcome eq "W"} { incr totW } elseif {$outcome eq "D"} { incr totD } else { incr totL }
		if {$side eq "white"} {
			if {$outcome eq "W"} { incr wW } elseif {$outcome eq "D"} { incr wD } else { incr wL }
		} else {
			if {$outcome eq "W"} { incr bW } elseif {$outcome eq "D"} { incr bD } else { incr bL }
		}

		if {[llength $form] < 10} { lappend form $outcome }

		if {$outcome eq "L" && [llength $losses] < 12} {
			set lg $g
			dict set lg userSide $side
			lappend losses $lg
		}

		set opKey "$eco|$side"
		if {![info exists opStats($opKey)]} {
			set opStats($opKey) [list 0 0 0]
		}
		lassign $opStats($opKey) ow od ol
		if {$outcome eq "W"} { incr ow } elseif {$outcome eq "D"} { incr od } else { incr ol }
		set opStats($opKey) [list $ow $od $ol]
	}

	set openings {}
	foreach opKey [array names opStats] {
		lassign [split $opKey |] eco side
		lassign $opStats($opKey) ow od ol
		set cnt [expr {$ow + $od + $ol}]
		lappend openings [dict create \
			eco    $eco \
			side   $side \
			games  $cnt \
			wins   $ow \
			draws  $od \
			losses $ol \
			score  [ScorePct $ow $od $ol]]
	}
	# Sort openings: lowest score first (most urgent to fix!), tie-break by most games
	set openings [lsort -command [namespace current]::CompareOpenings $openings]

	set total [expr {$totW + $totD + $totL}]
	set scorePct  [ScorePct $totW $totD $totL]
	set whitePct  [ScorePct $wW $wD $wL]
	set blackPct  [ScorePct $bW $bD $bL]

	# Build concrete 3-point weekly study plan from deterministic facts
	set plan {}
	set leakiest {}
	foreach op $openings {
		if {[dict get $op games] >= 2 && [dict get $op score] < 50.0} {
			set leakiest $op
			break
		}
	}
	if {![dict size $leakiest] && [llength $openings]} {
		set firstOp [lindex $openings 0]
		if {[dict get $firstOp score] < 50.0} { set leakiest $firstOp }
	}
	if {[dict size $leakiest]} {
		set lSide [string totitle [dict get $leakiest side]]
		lappend plan [format "Patch your leakiest opening: %s as %s (%.1f%% across %d game(s)) — drill your lines in Repertoire Trainer." \
			[dict get $leakiest eco] $lSide [dict get $leakiest score] [dict get $leakiest games]]
	} elseif {$total > 0} {
		lappend plan "Your opening scores are solid (>= 50%) — reinforce your sharpest lines in Repertoire Trainer."
	}

	if {[llength $losses]} {
		set topL [lindex $losses 0]
		lappend plan [format "Review & retry mistakes in your latest loss: %s vs %s (%s) using Visual Game Review." \
			[dict get $topL white] [dict get $topL black] [dict get $topL result]]
	} elseif {$total > 0} {
		lappend plan "Undefeated in this sample! Run Visual Game Review on your closest win to spot hidden inaccuracies."
	}

	if {$wW + $wD + $wL >= 2 && $bW + $bD + $bL >= 2} {
		if {$blackPct + 12.0 < $whitePct} {
			lappend plan [format "Focus on Black defence: Black score (%.1f%%) trails White (%.1f%%) by %.1f points." \
				$blackPct $whitePct [expr {$whitePct - $blackPct}]]
		} elseif {$whitePct + 12.0 < $blackPct} {
			lappend plan [format "Sharpen your White initiative: White score (%.1f%%) trails Black (%.1f%%)." \
				$whitePct $blackPct]
		} else {
			lappend plan "Spend 10 minutes in the Endgame Trainer (Lucena / Philidor / basic mates) to convert close games."
		}
	} else {
		lappend plan "Build endgame conversion habits with 3 positions in the tablebase-backed Endgame Trainer."
	}

	return [dict create \
		player        $p \
		generatedAt   [clock format [clock seconds] -format "%Y-%m-%d %H:%M"] \
		totalGames    $total \
		wins          $totW \
		draws         $totD \
		losses        $totL \
		scorePct      $scorePct \
		whiteGames    [expr {$wW + $wD + $wL}] \
		whiteScorePct $whitePct \
		blackGames    [expr {$bW + $bD + $bL}] \
		blackScorePct $blackPct \
		recentForm    $form \
		openings      $openings \
		priorityLosses $losses \
		studyPlan     $plan]
}


proc ::checkup::CompareOpenings {a b} {
	set sa [dict get $a score]
	set sb [dict get $b score]
	if {$sa != $sb} { return [expr {$sa < $sb ? -1 : 1}] }
	set ga [dict get $a games]
	set gb [dict get $b games]
	if {$ga != $gb} { return [expr {$ga > $gb ? -1 : 1}] }
	return 0
}


# Scan up to the latest $limit matching games in $base.
proc ::checkup::scanDatabase {base {player ""} {limit 30}} {
	if {$base eq "" || [llength [info commands ::scidb::db::count]] == 0} {
		return [analyzeGames {} $player]
	}
	if {[catch { ::scidb::db::count games $base Normal } count] || $count <= 0} {
		return [analyzeGames {} $player]
	}
	# Scan backward from end (up to 1500 games) so huge databases stay instant
	set maxScan [expr {min($count, 1500)}]
	set start [expr {$count - $maxScan}]
	set games {}
	for {set i [expr {$count - 1}]} {$i >= $start} {incr i -1} {
		if {[catch { ::scidb::db::get tags $i $base Normal } pairs]} { continue }
		set white ""; set black ""; set result "*"; set date ""; set eco ""; set event ""
		foreach pair $pairs {
			lassign $pair k v
			switch -- $k {
				White  { set white $v }
				Black  { set black $v }
				Result { set result $v }
				Date   { set date $v }
				ECO    { set eco $v }
				Event  { set event $v }
			}
		}
		if {$player ne "" && ![PlayerMatches $white $player] && ![PlayerMatches $black $player]} {
			continue
		}
		lappend games [dict create \
			index  $i \
			base   $base \
			white  $white \
			black  $black \
			result $result \
			date   $date \
			eco    $eco \
			event  $event]
		if {[llength $games] >= $limit} { break }
	}
	set rep [analyzeGames $games $player]
	dict set rep base $base
	return $rep
}


# ----------------------------------------------------------------------
# Standalone Coach / Student HTML Report generator.
# ----------------------------------------------------------------------

proc ::checkup::HtmlEscape {s} {
	return [string map {& &amp; < &lt; > &gt; \" &quot; ' &#39;} $s]
}


proc ::checkup::renderHtml {report} {
	set player [dict get $report player]
	set heading [expr {$player ne "" ? "Chess Checkup — [HtmlEscape $player]" : "Chess Checkup Report"}]
	set genAt  [HtmlEscape [dict get $report generatedAt]]
	set tot    [dict get $report totalGames]
	set w      [dict get $report wins]
	set d      [dict get $report draws]
	set l      [dict get $report losses]
	set sp     [format "%.1f%%" [dict get $report scorePct]]
	set wp     [format "%.1f%%" [dict get $report whiteScorePct]]
	set bp     [format "%.1f%%" [dict get $report blackScorePct]]
	set wg     [dict get $report whiteGames]
	set bg     [dict get $report blackGames]

	set barW 420.0
	set denom [expr {max(1.0, double($tot))}]
	set wPx [expr {$barW * $w / $denom}]
	set dPx [expr {$barW * $d / $denom}]
	set lX  [expr {$wPx + $dPx}]
	set lPx [expr {$barW - $wPx - $dPx}]

	set formHtml ""
	foreach f [dict get $report recentForm] {
		set cls [expr {$f eq "W" ? "pill-w" : ($f eq "D" ? "pill-d" : "pill-l")}]
		append formHtml "<span class=\"pill $cls\">$f</span>"
	}

	set planHtml ""
	foreach item [dict get $report studyPlan] {
		append planHtml "<li>[HtmlEscape $item]</li>\n"
	}

	set opRows ""
	foreach op [lrange [dict get $report openings] 0 11] {
		set sc [format "%.1f%%" [dict get $op score]]
		set scCls [expr {[dict get $op score] < 45.0 ? "bad" : ([dict get $op score] >= 55.0 ? "good" : "mid")}]
		append opRows "<tr><td><strong>[HtmlEscape [dict get $op eco]]</strong></td>"
		append opRows "<td>[string totitle [dict get $op side]]</td>"
		append opRows "<td>[dict get $op games]</td>"
		append opRows "<td>[dict get $op wins]-[dict get $op draws]-[dict get $op losses]</td>"
		append opRows "<td class=\"$scCls\"><strong>$sc</strong></td></tr>\n"
	}
	if {$opRows eq ""} {
		set opRows "<tr><td colspan=\"5\">No opening data in this sample.</td></tr>"
	}

	set lossRows ""
	foreach g [lrange [dict get $report priorityLosses] 0 9] {
		append lossRows "<tr><td>[HtmlEscape [dict get $g date]]</td>"
		append lossRows "<td>[HtmlEscape [dict get $g white]]</td>"
		append lossRows "<td>[HtmlEscape [dict get $g black]]</td>"
		append lossRows "<td>[HtmlEscape [dict get $g eco]]</td>"
		append lossRows "<td><strong>[HtmlEscape [dict get $g result]]</strong></td></tr>\n"
	}
	if {$lossRows eq ""} {
		set lossRows "<tr><td colspan=\"5\">No losses recorded in this sample.</td></tr>"
	}

	return [subst -nocommands {<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$heading</title>
<style>
  body { font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; background: #f6f8fa; color: #1f2328; margin: 0; padding: 28px 16px; }
  .wrap { max-width: 820px; margin: 0 auto; background: #fff; border: 1px solid #d0d7de; border-radius: 12px; padding: 28px 32px; box-shadow: 0 2px 10px rgba(0,0,0,.04); }
  h1 { margin: 0 0 4px; font-size: 24px; }
  .meta { color: #57606a; font-size: 13px; margin-bottom: 20px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; margin-bottom: 20px; }
  .card { background: #f6f8fa; border: 1px solid #d0d7de; border-radius: 8px; padding: 14px; }
  .card .lbl { font-size: 12px; color: #57606a; text-transform: uppercase; letter-spacing: .04em; }
  .card .val { font-size: 26px; font-weight: 700; margin-top: 4px; }
  .card .sub { font-size: 12px; color: #57606a; margin-top: 2px; }
  h2 { font-size: 16px; margin: 22px 0 10px; border-bottom: 1px solid #eaeef2; padding-bottom: 6px; }
  .pill { display: inline-block; width: 24px; height: 24px; line-height: 24px; text-align: center; border-radius: 5px; font-weight: 700; font-size: 12px; margin-right: 4px; color: #fff; }
  .pill-w { background: #16a34a; } .pill-d { background: #64748b; } .pill-l { background: #dc2626; }
  ol.plan { padding-left: 20px; line-height: 1.6; }
  table { width: 100%; border-collapse: collapse; font-size: 14px; }
  th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #eaeef2; }
  th { background: #f6f8fa; font-weight: 600; color: #57606a; }
  .good { color: #16a34a; } .mid { color: #d97706; } .bad { color: #dc2626; }
  .foot { margin-top: 26px; padding-top: 12px; border-top: 1px solid #eaeef2; font-size: 12px; color: #57606a; display: flex; justify-content: space-between; }
  .foot a { color: #2563eb; text-decoration: none; }
</style>
</head>
<body>
<div class="wrap">
  <h1>$heading</h1>
  <div class="meta">Generated $genAt &middot; Sample: $tot finished game(s)</div>
  <div class="grid">
    <div class="card"><div class="lbl">Overall Score</div><div class="val">$sp</div><div class="sub">$w W &middot; $d D &middot; $l L</div></div>
    <div class="card"><div class="lbl">As White</div><div class="val">$wp</div><div class="sub">$wg game(s)</div></div>
    <div class="card"><div class="lbl">As Black</div><div class="val">$bp</div><div class="sub">$bg game(s)</div></div>
  </div>
  <svg width="100%" height="18" viewBox="0 0 420 18" preserveAspectRatio="none" role="img" aria-label="Win Draw Loss Bar">
    <rect x="0" y="0" width="$wPx" height="18" fill="#16a34a" rx="3"/>
    <rect x="$wPx" y="0" width="$dPx" height="18" fill="#94a3b8"/>
    <rect x="$lX" y="0" width="$lPx" height="18" fill="#dc2626" rx="3"/>
  </svg>
  <div style="margin-top:10px"><strong>Recent Form (newest first):</strong> $formHtml</div>
  <h2>Weekly Study Plan</h2>
  <ol class="plan">$planHtml</ol>
  <h2>Opening Scorecard (Lowest Score First)</h2>
  <table><thead><tr><th>ECO</th><th>Side</th><th>Games</th><th>W-D-L</th><th>Score</th></tr></thead><tbody>$opRows</tbody></table>
  <h2>Priority Losses to Review</h2>
  <table><thead><tr><th>Date</th><th>White</th><th>Black</th><th>ECO</th><th>Result</th></tr></thead><tbody>$lossRows</tbody></table>
  <div class="foot"><span>Analyzed locally with <strong>Chesswiz</strong></span><a href="https://chesswizapp.com">chesswizapp.com</a></div>
</div>
</body>
</html>}]
}


proc ::checkup::exportHtml {report filepath} {
	set html [renderHtml $report]
	file mkdir [file dirname [file normalize $filepath]]
	set fh [::open $filepath w]
	fconfigure $fh -encoding utf-8
	puts $fh $html
	::close $fh
	return $filepath
}


# ----------------------------------------------------------------------
# Checkup Dashboard UI.
# ----------------------------------------------------------------------

proc ::checkup::DefaultBase {} {
	if {[llength [info commands ::application::onboarding::defaultMyGamesPath]]} {
		set myP [::application::onboarding::defaultMyGamesPath]
		if {[llength [info commands ::scidb::db::get]]
		 && ![catch { ::scidb::db::get open? $myP } isOpen] && $isOpen} {
			return $myP
		}
	}
	if {[llength [info commands ::scidb::db::get]]} {
		if {![catch { ::scidb::db::get name } cur] && $cur ne ""} { return $cur }
	}
	return ""
}


proc ::checkup::DefaultPlayer {} {
	if {[info exists ::application::onboarding::Options(username)]
	 && [string trim $::application::onboarding::Options(username)] ne ""} {
		return [string trim $::application::onboarding::Options(username)]
	}
	if {[info exists ::application::ai::Settings(me)]
	 && [string trim $::application::ai::Settings(me)] ne ""} {
		return [string trim $::application::ai::Settings(me)]
	}
	return ""
}


proc ::checkup::open {parent args} {
	variable Options
	variable Priv
	variable mc

	package require Tk 8.5

	array set opts [list -player [DefaultPlayer] -limit $Options(limit) -base [DefaultBase]]
	array set opts $args

	set dlg [winfo toplevel $parent].__checkup__
	if {[winfo exists $dlg]} {
		wm deiconify $dlg
		raise $dlg
		Refresh
		return $dlg
	}

	set Priv(dialog) $dlg
	set Priv(player) $opts(-player)
	set Priv(limit)  $opts(-limit)
	set Priv(base)   $opts(-base)

	toplevel $dlg -class Scidb
	wm title $dlg $mc::Title
	wm transient $dlg [winfo toplevel $parent]
	wm withdraw $dlg
	wm protocol $dlg WM_DELETE_WINDOW [namespace code close]
	bind $dlg <Escape> [namespace code close]

	set root [ttk::frame $dlg.root -padding {14 12}]
	pack $root -fill both -expand yes

	# Header
	ttk::label $root.title -text $mc::Title -font {TkDefaultFont 13 bold}
	ttk::label $root.sub -text $mc::Subtitle
	pack $root.title -anchor w
	pack $root.sub -anchor w -pady {2 8}

	# Filter bar
	set bar [ttk::frame $root.bar]
	ttk::label $bar.lp -text $mc::PlayerLabel
	ttk::entry $bar.pe -width 18 -textvariable [namespace current]::Priv(player)
	ttk::label $bar.ln -text $mc::GamesLabel
	ttk::combobox $bar.ne -state readonly -width 5 -values {10 25 30 50 100} \
		-textvariable [namespace current]::Priv(limit)
	ttk::button $bar.ref -text $mc::RefreshBtn -command [namespace code Refresh]
	ttk::button $bar.sync -text $mc::SyncBtn -command [namespace code OnSyncOnline]
	pack $bar.lp $bar.pe -side left -padx {0 6}
	pack $bar.ln $bar.ne -side left -padx {4 6}
	pack $bar.ref $bar.sync -side left -padx {4 0}
	pack $bar -fill x -pady {0 8}
	bind $bar.pe <Return> [namespace code Refresh]

	# KPI Scoreboard
	set kpi [ttk::frame $root.kpi]
	foreach key {overall white black} title {{Overall Score} {As White} {As Black}} {
		set c [ttk::labelframe $kpi.$key -text " $title " -padding {10 6}]
		ttk::label $c.val -text "--.-%" -font {TkDefaultFont 15 bold}
		ttk::label $c.sub -text "0 games"
		pack $c.val -anchor w
		pack $c.sub -anchor w
		pack $c -side left -fill x -expand yes -padx 3
		set Priv(kpiVal:$key) $c.val
		set Priv(kpiSub:$key) $c.sub
	}
	pack $kpi -fill x -pady {0 8}

	# Weekly Study Plan card
	set pf [ttk::labelframe $root.plan -text " Weekly Study Plan " -padding {10 6}]
	ttk::label $pf.txt -text "" -wraplength 580 -justify left
	pack $pf.txt -anchor w -fill x
	pack $pf -fill x -pady {0 8}
	set Priv(planLbl) $pf.txt

	# Notebook: Openings | Priority Losses
	set nb [ttk::notebook $root.nb]
	set opF [ttk::frame $nb.op -padding 6]
	set opTv [ttk::treeview $opF.tv -columns {eco side games wdl score} -show headings -height 7]
	$opTv heading eco   -text "ECO"
	$opTv heading side  -text "Side"
	$opTv heading games -text "Games"
	$opTv heading wdl   -text "W-D-L"
	$opTv heading score -text "Score"
	$opTv column eco   -width 70  -anchor w -stretch 0
	$opTv column side  -width 75  -anchor w -stretch 0
	$opTv column games -width 65  -anchor e -stretch 0
	$opTv column wdl   -width 95  -anchor center -stretch 0
	$opTv column score -width 85  -anchor e -stretch 1
	ttk::scrollbar $opF.sb -orient vertical -command [list $opTv yview]
	$opTv configure -yscrollcommand [list $opF.sb set]
	pack $opTv -side left -fill both -expand yes
	pack $opF.sb -side right -fill y
	$nb add $opF -text "Opening Scorecard"
	set Priv(opTree) $opTv

	set loF [ttk::frame $nb.lo -padding 6]
	set loTv [ttk::treeview $loF.tv -columns {date white black eco res} -show headings -height 7]
	$loTv heading date  -text "Date"
	$loTv heading white -text "White"
	$loTv heading black -text "Black"
	$loTv heading eco   -text "ECO"
	$loTv heading res   -text "Result"
	$loTv column date  -width 90  -anchor w -stretch 0
	$loTv column white -width 150 -anchor w -stretch 1
	$loTv column black -width 150 -anchor w -stretch 1
	$loTv column eco   -width 60  -anchor w -stretch 0
	$loTv column res   -width 65  -anchor center -stretch 0
	ttk::scrollbar $loF.sb -orient vertical -command [list $loTv yview]
	$loTv configure -yscrollcommand [list $loF.sb set]
	pack $loTv -side left -fill both -expand yes
	pack $loF.sb -side right -fill y
	$nb add $loF -text "Priority Losses"
	set Priv(lossTree) $loTv

	pack $nb -fill both -expand yes -pady {0 8}

	# Action bar
	set act [ttk::frame $root.act]
	ttk::button $act.rev -text $mc::ReviewLossBtn -command [namespace code OnReviewSelectedLoss]
	ttk::button $act.rep -text $mc::DrillRepBtn -command [namespace code OnDrillRepertoire]
	ttk::button $act.end -text $mc::EndgameBtn -command [namespace code OnTrainEndgames]
	ttk::button $act.svg -text "Share Card (SVG)\u2026" -command [namespace code OnExportSvg]
	ttk::button $act.exp -text $mc::ExportBtn -command [namespace code OnExportHtml]
	ttk::button $act.cls -text $mc::CloseBtn -command [namespace code close]
	pack $act.rev $act.rep $act.end -side left -padx {0 6}
	pack $act.cls -side right
	pack $act.exp $act.svg -side right -padx {0 6}
	pack $act -fill x

	ttk::label $root.status -text "" -anchor w
	pack $root.status -fill x -pady {6 0}
	set Priv(statusLbl) $root.status

	Refresh
	update idletasks
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
	wm deiconify $dlg
	return $dlg
}


proc ::checkup::Refresh {} {
	variable Options
	variable Priv
	variable mc

	set Options(limit) $Priv(limit)
	set base $Priv(base)
	if {$base eq ""} { set base [DefaultBase]; set Priv(base) $base }
	set rep [scanDatabase $base $Priv(player) $Priv(limit)]
	set Priv(report) $rep

	if {$Priv(dialog) eq "" || ![winfo exists $Priv(dialog)]} { return $rep }

	set tot [dict get $rep totalGames]
	$Priv(kpiVal:overall) configure -text [format "%.1f%%" [dict get $rep scorePct]]
	$Priv(kpiSub:overall) configure -text "[dict get $rep wins]W · [dict get $rep draws]D · [dict get $rep losses]L ($tot games)"
	$Priv(kpiVal:white) configure -text [format "%.1f%%" [dict get $rep whiteScorePct]]
	$Priv(kpiSub:white) configure -text "[dict get $rep whiteGames] game(s)"
	$Priv(kpiVal:black) configure -text [format "%.1f%%" [dict get $rep blackScorePct]]
	$Priv(kpiSub:black) configure -text "[dict get $rep blackGames] game(s)"

	set planLines {}
	set idx 0
	foreach p [dict get $rep studyPlan] {
		incr idx
		lappend planLines "$idx. $p"
	}
	$Priv(planLbl) configure -text [expr {[llength $planLines] ? [join $planLines "\n"] : $mc::NoGames}]

	$Priv(opTree) delete [$Priv(opTree) children {}]
	foreach op [dict get $rep openings] {
		$Priv(opTree) insert {} end -values [list \
			[dict get $op eco] \
			[string totitle [dict get $op side]] \
			[dict get $op games] \
			"[dict get $op wins]-[dict get $op draws]-[dict get $op losses]" \
			[format "%.1f%%" [dict get $op score]]]
	}

	$Priv(lossTree) delete [$Priv(lossTree) children {}]
	set i 0
	foreach g [dict get $rep priorityLosses] {
		$Priv(lossTree) insert {} end -id "L$i" -values [list \
			[dict get $g date] \
			[dict get $g white] \
			[dict get $g black] \
			[dict get $g eco] \
			[dict get $g result]]
		incr i
	}
	if {$i > 0} { $Priv(lossTree) selection set L0 }

	set baseLbl [expr {$base ne "" ? [file tail $base] : "(none)"}]
	$Priv(statusLbl) configure -text "Source: $baseLbl · Recent form: [join [dict get $rep recentForm] { }]"
	return $rep
}


proc ::checkup::OnSyncOnline {} {
	variable Priv
	if {[llength [info commands ::application::onboarding::syncMyGames]]} {
		$Priv(statusLbl) configure -text "Syncing online games\u2026"
		set ok [::application::onboarding::syncMyGames $Priv(dialog) [namespace code OnSyncDone]]
		if {!$ok} {
			::application::onboarding::open $Priv(dialog)
		}
	}
}


proc ::checkup::OnSyncDone {summary} {
	variable Priv
	if {[dict exists $summary myGamesBase] && [dict get $summary myGamesBase] ne ""} {
		set Priv(base) [dict get $summary myGamesBase]
	}
	Refresh
}


proc ::checkup::OnReviewSelectedLoss {} {
	variable Priv
	set losses [expr {[dict exists $Priv(report) priorityLosses] ? [dict get $Priv(report) priorityLosses] : {}}]
	if {![llength $losses]} { return }
	set idx 0
	set sel [$Priv(lossTree) selection]
	if {[llength $sel] && [regexp {^L(\d+)$} [lindex $sel 0] -> n]} { set idx $n }
	set g [lindex $losses $idx]
	set base [dict get $g base]
	set oneBased [expr {[dict get $g index] + 1}]
	set side [expr {[dict exists $g userSide] ? [dict get $g userSide] : "both"}]
	close
	catch { ::application::database::switchToBase $base }
	catch { ::application::assistant::DoOpenGame $oneBased "" "" }
	catch { ::application::switchTab board }
	if {[llength [info commands ::gamereview::run]]} {
		after idle [list ::gamereview::run .application -side $side]
	}
}


proc ::checkup::OnDrillRepertoire {} {
	close
	if {[llength [info commands ::reptrainer::open]]} {
		::reptrainer::open .application
	}
}


proc ::checkup::OnTrainEndgames {} {
	close
	if {[llength [info commands ::endtrainer::open]]} {
		::endtrainer::open .application
	}
}


proc ::checkup::renderShareCardSvg {report} {
	set player [expr {[dict exists $report player] && [dict get $report player] ne "" ? [dict get $report player] : "My Chess Checkup"}]
	set total  [expr {[dict exists $report totalGames] ? [dict get $report totalGames] : 0}]
	set wins   [expr {[dict exists $report wins] ? [dict get $report wins] : 0}]
	set draws  [expr {[dict exists $report draws] ? [dict get $report draws] : 0}]
	set losses [expr {[dict exists $report losses] ? [dict get $report losses] : 0}]
	set score  [format "%.1f%%" [expr {[dict exists $report scorePct] ? [dict get $report scorePct] : 0.0}]]
	set wPct   [format "%.1f%%" [expr {[dict exists $report whiteScorePct] ? [dict get $report whiteScorePct] : 0.0}]]
	set bPct   [format "%.1f%%" [expr {[dict exists $report blackScorePct] ? [dict get $report blackScorePct] : 0.0}]]
	set wCnt   [expr {[dict exists $report whiteGames] ? [dict get $report whiteGames] : 0}]
	set bCnt   [expr {[dict exists $report blackGames] ? [dict get $report blackGames] : 0}]
	set form   [expr {[dict exists $report recentForm] ? [dict get $report recentForm] : {}}]
	set ops    [expr {[dict exists $report openings] ? [dict get $report openings] : {}}]
	set plan   [expr {[dict exists $report studyPlan] ? [dict get $report studyPlan] : {}}]
	set focus  [expr {[llength $plan] ? [lindex $plan 0] : "Keep playing and reviewing your games in Chesswiz."}]
	# Word-wrap focus cleanly across 2 lines (max ~54 chars/line) so it never clips
	set focusLine1 ""
	set focusLine2 ""
	foreach word [split $focus " "] {
		if {$focusLine2 eq "" && [string length "$focusLine1 $word"] <= 54} {
			set focusLine1 [expr {$focusLine1 eq "" ? $word : "$focusLine1 $word"}]
		} elseif {[string length "$focusLine2 $word"] <= 52} {
			set focusLine2 [expr {$focusLine2 eq "" ? $word : "$focusLine2 $word"}]
		} else {
			if {![string match "*..." $focusLine2]} { append focusLine2 "..." }
			break
		}
	}

	# Recent form pills (last 10)
	set formSvg ""
	set fx 72
	foreach r [lrange $form 0 9] {
		set fill "#64748b"
		if {$r eq "W"} { set fill "#22c55e" } elseif {$r eq "L"} { set fill "#ef4444" }
		append formSvg [format {<rect x="%d" y="346" width="32" height="28" rx="7" fill="%s"/><text x="%d" y="365" text-anchor="middle" font-size="14" font-weight="700" fill="#0f172a">%s</text>} \
			$fx $fill [expr {$fx + 16}] [HtmlEscape $r]]
		incr fx 40
	}

	# Top 3 openings scorecard
	set opSvg ""
	set oy 424
	set shown 0
	foreach o [lrange $ops 0 2] {
		set eco   [HtmlEscape [dict get $o eco]]
		set side  [HtmlEscape [string totitle [dict get $o side]]]
		set opPct [dict get $o score]
		set barW  [expr {int(round($opPct * 2.2))}]
		append opSvg [format {<text x="72" y="%d" font-size="16" font-weight="700" fill="#f8fafc">%s (%s)</text><rect x="240" y="%d" width="220" height="14" rx="7" fill="#1e293b"/><rect x="240" y="%d" width="%d" height="14" rx="7" fill="#38bdf8"/><text x="476" y="%d" font-size="15" font-weight="700" fill="#cbd5e1">%.1f%%</text>} \
			$oy $eco $side [expr {$oy - 12}] [expr {$oy - 12}] $barW $oy $opPct]
		incr oy 34
		incr shown
	}
	if {$shown == 0} {
		set opSvg {<text x="72" y="424" font-size="16" fill="#94a3b8">Sync your Chess.com or Lichess games to unlock opening insights.</text>}
	}

	set today [clock format [clock seconds] -format "%Y-%m-%d"]
	return [format {<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" viewBox="0 0 1200 630">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%%" stop-color="#0b1512"/>
      <stop offset="55%%" stop-color="#11261f"/>
      <stop offset="100%%" stop-color="#0f172a"/>
    </linearGradient>
    <linearGradient id="accent" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%%" stop-color="#2f7d5c"/>
      <stop offset="100%%" stop-color="#e0b765"/>
    </linearGradient>
  </defs>
  <rect width="1200" height="630" rx="24" fill="url(#bg)"/>
  <rect x="24" y="24" width="1152" height="582" rx="18" fill="none" stroke="#284237" stroke-width="2"/>
  <rect x="72" y="64" width="212" height="30" rx="15" fill="#1f5b43"/>
  <text x="178" y="84" text-anchor="middle" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="13" font-weight="700" letter-spacing="1.2" fill="#e6f5ee">MY CHESS CHECKUP</text>
  <text x="1128" y="84" text-anchor="end" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#94a3b8">%s</text>
  <text x="72" y="144" font-family="Georgia,serif" font-size="40" font-weight="700" fill="#f8fafc">%s</text>
  <rect x="72" y="160" width="160" height="4" rx="2" fill="url(#accent)"/>

  <rect x="72" y="188" width="320" height="122" rx="14" fill="#13221d" stroke="#284237"/>
  <text x="96" y="220" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#94a3b8">OVERALL SCORE</text>
  <text x="96" y="268" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="44" font-weight="800" fill="#7cc4a1">%s</text>
  <text x="96" y="294" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#cbd5e1">%dW · %dD · %dL (%d games)</text>

  <rect x="416" y="188" width="220" height="122" rx="14" fill="#13221d" stroke="#284237"/>
  <text x="440" y="220" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#94a3b8">AS WHITE</text>
  <text x="440" y="268" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="40" font-weight="800" fill="#f8fafc">%s</text>
  <text x="440" y="294" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#cbd5e1">%d game(s)</text>

  <rect x="660" y="188" width="220" height="122" rx="14" fill="#13221d" stroke="#284237"/>
  <text x="684" y="220" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#94a3b8">AS BLACK</text>
  <text x="684" y="268" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="40" font-weight="800" fill="#e0b765">%s</text>
  <text x="684" y="294" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#cbd5e1">%d game(s)</text>

  <rect x="904" y="188" width="224" height="122" rx="14" fill="#13221d" stroke="#284237"/>
  <text x="928" y="220" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="15" fill="#94a3b8">ENGINE</text>
  <text x="928" y="262" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="24" font-weight="800" fill="#38bdf8">Stockfish</text>
  <text x="928" y="290" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="14" fill="#cbd5e1">100%% Local &amp; Free</text>

  <text x="72" y="336" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="14" font-weight="700" letter-spacing="0.8" fill="#94a3b8">RECENT FORM</text>
  %s

  <text x="72" y="400" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="14" font-weight="700" letter-spacing="0.8" fill="#94a3b8">OPENING SCORECARD</text>
  %s

  <rect x="572" y="384" width="556" height="124" rx="14" fill="#13221d" stroke="#284237"/>
  <text x="596" y="416" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="14" font-weight="700" letter-spacing="0.8" fill="#e0b765">NEXT STUDY FOCUS</text>
  <text x="596" y="450" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="16" fill="#f8fafc">%s</text>
  <text x="596" y="478" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="16" fill="#cbd5e1">%s</text>

  <line x1="72" y1="538" x2="1128" y2="538" stroke="#284237"/>
  <text x="72" y="574" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="17" font-weight="700" fill="#7cc4a1">Chesswiz</text>
  <text x="164" y="574" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="16" fill="#94a3b8">Free offline Game Review, ChessBase .cbh reader &amp; weekly checkups</text>
  <text x="1128" y="574" text-anchor="end" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="17" font-weight="700" fill="#38bdf8">chesswizapp.com</text>
</svg>} \
		[HtmlEscape $today] [HtmlEscape $player] \
		$score $wins $draws $losses $total \
		$wPct $wCnt $bPct $bCnt \
		$formSvg $opSvg [HtmlEscape $focusLine1] [HtmlEscape $focusLine2]]
}


proc ::checkup::exportShareCard {report filepath} {
	set svg [renderShareCardSvg $report]
	file mkdir [file dirname [file normalize $filepath]]
	set fh [::open $filepath w]
	fconfigure $fh -encoding utf-8
	puts $fh $svg
	::close $fh
	return $filepath
}


proc ::checkup::OnExportSvg {} {
	variable Priv
	set defName "chesswiz-checkup-card.svg"
	set path [tk_getSaveFile -parent $Priv(dialog) -title "Save Shareable Checkup Card (SVG)" \
		-initialfile $defName -defaultextension .svg \
		-filetypes {{{SVG Image} {.svg}} {{All Files} {*}}}]
	if {$path eq ""} { return }
	if {[catch { exportShareCard $Priv(report) $path } err]} {
		catch { ::dialog::error -parent $Priv(dialog) -message $err }
		return
	}
	$Priv(statusLbl) configure -text "Saved shareable summary card to [file tail $path]"
}


proc ::checkup::OnExportHtml {} {
	variable Priv
	set defName "chesswiz-checkup.html"
	set path [tk_getSaveFile -parent $Priv(dialog) -title "Export Checkup Report (HTML)" \
		-initialfile $defName -defaultextension .html \
		-filetypes {{{HTML Reports} {.html .htm}} {{All Files} {*}}}]
	if {$path eq ""} { return }
	if {[catch { exportHtml $Priv(report) $path } err]} {
		catch { ::dialog::error -parent $Priv(dialog) -message $err }
		return
	}
	$Priv(statusLbl) configure -text "Saved HTML report to [file tail $path]"
}


proc ::checkup::close {} {
	variable Priv
	if {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)]} {
		destroy $Priv(dialog)
	}
	set Priv(dialog) {}
}


proc ::checkup::WriteOptions {chan} {
	::options::writeItem $chan [namespace current]::Options
}

if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::checkup::WriteOptions
}

# vi:set ts=3 sw=3:
