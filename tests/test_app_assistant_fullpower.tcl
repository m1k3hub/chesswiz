# ======================================================================
# Scidb App Test — Full-Power Assistant Mode & Tournament Search/Download
# (tcl/app-assistant-loop.tcl, tcl/app-assistant-ai.tcl, tcl/app-download-games.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

tcltest::test fullpower-default-mode {StrictBounds defaults to 0 (full-power coaching & operator mode)} -body {
	set ::application::assistant::StrictBounds
} -result {0}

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
