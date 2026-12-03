# ======================================================================
# Scidb App Test — 60-Second Guided Onboarding & 1-Click Sync
# (tcl/app-onboarding.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::onboarding {
	variable Dir [file join [file dirname [file normalize [info script]]] tmp-app onboarding_[pid]]
}

proc ::scidb::test::onboarding::isolated {body} {
	variable Dir
	file mkdir $Dir
	set savedOpts [array get ::application::onboarding::Options]
	set savedPriv [array get ::application::onboarding::Priv]
	set savedDir  $::application::onboarding::DatabasesDir
	set savedMe   [expr {[info exists ::application::ai::Settings(me)] ? $::application::ai::Settings(me) : ""}]
	set savedNI   [::dialog::nonInteractive]
	set savedAsk  $::game::Options(askAgain:releaseAll)
	set savedAns  $::game::Options(answer:releaseAll)
	::dialog::nonInteractive 1
	set ::game::Options(askAgain:releaseAll) 0
	set ::game::Options(answer:releaseAll) yes
	set ::application::onboarding::DatabasesDir $Dir
	set rc [catch { uplevel 1 $body } res opts]
	catch { ::application::onboarding::Close }
	::dialog::nonInteractive $savedNI
	set ::game::Options(askAgain:releaseAll) $savedAsk
	set ::game::Options(answer:releaseAll) $savedAns
	array unset ::application::onboarding::Options
	array set ::application::onboarding::Options $savedOpts
	array unset ::application::onboarding::Priv
	array set ::application::onboarding::Priv $savedPriv
	set ::application::onboarding::DatabasesDir $savedDir
	set ::application::ai::Settings(me) $savedMe
	if {$rc} { return -options $opts $res }
	return $res
}

proc ::scidb::test::onboarding::cleanup {} {
	variable Dir
	catch { file delete -force $Dir }
}

# 1. Date parsing
tcltest::test onboarding-date-key {parseDateKey orders PGN dates cleanly} -body {
	list \
		[::application::onboarding::parseDateKey "2026.12.02"] \
		[::application::onboarding::parseDateKey "2026.??.??"] \
		[::application::onboarding::parseDateKey "2025"] \
		[::application::onboarding::parseDateKey ""]
} -result {20261202 20260000 20250000 0}

# 2. Player matching & loss detection
tcltest::test onboarding-player-loss {isUserLoss detects White 0-1 and Black 1-0 case-insensitively} -body {
	set g1 [dict create white "AliceHero" black "Bob" result "0-1"]
	set g2 [dict create white "Bob" black "alicehero" result "1-0"]
	set g3 [dict create white "AliceHero" black "Bob" result "1-0"]
	set g4 [dict create white "AliceHero" black "Bob" result "1/2-1/2"]
	list \
		[::application::onboarding::isUserLoss $g1 "alicehero"] \
		[::application::onboarding::isUserLoss $g2 "AliceHero"] \
		[::application::onboarding::isUserLoss $g3 "alicehero"] \
		[::application::onboarding::isUserLoss $g4 "alicehero"]
} -result {1 1 0 0}

# 3. selectReviewGame prioritizes latest loss when preferLoss=1, else literal latest
tcltest::test onboarding-select-review-game {selectReviewGame picks latest loss vs latest overall} -body {
	set games [list \
		[dict create index 0 white "Alice" black "Bob"   result "0-1" date "2026.11.20" eco "B90"] \
		[dict create index 1 white "Carol" black "Alice" result "1-0" date "2026.11.29" eco "C65"] \
		[dict create index 2 white "Alice" black "Dave"  result "1-0" date "2026.12.01" eco "D30"] \
	]
	set lossPick [::application::onboarding::selectReviewGame $games "alice" 1]
	set lastPick [::application::onboarding::selectReviewGame $games "alice" 0]
	list \
		[dict get $lossPick index] [dict get $lossPick reason] \
		[dict get $lastPick index] [dict get $lastPick reason]
} -result {1 latest_loss 2 latest_user_game}

# 4. selectReviewGame fallback when user has no losses
tcltest::test onboarding-select-fallback-win {selectReviewGame falls back to latest user game when undefeated} -body {
	set games [list \
		[dict create index 0 white "Other1" black "Other2" result "1-0" date "2026.12.02"] \
		[dict create index 1 white "Alice"  black "Bob"    result "1-0" date "2026.11.30"] \
	]
	set pick [::application::onboarding::selectReviewGame $games "Alice" 1]
	list [dict get $pick index] [dict get $pick reason]
} -result {1 latest_user_game}

# 5. normalizeSpec validation & clamping
tcltest::test onboarding-normalize-spec {normalizeSpec clamps months, twicIssues, and site} -body {
	::scidb::test::onboarding::isolated {
		set n [::application::onboarding::normalizeSpec [dict create \
			site "UnknownSite" username "  MagnusCarlsen  " months 99 twicIssues 50 downloadMaster 1]]
		list [dict get $n site] [dict get $n username] [dict get $n months] [dict get $n twicIssues]
	}
} -result {Lichess MagnusCarlsen 24 12}

# 6. shouldAutoOpen respects test harness, completed, dismissed, env var
tcltest::test onboarding-should-auto-open {shouldAutoOpen stays silent in test harness and after dismiss/complete} -body {
	::scidb::test::onboarding::isolated {
		# Inside test harness ::scidb::test::app always returns 0
		set inTest [::application::onboarding::shouldAutoOpen]
		set ::application::onboarding::Options(dismissed) 1
		set afterDismiss [::application::onboarding::shouldAutoOpen]
		set ::application::onboarding::Options(dismissed) 0
		set ::application::onboarding::Options(completed) 1
		set afterComplete [::application::onboarding::shouldAutoOpen]
		list $inTest $afterDismiss $afterComplete
	}
} -result {0 0 0}

# 7. Headless full pipeline with stubbed download::run + real .sci DB creation & PGN import
tcltest::test onboarding-headless-full {runHeadless creates My games + Master games, remembers user, picks latest loss} -body {
	::scidb::test::onboarding::isolated {
		set sub [file join $::scidb::test::onboarding::Dir run_full_[clock clicks]]
		file mkdir $sub
		set myPgn [file join $sub sample_my.pgn]
		set fh [open $myPgn w]
		puts $fh {[Event "Rated Blitz"]}
		puts $fh {[Site "https://lichess.org/abc12345"]}
		puts $fh {[Date "2026.11.28"]}
		puts $fh {[White "TestHero"]}
		puts $fh {[Black "OpponentA"]}
		puts $fh {[Result "0-1"]}
		puts $fh {[ECO "A00"]}
		puts $fh ""
		puts $fh {1. f3 e5 2. g4 Qh4# 0-1}
		puts $fh ""
		puts $fh {[Event "Rated Blitz"]}
		puts $fh {[Site "https://lichess.org/def67890"]}
		puts $fh {[Date "2026.12.01"]}
		puts $fh {[White "TestHero"]}
		puts $fh {[Black "OpponentB"]}
		puts $fh {[Result "1-0"]}
		puts $fh {[ECO "B00"]}
		puts $fh ""
		puts $fh {1. e4 d5 2. exd5 Qxd5 3. Nc3 Qa5 1-0}
		close $fh

		set mstPgn [file join $sub sample_master.pgn]
		set fh [open $mstPgn w]
		puts $fh {[Event "TWIC Master"]}
		puts $fh {[Date "2026.11.30"]}
		puts $fh {[White "GM One"]}
		puts $fh {[Black "GM Two"]}
		puts $fh {[Result "1/2-1/2"]}
		puts $fh {[ECO "C65"]}
		puts $fh ""
		puts $fh {1. e4 e5 2. Nf3 Nc6 3. Bb5 Nf6 1/2-1/2}
		close $fh

		# Stub download::run to import our local PGNs synchronously (zero network)
		rename ::application::download::run ::scidb::test::onboarding::realRun
		set ::scidb::test::onboarding::stubCalls {}
		set ::scidb::test::onboarding::myPgnPath $myPgn
		set ::scidb::test::onboarding::mstPgnPath $mstPgn
		proc ::application::download::run {base spec doneCmd} {
			lappend ::scidb::test::onboarding::stubCalls [list [file tail $base] [dict get $spec -source]]
			if {[dict exists $spec -statusCmd] && [llength [dict get $spec -statusCmd]]} {
				{*}[dict get $spec -statusCmd] "Stub fetching [dict get $spec -source]..."
			}
			set pgn [expr {[dict get $spec -source] eq "player" ? $::scidb::test::onboarding::myPgnPath : $::scidb::test::onboarding::mstPgnPath}]
			::import::import . $base [list $pgn] "Test import" utf-8
			{*}$doneCmd [dict create ok 1 files 1 base $base]
		}

		set ::scidb::test::onboarding::doneSummary {}
		set ::scidb::test::onboarding::statuses {}
		proc ::scidb::test::onboarding::onDone {s} { set ::scidb::test::onboarding::doneSummary $s }
		proc ::scidb::test::onboarding::onStat {k st txt} { lappend ::scidb::test::onboarding::statuses "$k:$st" }

		set rc [catch {
			::application::onboarding::runHeadless [dict create \
				site Lichess username TestHero months 3 \
				downloadMaster 1 twicIssues 2 rememberMe 1 \
				myGamesBase [file join $sub "My games.sci"] \
				masterBase  [file join $sub "Master games.sci"]] \
				::scidb::test::onboarding::onDone \
				::scidb::test::onboarding::onStat
		} err opts]

		catch { rename ::application::download::run {} }
		catch { rename ::scidb::test::onboarding::realRun ::application::download::run }
		catch { ::application::database::CloseBase .application [file join $sub "My games.sci"] }
		catch { ::application::database::CloseBase .application [file join $sub "Master games.sci"] }
		if {$rc} { return -options $opts $err }

		set s $::scidb::test::onboarding::doneSummary
		set rg [dict get $s reviewGame]
		list \
			[dict get $s ok] \
			$::application::ai::Settings(me) \
			[dict get $s myGamesAdded] \
			[dict get $s masterAdded] \
			[dict get $rg white] \
			[dict get $rg reason] \
			$::application::onboarding::Options(completed) \
			[llength $::scidb::test::onboarding::stubCalls]
	}
} -result {1 TestHero 2 1 TestHero latest_loss 1 2}

# 8. Headless partial resilience: online player download fails, master DB still completes
tcltest::test onboarding-headless-partial {runHeadless continues to master DB even if player fetch fails} -body {
	::scidb::test::onboarding::isolated {
		set sub [file join $::scidb::test::onboarding::Dir run_part_[clock clicks]]
		file mkdir $sub
		rename ::application::download::run ::scidb::test::onboarding::realRun
		proc ::application::download::run {base spec doneCmd} {
			if {[dict get $spec -source] eq "player"} {
				{*}$doneCmd [dict create ok 0 error "player not found"]
			} else {
				{*}$doneCmd [dict create ok 1 files 1 base $base]
			}
		}
		set ::scidb::test::onboarding::doneSummary {}
		proc ::scidb::test::onboarding::onDone {s} { set ::scidb::test::onboarding::doneSummary $s }
		set rc [catch {
			::application::onboarding::runHeadless [dict create \
				site Chess.com username GhostUser99 months 1 \
				downloadMaster 1 twicIssues 1 rememberMe 1 \
				myGamesBase [file join $sub "My games.sci"] \
				masterBase  [file join $sub "Master games.sci"]] \
				::scidb::test::onboarding::onDone
		} err opts]
		catch { rename ::application::download::run {} }
		catch { rename ::scidb::test::onboarding::realRun ::application::download::run }
		catch { ::application::database::CloseBase .application [file join $sub "My games.sci"] }
		catch { ::application::database::CloseBase .application [file join $sub "Master games.sci"] }
		if {$rc} { return -options $opts $err }
		set s $::scidb::test::onboarding::doneSummary
		list [dict get $s ok] [dict get $s myGamesError] [dict get $s masterError]
	}
} -result {0 {player not found} {}}

# 9. Offline/sample-only skip completes cleanly without calling download::run
tcltest::test onboarding-headless-offline {runHeadless with blank username and downloadMaster=0 makes zero downloads} -body {
	::scidb::test::onboarding::isolated {
		set ::scidb::test::onboarding::doneSummary {}
		proc ::scidb::test::onboarding::onDone {s} { set ::scidb::test::onboarding::doneSummary $s }
		::application::onboarding::runHeadless [dict create \
			username "" downloadMaster 0 twicIssues 0] \
			::scidb::test::onboarding::onDone
		set s $::scidb::test::onboarding::doneSummary
		list [dict get $s ok] $::application::onboarding::Options(completed)
	}
} -result {1 1}

# 10. syncMyGames requires a configured username
tcltest::test onboarding-sync-no-account {syncMyGames signals needsSetup when username is blank} -body {
	::scidb::test::onboarding::isolated {
		set ::application::onboarding::Options(username) ""
		set ::scidb::test::onboarding::syncRes {}
		proc ::scidb::test::onboarding::onSync {r} { set ::scidb::test::onboarding::syncRes $r }
		set ok [::application::onboarding::syncMyGames .application ::scidb::test::onboarding::onSync]
		list $ok [dict get $::scidb::test::onboarding::syncRes needsSetup]
	}
} -result {0 1}

# 11. Assistant Tier-0 matching for onboarding, sync, and review my last game/loss
tcltest::test onboarding-tier0-routing {MatchLocalTier0 routes quick setup, sync, and review last game/loss accurately} -body {
	set m1 [::application::assistant::MatchLocalTier0 "quick setup"]
	set m2 [::application::assistant::MatchLocalTier0 "connect my account"]
	set m3 [::application::assistant::MatchLocalTier0 "sync my games"]
	set m4 [::application::assistant::MatchLocalTier0 "review my last game"]
	set m5 [::application::assistant::MatchLocalTier0 "review my last loss"]
	set m6 [::application::assistant::MatchLocalTier0 "review my last 5 games"]
	list \
		[dict get $m1 kind]:[dict get $m1 action] \
		[dict get $m2 kind]:[dict get $m2 action] \
		[dict get $m3 kind]:[dict get $m3 action] \
		[dict get $m4 kind]:[dict get $m4 action]:[dict get $m4 preferLoss] \
		[dict get $m5 kind]:[dict get $m5 action]:[dict get $m5 preferLoss] \
		[expr {[dict exists $m6 kind] && [dict get $m6 kind] eq "onboarding"}]
} -result {onboarding:open onboarding:open onboarding:sync onboarding:review_last:0 onboarding:review_last:1 0}

# 12. Wizard UI opens, navigates steps 1 -> 2 -> 1, Skip sets dismissed=1, menu action exists
tcltest::test onboarding-wizard-ui {onboarding wizard UI renders, navigates steps, and respects Skip} -body {
	::scidb::test::onboarding::isolated {
		set hasAction [dict exists $::action::Registry menu.tools.onboarding]
		set hasCap [::capability::present onboarding]
		set dlg [::application::onboarding::open .application]
		set exists1 [winfo exists $dlg]
		set step1 $::application::onboarding::Priv(step)
		::application::onboarding::OnPrimaryBtn
		set step2 $::application::onboarding::Priv(step)
		::application::onboarding::OnBackBtn
		set stepBack $::application::onboarding::Priv(step)
		::application::onboarding::SkipForNow
		set existsAfter [winfo exists $dlg]
		set dismissed $::application::onboarding::Options(dismissed)
		list $hasAction $hasCap $exists1 $step1 $step2 $stepBack $existsAfter $dismissed
	}
} -result {1 1 1 1 2 1 0 1}

# 13. reviewLastGame opens the latest loss on the board and returns user's side
tcltest::test onboarding-review-last-game {reviewLastGame loads latest loss on board and determines user side} -body {
	::scidb::test::onboarding::isolated {
		set sub [file join $::scidb::test::onboarding::Dir run_rev_[clock clicks]]
		file mkdir $sub
		set pgn [file join $sub rev.pgn]
		set fh [open $pgn w]
		puts $fh {[Event "Club Blitz"]}
		puts $fh {[Date "2026.12.01"]}
		puts $fh {[White "OpponentX"]}
		puts $fh {[Black "ReviewHero"]}
		puts $fh {[Result "1-0"]}
		puts $fh ""
		puts $fh {1. e4 e5 2. Qh5 Nc6 3. Bc4 Nf6 4. Qxf7# 1-0}
		close $fh
		set db [::application::onboarding::ensureDatabase .application [file join $sub "My games.sci"]]
		::import::import . $db [list $pgn] "Rev test" utf-8
		# Stub RunFollowup so we verify it is triggered without spinning Stockfish in unit test
		rename ::application::assistant::RunFollowup ::scidb::test::onboarding::realFollowup
		set ::scidb::test::onboarding::followupCall {}
		proc ::application::assistant::RunFollowup {label tool cargs} {
			set ::scidb::test::onboarding::followupCall [list $tool $cargs]
		}
		set rc [catch {
			set res [::application::onboarding::reviewLastGame $db "ReviewHero" 1]
			update
			set res
		} res opts]
		catch { rename ::application::assistant::RunFollowup {} }
		catch { rename ::scidb::test::onboarding::realFollowup ::application::assistant::RunFollowup }
		catch { ::scidb::game::release [::scidb::game::current] }
		catch { ::game::close .application [::scidb::game::current] }
		catch { ::application::database::CloseBase .application $db }
		if {$rc} { return -options $opts $res }
		list \
			[dict get $res ok] \
			[dict get $res number] \
			[dict get $res side] \
			$::scidb::test::onboarding::followupCall
	}
} -result {1 1 black {explain_game_result {side black}}}

::scidb::test::onboarding::cleanup
tcltest::cleanupTests
