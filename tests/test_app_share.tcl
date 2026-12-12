# ======================================================================
# Scidb App Test — Interactive HTML Game Card, Update Checker & Diagnostics
# (tcl/app-share.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::share {
	variable Dir [file join [file dirname [file normalize [info script]]] tmp-app share_[pid]]
}

tcltest::test share-compare-versions {compareVersions orders semver and pre-release tags accurately} -body {
	list \
		[::share::compareVersions "1.0.0-beta.3" "1.0.0-beta.4"] \
		[::share::compareVersions "1.0.0-beta.3" "v1.0.0"] \
		[::share::compareVersions "1.0.0" "1.0.0"] \
		[::share::compareVersions "1.0.1" "1.0.0"] \
		[::share::compareVersions "1.0.0-alpha.2" "1.0.0-beta.1"] \
		[::share::compareVersions "1.0.0-beta.9" "1.0.0-rc.1"]
} -result {-1 -1 0 1 -1 -1}

tcltest::test share-parse-release-json {parseReleaseJson extracts newest tag, name, and html_url} -body {
	set json {[{"tag_name":"v1.0.0-beta.4","name":"Chesswiz 1.0 beta 4","html_url":"https://github.com/m1k3hub/chesswiz/releases/tag/v1.0.0-beta.4"}]}
	set d [::share::parseReleaseJson $json]
	list [dict get $d tag] [dict get $d name] [string match "https://github.com/*" [dict get $d url]]
} -result {v1.0.0-beta.4 {Chesswiz 1.0 beta 4} 1}

tcltest::test share-sanitize-diagnostics {sanitizeDiagnostics scrubs HOME paths and API token patterns} -body {
	set sample "path=$::env(HOME)/secret key1=sk-abc1234567890 key2=ghp_1234567890abcdef key3=lip_abcdef123456 key4=AIzaSyAbCdEfGhIjKlMn"
	set clean [::share::sanitizeDiagnostics $sample]
	list \
		[expr {[string first $::env(HOME) $clean] < 0}] \
		[expr {[string first "sk-abc" $clean] < 0}] \
		[expr {[string first "ghp_123" $clean] < 0}] \
		[expr {[string first "lip_abc" $clean] < 0}] \
		[expr {[string first "AIzaSy" $clean] < 0}] \
		[expr {[regexp -all {\[REDACTED\]} $clean] == 4}]
} -result {1 1 1 1 1 1}

tcltest::test share-export-game-card {exportGameCard writes a standalone interactive HTML game card with eval graph & accuracy} -body {
	file mkdir $::scidb::test::share::Dir
	set startFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
	lassign [::gamereview::sanFactsInFen e4 $startFen] _ f1
	lassign [::gamereview::sanFactsInFen e5 $f1] _ f2
	set plies [list [list k1 e4 $startFen] [list k2 e5 $f1]]
	set header [dict create white "Player <A>" black "Player & B" result "1-0" event "Club Open" date "2026.12.03" eco "C20"]
	set rev [list \
		[dict create ply 0 classification Best evalAfterStr "+0.3" whiteCpAfter 30 verdict "1. e4 — Top move." bestSan e4] \
		[dict create ply 1 classification Inaccuracy evalAfterStr "+0.8" whiteCpAfter 80 verdict "1... e5?!" bestSan c5]]
	set sum [dict create whiteAccuracy 96.2 blackAccuracy 84.5]

	set out [file join $::scidb::test::share::Dir card.html]
	::share::exportGameCard $out $header $plies $rev $sum
	set fh [open $out r]
	fconfigure $fh -encoding utf-8
	set html [read $fh]
	close $fh
	file delete -force $::scidb::test::share::Dir
	list \
		[string match "*<!doctype html>*" $html] \
		[string match "*Player &lt;A&gt;*" $html] \
		[string match "*Player &amp; B*" $html] \
		[string match "*96.2%*" $html] \
		[string match "*84.5%*" $html] \
		[string match "*const HAS_EVAL = true;*" $html] \
		[string match "*chesswizapp.com*" $html]
} -result {1 1 1 1 1 1 1}

tcltest::test share-update-checker-dialog {checkUpdates detects newer release cleanly with stubbed transport} -body {
	proc ::scidb::test::share::stubNewer {url cb} {
		set body {[{"tag_name":"v1.1.0","name":"Chesswiz 1.1.0","html_url":"https://github.com/m1k3hub/chesswiz/releases/tag/v1.1.0"}]}
		{*}$cb [dict create ok 1 code 200 data $body]
	}
	set dlg [::share::checkUpdates .application -getCmd ::scidb::test::share::stubNewer]
	update
	after 30
	update
	set status [$::share::Priv(statusLbl) cget -text]
	set dlState [$::share::Priv(dlBtn) cget -state]
	destroy $dlg
	list [string match "*v1.1.0*" $status] [expr {$dlState eq "normal"}]
} -result {1 1}

tcltest::test share-menu-and-tier0 {share actions, capability, and Assistant Tier-0 commands are wired} -body {
	set h1 [dict exists $::action::Registry menu.file.share_card]
	set h2 [dict exists $::action::Registry menu.help.check_updates]
	set h3 [dict exists $::action::Registry menu.help.copy_diagnostics]
	set cap [::capability::present share]
	set m1 [::application::assistant::MatchLocalTier0 "share game card"]
	set m2 [::application::assistant::MatchLocalTier0 "check for updates"]
	list $h1 $h2 $h3 $cap \
		[dict get $m1 kind]:[dict get $m1 action] \
		[dict get $m2 kind]:[dict get $m2 action]
} -result {1 1 1 1 share:card share:updates}

tcltest::test share-build-and-publish-card {buildCardPayload and publishGameCard serialize JSON and handle stubbed Cloudflare reply} -body {
	set startFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
	lassign [::gamereview::sanFactsInFen e4 $startFen] _ f1
	set plies [list [list k1 e4 $startFen] [list k2 c6 $f1]]
	set header [dict create white "Alice" black "Bob" result "1-0" event "Blitz" date "2026.12.04" eco "B10"]
	set rev [list [dict create ply 0 classification Best evalAfterStr "+0.3" whiteCpAfter 30 verdict "1. e4" bestSan e4]]
	set sum [dict create whiteAccuracy 95.0 blackAccuracy 88.2]
	set json [::share::buildCardPayload $header $plies $rev $sum]

	set ::scidb::test::share::pubGot {}
	proc ::scidb::test::share::stubPost {url body cb} {
		set ::scidb::test::share::postedUrl $url
		set ::scidb::test::share::postedBody $body
		{*}$cb [dict create ok 1 code 201 data {{"ok":true,"id":"AbCdEf1234","url":"https://chesswizapp.com/c/AbCdEf1234"}} error ""]
	}
	proc ::scidb::test::share::onPubDone {res} {
		set ::scidb::test::share::pubGot $res
	}
	set savedNI [::dialog::nonInteractive]
	::dialog::nonInteractive 1
	::share::publishGameCard .application $header $plies $rev $sum \
		-confirm 0 -postCmd ::scidb::test::share::stubPost -doneCmd ::scidb::test::share::onPubDone
	update
	after 30
	update
	::dialog::nonInteractive $savedNI
	list \
		[string match {*"white":"Alice"*} $json] \
		[string match {*"whiteAccuracy":95.0*} $json] \
		[expr {$::scidb::test::share::postedUrl eq "https://chesswizapp.com/api/cards"}] \
		[dict get $::scidb::test::share::pubGot ok] \
		[dict get $::scidb::test::share::pubGot url]
} -result {1 1 1 1 https://chesswizapp.com/c/AbCdEf1234}

tcltest::test about-dialog-precise-version {About Chesswiz shows exact release version, git commit, and build date consistently} -body {
	set info [::info::versionSummary]
	set rel [dict get $info release]
	::info::openDialog .application
	update
	set dlg .application.infoDialog
	set exists [winfo exists $dlg]
	set sysText [$dlg.top.nb.tabSystem.f.t get 1.0 end]
	set hasCopy [winfo exists $dlg.copy]
	destroy $dlg
	list \
		$exists \
		$hasCopy \
		[expr {$rel eq $::share::CurrentVersion}] \
		[regexp {^\d+\.\d+\.\d+} $rel] \
		[expr {[string first $rel $sysText] >= 0}] \
		[expr {[string first [dict get $info gitSha] [dict get $info detail]] >= 0}]
} -result {1 1 1 1 1 1}

tcltest::test share-json-escape-xss-and-controls {JsonEscape prevents script breakout and escapes JSON control characters} -body {
	set escaped [::share::JsonEscape "</script><!--\b\f\x00\x01\u2028\u2029"]
	file mkdir $::scidb::test::share::Dir
	set startFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
	lassign [::gamereview::sanFactsInFen e4 $startFen] _ f1
	set plies [list [list k1 e4 $startFen]]
	set header [dict create white {Evil</script><img src=x>} black {Bob<!--x} result "1-0" event "Test" date "2026.12.12" eco "B00"]
	set rev [list [dict create ply 0 classification Best evalAfterStr "+0.3" whiteCpAfter 30 verdict {Evil</script><img src=x>} bestSan e4]]
	set out [file join $::scidb::test::share::Dir card_xss.html]
	::share::exportGameCard $out $header $plies $rev {}
	set fh [open $out r]
	fconfigure $fh -encoding utf-8
	set html [read $fh]
	close $fh
	file delete -force $::scidb::test::share::Dir
	list \
		[expr {[string first "</script>" $escaped] < 0}] \
		[expr {[string first {<\/script>} $escaped] >= 0}] \
		[expr {[string first {\u003c!--} $escaped] >= 0}] \
		[expr {[string first {\b\f\u0000\u0001\u2028\u2029} $escaped] >= 0}] \
		[expr {[string first {Evil</script>} $html] < 0}] \
		[expr {[string first {Evil<\/script>} $html] >= 0}]
} -result {1 1 1 1 1 1}

tcltest::cleanupTests
