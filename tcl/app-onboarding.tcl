# ======================================================================
# ::application::onboarding -- 60-second Guided First-Run Setup & Sync.
#
# Brings a brand-new user from install to "first aha!" in under a minute:
#   Step 1: Connect a Lichess or Chess.com username (1-click import into
#           "My games.sci" + Assistant remember_me) or open an existing DB.
#   Step 2: Optionally fetch a starter master reference database from
#           The Week in Chess (TWIC) into "Master games.sci", or stay
#           offline with the bundled Sample games.
#   Step 3: Live async progress + "Ready to Improve" card featuring
#           1-click "Review My Last Game" (powered offline by Stockfish).
#
# Public API:
#   ::application::onboarding::maybeOpen $parent
#   ::application::onboarding::open $parent
#   ::application::onboarding::shouldAutoOpen
#   ::application::onboarding::selectReviewGame $games $username ?preferLoss?
#   ::application::onboarding::findLatestGame $base $username ?preferLoss?
#   ::application::onboarding::ensureDatabase $parent $path
#   ::application::onboarding::runHeadless $spec $doneCmd ?statusCmd?
#   ::application::onboarding::syncMyGames $parent ?doneCmd? ?statusCmd?
#   ::application::onboarding::reviewLastGame ?base? ?username? ?preferLoss?
#
# Pure helpers (shouldAutoOpen, selectReviewGame, parseDateKey,
# playerMatches, normalizeSpec) are UI-free and covered by
# tests/test_app_onboarding.tcl.
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-onboarding
}

package require Tcl 8.5

namespace eval application {
namespace eval onboarding {

namespace eval mc {
	set Title					"Welcome to Chesswiz — Quick Setup"
	set Subtitle				"Connect your games in 60 seconds so you can review mistakes and prepare right away."
	set Step1Tab				"1. Your Games"
	set Step2Tab				"2. Master Database"
	set Step3Tab				"3. Ready to Improve"

	set Step1Heading			"Bring in your own games"
	set Step1Desc				"Import your recent online games into a local \"My games\" database on your computer. Your games stay private and work offline."
	set SiteLabel				"Platform:"
	set UsernameLabel			"Username:"
	set MonthsLabel				"History:"
	set MonthsUnit				"month(s)"
	set TokenLabel				"Lichess token (optional):"
	set TokenHint				"Only needed if Lichess asks for a personal token (lichess.org/account/oauth/token)."
	set RememberMe				"Remember my username in the Assistant (enables \"my games\" and \"review my last game\")"
	set LocalOrLabel			"Already have a database (.pgn, .cbh, .sci, .si4)?"
	set OpenLocalBtn			"Open Existing Database\u2026"
	set SkipOnlineHint			"Leave username blank if you prefer to skip online import for now."

	set Step2Heading			"Starter master reference database"
	set Step2Desc				"Add recent tournament games for the Opening Tree, opponent prep, and position search."
	set MasterTwic				"Download recent master games from The Week in Chess (free, recommended)"
	set MasterWeeksLabel		"Latest weekly issues:"
	set MasterWeeksHint			"(2 weeks \u2248 5,000+ recent grandmaster & tournament games)"
	set MasterSampleOnly		"Keep the bundled Sample games only (2,177 games, instant & offline)"

	set Step3RunningHeading		"Setting up your chess workspace\u2026"
	set Step3DoneHeading		"You're ready to improve!"
	set Step3PartialHeading		"Setup finished with a note"
	set Step3CancelledHeading	"Setup cancelled"
	set ReviewLastBtn			"Review My Last Game"
	set OpenMyDbBtn				"Open My Games"
	set DoneBtn					"Start Exploring"

	set SkipBtn					"Skip for now"
	set BackBtn					"Back"
	set NextBtn					"Next"
	set StartBtn				"Start Setup"
	set CancelRunBtn			"Cancel"
	set CloseBtn				"Close"

	set TaskProfile				"Save player profile"
	set TaskMyGames				"Import your online games"
	set TaskMasterDb			"Starter master database"
	set TaskPickGame			"Pick game to review"

	set SyncTitle				"Syncing your games"
	set NoAccountConfigured		"No Lichess or Chess.com account is connected yet. Opening Quick Setup\u2026"
	set NoGamesToReview			"No games found to review yet. Import your games or open a database first."
}

array set Options {
	completed		0
	dismissed		0
	site			Lichess
	username		""
	months			3
	downloadMaster	1
	twicIssues		2
	rememberMe		1
	myGamesBase		""
	masterBase		""
	lastSyncEpoch	0
}

variable DatabasesDir {}		;# test override; "" uses standard user databases directory
variable MaxScanGames 2000		;# cap tag scan on huge databases so latest-game lookup stays instant

array set Priv {
	dialog			{}
	step			1
	running			0
	cancelled		0
	runId			0
	site			Lichess
	username		""
	months			3
	downloadMaster	1
	twicIssues		2
	rememberMe		1
	localOpened		""
	myGamesBase		""
	masterBase		""
	myGamesAdded	0
	myGamesTotal	0
	myGamesError	""
	masterAdded		0
	masterTotal		0
	masterError		""
	reviewGame		{}
	doneCmd			{}
	statusCmd		{}
}

} ;# namespace onboarding
} ;# namespace application


# ----------------------------------------------------------------------
# Pure, UI-free helpers (covered by unit tests without Tk or network).
# ----------------------------------------------------------------------

proc ::application::onboarding::defaultDatabasesDir {} {
	variable DatabasesDir
	if {$DatabasesDir ne ""} { return $DatabasesDir }
	if {[info exists ::scidb::dir::user] && $::scidb::dir::user ne ""} {
		return [file join $::scidb::dir::user databases]
	}
	if {[info exists ::scidb::dir::home] && $::scidb::dir::home ne ""} {
		return [file join $::scidb::dir::home databases]
	}
	return [file join [pwd] databases]
}


proc ::application::onboarding::defaultMyGamesPath {} {
	variable Options
	if {$Options(myGamesBase) ne ""} { return $Options(myGamesBase) }
	return [file join [defaultDatabasesDir] "My games.sci"]
}


proc ::application::onboarding::defaultMasterPath {} {
	variable Options
	if {$Options(masterBase) ne ""} { return $Options(masterBase) }
	return [file join [defaultDatabasesDir] "Master games.sci"]
}


# Normalize a PGN Date tag ("2026.12.01", "2026.??.??", "") into an integer YYYYMMDD key.
proc ::application::onboarding::parseDateKey {dateStr} {
	set s [string trim $dateStr]
	if {[regexp {^(\d{4})\.(\d{1,2}|\?\?)\.(\d{1,2}|\?\?)} $s -> y m d]} {
		set yi [scan $y %d]
		set mi [expr {$m eq "??" ? 0 : [scan $m %d]}]
		set di [expr {$d eq "??" ? 0 : [scan $d %d]}]
		return [expr {$yi * 10000 + $mi * 100 + $di}]
	}
	if {[regexp {^(\d{4})} $s -> y]} {
		return [expr {[scan $y %d] * 10000}]
	}
	return 0
}


# Case-insensitive match between a PGN player name and the user's handle/name.
proc ::application::onboarding::playerMatches {tagName userName} {
	set a [string tolower [string trim $tagName]]
	set b [string tolower [string trim $userName]]
	if {$a eq "" || $b eq ""} { return 0 }
	if {$a eq $b} { return 1 }
	if {[string first $b $a] >= 0} { return 1 }
	return 0
}


# Determine whether a game dict represents a finished loss for $username.
proc ::application::onboarding::isUserLoss {game username} {
	if {[string trim $username] eq ""} { return 0 }
	set res [string trim [expr {[dict exists $game result] ? [dict get $game result] : ""}]]
	set white [expr {[dict exists $game white] ? [dict get $game white] : ""}]
	set black [expr {[dict exists $game black] ? [dict get $game black] : ""}]
	if {$res eq "0-1" && [playerMatches $white $username]} { return 1 }
	if {$res eq "1-0" && [playerMatches $black $username]} { return 1 }
	return 0
}


# Determine whether a game dict involves $username as White or Black.
proc ::application::onboarding::isUserGame {game username} {
	if {[string trim $username] eq ""} { return 0 }
	set white [expr {[dict exists $game white] ? [dict get $game white] : ""}]
	set black [expr {[dict exists $game black] ? [dict get $game black] : ""}]
	return [expr {[playerMatches $white $username] || [playerMatches $black $username]}]
}


# Pure selector: pick the best game from a list of game dicts
# ({index white black result date eco}) for "Review My Last Game".
# Priority (most recent Date desc, then highest index desc):
#   1. If preferLoss=1 and username != "": user's most recent finished loss
#   2. If username != "": user's most recent game (win/draw/loss)
#   3. Most recent game in the list
proc ::application::onboarding::selectReviewGame {games {username ""} {preferLoss 1}} {
	if {![llength $games]} { return {} }

	set keyed {}
	foreach g $games {
		set idx [expr {[dict exists $g index] ? [dict get $g index] : 0}]
		set dkey [parseDateKey [expr {[dict exists $g date] ? [dict get $g date] : ""}]]
		lappend keyed [list $dkey $idx $g]
	}
	# Sort descending by date key, then descending by game index
	set sorted [lsort -command [namespace current]::CompareGameKeys $keyed]

	set u [string trim $username]
	if {$u ne "" && $preferLoss} {
		foreach item $sorted {
			set g [lindex $item 2]
			if {[isUserLoss $g $u]} {
				dict set g reason "latest_loss"
				return $g
			}
		}
	}
	if {$u ne ""} {
		foreach item $sorted {
			set g [lindex $item 2]
			if {[isUserGame $g $u]} {
				dict set g reason "latest_user_game"
				return $g
			}
		}
	}
	set best [lindex [lindex $sorted 0] 2]
	dict set best reason "latest_game"
	return $best
}


proc ::application::onboarding::CompareGameKeys {a b} {
	set da [lindex $a 0]
	set db [lindex $b 0]
	if {$da != $db} { return [expr {$da > $db ? -1 : 1}] }
	set ia [lindex $a 1]
	set ib [lindex $b 1]
	if {$ia != $ib} { return [expr {$ia > $ib ? -1 : 1}] }
	return 0
}


# Normalize a setup spec dict for runHeadless / UI Start.
proc ::application::onboarding::normalizeSpec {spec} {
	variable Options
	set out [dict create \
		site           $Options(site) \
		username       "" \
		months         $Options(months) \
		downloadMaster $Options(downloadMaster) \
		twicIssues     $Options(twicIssues) \
		rememberMe     $Options(rememberMe) \
		myGamesBase    [defaultMyGamesPath] \
		masterBase     [defaultMasterPath] \
	]
	foreach k {site username months downloadMaster twicIssues rememberMe myGamesBase masterBase} {
		if {[dict exists $spec $k]} {
			dict set out $k [dict get $spec $k]
		}
	}
	if {[dict get $out site] ni {Lichess Chess.com}} {
		dict set out site Lichess
	}
	set uname [string trim [dict get $out username]]
	if {[llength [info commands ::application::download::playerName]]} {
		set clean [::application::download::playerName $uname]
		if {$clean ne ""} { set uname $clean }
	}
	dict set out username $uname
	set m [dict get $out months]
	if {![string is integer -strict $m] || $m < 1} { set m 3 }
	if {$m > 24} { set m 24 }
	dict set out months $m
	set dm [expr {[string is true -strict [dict get $out downloadMaster]] ? 1 : 0}]
	dict set out downloadMaster $dm
	set ti [dict get $out twicIssues]
	if {![string is integer -strict $ti] || $ti < 0} { set ti 2 }
	if {$ti > 12} { set ti 12 }
	dict set out twicIssues $ti
	set rm [expr {[string is true -strict [dict get $out rememberMe]] ? 1 : 0}]
	dict set out rememberMe $rm
	return $out
}


# Pure first-run eligibility check. Never opens during tests, CLI file opens,
# or for returning users who already have their own databases or profile.
proc ::application::onboarding::shouldAutoOpen {} {
	variable Options

	if {$Options(completed) || $Options(dismissed)} { return 0 }
	if {[info exists ::env(CHESSWIZ_NO_ONBOARDING)]
	 && [string is true -strict $::env(CHESSWIZ_NO_ONBOARDING)]} {
		return 0
	}
	if {[namespace exists ::scidb::test::app]
	 || [namespace exists ::RequestEval]
	 || [namespace exists ::BoundsEval]} {
		return 0
	}
	if {[llength [info commands ::process::arguments]]
	 && [llength [::process::arguments]] > 0} {
		return 0
	}
	# Respect returning users who already configured their name
	if {[info exists ::application::ai::Settings(me)]
	 && [string trim $::application::ai::Settings(me)] ne ""} {
		return 0
	}
	# Respect returning users who already have non-sample user databases open/recent
	set samplePath ""
	if {[llength [info commands ::application::sample::location]]} {
		catch { set samplePath [::application::sample::location] }
	}
	set builtins {}
	foreach v {::scidb::clipbaseName ::scidb::scratchbaseName ::scidb::mergebaseName} {
		if {[info exists $v]} { lappend builtins [set $v] }
	}
	if {[info exists ::application::database::Vars(switcher)]
	 && [llength [info commands $::application::database::Vars(switcher)]]} {
		if {![catch { $::application::database::Vars(switcher) bases } bases]} {
			foreach b $bases {
				if {$b in $builtins} { continue }
				if {$samplePath ne "" && [IsSameFile $b $samplePath]} { continue }
				return 0
			}
		}
	}
	if {[llength [info commands ::application::database::recentFiles]]} {
		if {![catch { ::application::database::recentFiles } recents]} {
			foreach entry $recents {
				set f [lindex $entry 1]
				if {$f eq "" || ![file readable $f]} { continue }
				if {$samplePath ne "" && [IsSameFile $f $samplePath]} { continue }
				return 0
			}
		}
	}
	return 1
}


proc ::application::onboarding::IsSameFile {a b} {
	if {$a eq $b} { return 1 }
	if {[llength [info commands ::platform::sys::sameFile]]} {
		if {![catch { ::platform::sys::sameFile $a $b } same] && $same} { return 1 }
	}
	return [expr {[file normalize $a] eq [file normalize $b]}]
}


# ----------------------------------------------------------------------
# Database & game helpers (work both headlessly and with UI).
# ----------------------------------------------------------------------

proc ::application::onboarding::BaseGameCount {base} {
	if {$base eq "" || [llength [info commands ::scidb::db::count]] == 0} { return 0 }
	if {[catch { ::scidb::db::count games $base Normal } n] || ![string is integer -strict $n]} {
		return 0
	}
	return $n
}


# Open an existing database writable, or create it cleanly if it does not exist.
proc ::application::onboarding::ensureDatabase {parent path} {
	set path [file normalize $path]
	set isOpen 0
	if {[llength [info commands ::scidb::db::get]]} {
		catch { set isOpen [::scidb::db::get open? $path] }
	}
	if {[string is true -strict $isOpen]} {
		catch { ::application::database::switchToBase $path }
		return $path
	}
	file mkdir [file dirname $path]
	if {[file exists $path]} {
		if {[llength [info commands ::application::database::openBase]]} {
			set ok [::application::database::openBase $parent $path no -readonly 0 -switchToBase 1 -progress 0]
			if {!$ok} { error "could not open database $path" }
		}
		return $path
	}
	if {[llength [info commands ::application::database::newBase]]} {
		set ok [::application::database::newBase $parent Normal $path]
		if {!$ok} { error "could not create database $path" }
	}
	return $path
}


# Scan up to MaxScanGames most recent games in $base and select the best review candidate.
proc ::application::onboarding::findLatestGame {base {username ""} {preferLoss 1}} {
	variable MaxScanGames

	if {$base eq "" || [llength [info commands ::scidb::db::count]] == 0} { return {} }
	set count [BaseGameCount $base]
	if {$count <= 0} { return {} }
	set start [expr {$count > $MaxScanGames ? $count - $MaxScanGames : 0}]
	set games {}
	for {set i $start} {$i < $count} {incr i} {
		if {[catch { ::scidb::db::get tags $i $base Normal } pairs]} { continue }
		set white ""
		set black ""
		set result "*"
		set date ""
		set eco ""
		foreach pair $pairs {
			lassign $pair k v
			switch -- $k {
				White  { set white $v }
				Black  { set black $v }
				Result { set result $v }
				Date   { set date $v }
				ECO    { set eco $v }
			}
		}
		lappend games [dict create \
			index  $i \
			base   $base \
			white  $white \
			black  $black \
			result $result \
			date   $date \
			eco    $eco]
	}
	return [selectReviewGame $games $username $preferLoss]
}


proc ::application::onboarding::FormatGameLabel {game} {
	if {![dict size $game]} { return "" }
	set w [expr {[dict exists $game white] ? [dict get $game white] : "?"}]
	set b [expr {[dict exists $game black] ? [dict get $game black] : "?"}]
	set r [expr {[dict exists $game result] ? [dict get $game result] : "*"}]
	set d [expr {[dict exists $game date] ? [dict get $game date] : ""}]
	set eco [expr {[dict exists $game eco] ? [dict get $game eco] : ""}]
	set label "$w vs $b ($r)"
	if {$d ne "" && $d ne "????.??.??"} { append label " \u2014 $d" }
	if {$eco ne ""} { append label " \[$eco\]" }
	return $label
}


# ----------------------------------------------------------------------
# Headless orchestration pipeline (used by UI wizard, Assistant, and tests).
# ----------------------------------------------------------------------

proc ::application::onboarding::runHeadless {spec doneCmd {statusCmd {}}} {
	variable Options
	variable Priv

	if {$Priv(running)} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create \
				ok 0 \
				cancelled 0 \
				error "setup is already running" \
				myGamesBase "" \
				myGamesTotal 0 \
				myGamesError "setup is already running" \
				reviewGame {}]
		}
		return 0
	}

	set norm [normalizeSpec $spec]
	incr Priv(runId)
	set runId $Priv(runId)
	set Priv(running) 1
	set Priv(cancelled) 0
	set Priv(doneCmd) $doneCmd
	set Priv(statusCmd) $statusCmd
	set Priv(myGamesAdded) 0
	set Priv(myGamesTotal) 0
	set Priv(myGamesError) ""
	set Priv(masterAdded) 0
	set Priv(masterTotal) 0
	set Priv(masterError) ""
	set Priv(reviewGame) {}

	set site     [dict get $norm site]
	set username [dict get $norm username]
	set months   [dict get $norm months]
	set dm       [dict get $norm downloadMaster]
	set ti       [dict get $norm twicIssues]
	set rm       [dict get $norm rememberMe]
	set myBase   [dict get $norm myGamesBase]
	set mstBase  [dict get $norm masterBase]

	set Options(site) $site
	if {$username ne ""} { set Options(username) $username }
	set Options(months) $months
	set Options(downloadMaster) $dm
	set Options(twicIssues) $ti
	set Options(rememberMe) $rm

	# Step 1: Remember user profile for Assistant
	EmitStatus profile running "Saving profile\u2026"
	if {$rm && $username ne ""} {
		if {[llength [info commands ::application::assistant::DoRememberMe]]} {
			catch { ::application::assistant::DoRememberMe $username }
		} else {
			set ::application::ai::Settings(me) $username
		}
		EmitStatus profile done "Assistant remembers you as $username"
	} else {
		EmitStatus profile skipped "Skipped (no username entered)"
	}

	# Step 2: Import user's online games (if username provided)
	if {$username ne ""} {
		set parent [ParentWin]
		if {[catch { set myBase [ensureDatabase $parent $myBase] } err]} {
			set Priv(myGamesError) $err
			EmitStatus mygames error "Could not open My games database: $err"
			RunMasterStep $runId $norm ""
			return 1
		}
		set Priv(myGamesBase) $myBase
		set Options(myGamesBase) $myBase
		set before [BaseGameCount $myBase]
		EmitStatus mygames running "Downloading $site games for $username (last $months month(s))\u2026"
		::application::download::run $myBase \
			[dict create \
				-source player \
				-site $site \
				-player $username \
				-months $months \
				-statusCmd [namespace code [list OnDownloadProgress $runId mygames]]] \
			[namespace code [list OnMyGamesDone $runId $norm $myBase $before]]
	} else {
		EmitStatus mygames skipped "Skipped (no online username entered)"
		RunMasterStep $runId $norm ""
	}
	return 1
}


proc ::application::onboarding::OnDownloadProgress {runId stepKey text} {
	variable Priv
	if {$runId != $Priv(runId) || $Priv(cancelled)} { return }
	EmitStatus $stepKey running $text
}


proc ::application::onboarding::OnMyGamesDone {runId norm myBase before result} {
	variable Priv
	if {$runId != $Priv(runId)} { return }
	if {$Priv(cancelled)} {
		FinishRun $runId $norm 1
		return
	}
	set after [BaseGameCount $myBase]
	set added [expr {max(0, $after - $before)}]
	set Priv(myGamesAdded) $added
	set Priv(myGamesTotal) $after
	if {[dict exists $result ok] && [dict get $result ok]} {
		if {$added > 0} {
			EmitStatus mygames done "Imported $added game(s) into [file tail $myBase] ($after total)"
		} else {
			EmitStatus mygames done "Synced [file tail $myBase] ($after game(s) available)"
		}
	} else {
		set err [expr {[dict exists $result error] ? [dict get $result error] : "download failed"}]
		set Priv(myGamesError) $err
		EmitStatus mygames error $err
	}
	RunMasterStep $runId $norm $myBase
}


proc ::application::onboarding::RunMasterStep {runId norm myBase} {
	variable Options
	variable Priv

	if {$runId != $Priv(runId)} { return }
	if {$Priv(cancelled)} {
		FinishRun $runId $norm 1
		return
	}
	set dm [dict get $norm downloadMaster]
	set ti [dict get $norm twicIssues]
	if {!$dm || $ti <= 0} {
		EmitStatus master skipped "Using bundled Sample games (offline)"
		PickGameAndFinish $runId $norm $myBase ""
		return
	}
	set mstBase [dict get $norm masterBase]
	set parent [ParentWin]
	if {[catch { set mstBase [ensureDatabase $parent $mstBase] } err]} {
		set Priv(masterError) $err
		EmitStatus master error "Could not open Master games database: $err"
		PickGameAndFinish $runId $norm $myBase ""
		return
	}
	set Priv(masterBase) $mstBase
	set Options(masterBase) $mstBase
	set before [BaseGameCount $mstBase]
	EmitStatus master running "Downloading latest $ti TWIC issue(s) into [file tail $mstBase]\u2026"
	::application::download::run $mstBase \
		[dict create \
			-source twic \
			-issues $ti \
			-statusCmd [namespace code [list OnDownloadProgress $runId master]]] \
		[namespace code [list OnMasterDone $runId $norm $myBase $mstBase $before]]
}


proc ::application::onboarding::OnMasterDone {runId norm myBase mstBase before result} {
	variable Priv
	if {$runId != $Priv(runId)} { return }
	if {$Priv(cancelled)} {
		FinishRun $runId $norm 1
		return
	}
	set after [BaseGameCount $mstBase]
	set added [expr {max(0, $after - $before)}]
	set Priv(masterAdded) $added
	set Priv(masterTotal) $after
	if {[dict exists $result ok] && [dict get $result ok]} {
		EmitStatus master done "Imported $added master game(s) into [file tail $mstBase] ($after total)"
	} else {
		set err [expr {[dict exists $result error] ? [dict get $result error] : "download failed"}]
		set Priv(masterError) $err
		EmitStatus master error $err
	}
	PickGameAndFinish $runId $norm $myBase $mstBase
}


proc ::application::onboarding::PickGameAndFinish {runId norm myBase mstBase} {
	variable Priv

	EmitStatus pick running "Finding your most recent game\u2026"
	set username [dict get $norm username]
	set candidate {}
	# Prefer the user's own database first, then local opened DB, then master/active DB
	foreach b [list $myBase $Priv(localOpened) $mstBase] {
		if {$b ne "" && [BaseGameCount $b] > 0} {
			set candidate [findLatestGame $b $username 1]
			if {[dict size $candidate]} { break }
		}
	}
	if {![dict size $candidate] && [llength [info commands ::scidb::db::get]]} {
		if {![catch { ::scidb::db::get name } active] && [BaseGameCount $active] > 0} {
			set candidate [findLatestGame $active $username 1]
		}
	}
	# Switch active database back to My games if it has games so user sees their own games first
	if {$myBase ne "" && [BaseGameCount $myBase] > 0} {
		catch { ::application::database::switchToBase $myBase }
	}
	set Priv(reviewGame) $candidate
	if {[dict size $candidate]} {
		EmitStatus pick done "Ready: [FormatGameLabel $candidate]"
	} else {
		EmitStatus pick skipped "No games found yet"
	}
	FinishRun $runId $norm 0
}


proc ::application::onboarding::FinishRun {runId norm cancelled} {
	variable Options
	variable Priv

	if {$runId != $Priv(runId)} { return }
	set Priv(running) 0
	if {!$cancelled} {
		set Options(completed) 1
		set Options(lastSyncEpoch) [clock seconds]
	}
	set hasErr [expr {$Priv(myGamesError) ne "" || $Priv(masterError) ne ""}]
	set summary [dict create \
		ok           [expr {!$cancelled && !$hasErr}] \
		cancelled    $cancelled \
		username     [dict get $norm username] \
		site         [dict get $norm site] \
		myGamesBase  $Priv(myGamesBase) \
		myGamesAdded $Priv(myGamesAdded) \
		myGamesTotal $Priv(myGamesTotal) \
		myGamesError $Priv(myGamesError) \
		masterBase   $Priv(masterBase) \
		masterAdded  $Priv(masterAdded) \
		masterTotal  $Priv(masterTotal) \
		masterError  $Priv(masterError) \
		reviewGame   $Priv(reviewGame)]

	set done $Priv(doneCmd)
	set Priv(doneCmd) {}
	set Priv(statusCmd) {}
	if {[llength $done]} { catch { {*}$done $summary } }
}


proc ::application::onboarding::cancel {} {
	variable Priv
	if {!$Priv(running)} { return }
	set Priv(cancelled) 1
	catch { ::application::download::Close }
}


proc ::application::onboarding::EmitStatus {stepKey state text} {
	variable Priv
	if {[llength $Priv(statusCmd)]} {
		catch { {*}$Priv(statusCmd) $stepKey $state $text }
	}
}


proc ::application::onboarding::ParentWin {} {
	variable Priv
	if {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)]} { return $Priv(dialog) }
	if {[llength [info commands winfo]] && [winfo exists .application]} { return .application }
	return .
}


# ----------------------------------------------------------------------
# Returning-user 1-click sync & "Review My Last Game" triggers.
# ----------------------------------------------------------------------

proc ::application::onboarding::syncMyGames {parent {doneCmd {}} {statusCmd {}}} {
	variable Options
	set uname [string trim $Options(username)]
	if {$uname eq ""} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create ok 0 needsSetup 1 error $mc::NoAccountConfigured]
		}
		return 0
	}
	set spec [dict create \
		site           $Options(site) \
		username       $uname \
		months         $Options(months) \
		downloadMaster 0 \
		twicIssues     0 \
		rememberMe     1 \
		myGamesBase    [defaultMyGamesPath]]
	return [runHeadless $spec $doneCmd $statusCmd]
}


# Open the latest game (preferring latest loss for $username) on the board
# and run Stockfish turning-point review in the Assistant (100% offline-capable).
proc ::application::onboarding::reviewLastGame {{base ""} {username ""} {preferLoss 1}} {
	variable Options
	variable Priv

	if {$username eq ""} {
		set username [string trim $Options(username)]
		if {$username eq "" && [info exists ::application::ai::Settings(me)]} {
			set username [string trim $::application::ai::Settings(me)]
		}
	}
	set game {}
	if {$base ne ""} {
		set game [findLatestGame $base $username $preferLoss]
	} else {
		# Try cached reviewGame from the just-completed wizard, then My games, then active DB
		if {[dict size $Priv(reviewGame)] && [dict exists $Priv(reviewGame) base]} {
			set gb [dict get $Priv(reviewGame) base]
			if {[BaseGameCount $gb] > [dict get $Priv(reviewGame) index]} {
				set game $Priv(reviewGame)
			}
		}
		if {![dict size $game]} {
			set myPath [defaultMyGamesPath]
			if {[BaseGameCount $myPath] > 0} {
				set game [findLatestGame $myPath $username $preferLoss]
			}
		}
		if {![dict size $game] && [llength [info commands ::scidb::db::get]]} {
			if {![catch { ::scidb::db::get name } active] && [BaseGameCount $active] > 0} {
				set game [findLatestGame $active $username $preferLoss]
			}
		}
	}
	if {![dict size $game]} {
		return [dict create ok 0 error $mc::NoGamesToReview]
	}

	set targetBase [dict get $game base]
	set idx [dict get $game index]
	set oneBased [expr {$idx + 1}]

	catch { ::application::database::switchToBase $targetBase }
	if {[llength [info commands ::application::assistant::DoOpenGame]]} {
		if {[catch { ::application::assistant::DoOpenGame $oneBased "" "" } err]} {
			return [dict create ok 0 error "could not open game #$oneBased: $err"]
		}
	}
	catch { ::application::switchTab board }
	if {[llength [info commands ::application::assistant::show]]} {
		catch { ::application::assistant::show }
	}
	# Determine side to review (the user's colour if known, else auto)
	set side auto
	if {$username ne ""} {
		if {[playerMatches [dict get $game white] $username]} {
			set side white
		} elseif {[playerMatches [dict get $game black] $username]} {
			set side black
		}
	}
	set reviewSide [expr {$side in {white black} ? $side : "both"}]
	set label "Review my last game ([FormatGameLabel $game])"
	if {[llength [info commands ::gamereview::run]]} {
		after idle [list ::gamereview::run .application -side $reviewSide]
	} elseif {[llength [info commands ::application::assistant::RunFollowup]]} {
		after idle [list ::application::assistant::RunFollowup $label explain_game_result [dict create side $side]]
	}
	return [dict create ok 1 game $game number $oneBased side $side label [FormatGameLabel $game]]
}


# Called from Assistant Tier-0 ("sync my games")
proc ::application::onboarding::syncFromAssistant {} {
	variable Options
	if {[string trim $Options(username)] eq ""} {
		after idle [list ::application::onboarding::open .application]
		return $mc::NoAccountConfigured
	}
	set uname $Options(username)
	set site $Options(site)
	syncMyGames .application \
		[namespace code OnAssistantSyncDone] \
		[namespace code OnAssistantSyncStatus]
	return "Syncing $site games for $uname into [file tail [defaultMyGamesPath]]\u2026"
}


proc ::application::onboarding::OnAssistantSyncStatus {stepKey state text} {
	if {$stepKey eq "mygames" && $state eq "running"} {
		if {[llength [info commands ::application::assistant::SetProgress]]} {
			catch { ::application::assistant::SetProgress $text }
		}
	}
}


proc ::application::onboarding::OnAssistantSyncDone {summary} {
	if {[llength [info commands ::application::assistant::SetProgress]]} {
		catch { ::application::assistant::SetProgress "" }
	}
	if {![llength [info commands ::application::assistant::Append]]} { return }
	if {[dict get $summary ok]} {
		set added [dict get $summary myGamesAdded]
		set total [dict get $summary myGamesTotal]
		set msg "Synced [dict get $summary site] games for [dict get $summary username]: $added new ($total total)."
		if {[dict size [dict get $summary reviewGame]]} {
			append msg "\nLatest game: [FormatGameLabel [dict get $summary reviewGame]]"
		}
		::application::assistant::Append assistant $msg
		if {[llength [info commands ::application::assistant::AppendChips]]
		 && [dict size [dict get $summary reviewGame]]} {
			::application::assistant::AppendChips [list \
				[list "Review my last game" [list ::application::onboarding::reviewLastGame]]]
		}
	} else {
		set errMsg ""
		if {[dict exists $summary myGamesError]} {
			set errMsg [dict get $summary myGamesError]
		} elseif {[dict exists $summary error]} {
			set errMsg [dict get $summary error]
		}
		::application::assistant::Append error "Sync failed: $errMsg"
	}
}


# ----------------------------------------------------------------------
# Startup trigger & Guided 3-Step Wizard UI.
# ----------------------------------------------------------------------

proc ::application::onboarding::maybeOpen {parent} {
	if {![shouldAutoOpen]} { return "" }
	if {[llength [info commands winfo]] && [winfo exists .application.lang]} {
		after 500 [list ::application::onboarding::maybeOpen $parent]
		return ""
	}
	return [open $parent]
}


proc ::application::onboarding::open {parent} {
	variable Options
	variable Priv
	variable mc

	package require Tk 8.5

	set dlg $parent.__onboarding__
	if {[winfo exists $dlg]} {
		wm deiconify $dlg
		raise $dlg
		return $dlg
	}

	set Priv(dialog) $dlg
	set Priv(step) 1
	set Priv(localOpened) ""
	set Priv(site) $Options(site)
	set Priv(username) $Options(username)
	set Priv(months) $Options(months)
	set Priv(downloadMaster) $Options(downloadMaster)
	set Priv(twicIssues) $Options(twicIssues)
	set Priv(rememberMe) $Options(rememberMe)
	set Priv(reviewGame) {}

	toplevel $dlg -class Scidb
	wm title $dlg $mc::Title
	if {[winfo exists $parent]} {
		wm transient $dlg [winfo toplevel $parent]
	}
	wm withdraw $dlg
	wm protocol $dlg WM_DELETE_WINDOW [namespace code Close]
	bind $dlg <Escape> [namespace code Close]

	set root [ttk::frame $dlg.root -padding {16 14 16 12}]
	pack $root -fill both -expand yes

	# --- Header & Stepper ---
	set hdr [ttk::frame $root.hdr]
	ttk::label $hdr.title -text $mc::Title -font {TkDefaultFont 13 bold}
	ttk::label $hdr.sub -text $mc::Subtitle -wraplength 540 -justify left
	pack $hdr.title -anchor w
	pack $hdr.sub -anchor w -pady {2 8}
	pack $hdr -fill x

	set stepper [ttk::frame $root.stepper]
	ttk::label $stepper.s1 -text $mc::Step1Tab -padding {8 4}
	ttk::label $stepper.sep1 -text "\u2192" -padding {4 4}
	ttk::label $stepper.s2 -text $mc::Step2Tab -padding {8 4}
	ttk::label $stepper.sep2 -text "\u2192" -padding {4 4}
	ttk::label $stepper.s3 -text $mc::Step3Tab -padding {8 4}
	pack $stepper.s1 $stepper.sep1 $stepper.s2 $stepper.sep2 $stepper.s3 -side left
	pack $stepper -fill x -pady {0 6}
	pack [ttk::separator $root.sepTop -orient horizontal] -fill x -pady {0 10}

	set Priv(stepper1) $stepper.s1
	set Priv(stepper2) $stepper.s2
	set Priv(stepper3) $stepper.s3

	# --- Content Body (swapped per step) ---
	set body [ttk::frame $root.body]
	pack $body -fill both -expand yes
	set Priv(body) $body

	BuildStep1 $body.p1
	BuildStep2 $body.p2
	BuildStep3 $body.p3

	pack [ttk::separator $root.sepBot -orient horizontal] -fill x -pady {12 8}

	# --- Footer Buttons ---
	set foot [ttk::frame $root.foot]
	ttk::button $foot.skip -text $mc::SkipBtn -command [namespace code SkipForNow]
	ttk::button $foot.next -text $mc::NextBtn -command [namespace code OnPrimaryBtn]
	ttk::button $foot.back -text $mc::BackBtn -command [namespace code OnBackBtn]
	pack $foot.skip -side left
	pack $foot.next -side right
	pack $foot.back -side right -padx {0 8}
	pack $foot -fill x

	set Priv(btnSkip) $foot.skip
	set Priv(btnBack) $foot.back
	set Priv(btnNext) $foot.next

	ShowStep 1
	update idletasks
	wm resizable $dlg no no
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
	wm deiconify $dlg
	catch { focus $Priv(usernameEntry) }
	return $dlg
}


proc ::application::onboarding::BuildStep1 {f} {
	variable Priv
	variable mc

	ttk::frame $f
	ttk::label $f.h -text $mc::Step1Heading -font {TkDefaultFont 11 bold}
	ttk::label $f.d -text $mc::Step1Desc -wraplength 540 -justify left
	pack $f.h -anchor w
	pack $f.d -anchor w -pady {2 10}

	set box [ttk::labelframe $f.online -text " Online Account " -padding {12 10}]
	set r1 [ttk::frame $box.r1]
	ttk::label $r1.lsite -text $mc::SiteLabel -width 12 -anchor w
	ttk::radiobutton $r1.lichess -text "Lichess" -value Lichess \
		-variable [namespace current]::Priv(site) -command [namespace code UpdateTokenVisibility]
	ttk::radiobutton $r1.chesscom -text "Chess.com" -value Chess.com \
		-variable [namespace current]::Priv(site) -command [namespace code UpdateTokenVisibility]
	pack $r1.lsite $r1.lichess $r1.chesscom -side left -padx {0 10}
	pack $r1 -fill x -pady {0 6}

	set r2 [ttk::frame $box.r2]
	ttk::label $r2.luser -text $mc::UsernameLabel -width 12 -anchor w
	ttk::entry $r2.user -width 24 -textvariable [namespace current]::Priv(username)
	ttk::label $r2.lmo -text $mc::MonthsLabel
	ttk::combobox $r2.mo -state readonly -width 4 -values {1 3 6 12} \
		-textvariable [namespace current]::Priv(months)
	ttk::label $r2.unit -text $mc::MonthsUnit
	pack $r2.luser -side left
	pack $r2.user -side left -fill x -expand yes -padx {0 10}
	pack $r2.lmo $r2.mo $r2.unit -side left -padx {0 4}
	pack $r2 -fill x -pady {0 6}
	set Priv(usernameEntry) $r2.user
	bind $r2.user <Return> [namespace code OnPrimaryBtn]

	set r3 [ttk::frame $box.r3]
	ttk::label $r3.ltok -text $mc::TokenLabel
	ttk::entry $r3.tok -show * -width 28 \
		-textvariable ::application::download::Options(lichess:token)
	pack $r3.ltok -side left -padx {0 6}
	pack $r3.tok -side left -fill x -expand yes
	ttk::label $box.tokhint -text $mc::TokenHint -wraplength 500 -justify left
	set Priv(tokenRow) $r3
	set Priv(tokenHint) $box.tokhint

	ttk::checkbutton $box.rem -text $mc::RememberMe \
		-variable [namespace current]::Priv(rememberMe)
	pack $box.rem -anchor w -pady {6 2}
	ttk::label $box.hint -text $mc::SkipOnlineHint -wraplength 500 -justify left
	pack $box.hint -anchor w -pady {2 0}
	pack $box -fill x -pady {0 10}

	set loc [ttk::frame $f.local]
	ttk::label $loc.lbl -text $mc::LocalOrLabel
	ttk::button $loc.btn -text $mc::OpenLocalBtn -command [namespace code OpenExistingLocal]
	ttk::label $loc.chosen -text "" -wraplength 500
	pack $loc.lbl -side left
	pack $loc.btn -side right
	pack $loc -fill x
	pack $loc.chosen -anchor w -pady {4 0}
	set Priv(localChosenLabel) $loc.chosen

	UpdateTokenVisibility
}


proc ::application::onboarding::UpdateTokenVisibility {} {
	variable Priv
	if {![info exists Priv(tokenRow)] || ![winfo exists $Priv(tokenRow)]} { return }
	if {$Priv(site) eq "Lichess"} {
		pack $Priv(tokenRow) -fill x -pady {2 0} -before [winfo parent $Priv(tokenRow)].rem
		pack $Priv(tokenHint) -anchor w -pady {1 2} -before [winfo parent $Priv(tokenRow)].rem
	} else {
		pack forget $Priv(tokenRow)
		pack forget $Priv(tokenHint)
	}
}


proc ::application::onboarding::BuildStep2 {f} {
	variable Priv
	variable mc

	ttk::frame $f
	ttk::label $f.h -text $mc::Step2Heading -font {TkDefaultFont 11 bold}
	ttk::label $f.d -text $mc::Step2Desc -wraplength 540 -justify left
	pack $f.h -anchor w
	pack $f.d -anchor w -pady {2 12}

	set box [ttk::labelframe $f.master -text " Reference Database " -padding {12 10}]
	ttk::radiobutton $box.twic -text $mc::MasterTwic -value 1 \
		-variable [namespace current]::Priv(downloadMaster) -command [namespace code UpdateMasterControls]
	pack $box.twic -anchor w -pady {0 6}

	set wrow [ttk::frame $box.weeks]
	ttk::label $wrow.lbl -text $mc::MasterWeeksLabel
	ttk::combobox $wrow.cb -state readonly -width 4 -values {1 2 4 8} \
		-textvariable [namespace current]::Priv(twicIssues)
	ttk::label $wrow.hint -text $mc::MasterWeeksHint
	pack $wrow.lbl $wrow.cb $wrow.hint -side left -padx {0 6}
	pack $wrow -anchor w -padx {22 0} -pady {0 10}
	set Priv(twicCombo) $wrow.cb

	ttk::radiobutton $box.sample -text $mc::MasterSampleOnly -value 0 \
		-variable [namespace current]::Priv(downloadMaster) -command [namespace code UpdateMasterControls]
	pack $box.sample -anchor w
	pack $box -fill x

	UpdateMasterControls
}


proc ::application::onboarding::UpdateMasterControls {} {
	variable Priv
	if {![info exists Priv(twicCombo)] || ![winfo exists $Priv(twicCombo)]} { return }
	$Priv(twicCombo) configure -state [expr {$Priv(downloadMaster) ? "readonly" : "disabled"}]
}


proc ::application::onboarding::BuildStep3 {f} {
	variable Priv
	variable mc

	ttk::frame $f
	ttk::label $f.h -text $mc::Step3RunningHeading -font {TkDefaultFont 11 bold}
	pack $f.h -anchor w -pady {0 8}
	set Priv(step3Heading) $f.h

	ttk::progressbar $f.pb -mode indeterminate -length 520
	pack $f.pb -fill x -pady {0 10}
	set Priv(progressBar) $f.pb

	set listf [ttk::labelframe $f.tasks -text " Progress " -padding {12 8}]
	foreach {key label} [list \
		profile $mc::TaskProfile \
		mygames $mc::TaskMyGames \
		master  $mc::TaskMasterDb \
		pick    $mc::TaskPickGame] {
		set row [ttk::frame $listf.r_$key]
		ttk::label $row.icon -text "\u2022" -width 3 -anchor center
		ttk::label $row.name -text $label -width 24 -anchor w
		ttk::label $row.msg -text "Pending" -wraplength 290 -justify left
		pack $row.icon -side left
		pack $row.name -side left -padx {0 8}
		pack $row.msg -side left -fill x -expand yes
		pack $row -fill x -pady 2
		set Priv(taskIcon:$key) $row.icon
		set Priv(taskMsg:$key) $row.msg
	}
	pack $listf -fill x -pady {0 10}

	# Action card shown once setup finishes
	set cta [ttk::labelframe $f.cta -text " First Step " -padding {12 10}]
	ttk::label $cta.game -text "" -wraplength 500 -justify left -font {TkDefaultFont 10 bold}
	set btns [ttk::frame $cta.btns]
	ttk::button $btns.review -text $mc::ReviewLastBtn -command [namespace code OnClickReviewLast]
	ttk::button $btns.mydb -text $mc::OpenMyDbBtn -command [namespace code OnClickOpenMyDb]
	ttk::button $btns.done -text $mc::DoneBtn -command [namespace code Close]
	pack $btns.review -side left -padx {0 8}
	pack $btns.mydb -side left -padx {0 8}
	pack $btns.done -side left
	pack $cta.game -anchor w -pady {0 8}
	pack $btns -anchor w
	set Priv(ctaFrame) $cta
	set Priv(ctaGameLabel) $cta.game
	set Priv(ctaReviewBtn) $btns.review
	set Priv(ctaMyDbBtn) $btns.mydb
}


proc ::application::onboarding::ShowStep {n} {
	variable Priv
	variable mc

	set Priv(step) $n
	foreach i {1 2 3} {
		set pane $Priv(body).p$i
		pack forget $pane
		set lbl $Priv(stepper$i)
		if {$i == $n} {
			$lbl configure -font {TkDefaultFont 10 bold} -relief sunken
		} else {
			$lbl configure -font {TkDefaultFont 10} -relief flat
		}
	}
	pack $Priv(body).p$n -fill both -expand yes

	switch -- $n {
		1 {
			$Priv(btnBack) configure -state disabled
			$Priv(btnNext) configure -state normal -text $mc::NextBtn
			$Priv(btnSkip) configure -state normal
		}
		2 {
			$Priv(btnBack) configure -state normal
			$Priv(btnNext) configure -state normal -text $mc::StartBtn
			$Priv(btnSkip) configure -state normal
		}
		3 {
			$Priv(btnBack) configure -state disabled
			$Priv(btnSkip) configure -state disabled
			if {$Priv(running)} {
				$Priv(btnNext) configure -state normal -text $mc::CancelRunBtn
			} else {
				$Priv(btnNext) configure -state normal -text $mc::CloseBtn
			}
		}
	}
}


proc ::application::onboarding::OnBackBtn {} {
	variable Priv
	if {$Priv(running)} { return }
	if {$Priv(step) > 1} { ShowStep [expr {$Priv(step) - 1}] }
}


proc ::application::onboarding::OnPrimaryBtn {} {
	variable Priv
	switch -- $Priv(step) {
		1 { ShowStep 2 }
		2 { StartWizardRun }
		3 {
			if {$Priv(running)} {
				cancel
			} else {
				Close
			}
		}
	}
}


proc ::application::onboarding::OpenExistingLocal {} {
	variable Priv
	set dlg $Priv(dialog)
	set types {
		{{Chess Databases} {.sci .si4 .si3 .cbh .cbv .pgn .pgn.gz}}
		{{All Files} {*}}
	}
	set path [tk_getOpenFile -parent $dlg -title "Open Chess Database" -filetypes $types]
	if {$path eq ""} { return }
	if {[llength [info commands ::application::database::openBase]]} {
		if {[catch { ::application::database::openBase $dlg $path yes -switchToBase 1 } err]} {
			catch { ::dialog::error -parent $dlg -message $err }
			return
		}
	}
	set Priv(localOpened) $path
	if {[info exists Priv(localChosenLabel)] && [winfo exists $Priv(localChosenLabel)]} {
		$Priv(localChosenLabel) configure -text "Opened: [file tail $path]"
	}
}


proc ::application::onboarding::StartWizardRun {} {
	variable Priv
	variable mc

	foreach key {profile mygames master pick} {
		if {[info exists Priv(taskIcon:$key)] && [winfo exists $Priv(taskIcon:$key)]} {
			$Priv(taskIcon:$key) configure -text "\u2022"
			$Priv(taskMsg:$key) configure -text "Pending"
		}
	}
	pack forget $Priv(ctaFrame)
	$Priv(step3Heading) configure -text $mc::Step3RunningHeading
	$Priv(progressBar) configure -mode indeterminate
	$Priv(progressBar) start 12

	ShowStep 3

	set spec [dict create \
		site           $Priv(site) \
		username       $Priv(username) \
		months         $Priv(months) \
		downloadMaster $Priv(downloadMaster) \
		twicIssues     $Priv(twicIssues) \
		rememberMe     $Priv(rememberMe)]

	runHeadless $spec [namespace code OnWizardDone] [namespace code OnWizardStatus]
	# Ensure Cancel button reflects running state right away
	if {$Priv(running) && [winfo exists $Priv(btnNext)]} {
		$Priv(btnNext) configure -text $mc::CancelRunBtn
	}
}


proc ::application::onboarding::OnWizardStatus {stepKey state text} {
	variable Priv
	if {$Priv(dialog) eq "" || ![winfo exists $Priv(dialog)]} { return }
	set icon "\u2022"
	switch -- $state {
		running { set icon "\u23f3" }
		done    { set icon "\u2713" }
		skipped { set icon "\u2014" }
		error   { set icon "\u2717" }
	}
	if {[info exists Priv(taskIcon:$stepKey)] && [winfo exists $Priv(taskIcon:$stepKey)]} {
		$Priv(taskIcon:$stepKey) configure -text $icon
		$Priv(taskMsg:$stepKey) configure -text $text
	}
}


proc ::application::onboarding::OnWizardDone {summary} {
	variable Priv
	variable mc

	if {$Priv(dialog) eq "" || ![winfo exists $Priv(dialog)]} { return }
	catch { $Priv(progressBar) stop }
	$Priv(progressBar) configure -mode determinate -maximum 100 -value 100

	if {[dict exists $summary cancelled] && [dict get $summary cancelled]} {
		$Priv(step3Heading) configure -text $mc::Step3CancelledHeading
		$Priv(btnBack) configure -state normal
	} elseif {[dict exists $summary ok] && [dict get $summary ok]} {
		$Priv(step3Heading) configure -text $mc::Step3DoneHeading
	} else {
		$Priv(step3Heading) configure -text $mc::Step3PartialHeading
		$Priv(btnBack) configure -state normal
	}
	$Priv(btnNext) configure -text $mc::CloseBtn -state normal

	set rg [expr {[dict exists $summary reviewGame] ? [dict get $summary reviewGame] : {}}]
	if {[dict size $rg]} {
		set prefix "Latest game ready to review:"
		if {[dict exists $rg reason] && [dict get $rg reason] eq "latest_loss"} {
			set prefix "Most recent loss ready to review:"
		}
		$Priv(ctaGameLabel) configure -text "$prefix\n[FormatGameLabel $rg]"
		$Priv(ctaReviewBtn) configure -state normal
	} else {
		$Priv(ctaGameLabel) configure -text "Your workspace is ready. Open any game or ask the Assistant anything."
		$Priv(ctaReviewBtn) configure -state disabled
	}
	set myBase [expr {[dict exists $summary myGamesBase] ? [dict get $summary myGamesBase] : ""}]
	set myTot  [expr {[dict exists $summary myGamesTotal] ? [dict get $summary myGamesTotal] : 0}]
	set hasMyDb [expr {$myBase ne "" && $myTot > 0}]
	$Priv(ctaMyDbBtn) configure -state [expr {$hasMyDb ? "normal" : "disabled"}]
	pack $Priv(ctaFrame) -fill x
}


proc ::application::onboarding::OnClickReviewLast {} {
	Close
	reviewLastGame
}


proc ::application::onboarding::OnClickOpenMyDb {} {
	variable Priv
	set b $Priv(myGamesBase)
	Close
	if {$b ne ""} { catch { ::application::database::switchToBase $b } }
	catch { ::application::switchTab database }
}


proc ::application::onboarding::SkipForNow {} {
	variable Options
	set Options(dismissed) 1
	Close
}


proc ::application::onboarding::Close {} {
	variable Priv
	if {$Priv(running)} { cancel }
	if {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)]} {
		destroy $Priv(dialog)
	}
	set Priv(dialog) {}
}


# ----------------------------------------------------------------------
# Options persistence.
# ----------------------------------------------------------------------

proc ::application::onboarding::WriteOptions {chan} {
	::options::writeItem $chan [namespace current]::Options
}

if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::application::onboarding::WriteOptions
}

# vi:set ts=3 sw=3:
