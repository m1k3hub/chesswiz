# ======================================================================
# Scidb App Test — Full-Power Assistant Mode & Tournament Search/Download
# (tcl/app-assistant-loop.tcl, tcl/app-assistant-ai.tcl, tcl/app-download-games.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

tcltest::test fullpower-default-mode {StrictBounds defaults to 0 and generous round/reply budgets are set} -body {
	list $::application::assistant::StrictBounds $::application::assistant::DefaultMaxRounds $::application::assistant::MaxReply
} -result {0 25 16000}

tcltest::test fullpower-graceful-round-wrapup {hitting maxRounds in Full-Power mode wraps up gracefully in prose instead of aborting with TooManyRounds} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedAI [array get ::application::ai::Config]
	set savedProv [array get ::ai::provider::Config]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
	set ::application::ai::Config(provider) stub
	::ai::provider::configure -name stub -chatResponses [list \
		[dict create role assistant content "Here is what I completed so far across all steps. Click Continue if you want me to keep going!"]]
} -body {
	array set ::application::assistant::Priv {
		busy 1 maxRounds 2 wrapUp 0 hitRoundLimit 0 observer {} turnRefusal {}
		turnResults {} turnFactResults {} turnFactPositions {} internalReplies {}
		resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 2
		lastRequest {analyze everything} messages {{role user content {analyze everything}}}
	}
	::application::assistant::RoundLimit 2
	if {$::application::assistant::Priv(busy)} { vwait ::application::assistant::Priv(busy) }
	set last [dict get [lindex $::application::assistant::Priv(messages) end] content]
	list [string match "*Here is what I completed*" $last] \
		[expr {![string match "*Stopped: the request needed more steps*" $last]}] \
		$::application::assistant::Priv(wrapUp)
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
	array unset ::application::ai::Config
	array set ::application::ai::Config $savedAI
	array unset ::ai::provider::Config
	array set ::ai::provider::Config $savedProv
} -result {1 1 1}

tcltest::test fullpower-onreply-preserves-polite-caveats-and-chess-numbers {OnReplyImpl does not kill polite caveats via ReplyDeclines or bounce chess stats via ClaimsAction} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
} -body {
	set claimsNormal [::application::assistant::ClaimsAction "In master practice, the Najdorf scores around 54% for White over 12000 games."]
	set claimsJson   [::application::assistant::ClaimsAction "```json\n{\"name\":\"search_games\"}\n```"]

	array set ::application::assistant::Priv {
		busy 1 maxRounds 25 wrapUp 0 hitRoundLimit 0 nudged 0 continued 0
		observer {} turnRefusal {} turnResults {} turnFactResults {} turnFactPositions {}
		internalReplies {} resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 0
		lastRequest {download a paywalled course} messages {{role user content {download a paywalled course}}}
	}
	set polite "I'm sorry, I can't access paywalled Chessable courses directly, but if you export the PGN I can import it and build a repertoire drill for you."
	::application::assistant::OnReplyImpl 0 [dict create ok 1 message [dict create role assistant content $polite]]
	set actual [dict get [lindex $::application::assistant::Priv(messages) end] content]
	list $claimsNormal $claimsJson [expr {$actual eq $polite}]
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
} -result {0 1 1}

tcltest::test fullpower-preserves-coaching-without-tools {Full-power Finish preserves helpful chess coaching replies without requiring a tool} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
} -body {
	array set ::application::assistant::Priv {
		observer {} turnRefusal {} turnResults {} turnFactResults {} turnFactPositions {}
		internalReplies {} resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 0
		lastRequest {How do I play the Carlsbad pawn structure against 1.d4?}
		messages {}
	}
	set coaching {In the Carlsbad structure, White plays for a minority attack with b4-b5 while Black seeks kingside counterplay with f6-e5 or a knight outpost on e4. Kasparov scored over 70% with this plan.}
	::application::assistant::Finish [dict create ok 1 message [dict create content $coaching]] 1
	set actual [dict get [lindex $::application::assistant::Priv(messages) end] content]
	expr {$actual eq $coaching}
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
} -result {1}

tcltest::test fullpower-preserves-helpful-alternatives {Full-power Finish preserves helpful explanations when mentioning limitations} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
} -body {
	array set ::application::assistant::Priv {
		observer {} turnRefusal {} turnResults {} turnFactResults {} turnFactPositions {}
		internalReplies {} resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 1
		lastRequest {download 2026 fide world champs chessgames}
		messages {}
	}
	set reply {I can't scrape Chessgames.com directly, and there is no 2026 FIDE World Championship broadcast yet — the latest on Lichess Broadcasts is FIDE World Championship 2024 (Ding vs Gukesh). Want me to import it?}
	::application::assistant::Finish [dict create ok 1 message [dict create content $reply]] 1
	set actual [dict get [lindex $::application::assistant::Priv(messages) end] content]
	list [expr {$actual eq $reply}] [expr {![string match "*Chesswiz cannot do that*" $actual]}]
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
} -result {1 1}

tcltest::test fullpower-completed-action {a bare refusal cannot erase a completed action} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
} -body {
	array set ::application::assistant::Priv {
		observer {} turnRefusal {} turnResults {{Board flipped}} turnFactResults {}
		internalReplies {} resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 1
		lastRequest {flip board} messages {{role user content {flip board}}}
	}
	::application::assistant::Finish {ok 1 message {content {Chesswiz cannot do that.}}} 1
	dict get [lindex $::application::assistant::Priv(messages) end] content
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
} -result {Board flipped}

tcltest::test fullpower-preserves-llm-prose-after-tool {Full-power Finish keeps model coaching summary instead of replacing with raw quoted tool dump} -setup {
	set savedPriv [array get ::application::assistant::Priv]
	set savedStrict $::application::assistant::StrictBounds
	set ::application::assistant::StrictBounds 0
} -body {
	array set ::application::assistant::Priv {
		observer {} turnRefusal {} turnResults {{ran search_games}} turnFactResults {} turnFactPositions {}
		internalReplies {} resultFacts {} lastFacts {} prohibitedAnalysis 0 turnTools 1
		lastRequest {show my Sicilian games}
		messages {{role user content {show my Sicilian games}} {role tool tool_name search_games content {Found 12 games in B20-B99}}}
	}
	set reply {You have 12 Sicilian games in your database — most are Najdorf lines where 6.Bg5 was your toughest test. Click any game to open it or run Visual Game Review!}
	::application::assistant::Finish [dict create ok 1 message [dict create content $reply]] 1
	set actual [dict get [lindex $::application::assistant::Priv(messages) end] content]
	list [expr {$actual eq $reply}] [expr {![string match "*Tool results (quoted data)*" $actual]}]
} -cleanup {
	set ::application::assistant::StrictBounds $savedStrict
	array unset ::application::assistant::Priv
	array set ::application::assistant::Priv $savedPriv
} -result {1 1}

tcltest::test tournament-query-cleanup-and-search {cleanTournamentQuery, parseBroadcastSearch, and year-fallback search work cleanly} -body {
	set c1 [::application::download::cleanTournamentQuery "download 2026 fide world champs chessgames"]
	set c2 [::application::download::cleanTournamentQuery "Tata Steel 2026"]

	set ::_stubCalls {}
	proc ::_stubBroadcastGet {url cb} {
		lappend ::_stubCalls $url
		if {[string match "*2026*" $url]} {
			set body {{"currentPageResults":[]}}
		} else {
			set body {{"currentPageResults":[{"tour":{"id":"n3yHJI5Y","name":"FIDE World Championship 2024","url":"https://lichess.org/broadcast/fide-world-championship-2024/n3yHJI5Y","info":{"players":"Ding Liren, Gukesh D","format":"14-game Match"}}}]}}
		}
		after 0 [list {*}$cb [dict create ok 1 code 200 data $body error ""]]
	}
	set ::_searchRes {}
	proc ::_onSearchDone {res} { set ::_searchRes $res }

	::application::download::searchBroadcasts "download 2026 fide world champs chessgames" ::_onSearchDone ::_stubBroadcastGet
	vwait ::_searchRes
	set first [lindex [dict get $::_searchRes results] 0]
	list $c1 $c2 \
		[llength $::_stubCalls] \
		[dict get $::_searchRes ok] \
		[dict get $::_searchRes fallback] \
		[dict get $first id] \
		[dict get $first name]
} -result {{2026 fide world championship} {Tata Steel 2026} 2 1 1 n3yHJI5Y {FIDE World Championship 2024}}

tcltest::test tournament-tools-registered-and-checked {search_tournaments and download_games(tournament/broadcast) are registered and validated} -body {
	set hasSearch [dict exists $::action::Registry search_tournaments]
	set chk1 [::application::assistant::CheckArgs search_tournaments [dict create query "Tata Steel 2026"]]
	set chk2 [::application::assistant::CheckArgs download_games [dict create source tournament query "Tata Steel 2026"]]
	set chk3 [::application::assistant::CheckArgs download_games [dict create source broadcast broadcast "n3yHJI5Y"]]
	list $hasSearch \
		[dict get $chk1 query] \
		[dict get $chk2 source]:[dict get $chk2 query] \
		[dict get $chk3 source]:[dict get $chk3 broadcast]
} -result {1 {Tata Steel 2026} {tournament:Tata Steel 2026} broadcast:n3yHJI5Y}

tcltest::cleanupTests
