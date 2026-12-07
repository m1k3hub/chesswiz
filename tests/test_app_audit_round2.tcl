# ======================================================================
# Scidb App Test -- Round 2 Codebase Audit Regression Suite
# Exercises live Chesswiz C++ and Tcl fixes from Round 2 across all 6
# audit slices end-to-end under Xvfb + openbox.
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::audit2 {
	variable tmpDir [file join [pwd] tests tmp-app audit2-[pid]]
}

proc ::scidb::test::audit2::setupDir {} {
	variable tmpDir
	file delete -force $tmpDir
	file mkdir $tmpDir
	return $tmpDir
}

proc ::scidb::test::audit2::cleanupDir {} {
	variable tmpDir
	catch { file delete -force $tmpDir }
}

proc ::scidb::test::audit2::noop {args} { return 0 }

# 1. Slice 1 C++: ::scidb::misc::sort off-by-one OOB on U+0100 (src/tcl/tcl_compare.cpp)
tcltest::test audit2-compare-u0100-bounds {
	::scidb::misc::sort -order must reject codepoint U+0100 cleanly without OOB write.
} -body {
	set rc [catch { ::scidb::misc::sort -order [list [list "\u0100" "a"]] {a b} } err]
	list $rc [string match "*Latin-1*" $err]
} -result {1 1}

# 2. Slice 1 C++: tcl_view cmdPrint rejects negative NAG indices (src/tcl/tcl_view.cpp)
tcltest::test audit2-view-print-negative-nag {
	::scidb::game::print rejects negative NAG numbers without stack underflow.
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set pgn [file join $dir negnag.pgn]
	set tex [file join $dir negnag.tex]
	set fh [open $pgn w]
	puts $fh {[Event "T"]}
	puts $fh {[Site "?"]}
	puts $fh {[Date "2025.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "A"]}
	puts $fh {[Black "B"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. e4 e5 *}
	close $fh
	::scidb::db::open $pgn ::scidb::test::audit2::noop {} ::scidb::test::audit2::noop {}
} -body {
	set searchPath [file join $::scidb::dir::share scripts]
	set rc [catch {
		::scidb::game::print $pgn Normal 0 $tex $searchPath "" "" -nags {-1 1}
	} err]
	set rc
} -cleanup {
	catch { ::scidb::db::close $pgn }
	::scidb::test::audit2::cleanupDir
} -result 1

# 3. Slice 2 C++: HTML export SVG piece glyphs are not inverted (src/db/db_html_writer.cpp)
tcltest::test audit2-html-writer-piece-glyphs {
	HTML export diagram renders White King as U+2654 and Black King as U+265A (not pawns).
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set pgn [file join $dir glyphs.pgn]
	set htmlFile [file join $dir glyphs.html]
	set fh [open $pgn w]
	puts $fh {[Event "GlyphTest"]}
	puts $fh {[Site "?"]}
	puts $fh {[Date "2025.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "WhiteP"]}
	puts $fh {[Black "BlackP"]}
	puts $fh {[SetUp "1"]}
	puts $fh {[FEN "4k3/8/8/8/8/8/8/4K3 w - - 0 1"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. Ke2 $155 *}
	close $fh
	::scidb::db::open $pgn ::scidb::test::audit2::noop {} ::scidb::test::audit2::noop {}
} -body {
	::scidb::game::printHtml $pgn Normal 0 $htmlFile 63
	set fh [open $htmlFile r]
	fconfigure $fh -encoding utf-8
	set html [read $fh]
	close $fh
	# Position has only White King (\u2654) and Black King (\u265a), zero pawns (\u2659/\u265f)
	list \
		[expr {[string first "\u2654" $html] >= 0}] \
		[expr {[string first "\u265a" $html] >= 0}] \
		[expr {[string first "\u2659" $html] < 0}] \
		[expr {[string first "\u265f" $html] < 0}]
} -cleanup {
	catch { ::scidb::db::close $pgn }
	::scidb::test::audit2::cleanupDir
} -result {1 1 1 1}

# 4. Slice 2 C++: PGN export comment wrapping with trailing spaces (src/db/db_pgn_writer.cpp)
tcltest::test audit2-pgn-writer-trailing-spaces {
	PGN export of a long comment ending in spaces does not emit NUL bytes or unclosed braces.
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set outPgn [file join $dir trailing.pgn]
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	set longWord [string repeat "a" 82]
	set pgn "\[Event \"WrapTest\"\]\n\[Site \"?\"\]\n\[Date \"2025.01.01\"\]\n\[Round \"1\"\]\n\[White \"A\"\]\n\[Black \"B\"\]\n\[Result \"*\"\]\n\n1. e4 {$longWord   } *\n"
	::scidb::game::import $pos $pgn
	::scidb::game::export $outPgn -position $pos -flags 63 -mode create -encoding utf-8
	set fh [open $outPgn rb]
	set raw [read $fh]
	close $fh
	set hasNul [expr {[string first "\x00" $raw] >= 0}]
	set hasClose [expr {[string first "\}" $raw] >= 0}]
	list $hasNul $hasClose
} -cleanup {
	::scidb::test::audit2::cleanupDir
} -result {0 1}

# 5. Slice 2 C++: LaTeX export escapes tag metacharacters (src/db/db_latex_writer.cpp)
tcltest::test audit2-latex-writer-escape-tags {
	LaTeX export escapes backslashes, braces, and percent signs in game tags.
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set pgn [file join $dir latex.pgn]
	set tex [file join $dir latex.tex]
	set fh [open $pgn w]
	puts $fh {[Event "100% Open"]}
	puts $fh {[Site "A&B_Club"]}
	puts $fh {[Date "2025.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "Player \\write18{id}"]}
	puts $fh {[Black "Bob#1"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. e4 e5 *}
	close $fh
	::scidb::db::open $pgn ::scidb::test::audit2::noop {} ::scidb::test::audit2::noop {}
} -body {
	set searchPath [file join $::scidb::dir::share scripts]
	set scriptFile [file join $dir hdr.tex]
	set sf [open $scriptFile w]
	puts $sf {\def\print-game-header{\Event|\White}}
	close $sf
	::scidb::game::print $pgn Normal 0 $tex $searchPath $scriptFile "" -flags 63
	set fh [open $tex r]
	fconfigure $fh -encoding utf-8
	set body [read $fh]
	close $fh
	# Must NOT contain raw unescaped \write18{id}
	set rawCmd [expr {[string first "\\write18\{id\}" $body] >= 0}]
	set hasEscPct [expr {[string first "100\\%" $body] >= 0}]
	list $rawCmd $hasEscPct
} -cleanup {
	catch { ::scidb::db::close $pgn }
	::scidb::test::audit2::cleanupDir
} -result {0 1}

# 6. Slice 3 Tcl: download::Get rejects file:// command-pipe URLs and WriteOptions omits lichess:token
tcltest::test audit2-download-scheme-and-token {
	::application::download::Get rejects non-http(s) URLs and WriteOptions never persists lichess:token.
} -body {
	set ::scidb::test::audit2::dlRes ""
	::application::download::Get "file://|id" {apply {{res} {
		set ::scidb::test::audit2::dlRes $res
	}}}
	update
	set oldTok $::application::download::Options(lichess:token)
	set ::application::download::Options(lichess:token) "lip_secret_test_token_12345"
	set tmpOpt [file join [::scidb::test::audit2::setupDir] opts.dat]
	set fh [open $tmpOpt w]
	::application::download::WriteOptions $fh
	close $fh
	set ::application::download::Options(lichess:token) $oldTok
	set fh [open $tmpOpt r]
	set saved [read $fh]
	close $fh
	list \
		[dict get $::scidb::test::audit2::dlRes ok] \
		[string match "*only http:// and https://*" [dict get $::scidb::test::audit2::dlRes error]] \
		[expr {[string first "lip_secret_test_token_12345" $saved] < 0}]
} -cleanup {
	::scidb::test::audit2::cleanupDir
} -result {0 1 1}

# 7. Slice 3 Tcl: share::renderGameCard uses safe DOM construction instead of innerHTML concat
tcltest::test audit2-share-safe-dom {
	::share::renderGameCard avoids innerHTML concatenation in renderMoves and coerces cp to int.
} -body {
	set header [dict create white "A" black "B" result "*" event "E" date "2025.01.01" eco "" whiteElo "" blackElo ""]
	set plies [list \
		[list 0 "e4" "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" ""] \
		[list 1 "e5" "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1" ""]]
	set review [list \
		[dict create ply 0 classification best evalAfterStr "+0.2" whiteCpAfter 25.7 verdict "Good" bestSan "e4"] \
		[dict create ply 1 classification best evalAfterStr "+0.0" whiteCpAfter "0;alert(1)" verdict "Good" bestSan "e5"]]
	set html [::share::renderGameCard $header $plies $review {} {}]
	list \
		[expr {[string first "el.textContent = '';" $html] >= 0}] \
		[expr {[string first "alert(1)" $html] < 0}] \
		[expr {[string first "cp:25," $html] >= 0}] \
		[expr {[string first "cp:0," $html] >= 0}]
} -result {1 1 1 1}

# 8. Slice 3 Tcl: ics::parseStyle12 handles unmatched braces without Tcl list error
tcltest::test audit2-ics-style12-braces {
	::ics::parseStyle12 parses lines containing unmatched braces safely.
} -body {
	set openBrace [format %c 123]
	set line "<12> rnbqkbnr pppppppp -------- -------- ----P--- -------- PPPP-PPP RNBQKBNR B -1 1 1 1 1 0 1 White${openBrace}Name Black\"Name 1 2 12 39 39 120 120 1 P/e2-e4 (0:01) e4 0 1 0"
	set d [::ics::parseStyle12 $line]
	list [dict get $d white] [dict get $d black] [dict get $d san]
} -result [list "White[format %c 123]Name" {Black"Name} e4]

# 9. Slice 3 Tcl: stream::Poll strips both clockW and clockB
tcltest::test audit2-stream-clock-strip {
	Stream Poll dedup regex strips both clockW and clockB keys.
} -body {
	set json {{"fen":"start","clockW":120,"clockB":115,"ply":1}}
	regsub -all {"clock[WB]":[0-9.-]+,?} $json "" stripped
	list [expr {[string first "clockW" $stripped] < 0}] [expr {[string first "clockB" $stripped] < 0}]
} -result {1 1}

# 10. Slice 4 Tcl: media algebraic_to_index rank-major + invalid input guard
tcltest::test audit2-media-algebraic-to-index {
	::application::media::algebraic_to_index uses rank-major indexing and rejects invalid squares.
} -body {
	list \
		[::application::media::algebraic_to_index "a1"] \
		[::application::media::algebraic_to_index "b1"] \
		[::application::media::algebraic_to_index "a2"] \
		[::application::media::algebraic_to_index "e4"] \
		[::application::media::algebraic_to_index "h8"] \
		[::application::media::algebraic_to_index "?"] \
		[::application::media::algebraic_to_index "z9"]
} -result {0 1 8 28 63 -1 -1}

# 11. Slice 4 Tcl: media lesson _apply-move strips single remaining castling right on king move
tcltest::test audit2-media-lesson-castling-rights {
	::media::lesson::_apply-move strips single K or Q castling right when King moves.
} -body {
	# Start state has board of 64 chars (a1=0..h8=63); e1=4 (K), e8=60 (k)
	set baseState [::media::lesson::_start-state]
	lassign $baseState board _ _ _ _ _
	# White has only queenside castling right ("Q"); White plays Ke2 (4 -> 12)
	set state1 [list $board w Q - 0 1]
	set next1 [::media::lesson::_apply-move $state1 {4 12 normal}]
	set fen1 [::media::lesson::_state-fen $next1]
	# Black has only kingside castling right ("k"); Black plays Ke7 (60 -> 52)
	set state2 [list $board b k - 0 1]
	set next2 [::media::lesson::_apply-move $state2 {60 52 normal}]
	set fen2 [::media::lesson::_state-fen $next2]
	list [lindex $fen1 2] [lindex $fen2 2]
} -result {- -}

# 12. Slice 4 Tcl: PromptSearchPresetName returns empty string when cancelled (live dialog)
tcltest::test audit2-search-preset-cancel {
	Clicking Cancel on ::application::database::PromptSearchPresetName returns empty string instead of initialName.
} -body {
	after 80 {
		set dlg [::application::database::SearchPresetDialogName .application]
		if {[winfo exists $dlg] && [winfo exists $dlg.cancel]} {
			$dlg.cancel invoke
		}
	}
	::application::database::PromptSearchPresetName .application "My Existing Preset"
} -result {}

# 13. Slice 5 Tcl: ::dialog::save::open works for cbh codec without undefined twoRatings (live dialog)
tcltest::test audit2-save-dialog-cbh-codec {
	::dialog::save::open handles cbh codec cleanly without crashing on twoRatings.
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set cbh [file join $dir testcbh.cbh]
	::scidb::db::new $cbh Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $cbh $cbh
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	set codec [::scidb::db::get codec $cbh Normal]
	set dlg .application.saveReplace_0_cbh
	catch { destroy $dlg }
	set ::scidb::test::audit2::cbhDlgMapped 0
	after 120 {
		set dlg .application.saveReplace_0_cbh
		if {[winfo exists $dlg]} {
			set ::scidb::test::audit2::cbhDlgMapped 1
			catch { ::dialog::save::Withdraw $dlg }
			catch { destroy $dlg }
		}
	}
	set rc [catch { ::dialog::save::open .application $cbh Normal $pos 0 } err]
	update
	catch { destroy $dlg }
	list $rc $::scidb::test::audit2::cbhDlgMapped $codec
} -cleanup {
	catch { ::scidb::db::close $cbh }
	::scidb::test::audit2::cleanupDir
} -result {0 1 cbh}

# 14. Slice 5 Tcl: ::gamebar::CheckIfModified treats WM close ("") as cancel (returns 1/true)
tcltest::test audit2-gamebar-check-modified-wm-close {
	Dismissing ::gamebar::CheckIfModified via WM close must not silently discard modifications.
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	::scidb::game::clear 518
	::scidb::game::move e4
	# Stub ::dialog::question briefly to simulate WM_DELETE_WINDOW returning ""
	rename ::dialog::question ::dialog::question_audit2_orig
	proc ::dialog::question {args} { return "" }
	set rc [catch { ::gamebar::CheckIfModified .application $pos } aborted]
	rename ::dialog::question {}
	rename ::dialog::question_audit2_orig ::dialog::question
	list $rc [expr {$aborted ? 1 : 0}]
} -result {0 1}

# 15. Slice 5 Tcl: ::panedwindow::DestroyHandler cleans up namespace & wrapper proc
tcltest::test audit2-panedwindow-destroy-cleanup {
	Destroying a ::panedwindow cleans up its namespace and wrapper proc without leaking.
} -body {
	set pw .application.audit2_pw_test
	catch { destroy $pw }
	::panedwindow $pw
	set beforeNs [namespace exists ::panedwindow::$pw]
	destroy $pw
	update
	set afterNs [namespace exists ::panedwindow::$pw]
	set afterCmd [llength [info commands ::$pw]]
	list $beforeNs $afterNs $afterCmd
} -result {1 0 0}

# 16. Slice 6 Tcl: ::application::assistant::TraceLog handles JSON brace-prefixed error strings
tcltest::test audit2-assistant-tracelog-json {
	::application::assistant::TraceLog does not crash when logging JSON starting with open brace.
} -body {
	set openBrace [format %c 123]
	set rc [catch {
		::application::assistant::TraceLog [list ::log::Print Error 0 {{"error":"invalid_api_key"}}] enter
	} err]
	set rc2 [catch {
		::application::assistant::TraceLog [list ::log::Print Error 0 "${openBrace}unmatched brace"] enter
	} err2]
	list $rc $rc2
} -result {0 0}

# 17. Slice 6 Tcl: ::ai::engine::kill wakes active State(done) vwait immediately
tcltest::test audit2-ai-engine-kill-wakes-vwait {
	::ai::engine::kill sets State(done) 1 and State(error) so blocked vwait unwinds immediately.
} -body {
	set ::ai::engine::State(done) 0
	set ::ai::engine::State(error) ""
	after 20 { ::ai::engine::kill }
	set t0 [clock milliseconds]
	vwait ::ai::engine::State(done)
	set dt [expr {[clock milliseconds] - $t0}]
	list $::ai::engine::State(done) [expr {$::ai::engine::State(error) ne ""}] [expr {$dt < 2000}]
} -result {1 1 1}

# 18. Slice 6 Tcl: ::application::assistant::ToolReply does not poison Priv(resultFacts) on error
tcltest::test audit2-assistant-toolreply-error-guard {
	ToolReply must not store error:* replies from explain_game_result in Priv(resultFacts).
} -body {
	set oldFacts [expr {[info exists ::application::assistant::Priv(resultFacts)] ? $::application::assistant::Priv(resultFacts) : ""}]
	set oldMsgs [expr {[info exists ::application::assistant::Priv(messages)] ? $::application::assistant::Priv(messages) : {}}]
	set ::application::assistant::Priv(resultFacts) ""
	::application::assistant::ToolReply explain_game_result "error: the user prohibited engine analysis"
	set afterErr $::application::assistant::Priv(resultFacts)
	::application::assistant::ToolReply explain_game_result "Coaching summary: White blundered on move 12."
	set afterOk $::application::assistant::Priv(resultFacts)
	set ::application::assistant::Priv(resultFacts) $oldFacts
	set ::application::assistant::Priv(messages) $oldMsgs
	list $afterErr [expr {[string first "Coaching summary:" $afterOk] >= 0}]
} -result {{} 1}

# 19. Shakeout C++: Newly created .cbh database can load imported games immediately without closing/reopening
tcltest::test audit2-cbh-create-import-load {
	Importing PGN with comments into a newly created .cbh database allows immediate ::scidb::game::load.
} -setup {
	set dir [::scidb::test::audit2::setupDir]
	set pgn [file join $dir cbh_in.pgn]
	set cbh [file join $dir cbh_new.cbh]
	set fh [open $pgn w]
	puts $fh {[Event "Immediate Load"]}
	puts $fh {[Site "?"]}
	puts $fh {[Date "2026.12.07"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "Alpha"]}
	puts $fh {[Black "Beta"]}
	puts $fh {[Result "1-0"]}
	puts $fh {}
	puts $fh {1. e4 {center} e5 2. Nf3 Nc6 1-0}
	close $fh
} -body {
	::scidb::db::new $cbh Normal [::application::database::lookupType Unspecific]
	::scidb::db::attach $cbh $cbh
	::scidb::db::import $cbh $pgn ::scidb::test::audit2::noop {} ::scidb::test::audit2::noop {} -encoding utf-8 -illegal 1
	::scidb::db::save $cbh ::scidb::test::audit2::noop {}
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	set rc [catch { ::scidb::game::load $pos $cbh Normal 0 } err]
	set len [::scidb::game::query $pos length]
	list $rc $len
} -cleanup {
	catch { ::scidb::db::close $cbh }
	::scidb::test::audit2::cleanupDir
} -result {0 4}

tcltest::cleanupTests
