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

tcltest::test coach-tools-registered {all 7 full-power coach tools are registered in ::action::Registry} -body {
	list \
		[dict exists $::action::Registry what_if] \
		[dict exists $::action::Registry coach_drill] \
		[dict exists $::action::Registry publish_coach_card] \
		[dict get [::action::get publish_coach_card] confirm] \
		[dict exists $::action::Registry tournament_companion] \
		[dict exists $::action::Registry model_game_finder] \
		[dict exists $::action::Registry repertoire_builder] \
		[dict exists $::action::Registry endgame_sparring]
} -result {1 1 1 1 1 1 1 1}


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


# ----------------------------------------------------------------------
# 5. Live Tournament Companion (Scoreboard, Upsets, CQL6 Fireworks & Board Jump)
# ----------------------------------------------------------------------

proc ::_coachMakeTestPgn {path} {
	# 4 real legal games:
	#   #1: Opposite-side castling + checkmate firework + rating upset (Underdog 2480 beats TopSeed 2720, ECO B76)
	#   #2: Quick checkmate miniature (Scholar-like mate, ECO C20)
	#   #3: Classic Isolated Queen's Pawn (IQP) master win (Kasparov 2810 vs Opponent 2690, ECO D34)
	#   #4: Club player IQP loss (ClubHero 1750 vs Rival 1800, ECO D34) + second IQP loss for Style Twin profile
	set pgn {
[Event "Tata Steel Test 2026"]
[Site "Wijk aan Zee"]
[Date "2026.01.20"]
[White "Underdog, U"]
[Black "TopSeed, T"]
[WhiteElo "2480"]
[BlackElo "2720"]
[ECO "B76"]
[Result "1-0"]

1. e4 c5 2. Nf3 d6 3. d4 cxd4 4. Nxd4 Nf6 5. Nc3 g6 6. Be3 Bg7 7. f3 O-O 8. Qd2 Nc6 9. O-O-O d5 10. exd5 Nxd5 11. Nxc6 bxc6 12. Bd4 e5 13. Bc5 Be6 14. Ne4 Re8 15. h4 Qc7 16. h5 f5 17. hxg6 fxe4 18. gxh7+ Kh8 19. fxe4 Nf4 20. g3 Ng6 21. Qg5 Qf7 22. Rd6 Bf6 23. Qh6 Qg7 24. Qh5 Bf7 25. Qf5 Be7 26. Rxc6 Rf8 27. Bxe7 Nxe7 28. Qd7 Nxc6 29. Qxc6 Qg5+ 30. Kb1 Rac8 31. Qa4 Qxg3 32. Bd3 Qf3 33. Rf1 Qh3 34. Qb5 Qe6 35. b3 Kxh7 36. Bc4 Qg6 37. Rh1+ Kg7 38. Qxe5+ Qf6 39. Rg1+ Bg6 40. Qh5 Rh8 41. Qg4 Rcd8 42. e5 Qc6 43. Bd3 Rh6 44. Qg5 Re8 45. Bxg6 Rxg6 46. Qxg6+ Qxg6 47. Rxg6+ Kxg6 48. Kb2 Rxe5 49. c4 Kf6 50. Kc3 Ke6 51. Kd4 Kd6 52. b4 Re2 53. a4 Ra2 54. a5 Ra4 55. Kc3 Kc6 56. Kb3 Ra1 57. Kb2 Re1 58. Kc3 Re3+ 59. Kd4 Rb3 60. b5+ Kc7 61. Kc5 Ra3 62. a6 Ra4 63. Kd5 Kb6 64. c5+ Kxb5 65. c6 Rxa6 66. c7 Rc6 67. c8=Q Rxc8 1-0

[Event "Tata Steel Test 2026"]
[Site "Wijk aan Zee"]
[Date "2026.01.21"]
[White "Sharp, S"]
[Black "Careless, C"]
[WhiteElo "2650"]
[BlackElo "2640"]
[ECO "C20"]
[Result "1-0"]

1. e4 e5 2. Bc4 Nc6 3. Qh5 Nf6 4. Qxf7# 1-0

[Event "SuperGM Classic"]
[Site "Linares"]
[Date "2025.05.10"]
[White "Kasparov, Garry"]
[Black "Karpov, Anatoly"]
[WhiteElo "2810"]
[BlackElo "2740"]
[ECO "D34"]
[Result "1-0"]

1. d4 d5 2. c4 e6 3. Nc3 c5 4. cxd5 exd5 5. Nf3 Nc6 6. g3 Nf6 7. Bg2 Be7 8. O-O O-O 9. Bg5 cxd4 10. Nxd4 h6 11. Be3 Re8 12. Rc1 Bf8 13. Nxc6 bxc6 14. Bd4 Rb8 15. Na4 Ba6 16. Re1 Bb5 17. Nc5 Bxc5 18. Rxc5 Ne4 19. Rc2 Qa5 20. b3 Rbd8 21. Qa1 f6 22. Rec1 Rd7 23. e3 Rde7 24. Qb2 Qd8 25. a4 Ba6 26. Rxc6 Bb7 27. R6c2 Qd7 28. Qa3 Qf5 29. b4 Ng5 30. Rc7 Nf3+ 31. Bxf3 Qxf3 32. Rxe7 Rxe7 33. b5 Re4 34. Qd6 Kh7 35. Rc7 Rg4 36. Qe7 Qd1+ 37. Kg2 1-0

[Event "Club League"]
[Site "Online"]
[Date "2026.02.01"]
[White "ClubHero, M"]
[Black "Rival, A"]
[WhiteElo "1750"]
[BlackElo "1800"]
[ECO "D34"]
[Result "0-1"]

1. d4 d5 2. c4 e6 3. Nc3 c5 4. cxd5 exd5 5. Nf3 Nc6 6. g3 Nf6 7. Bg2 Be7 8. O-O O-O 9. dxc5 Bxc5 10. Bg5 d4 11. Ne4 Be7 12. Nxf6+ Bxf6 13. Bxf6 Qxf6 14. Qd2 Re8 15. Rfd1 Bg4 0-1

[Event "Club League"]
[Site "Online"]
[Date "2026.02.02"]
[White "ClubHero, M"]
[Black "Rival, B"]
[WhiteElo "1755"]
[BlackElo "1810"]
[ECO "D34"]
[Result "0-1"]

1. d4 d5 2. c4 e6 3. Nc3 c5 4. cxd5 exd5 5. Nf3 Nc6 6. g3 Nf6 7. Bg2 Be7 8. O-O O-O 9. dxc5 Bxc5 10. Na4 Be7 11. Be3 Re8 12. Rc1 Bg4 13. Nc5 Bxc5 14. Bxc5 Ne4 15. Be3 Qd7 0-1
}
	set fh [open $path w]
	fconfigure $fh -encoding utf-8
	puts $fh [string trim $pgn]
	close $fh
}

tcltest::test coach-tournament-companion-live-scan {tournament_companion computes scoreboard, upsets, CQL6 fireworks, opens wildest game at firework ply, and supports #2 chip} -setup {
	set ::_coachDbPgn [file join [tcltest::temporaryDirectory] "coach-tourney-test.pgn"]
	::_coachMakeTestPgn $::_coachDbPgn
	::application::assistant::DoOpenDatabase $::_coachDbPgn
	update
} -body {
	set reply [::application::assistant::runTool tournament_companion [dict create event "Tata Steel Test 2026" open_top 1]]
	set hasBoard  [string match "*Scoreboard: White wins 2*" $reply]
	set hasUpset  [string match "*Underdog, U (2480) beat TopSeed, T (2720)*" $reply]
	set hasWild   [expr {[string match "*opposite castling*" $reply] || [string match "*checkmate*" $reply]}]
	set hasLoaded [string match "*Spotlight loaded on board:*" $reply]
	set chip2     [::application::assistant::coach::ClickTournamentChip 1]
	set chip2Ok   [string match "*Loaded spotlight #2:*" $chip2]

	list $hasBoard $hasUpset $hasWild $hasLoaded $chip2Ok
} -result {1 1 1 1 1}


# ----------------------------------------------------------------------
# 6. Style Twin & Model Game Finder
# ----------------------------------------------------------------------

tcltest::test coach-style-twin-and-model-game-finder {model_game_finder resolves aliases, profiles Style Twin & weakest IQP, finds master model game via CQL6, and loads it at the key ply} -body {
	set aliasOk [expr {[::application::assistant::coach::resolveStructureId "IQP"] eq "isolated_queen_pawn"
		&& [::application::assistant::coach::resolveStructureId "Rook Endings"] eq "rook_endgame"}]

	# Profile ClubHero (who lost 2 IQP games) and automatically pick IQP model game by Kasparov (2810)!
	set reply [::application::assistant::runTool model_game_finder [dict create player "ClubHero" side white min_elo 2400 open_model 1]]
	set hasTwin   [string match "*Style Twin Profile for ClubHero, M*" $reply]
	set hasArch   [string match "*Dynamic IQP Pressurer*" $reply]
	set hasWeak   [string match "*Weakest structure: isolated queen pawn*" $reply]
	set hasModel  [string match "*Kasparov, Garry - Karpov, Anatoly*" $reply]
	set hasLoaded [string match "*Loaded Model Game #1 on the board at move*" $reply]

	# Explicit structure alias lookup without player
	set reply2 [::application::assistant::runTool model_game_finder [dict create structure "opposite wing castling" open_model 0]]
	set hasOpp [string match "*Underdog, U - TopSeed, T*" $reply2]

	list $aliasOk $hasTwin $hasArch $hasWeak $hasModel $hasLoaded $hasOpp
} -cleanup {
	catch { ::scidb::game::close [::scidb::game::current] }
	catch { $::application::database::Vars(switcher) remove $::_coachDbPgn }
	catch { ::scidb::db::close $::_coachDbPgn }
	file delete -force $::_coachDbPgn
} -result {1 1 1 1 1 1 1}


# ----------------------------------------------------------------------
# 7. Opening Repertoire Builder & Trap Doctor
# ----------------------------------------------------------------------

tcltest::test coach-repertoire-builder-and-trap-doctor {repertoire_builder stages lines, saves into a repertoire DB, and Trap Doctor pinpoints recurring quick opening losses} -setup {
	set savedEval $::application::assistant::coach::Priv(evalCmd)
	set savedConf $::application::assistant::Priv(reqconfirm)
	set ::application::assistant::coach::Priv(evalCmd) ::_coachStubEval
	set ::application::assistant::Priv(reqconfirm) [list apply {{what} {return 1}}]

	set tmpRep [file join [tcltest::temporaryDirectory] "coach-white-rep.sci"]
	foreach ext {.sci .scg .snm .stc .scn} { file delete -force "[file rootname $tmpRep]$ext" }

	set tmpTrapPgn [file join [tcltest::temporaryDirectory] "coach-traps-test.pgn"]
	set fh [open $tmpTrapPgn w]
	fconfigure $fh -encoding utf-8
	puts $fh {[Event "Blitz 1"]
[White "Attacker, A"]
[Black "TrapVictim, V"]
[ECO "C57"]
[Result "1-0"]

1. e4 e5 2. Nf3 Nc6 3. Bc4 Nf6 4. Ng5 d5 5. exd5 Nxd5 6. Nxf7 Kxf7 7. Qf3+ Ke6 8. Nc3 Nce7 9. d4 c6 10. O-O 1-0

[Event "Blitz 2"]
[White "Attacker, B"]
[Black "TrapVictim, V"]
[ECO "C57"]
[Result "1-0"]

1. e4 e5 2. Nf3 Nc6 3. Bc4 Nf6 4. Ng5 d5 5. exd5 Nxd5 6. Nxf7 Kxf7 7. Qf3+ Kg8 8. Bxd5+ 1-0
}
	close $fh
} -body {
	# 1. Stage a Moscow Anti-Sicilian line
	set stageReply [::application::assistant::runTool repertoire_builder [dict create \
		action stage \
		moves "1.e4 c5 2.Nf3 d6 3.Bb5+ Bd7 4.Bxd7+ Qxd7 5.O-O" \
		color white \
		title "Moscow Anti-Sicilian" \
		note "Solid structure with c2-c4 Marozy bind plan."]]
	set stageOk [expr {[string match "*Staged White Repertoire Line*" $stageReply] && [string match "*Moscow Anti-Sicilian*" $stageReply]}]

	# Reject illegal opening move cleanly
	set badStage [::application::assistant::runTool repertoire_builder [dict create action stage moves "1.e4 e5 2.Qxe5"]]
	set badStageOk [string match "error:*illegal*" $badStage]

	# 2. Save staged line into a new repertoire DB
	set saveReply [::application::assistant::runTool repertoire_builder [dict create \
		action save_line color white title "Moscow Anti-Sicilian" repertoire $tmpRep]]
	set saveOk [expr {[string match "*Saved opening line into repertoire*" $saveReply] && [::scidb::db::count games $tmpRep Normal] == 1}]

	# 3. Run Trap Doctor on recurring Fried Liver losses!
	::application::assistant::DoOpenDatabase $tmpTrapPgn
	update
	set trapReply [::application::assistant::runTool repertoire_builder [dict create \
		action trap_doctor player "TrapVictim" max_moves 20 open_trap 1]]
	set trapFound  [string match "*found 2 quick opening loss(es)*" $trapReply]
	set trapEco    [string match "*ECO C57 as Black*2 quick loss(es)*" $trapReply]
	set trapLoaded [string match "*Loaded #1 trap game on board:*" $trapReply]

	list $stageOk $badStageOk $saveOk $trapFound $trapEco $trapLoaded
} -cleanup {
	set ::application::assistant::coach::Priv(evalCmd) $savedEval
	set ::application::assistant::Priv(reqconfirm) $savedConf
	catch { ::scidb::game::close [::scidb::game::current] }
	catch { $::application::database::Vars(switcher) remove $tmpTrapPgn }
	catch { ::scidb::db::close $tmpTrapPgn }
	catch { $::application::database::Vars(switcher) remove $tmpRep }
	catch { ::scidb::db::close $tmpRep }
	file delete -force $tmpTrapPgn
	foreach ext {.sci .scg .snm .stc .scn} { file delete -force "[file rootname $tmpRep]$ext" }
} -result {1 1 1 1 1 1}


# ----------------------------------------------------------------------
# 8. Endgame Sparring Partner (7-Man Syzygy Oracle + Board Hook)
# ----------------------------------------------------------------------

tcltest::test coach-endgame-sparring-syzygy-and-board-hook {endgame_sparring sets up Lucena, hints without spoiling, pauses on a slip, and plays optimal opponent resistance on a winning move} -setup {
	set savedTb $::application::assistant::coach::Priv(tablebaseCmd)
	proc ::_coachStubSyzygy {fen} {
		# Initial Lucena position: White to move wins with Rc4 (c1c4)
		if {[string match "1K1k4/1P6/8/8/8/8/r7/2R5 w*" $fen]} {
			return [dict create ok 1 source syzygy wdl win checkmate 0 stalemate 0 dtm 14 bestSan Rc4 bestUci c1c4 moves {}]
		}
		# After White plays winning 1.Rc4: Black to move is losing, best resistance is Ra6
		if {[string match "1K1k4/1P6/8/8/2R5/8/r7/8 b*" $fen]} {
			return [dict create ok 1 source syzygy wdl loss checkmate 0 stalemate 0 dtm 13 bestSan Ra6 bestUci a2a6 moves {}]
		}
		# After White blunders 1.Rc8+: Black to move draws with Kd7!
		if {[string match "1KRk4/1P6/8/8/8/8/r7/8 b*" $fen]} {
			return [dict create ok 1 source syzygy wdl draw checkmate 0 stalemate 0 dtm "" bestSan Kd7 bestUci d8d7 moves {}]
		}
		return [dict create ok 1 source syzygy wdl draw checkmate 0 stalemate 0 dtm "" bestSan "" bestUci "" moves {}]
	}
	set ::application::assistant::coach::Priv(tablebaseCmd) ::_coachStubSyzygy
} -body {
	set startReply [::application::assistant::runTool endgame_sparring [dict create action start position lucena]]
	set active1    [::application::assistant::coach::sparringActive?]
	set hasLucena  [expr {[string match "*Lucena Position*" $startReply] && [string match "*Syzygy*" $startReply] && [string match "*Goal: WIN*" $startReply]}]

	# Hint highlights C1 rook without revealing Rc4
	set hintReply [::application::assistant::runTool endgame_sparring [dict create action hint]]
	set hintOk    [expr {[string match "*rook on C1*" $hintReply] && [string match "*without revealing Rc4*" $hintReply]}]

	# Slipping with 1.Rc8+ (throws win into draw) PAUSES and does NOT advance board!
	set slipRes [::application::assistant::coach::onSparringMove "Rc8+"]
	set slipOk  [expr {[dict get $slipRes ok] == 1 && [dict get $slipRes preserved] == 0 && [dict get $slipRes slipped] == 1 && [dict get $slipRes oppRefutation] eq "Kd7"}]

	# Winning move 1.Rc4 preserves the win AND plays Black's optimal resistance 1...Ra6!
	set winRes  [::application::assistant::coach::onSparringMove "Rc4"]
	set winOk   [expr {[dict get $winRes ok] == 1 && [dict get $winRes preserved] == 1 && [dict get $winRes oppSan] eq "Ra6"}]

	# Reveal + status + stop cleanly
	set revReply  [::application::assistant::runTool endgame_sparring [dict create action reveal]]
	set statReply [::application::assistant::runTool endgame_sparring [dict create action status]]
	set stopReply [::application::assistant::runTool endgame_sparring [dict create action stop]]
	set cleanEnd  [expr {[string match "*moves played: 1, slips: 1*" $statReply] && [string match "*Ended endgame sparring*" $stopReply] && ![::application::assistant::coach::sparringActive?]}]

	list $active1 $hasLucena $hintOk $slipOk $winOk $cleanEnd
} -cleanup {
	catch { ::application::assistant::runTool endgame_sparring [dict create action stop] }
	set ::application::assistant::coach::Priv(tablebaseCmd) $savedTb
} -result {1 1 1 1 1 1}

tcltest::test coach-regression-sparring-clear-and-publish {FlipWdl unknown, sparring reset metadata, opponent insufficient-material end, Tier-0 clear while busy, and FinishPublishCard sync error} -setup {
	set savedTb $::application::assistant::coach::Priv(tablebaseCmd)
	proc ::_coachStubSyzygyReg {fen} {
		if {[string match "1K1k4/1P6/8/8/8/8/r7/2R5 w*" $fen]} {
			return [dict create ok 1 source syzygy wdl win checkmate 0 stalemate 0 dtm 14 bestSan Rc4 bestUci c1c4 moves {}]
		}
		if {[string match "8/8/8/8/8/5k2/4P3/K7 w*" $fen]} {
			return [dict create ok 1 source syzygy wdl draw checkmate 0 stalemate 0 dtm "" bestSan Kb1 bestUci a1b1 moves {}]
		}
		if {[string match "8/8/8/8/8/5k2/4P3/1K6 b*" $fen]} {
			return [dict create ok 1 source syzygy wdl draw checkmate 0 stalemate 0 dtm "" bestSan Kxe2 bestUci f3e2 moves {}]
		}
		return [dict create ok 1 source syzygy wdl draw checkmate 0 stalemate 0 dtm "" bestSan "" bestUci "" moves {}]
	}
	set ::application::assistant::coach::Priv(tablebaseCmd) ::_coachStubSyzygyReg
	rename ::share::publishGameCard ::_coachSavedPublishCard
	proc ::share::publishGameCard {args} { return [dict create ok 0 error "stub publish rejected"] }
} -body {
	set flipUnknown [expr {[::application::assistant::coach::FlipWdl unknown] eq "unknown"}]

	# Reset preserves built-in preset metadata (title/concept/goal)
	::application::assistant::runTool endgame_sparring [dict create action start position lucena]
	set resetReply [::application::assistant::runTool endgame_sparring [dict create action reset]]
	set resetOk [expr {[string match "*Lucena Position*" $resetReply]
		&& ![string match "*Custom Endgame Sparring*" $resetReply]
		&& [dict get $::application::assistant::coach::Priv(sparringState) goal] eq "win"}]
	::application::assistant::runTool endgame_sparring [dict create action stop]

	# Opponent reply capturing last pawn into K vs K ends sparring cleanly
	::application::assistant::runTool endgame_sparring [dict create action start position current fen "8/8/8/8/8/5k2/4P3/K7 w - - 0 1"]
	set oppEndRes [::application::assistant::coach::onSparringMove "Kb1"]
	set oppEndOk [expr {[dict get $oppEndRes ok] == 1
		&& [dict get $oppEndRes finished] == 1
		&& [dict get $oppEndRes outcome] eq "insufficient_material"
		&& ![::application::assistant::coach::sparringActive?]}]

	# FinishPublishCard returns error string directly (never a dangling \x00later:* token)
	set hdr [dict create white W black B result * event E date 2026.12.12 eco A00]
	set cmeta [dict create notes {}]
	set pubRes [::application::assistant::coach::FinishPublishCard $hdr {} {} {} $cmeta 0 link ""]
	set pubOk [expr {[string match "error: stub publish rejected" $pubRes] && ![string match "\x00later:*" $pubRes]}]

	# Tier-0 clear chat clears messages even when Priv(busy) is 1
	set savedMsgs $::application::assistant::Priv(messages)
	set savedBusy $::application::assistant::Priv(busy)
	set ::application::assistant::Priv(messages) [list [dict create role user content "stale"]]
	set ::application::assistant::Priv(busy) 1
	set cleared [::application::assistant::ExecuteLocalTier0 "clear chat"]
	set clearOk [expr {$cleared == 1
		&& [llength $::application::assistant::Priv(messages)] == 0
		&& $::application::assistant::Priv(busy) == 0}]
	set ::application::assistant::Priv(messages) $savedMsgs
	::application::assistant::SetBusy $savedBusy

	list $flipUnknown $resetOk $oppEndOk $pubOk $clearOk
} -cleanup {
	catch { ::application::assistant::runTool endgame_sparring [dict create action stop] }
	set ::application::assistant::coach::Priv(tablebaseCmd) $savedTb
	catch { rename ::share::publishGameCard {} }
	catch { rename ::_coachSavedPublishCard ::share::publishGameCard }
	catch { rename ::_coachStubSyzygyReg {} }
} -result {1 1 1 1 1}

tcltest::cleanupTests
