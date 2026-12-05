# ======================================================================
# Scidb App Test — Full-Power Assistant Coach Features:
#   1. "What-If" Board Sandbox (what_if + refutation PV + board variation)
#   2. Socratic Blunder Drill (coach_drill + onBoardMove hook + hints/reveal)
#   3. One-Prompt Coach-Annotated Share Card (publish_coach_card + v2 payload & HTML)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

# Helper: load a short game with a clear blunder
proc ::_coachLoadSampleGame {} {
	::application::assistant::DoNewGame
	foreach san {e4 e5 Nf3 Nc6 Bc4 Nf6 Ng5 d5 exd5 Na5} {
		::scidb::game::move $san
		::scidb::game::go 1
	}
	::scidb::game::go start
}

# Deterministic stub Stockfish evaluator for unit tests (zero engine wait, zero network)
proc ::_coachStubEval {fen depth multipv} {
	# Initial position before 1.e4 or after specific positions
	if {[string match "*5.d5*" $fen] || [string match "*r1bqkb1r/ppp2ppp/2n2n2/3pp1N1/*" $fen]} {
		return [dict create cpl 120 bestMove e4d5 gapCp 180 \
			multipv [list [dict create kind cp value 120 pv {e4d5 f6d5}]]]
	}
	# Position after 1.e4 e5 2.Nf3 Nc6 3.Bc4 Nf6 (before 4.Ng5)
	if {[string match "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w*" $fen]} {
		return [dict create cpl 40 bestMove d2d3 gapCp 60 \
			multipv [list [dict create kind cp value 40 pv {d2d3 f8c5 e1g1}] \
			              [dict create kind cp value 15 pv {f3g5 d7d5 e4d5}]]]
	}
	# Position after White tests 4.Bxf7+ (sacrifice) — Black replies Kxf7 and is clearly better!
	if {[string match "r1bqkb1r/pppp1Bpp/2n2n2/4p3/4P3/5N2/PPPP1PPP/RNBQK2R b*" $fen]} {
		return [dict create cpl 340 bestMove e8f7 gapCp 280 \
			multipv [list [dict create kind cp value 340 pv {e8f7 b1c3 d7d6}]]]
	}
	# Default neutral eval
	return [dict create cpl 25 bestMove e2e4 gapCp 20 \
		multipv [list [dict create kind cp value 25 pv {e2e4 e7e5}]]]
}

# ----------------------------------------------------------------------
# 1. Registry & Schema checks
# ----------------------------------------------------------------------

tcltest::test coach-tools-registered {what_if, coach_drill, and publish_coach_card are registered in ::action::Registry} -body {
	list \
		[dict exists $::action::Registry what_if] \
		[dict exists $::action::Registry coach_drill] \
		[dict exists $::action::Registry publish_coach_card] \
		[dict get [::action::get publish_coach_card] confirm]
} -result {1 1 1 1}


# ----------------------------------------------------------------------
# 2. What-If Board Sandbox
# ----------------------------------------------------------------------

tcltest::test coach-what-if-refutation-and-variation {what_if evaluates hypothetical move, returns refutation PV, and inserts variation on board} -setup {
	set savedEval $::application::assistant::coach::Priv(evalCmd)
	set ::application::assistant::coach::Priv(evalCmd) ::_coachStubEval
	::application::assistant::undo::clear
	::_coachLoadSampleGame
	# Step to position after 3...Nf6 (ply 6)
	::scidb::game::go 6
} -body {
	set reply [::application::assistant::runTool what_if [dict create moves "Bxf7+" depth 12]]
	set hasCls   [expr {[string match "*Blunder*" $reply] || [string match "*Mistake*" $reply]}]
	set hasRef   [string match "*Kxf7*" $reply]
	set hasBest  [string match "*d3*" $reply]

	# Click the "Play refutation on board" chip helper
	set chipRes [::application::assistant::coach::ClickWhatIfChip refutation]
	set addedOk [string match "*Bxf7*Kxf7*" $chipRes]
	set canUndo [::application::assistant::undo::canUndo]

	# Illegal move returns clean error
	set badRes  [::application::assistant::runTool what_if [dict create moves "Qxh8" depth 12]]
	set badErr  [string match "error:*illegal*" $badRes]

	list $hasCls $hasRef $hasBest $addedOk $canUndo $badErr
} -cleanup {
	set ::application::assistant::coach::Priv(evalCmd) $savedEval
} -result {1 1 1 1 1 1}


# ----------------------------------------------------------------------
# 3. Socratic Blunder Drill + Live Board Hook
# ----------------------------------------------------------------------

tcltest::test coach-socratic-drill-lifecycle {coach_drill starts from review, intercepts board moves, hints without spoiling, reveals, and advances} -setup {
	set savedEval $::application::assistant::coach::Priv(evalCmd)
	set ::application::assistant::coach::Priv(evalCmd) ::_coachStubEval
	::_coachLoadSampleGame
	set plies [::scidb::game::query mainline]

	# Seed cached ::gamereview::Priv(results) matching this exact game with 1 clear blunder on ply 6 (4.Ng5 -> best 4.d3)
	set fakeResults {}
	set idx 0
	set prevKey ""
	foreach p $plies {
		lassign $p key san fenBefore
		set side [expr {$idx % 2 == 0 ? "white" : "black"}]
		set mnum [::gamereview::formatMoveNum $idx]
		lassign [::gamereview::sanFactsInFen $san $fenBefore] uci _
		set cls "Best"; set bestMove $uci; set bestSan $san; set wpLoss 0.0; set cpBefore 30; set cpAfter 30
		if {$idx == 6} {
			set cls "Blunder"
			set bestMove "d2d3"
			set bestSan  "d3"
			set wpLoss   26.0
			set cpBefore 40
			set cpAfter  -240
		}
		lappend fakeResults [dict create \
			ply $idx key $key prevKey $prevKey san $san uci $uci side $side moveNum $mnum \
			fenBefore $fenBefore classification $cls bestMove $bestMove bestSan $bestSan \
			bestPv [list $bestMove] wpLoss $wpLoss cpBeforeMover $cpBefore whiteCpAfter $cpAfter \
			evalBeforeStr "+0.4" evalAfterStr "-2.4" verdict "Blunder"]
		set prevKey $key
		incr idx
	}
	set ::gamereview::Priv(results) $fakeResults
	set ::gamereview::Priv(summary) [dict create whiteAccuracy 82.5 blackAccuracy 91.0]
} -body {
	set startReply [::application::assistant::runTool coach_drill [dict create action start side white]]
	set active1    [::application::assistant::coach::drillActive?]
	set hasSecret  [string match "*SECRET COACH DATA*d3*" $startReply]
	set hasInstruct [string match "*DO NOT REVEAL*" $startReply]

	# Socratic hint names piece & square (D2) without revealing destination d3
	set hintReply [::application::assistant::runTool coach_drill [dict create action hint]]
	set hintOk    [expr {[string match "*pawn*D2*" $hintReply] && [string match "*WITHOUT naming*" $hintReply]}]

	# Wrong move via board hook (playing the original blunder Ng5) does NOT pass
	set wrongGrade [::application::assistant::coach::onBoardMove "Ng5"]
	set wrongFail  [expr {[dict get $wrongGrade ok] == 1 && [dict get $wrongGrade passed] == 0}]

	# Correct move via board hook (playing d3) passes and increments solved count!
	set rightGrade [::application::assistant::coach::onBoardMove "d3"]
	set rightPass  [expr {[dict get $rightGrade ok] == 1 && [dict get $rightGrade passed] == 1 && [dict get $rightGrade solved] == 1}]

	# Reveal + next completes drill cleanly
	set revReply [::application::assistant::runTool coach_drill [dict create action reveal]]
	set revOk    [string match "*Revealed best move*d3*" $revReply]
	set endReply [::application::assistant::runTool coach_drill [dict create action next]]
	set endOk    [expr {[string match "*Drill complete*1/1*" $endReply] && ![::application::assistant::coach::drillActive?]}]

	list $active1 $hasSecret $hasInstruct $hintOk $wrongFail $rightPass $revOk $endOk
} -cleanup {
	catch { ::application::assistant::runTool coach_drill [dict create action stop] }
	set ::application::assistant::coach::Priv(evalCmd) $savedEval
	set ::gamereview::Priv(results) {}
	set ::gamereview::Priv(summary) {}
} -result {1 1 1 1 1 1 1 1}


# ----------------------------------------------------------------------
# 4. One-Prompt Coach-Annotated Share Card (HTML + v2 JSON Publish)
# ----------------------------------------------------------------------

tcltest::test coach-publish-card-html-and-v2-payload {publish_coach_card writes PGN comments, exports Coach HTML with Key Moments, and sends v2 JSON payload} -setup {
	set savedEval $::application::assistant::coach::Priv(evalCmd)
	set savedPost $::application::assistant::coach::Priv(postCmd)
	set ::application::assistant::coach::Priv(evalCmd) ::_coachStubEval
	::_coachLoadSampleGame
	set tmpHtml [file join [tcltest::temporaryDirectory] "coach-card-test.html"]
	file delete -force $tmpHtml

	set ::_postedBody ""
	proc ::_stubCoachPost {url body cb} {
		set ::_postedBody $body
		after 0 [list {*}$cb [dict create ok 1 code 201 data {{"ok":true,"id":"CoachTest1","url":"https://chesswizapp.com/c/CoachTest1"}} error ""]]
	}
	set ::application::assistant::coach::Priv(postCmd) ::_stubCoachPost
} -body {
	set notes [list \
		[dict create move 4 side white note "The Fried Liver lunge! Premature before castling, though sharp."] \
		[dict create move 5 side black note "Na5 counters the bishop cleanly — classic Two Knights defense."]]

	# 1. Local HTML export (mode=html, run_review=0 for instant deterministic test)
	set htmlReply [::application::assistant::runTool publish_coach_card [dict create \
		headline "Two Knights Firestorm" \
		summary "White lunged early with Ng5, but Black knew the Na5 counterattack cold." \
		persona "Witty IM Coach" \
		notes $notes \
		annotate_board 1 \
		run_review 0 \
		mode html \
		filename $tmpHtml] [list publish_coach_card [dict create \
		headline "Two Knights Firestorm" \
		summary "White lunged early with Ng5, but Black knew the Na5 counterattack cold." \
		persona "Witty IM Coach" \
		notes $notes \
		annotate_board 1 \
		run_review 0 \
		mode html \
		filename $tmpHtml]]]
	set fh [open $tmpHtml r]
	fconfigure $fh -encoding utf-8
	set html [read $fh]
	close $fh

	set htmlHasBanner [string match "*Two Knights Firestorm*" $html]
	set htmlHasPersona [string match "*Witty IM Coach*" $html]
	set htmlHasPills  [expr {[string match "*Key Moments:*" $html] && [string match "*4.Ng5*" $html] && [string match "*5...Na5*" $html]}]
	set htmlHasNote   [string match "*Fried Liver lunge!*" $html]

	# 2. v2 JSON payload via ::share::buildCardPayload
	set plies [::scidb::game::query mainline]
	set notesByPly [::application::assistant::coach::NormalizeNotes $notes $plies]
	set coachMeta [dict create headline "Two Knights Firestorm" summary "Sharp game." persona "Witty IM Coach" notes $notesByPly]
	set json [::share::buildCardPayload [::share::CurrentGameHeader] $plies {} {} $coachMeta]
	set jsonHasCoach [expr {[string first "\"coach\":\{\"headline\":\"Two Knights Firestorm\"" $json] >= 0 && [string first "\"persona\":\"Witty IM Coach\"" $json] >= 0}]
	set jsonHasNote  [expr {[string first "\"note\":\"The Fried Liver lunge!" $json] >= 0}]

	# 3. Hosted publish flow via ::share::publishGameCard with stubbed POST
	set ::_pubReply {}
	::share::publishGameCard . [::share::CurrentGameHeader] $plies {} {} \
		-confirm 0 -coachMeta $coachMeta -postCmd ::_stubCoachPost \
		-doneCmd [list apply {{r} {set ::_pubReply $r}}]
	vwait ::_pubReply
	set pubOk [expr {[dict get $::_pubReply ok] == 1 && [dict get $::_pubReply url] eq "https://chesswizapp.com/c/CoachTest1" && [string first "\"headline\":\"Two Knights Firestorm\"" $::_postedBody] >= 0}]

	list $htmlHasBanner $htmlHasPersona $htmlHasPills $htmlHasNote $jsonHasCoach $jsonHasNote $pubOk
} -cleanup {
	file delete -force $tmpHtml
	set ::application::assistant::coach::Priv(evalCmd) $savedEval
	set ::application::assistant::coach::Priv(postCmd) $savedPost
} -result {1 1 1 1 1 1 1}

tcltest::cleanupTests
