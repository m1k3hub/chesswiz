# ======================================================================
# Scidb App Test -- Round 3 Codebase Audit Regression Suite
# Exercises live Chesswiz C++ and Tcl fixes from Round 3 end-to-end
# under Xvfb + openbox.
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

namespace eval ::scidb::test::audit3 {
	variable tmpDir [file join [pwd] tests tmp-app audit3-[pid]]
	variable pwned 0
	variable pollId ""
}

proc ::scidb::test::audit3::cancelPoll {} {
	variable pollId
	if {$pollId ne ""} {
		catch { after cancel $pollId }
		set pollId ""
	}
}

proc ::scidb::test::audit3::whenReady {condScript actionScript {timeoutMs 3000}} {
	variable pollId
	cancelPoll
	set deadline [expr {[clock milliseconds] + $timeoutMs}]
	set step [list apply {{cond action deadline self} {
		set ::scidb::test::audit3::pollId ""
		if {[uplevel #0 $cond]} {
			uplevel #0 $action
		} elseif {[clock milliseconds] < $deadline} {
			set ::scidb::test::audit3::pollId [after 20 [list {*}$self $cond $action $deadline $self]]
		} else {
			uplevel #0 $action
		}
	}}]
	set pollId [after 20 [list {*}$step $condScript $actionScript $deadline $step]]
}

proc ::scidb::test::audit3::makePngChunk {type data} {
	set body "${type}${data}"
	set crc [zlib crc32 $body]
	return [binary format Ia*I [string length $data] $body $crc]
}

proc ::scidb::test::audit3::setupDir {} {
	variable tmpDir
	file delete -force $tmpDir
	file mkdir $tmpDir
	return $tmpDir
}

proc ::scidb::test::audit3::cleanupDir {} {
	variable tmpDir
	catch { file delete -force $tmpDir }
}

proc ::scidb::test::audit3::noop {args} { return 0 }

proc ::scidb::test::audit3::pwn {args} {
	variable pwned
	incr pwned
	return "pwned"
}

# 1. C++ Tk misc + Tk image safety (tk_misc.cpp, tk_image.cpp)
tcltest::test audit3-cpp-tk-misc-and-image {
	::scidb::tk::misc rejects missing/unknown subcommands without OOB;
	::scidb::tk::image handles in-place disable, lighten alpha=1.0, tiny shadow, and mismatched blur.
} -body {
	set rcNoArg [catch { ::scidb::tk::misc } errNoArg]
	set rcBad   [catch { ::scidb::tk::misc bogus_subcmd_xyz } errBad]

	set p1 [image create photo -width 3 -height 3]
	$p1 put {#336699 #6699cc #99ccff} -to 0 0 3 3
	set p2 [image create photo -width 2 -height 2]
	$p2 put {#112233 #445566} -to 0 0 2 2
	set pFmt [image create photo __audit3_%s%n__ -width 4 -height 4]
	$pFmt put {#aabbcc} -to 0 0 4 4

	# In-place disable previously freed srcBlock before memcpy (heap UAF)
	::scidb::tk::image disable $p1 $p1 128
	# Lighten with alpha=1.0 previously divided by opacity=0 (SIGFPE)
	::scidb::tk::image lighten 1.0 $p1
	# Shadow on 2x2 photo previously wrote OOB (Rows=8, Cols=5)
	::scidb::tk::image shadow 0.5 x $p2
	::scidb::tk::image shadow 0.5 y $p2
	# Blur mismatch previously omitted subcmd arg -> format string bug
	set rcBlur [catch { ::scidb::tk::image blur 1 $pFmt $p2 } errBlur]
	# Boost on fully transparent (maxval == 0) photo must not divide by zero
	set pZero [image create photo -width 2 -height 2]
	::scidb::tk::image boost 0.1 0.9 $pZero
	# Smear rejects extra trailing arguments
	set rcSmearExtra [catch { ::scidb::tk::image smear 1 $p1 $p1 extra }]

	set pixel [$p1 get 0 0]
	image delete $p1 $p2 $pFmt $pZero

	list $rcNoArg $rcBad $rcBlur [expr {[string first "same dimensions" $errBlur] >= 0}] $rcSmearExtra $pixel
} -result {1 1 1 1 1 {255 255 255}}

# 2. C++ JPEG/PNG malformed inputs (jpeg_decoder.cpp, jpeg_stream.cpp, tk_jpeg.cpp, tk_png.cpp)
tcltest::test audit3-cpp-jpeg-and-png-malformed {
	Malformed JPEG/PNG inputs return clean errors without crashes, hangs, leaks, or OOB reads.
} -body {
	set results {}
	# Too short for magic
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ff"] }]
	# SOI + APP0 with rawLen=0 (previously length = -2 -> huge unsigned new[])
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8ffe00000"] }]
	# SOI + DQT with truncated table (length=3 -> remaining=1 < 65)
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8ffdb000300"] }]
	# SOI + DHT with truncated table (length=3 -> remaining=1 < 17)
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8ffc4000300"] }]
	# SOI + COM with segLen=1 (previously skip(-1))
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8fffe0001"] }]
	# Truncated PNG signature
	lappend results [catch { image create photo -format png -data [binary format H* "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de"] }]

	# JPEG duplicate SOF0 (1x1 then 16x16) must error instead of overflowing/leaking image buffer
	set dupSofHex "ffd8ffc0000b080001000101011100ffc0000b080010001001011100ffd9"
	lappend results [catch { image create photo -format jpeg -data [binary format H* $dupSofHex] }]
	# JPEG 65535x65535 progressive SOF2 must be rejected before allocating component buffers
	set hugeSof2Hex "ffd8ffc2000b08ffffffff01011100ffd9"
	lappend results [catch { image create photo -format jpeg -data [binary format H* $hugeSof2Hex] }]
	# JPEG SOI + EOI (no SOF) must error cleanly
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8ffd9"] }]
	# JPEG SOF2 + EOI (no SOS) must error cleanly without assertion abort
	lappend results [catch { image create photo -format jpeg -data [binary format H* "ffd8ffc2000b080001000101011100ffd9"] }]
	# JPEG malformed DC Huffman symbol 0x20 (>15) must return error without abort/UB shift
	set dqt1 [string repeat "01" 64]
	set badDcHex "ffd8ffdb004300${dqt1}ffc0000b080001000101011100ffc40014000100000000000000000000000000000020ffc40014100100000000000000000000000000000000ffda0008010100003f0000000000ffd9"
	lappend results [catch { image create photo -format jpeg -data [binary format H* $badDcHex] }]

	# PNG helper sanity + regression cases (valid baseline, trailing IDAT byte, extra IDAT, early EOF, interlaced extra byte, raw 0xFF byte)
	set pngSig [binary format H* "89504e470d0a1a0a"]
	set ihdr1x1 [::scidb::test::audit3::makePngChunk IHDR [binary format IIccccc 1 1 8 2 0 0 0]]
	set ihdr2x2 [::scidb::test::audit3::makePngChunk IHDR [binary format IIccccc 2 2 8 2 0 0 0]]
	set ihdr1x1i [::scidb::test::audit3::makePngChunk IHDR [binary format IIccccc 1 1 8 2 0 0 1]]
	set iend [::scidb::test::audit3::makePngChunk IEND ""]
	set zValid1x1 [zlib compress [binary format cccc 0 255 0 0]]

	# Valid 1x1 PNG must succeed (proves crafted PNG chunks have valid CRCs)
	set validPng "${pngSig}${ihdr1x1}[::scidb::test::audit3::makePngChunk IDAT $zValid1x1]${iend}"
	set rcValidPng [catch { image create photo -format png -data $validPng } validImg]
	if {$rcValidPng == 0} { image delete $validImg }
	lappend results [expr {$rcValidPng == 0}]

	# Trailing garbage byte after Z_STREAM_END inside IDAT must error immediately (not spin forever)
	set trailPng "${pngSig}${ihdr1x1}[::scidb::test::audit3::makePngChunk IDAT "${zValid1x1}\x00"]${iend}"
	lappend results [catch { image create photo -format png -data $trailPng }]

	# Second non-empty IDAT after Z_STREAM_END must error cleanly
	set extraIdatPng "${pngSig}${ihdr1x1}[::scidb::test::audit3::makePngChunk IDAT $zValid1x1][::scidb::test::audit3::makePngChunk IDAT "\x00"]${iend}"
	lappend results [catch { image create photo -format png -data $extraIdatPng }]

	# Early-EOF empty zlib stream on 2x2 PNG must error instead of rendering uninitialized heap pixels
	set truncIdatPng "${pngSig}${ihdr2x2}[::scidb::test::audit3::makePngChunk IDAT [zlib compress ""]]${iend}"
	lappend results [catch { image create photo -format png -data $truncIdatPng }]

	# 1x1 interlaced PNG with 1 extra decompressed byte past final phase must error
	set zInterlaceExtra [zlib compress [binary format ccccc 0 1 2 3 0]]
	set extraPhasePng "${pngSig}${ihdr1x1i}[::scidb::test::audit3::makePngChunk IDAT $zInterlaceExtra]${iend}"
	lappend results [catch { image create photo -format png -data $extraPhasePng }]

	# Raw 0xFF-prefixed bytes probed through PNG base64 decoder (gspFrom64[255]) must error cleanly
	lappend results [catch { image create photo -format png -data [binary format H* "ffd8ffe000104a46494600010101004800480000"] }]

	set results
} -result {1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1}

# 2b. C++ SVG parser hardening (svg_parser.cpp)
tcltest::test audit3-cpp-svg-hardening {
	SVG parser handles nested style self-aliasing, caps style recursion depth, rejects zero-arg transforms,
	and propagates Expat callback errors without unwinding across C frames or leaking XML_Parser.
} -body {
	set pSvg [image create photo -width 16 -height 16]
	# Valid SVG with nested style self-aliasing
	set svgNestedStyle {<svg><path style="style:fill:#ff0000;" d="M 0 0 L 10 0 L 10 10 Z"/></svg>}
	set rcValid [catch { ::scidb::tk::image create svgNestedStyle $pSvg }]
	# Deeply recursive style (> MaxStyleDepth=16) must fail cleanly
	set deepStyle "[string repeat "style:" 20]fill:#ff0000"
	set svgDeep "<svg><path style=\"$deepStyle\" d=\"M 0 0 L 10 0 L 10 10 Z\"/></svg>"
	set rcDeep [catch { ::scidb::tk::image create svgDeep $pSvg }]
	# Nested <path> throws inside Expat start_element callback; must convert to clean Tcl error
	set svgNestedPath {<svg><path d="M 0 0 L 10 10 Z"><path d="M 0 0 L 5 5 Z"/></path></svg>}
	set rcNestedPath [catch { ::scidb::tk::image create svgNestedPath $pSvg }]
	# Zero-arg transform translate() must be rejected cleanly
	set svgBadTrans {<svg><g transform="translate()"><path d="M 0 0 L 10 10 Z"/></g></svg>}
	set rcBadTrans [catch { ::scidb::tk::image create svgBadTrans $pSvg }]
	# Malformed XML must fail cleanly
	set svgMalformed {<svg><path}
	set rcMalformed [catch { ::scidb::tk::image create svgMalformed $pSvg }]
	image delete $pSvg
	list $rcValid $rcDeep $rcNestedPath $rcBadTrans $rcMalformed
} -result {0 1 1 1 1}

# 3. C++ Tk notebook & multiwindow fixes (tk_notebook.cpp, tk_multiwindow.cpp)
tcltest::test audit3-cpp-tk-notebook-and-multiwindow {
	::tk::notebook rejects >4 padding elements, preserves state on reconfigure, and identify terminates varargs;
	::tk::multiwindow next handles all hidden panes cleanly.
} -setup {
	set tl [toplevel .__audit3_nb__]
	wm withdraw $tl
} -body {
	set nb [::tk::notebook $tl.nb]
	set f1 [frame $nb.f1 -width 40 -height 40]
	set f2 [frame $nb.f2 -width 40 -height 40]
	$nb add $f1 -text "One"
	$nb add $f2 -text "Two"
	# >4 padding elements must error instead of overflowing pixels[4] on stack
	set rcPad [catch { $nb paneconfigure $f1 -padding {1 2 3 4 5} }]
	# Out-of-range padding values must error with non-empty message
	set rcPadNeg [catch { $nb paneconfigure $f1 -padding {-1} } errPadNeg]
	set rcPadBig [catch { $nb paneconfigure $f1 -padding {40000} } errPadBig]
	# Padding save/restore on failed configure must preserve prior value
	$nb paneconfigure $f1 -padding {2 3 4 5}
	set rcPadRollback [catch { $nb paneconfigure $f1 -padding {9 9 9 9} -bogusopt 1 }]
	set padAfterRollback [$nb panecget $f1 -padding]
	# panecget unknown option must report unknown option, not "not managed by this window"
	set rcPaneCgetBad [catch { $nb panecget $f1 -nonexistent_opt } errPaneCgetBad]
	set cgetMsgOk [expr {$rcPaneCgetBad == 1 && [string first "not managed" $errPaneCgetBad] < 0}]
	# Re-adding existing slave must not memset(slave, 0) and crash
	$nb add $f1 -text "OneUpdated"
	set txt [$nb panecget $f1 -text]
	pack $nb -fill both -expand yes
	update idletasks
	# identify with bad int must error cleanly (without leaking Tcl_Release)
	set rcIdBad [catch { $nb identify notanint 0 }]
	set idRes [$nb identify 5 5]

	set mw [::tk::multiwindow $tl.mw]
	set m1 [frame $mw.m1 -width 20 -height 20]
	set m2 [frame $mw.m2 -width 20 -height 20]
	$mw add $m1
	$mw add $m2 -hide 1
	# All non-first panes hidden -> next must not read past mw->slaves[numSlaves]
	$mw next
	list $rcPad $rcPadNeg [expr {$errPadNeg ne ""}] $rcPadBig [expr {$errPadBig ne ""}] \
		$rcPadRollback $padAfterRollback $cgetMsgOk $txt $rcIdBad [expr {$idRes eq "" || [winfo exists $idRes]}]
} -cleanup {
	catch { destroy .__audit3_nb__ }
} -result {1 1 1 1 1 1 {2 3 4 5} 1 OneUpdated 1 1}

# 4. C++ Chess960 queenside castling with King on b1 (db_board.cpp)
tcltest::test audit3-cpp-chess960-b1-castling {
	Chess960 White O-O-O from b1 must reject attacked c1 and allow unattacked c1.
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	# Attacked c1 (Black rook on c2): O-O-O MUST be rejected
	::scidb::game::clear "4k3/8/8/8/8/8/2r5/RK6 w A - 0 1"
	set validBlocked [::scidb::game::valid? O-O-O]
	set rcBlocked [catch { ::scidb::game::move O-O-O }]
	set lenBlocked [::scidb::game::query length]

	# Unattacked c1: O-O-O MUST succeed
	::scidb::game::clear "4k3/8/8/8/8/8/8/RK6 w A - 0 1"
	set validClear [::scidb::game::valid? O-O-O]
	set rcClear [catch { ::scidb::game::move O-O-O }]
	set lenClear [::scidb::game::query length]

	list $validBlocked [expr {$rcBlocked != 0 && $lenBlocked == 0}] $validClear [expr {$rcClear == 0 && $lenClear == 1}]
} -cleanup {
	catch { ::scidb::game::new }
} -result {0 1 1 1}

# 5. C++ PGN unknown [%...] tag does not truncate subsequent [%csl]/[%cal]/[%clk]
tcltest::test audit3-cpp-pgn-marks-after-unknown-tag {
	Unknown [%foo bar] comment tag does not drop following [%csl] or [%clk] tags.
} -setup {
	set dir [::scidb::test::audit3::setupDir]
	set pgn [file join $dir marks.pgn]
	set fh [open $pgn w]
	puts $fh {[Event "Marks"]}
	puts $fh {[Site "?"]}
	puts $fh {[Date "2026.01.01"]}
	puts $fh {[Round "1"]}
	puts $fh {[White "A"]}
	puts $fh {[Black "B"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. e4 {[%foo bar] [%csl Ge4] [%clk 0:05:00] hello} e5 {c1} {c2} *}
	close $fh
	::scidb::db::open $pgn ::scidb::test::audit3::noop {} ::scidb::test::audit3::noop {}
} -body {
	set pos [::scidb::game::current]
	if {$pos < 0} {
		::application::pgn::ensureScratchGame
		set pos [::scidb::game::current]
	}
	::scidb::game::load $pos $pgn Normal 0
	::scidb::game::go 1
	set marks [::scidb::game::query marks]
	set hasClk [::scidb::game::query moveInfo clk]
	set hasEval [::scidb::game::query moveInfo eval]
	# Flags: Flag_Include_Comments(2) | Flag_Include_Move_Info(8) | Flag_Include_Marks(16) = 26
	set outWithInfo [::scidb::game::toPGN original -flags 26]
	set out [::scidb::game::toPGN original]
	list \
		[expr {[string first "e4" $marks] >= 0}] \
		$hasClk \
		$hasEval \
		[expr {[string first {[%clk 0:05:00]} $outWithInfo] >= 0}] \
		[expr {[string first "hello" $out] >= 0}]
} -cleanup {
	catch { ::scidb::game::new }
	catch { ::scidb::db::close $pgn }
	::scidb::test::audit3::cleanupDir
} -result {1 1 0 1 1}

# 6. Tcl archive.tcl RCE, path traversal, truncated loop, and packStreams fixes
tcltest::test audit3-tcl-archive-security-and-packstreams {
	archive::unpack/inspect reject RCE attr overwrite, ../ path traversal, and truncated files;
	archive::packStreams records accurate TotalSize and returns fileCount.
} -setup {
	set dir [::scidb::test::audit3::setupDir]
	set extractDir [file join $dir out]
	file mkdir $extractDir
	set ::scidb::test::audit3::pwned 0
} -body {
	# (a) Malicious archive trying to overwrite procGetName -> RCE
	set rceArch [file join $dir rce.scv]
	set fh [open $rceArch w]
	fconfigure $fh -translation lf
	puts $fh "iveArch"
	puts $fh "<Format> pgn"
	puts $fh "<Type> single"
	puts $fh "<TotalSize> 4"
	puts $fh "<procGetName> ::scidb::test::audit3::pwn"
	puts $fh "<-- H E A D -->"
	puts $fh "<FileName> safe.pgn"
	puts $fh "<Size> 4"
	puts $fh "<Compression> raw"
	puts $fh "<-- D A T A -->"
	puts -nonewline $fh "test"
	close $fh
	set okRce [::archive::unpack $rceArch ::scidb::test::audit3::noop {} $extractDir]

	# (b) Path traversal archive
	set travArch [file join $dir trav.scv]
	set fh [open $travArch w]
	fconfigure $fh -translation lf
	puts $fh "iveArch"
	puts $fh "<Format> pgn"
	puts $fh "<Type> single"
	puts $fh "<TotalSize> 4"
	puts $fh "<-- H E A D -->"
	puts $fh "<FileName> ../escaped.txt"
	puts $fh "<Size> 4"
	puts $fh "<Compression> raw"
	puts $fh "<-- D A T A -->"
	puts -nonewline $fh "evil"
	close $fh
	set okTravUnpack [::archive::unpack $travArch ::scidb::test::audit3::noop {} $extractDir]
	set okTravInspect [llength [::archive::inspect $travArch $extractDir]]
	set escapedExists [file exists [file join $dir escaped.txt]]

	# (c) Truncated archive (no <-- H E A D -->) must terminate without hanging
	set truncArch [file join $dir trunc.scv]
	set fh [open $truncArch w]
	fconfigure $fh -translation lf
	puts $fh "iveArch"
	puts $fh "<Format> pgn"
	puts $fh "<Type> single"
	close $fh
	set okTrunc [::archive::unpack $truncArch ::scidb::test::audit3::noop {} $extractDir]

	# (d) packStreams must return fileCount=1 and write TotalSize=5
	set streamArch [file join $dir stream.scv]
	proc ::scidb::test::audit3::writeDummy {path fd prog} {
		puts -nonewline $fd "hello"
		return [list 5 5 0]
	}
	set fc [::archive::packStreams $streamArch $dir {a.pgn} {pgn} raw 0 1 \
		::scidb::test::audit3::writeDummy ::scidb::test::audit3::noop {}]
	set fh [open $streamArch r]
	set sdata [read $fh]
	close $fh
	set hasTotal [regexp {<TotalSize>\s+5\M} $sdata]

	list $::scidb::test::audit3::pwned $okRce $okTravUnpack $okTravInspect $escapedExists $fc $hasTotal
} -cleanup {
	catch { rename ::scidb::test::audit3::writeDummy {} }
	::scidb::test::audit3::cleanupDir
} -result {0 1 0 0 0 1 1}

# 7. Tcl web.tcl & app-share.tcl URL scheme allowlist and fragment escaping
tcltest::test audit3-tcl-web-and-share-url-safety {
	::web::open rejects dangerous schemes and percent-encodes unsafe fragment characters;
	::share rejects non-https URLs.
} -setup {
	set ::scidb::test::audit3::openedUrls {}
	rename ::platform::sys::openURL ::scidb::test::audit3::realOpenURL
	proc ::platform::sys::openURL {u} {
		lappend ::scidb::test::audit3::openedUrls $u
	}
} -body {
	::web::open . "file:///etc/passwd"
	::web::open . "javascript:alert(1)"
	::web::open . "https://example.com/a#frag with & | spaces"
	::share::OpenUrl "file:///etc/passwd"
	::share::OpenUrl "https://chesswizapp.com/c/abc"
	list \
		[llength $::scidb::test::audit3::openedUrls] \
		[lindex $::scidb::test::audit3::openedUrls 0] \
		[lindex $::scidb::test::audit3::openedUrls 1]
} -cleanup {
	rename ::platform::sys::openURL {}
	rename ::scidb::test::audit3::realOpenURL ::platform::sys::openURL
} -result {2 https://example.com/a#frag%20with%20%26%20%7C%20spaces https://chesswizapp.com/c/abc}

# 8. Tcl app-download-games.tcl cancel does not deadlock Priv(running)
tcltest::test audit3-tcl-download-cancel-no-deadlock {
	Closing an active download resets Priv(running), notifies Done with cancelled,
	and ignores late callbacks from the old run.
} -setup {
	set ::scidb::test::audit3::dlCb ""
	set ::scidb::test::audit3::dlDone {}
	rename ::application::download::Get ::scidb::test::audit3::realDlGet
	proc ::application::download::Get {url cb} {
		set ::scidb::test::audit3::dlCb $cb
	}
} -body {
	::application::download::run $::scidb::clipbaseName \
		{-source url -url https://example.com/test.pgn} \
		[list apply {{res} { set ::scidb::test::audit3::dlDone $res }}]
	set runningBefore $::application::download::Priv(running)
	::application::download::Close
	set runningAfter $::application::download::Priv(running)
	# Late callback from cancelled run must be ignored without re-arming running
	if {$::scidb::test::audit3::dlCb ne ""} {
		{*}$::scidb::test::audit3::dlCb [dict create ok 1 code 200 data "" error ""]
	}
	list $runningBefore $runningAfter $::application::download::Priv(running) \
		[dict get $::scidb::test::audit3::dlDone ok] \
		[dict get $::scidb::test::audit3::dlDone cancelled]
} -cleanup {
	rename ::application::download::Get {}
	rename ::scidb::test::audit3::realDlGet ::application::download::Get
} -result {1 0 0 0 1}

# 9. Tcl online-view AskPromotion + stream-chat IRCv3 unescape + stream JsonString
tcltest::test audit3-tcl-online-promotion-and-stream {
	AskPromotion resolves both selection after unmap and cancel on unmap without hanging;
	stream::chat::Parse unescapes single-backslash IRCv3 tags;
	stream::JsonString escapes control characters.
} -setup {
	set tl [toplevel .__audit3_ov__]
	set ov [::online::view::create $tl.ov lichess w]
	pack $ov -fill both -expand yes
	update
} -body {
	# Case A: simulated menu selection after unmap (X11 sequence)
	::scidb::test::audit3::whenReady \
		[list apply {{w} { expr {[winfo exists $w.promo] && [winfo viewable $w.promo]} }} $ov] \
		[list apply {{w} {
			if {[winfo exists $w.promo]} { $w.promo unpost }
			eval [::action::html::Command online promotion $w q]
		}} $ov]
	set chosen [::online::view::AskPromotion $ov]
	::scidb::test::audit3::cancelPoll

	# Case B: dismissed menu without selection must return "" without hanging
	::scidb::test::audit3::whenReady \
		[list apply {{w} { expr {[winfo exists $w.promo] && [winfo viewable $w.promo]} }} $ov] \
		[list apply {{w} {
			if {[winfo exists $w.promo]} { $w.promo unpost }
		}} $ov]
	set cancelled [::online::view::AskPromotion $ov]
	::scidb::test::audit3::cancelPoll

	# Case C: IRCv3 tag unescaping
	lassign [::stream::chat::Parse {@display-name=Foo\sBar\:1\\2 :u!u@u PRIVMSG #c :hi}] tags _ _ _
	set dname [dict get $tags display-name]

	# Case D: JsonString control char escaping
	set jstr [::stream::JsonString "a\x01\x1fb"]

	list $chosen $cancelled $dname $jstr
} -cleanup {
	::scidb::test::audit3::cancelPoll
	catch { destroy .__audit3_ov__ }
} -result [list q {} {Foo Bar;1\2} {"a\u0001\u001fb"}]

# 10. Tcl ICS spoofing protection, Lichess null clock, ICCF defaults & Cancel
tcltest::test audit3-tcl-ics-lichess-iccf {
	ICS ignores spoofed chat triggers when logged in;
	Lichess BoardPgn tolerates null clock;
	ICCF WhiteDefaulted/BlackDefaulted, deobfuscate bad hex, and Cancel preservation work.
} -body {
	# ICS logged-in spoofing guard
	set savedLoggedIn $::ics::Priv(loggedIn)
	set savedState    $::ics::Priv(state)
	set savedActive   $::ics::Priv(active)
	set savedGameInfo $::ics::Priv(gameInfo)
	set ::ics::Priv(loggedIn) 1
	set ::ics::Priv(state) playing
	set ::ics::Priv(active) 1
	set ::ics::Priv(gameInfo) [dict create game 42]
	::ics::ProcessLine "troll tells you: **** Invalid password! *****"
	::ics::ProcessLine "troll says: You are now observing game 999."
	set stillLoggedIn $::ics::Priv(loggedIn)
	set gameUnchanged [expr {[dict get $::ics::Priv(gameInfo) game] == 42}]
	set ::ics::Priv(loggedIn) $savedLoggedIn
	set ::ics::Priv(state)    $savedState
	set ::ics::Priv(active)   $savedActive
	set ::ics::Priv(gameInfo) $savedGameInfo

	# Lichess BoardPgn with null/empty clock (correspondence)
	set lpgn [::lichess::BoardPgn [dict create id abc123 rated 0 speed correspondence \
		white [dict create name W] black [dict create name B] clock {}] "*"]
	set hasSite [expr {[string first "https://lichess.org/abc123" $lpgn] >= 0}]

	# ICCF resultToPgn, deobfuscate bad hex, and Settings Cancel preservation
	set wd [::iccf::xfcc::resultToPgn WhiteDefaulted]
	set bd [::iccf::xfcc::resultToPgn BlackDefaulted]
	set badHex [::iccf::xfcc::deobfuscate "ZZZZ"]
	set savedUser $::iccf::xfcc::Config(username)
	set ::iccf::xfcc::Config(username) "orig_user"
	set dlg [::iccf::xfcc::openSettings .]
	update
	$dlg.f.user delete 0 end
	$dlg.f.user insert 0 modified_user
	$dlg.btns.cancel invoke
	set afterCancel $::iccf::xfcc::Config(username)
	set dlg [::iccf::xfcc::openSettings .]
	update
	set restored [$dlg.f.user get]
	$dlg.btns.cancel invoke
	set ::iccf::xfcc::Config(username) $savedUser

	list $stillLoggedIn $gameUnchanged $hasSite $wd $bd $badHex $afterCancel $restored
} -result {1 1 1 0-1 1-0 {} orig_user orig_user}

# 11. Tcl TD + playengine material & TPR & override_pairing & prizes & TRF
tcltest::test audit3-tcl-td-and-material {
	playengine insufficientMaterial & hasMatingMaterial handle K+B+B+N and asymmetric flagging;
	td::model override_pairing keeps valid partition and prizes preserves prior paid records;
	td::trf emits Z for 0-point bye.
} -body {
	set ins1 [::playengine::insufficientMaterial "4k3/8/8/8/8/8/2BBN3/4K3 w - - 0 1"]
	set ins2 [::playengine::insufficientMaterial "4k3/8/8/8/2b5/8/2B5/4K3 w - - 0 1"]
	# White K+Q vs Black K: White has mating material, Black does not
	set matW [::playengine::hasMatingMaterial "4k3/8/8/8/8/8/4Q3/4K3 w - - 0 1" w]
	set matB [::playengine::hasMatingMaterial "4k3/8/8/8/8/8/4Q3/4K3 w - - 0 1" b]
	# White K+N vs Black K+P: help-mate possible for White
	set matNP [::playengine::hasMatingMaterial "4k3/4p3/8/8/8/8/4N3/4K3 w - - 0 1" w]

	# TRF 0-point bye -> Z
	set trfCode [::td::trf::Code [dict create white p1 black {} category pairing-bye points 0 count_standings 0] p1]

	# TD model cross-board override_pairing (A-B, C-D -> override board 0 to B-C -> board 1 must become A-D)
	lassign [::td::model::Apply create [dict create state {} path /tmp/audit3.td now 1000] \
		[dict create name "Audit3 Open" system round-robin players [list \
			[dict create name Alice rating 2000 kind human] \
			[dict create name Bob rating 1900 kind human] \
			[dict create name Carol rating 1800 kind human] \
			[dict create name Dave rating 1700 kind human]]]] st _ _ _
	set pids [lmap p [dict get $st players] { dict get $p id }]
	lassign $pids p1 p2 p3 p4
	dict set st pairings [list \
		[dict create id r1b1 round 1 board 1 white $p1 black $p2 status pending result * played 0 category played] \
		[dict create id r1b2 round 1 board 2 white $p3 black $p4 status pending result * played 0 category played]]
	lassign [::td::model::Apply override_pairing [dict create state $st now 1001] \
		[dict create pairing r1b1 white $p2 black $p3 reason "swap test" ruling "TD approved"]] st2 _ _ _
	set b0 [lindex [dict get $st2 pairings] 0]
	set b1 [lindex [dict get $st2 pairings] 1]
	set partOk [expr {[lsort [list [dict get $b0 white] [dict get $b0 black] [dict get $b1 white] [dict get $b1 black]]] eq [lsort $pids]}]

	# TD model prizes preserves earlier paid player when paying second player
	dict set st2 pairings [list \
		[dict create id r1b1 round 1 board 1 white $p1 black $p2 status complete result 1-0 played 1 category played count_standings 1] \
		[dict create id r1b2 round 1 board 2 white $p3 black $p4 status complete result 1-0 played 1 category played count_standings 1]]
	set prizeSpec [dict create system hort rounding cent one_prize_per_player 1 \
		categories [list [dict create name Open filter {} prizes {10000 5000}]]]
	lassign [::td::model::Apply prizes [dict create state $st2 now 2000] [dict merge $prizeSpec [dict create pay_player $p1 receipt R1]]] st3 _ _ _
	lassign [::td::model::Apply prizes [dict create state $st3 now 2001] [dict merge $prizeSpec [dict create pay_player $p3 receipt R2]]] st4 _ _ _
	set paidIds {}
	foreach e [dict get $st4 prizes payouts] {
		if {[dict exists $e paid] && [dict get $e paid]} { lappend paidIds [dict get $e player] }
	}
	set paidExpected [lsort [list $p1 $p3]]

	list $ins1 $ins2 $matW $matB $matNP $trfCode $partOk [expr {[lsort $paidIds] eq $paidExpected}]
} -result {0 1 1 0 1 Z 1 1}

# 12. Tcl search mode selectors, repertoire report labels, dossier percentage
tcltest::test audit3-tcl-search-modes-and-dossier {
	RatingModeFromLabel, AdvancedPlayerModeFromLabel, and OpeningPrepMethodFromLabel
	round-trip every mode; BuildDossierSummary scales percentage via PrepReportPercent.
} -body {
	set rModes {}
	foreach m {white black average both} {
		set lbl [::application::database::RatingModeLabel $m]
		lappend rModes [::application::database::RatingModeFromLabel $lbl]
	}
	set aModes {}
	foreach m {any white black} {
		set lbl [::application::database::AdvancedPlayerModeLabel $m]
		lappend aModes [::application::database::AdvancedPlayerModeFromLabel $lbl]
	}
	set pModes {}
	foreach m {exact fast quick} {
		set lbl [::application::database::OpeningPrepMethodLabel $m]
		lappend pModes [::application::database::OpeningPrepMethodFromLabel $lbl]
	}

	# Check BuildDossierSummary formats 6250 -> 62.5% (not 6250.0%)
	set tl [toplevel .__audit3_dos__]
	wm withdraw $tl
	set tw [text $tl.t]
	set fakeStats [list {2020.01.01 2026.01.01} {2000 2200} 8 {3 1 0 7500} {1 1 2 5000} {4 2 2 6250} {{} {}}]
	::application::database::player::BuildDossierSummary $tw 0 $fakeStats "" Normal
	set txt [$tw get 1.0 end]
	destroy $tl

	list $rModes $aModes $pModes \
		[expr {[string first "62.5%" $txt] >= 0}] \
		[expr {[string first "6250" $txt] < 0}]
} -cleanup {
	catch { destroy .__audit3_dos__ }
} -result {{white black average both} {any white black} {exact fast quick} 1 1}

# 13. Tcl AI core & assistant fixes (provider, engine, systemone, egress, tier, positions, undo, coach)
tcltest::test audit3-tcl-ai-and-assistant {
	jsonObject enforces RFC 8259 numbers; CheckFen rejects control chars/>6 fields;
	systemone keeps SCIDB_AI_*_KEY out of env-var name; tier::rule is case-insensitive;
	positions::patterns survives corrupt file; assistant undo snapshot/restore works.
} -setup {
	set dir [::scidb::test::audit3::setupDir]
} -body {
	# jsonObject RFC 8259
	set jo [::ai::provider::jsonObject [list a NaN b Inf c 0x10 d +5 e 007 f -12.5e3 g true]]
	set joOk [expr {
		[string first {"a":"NaN"} $jo] >= 0 &&
		[string first {"b":"Inf"} $jo] >= 0 &&
		[string first {"c":"0x10"} $jo] >= 0 &&
		[string first {"d":"+5"} $jo] >= 0 &&
		[string first {"e":"007"} $jo] >= 0 &&
		[string first {"f":-12.5e3} $jo] >= 0 &&
		[string first {"g":true} $jo] >= 0
	}]

	# CheckFen rejects newline injection and >6 fields
	set rcNl [catch { ::ai::engine::CheckFen "8/8/8/8/8/8/4K3/4k3 w - - 0 1\nquit" }]
	set rc7  [catch { ::ai::engine::CheckFen "8/8/8/8/8/8/4K3/4k3 w - - 0 1 extra" }]

	# systemone SCIDB_AI_TYPESAFE_KEY does not overwrite key env-var name or leak secret
	set hadEnv [info exists ::env(SCIDB_AI_TYPESAFE_KEY)]
	if {$hadEnv} { set savedEnv $::env(SCIDB_AI_TYPESAFE_KEY) }
	set savedBackends $::ai::systemone::Backends
	set ::env(SCIDB_AI_TYPESAFE_KEY) "sk-audit3-secret-value"
	::ai::systemone::ApplyEnv
	set bList [::ai::systemone::backends]
	set secretLeaked [expr {[string first "sk-audit3-secret-value" $bList] >= 0}]
	set tsRow {}
	foreach b $bList { if {[dict get $b name] eq "typesafe"} { set tsRow $b; break } }
	set tsKeyName [dict get $tsRow key]
	set tsHasKey  [dict get $tsRow hasKey]
	set ::ai::systemone::Backends $savedBackends
	if {$hadEnv} { set ::env(SCIDB_AI_TYPESAFE_KEY) $savedEnv } else { unset -nocomplain ::env(SCIDB_AI_TYPESAFE_KEY) }

	# ai::tier::rule case-insensitive
	set tierUp [::ai::tier::rule "WRITE AN ESSAY about the Sicilian"]

	# ai::positions::patterns survives corrupt file
	set savedUser $::scidb::dir::user
	set ::scidb::dir::user $dir
	file mkdir [file join $dir ai]
	set fh [open [file join $dir ai patterns.dat] w]
	puts $fh "\x7bunbalanced brace corrupt"
	close $fh
	set pats [::ai::positions::patterns]
	set ::scidb::dir::user $savedUser

	# Assistant coach ClearDrillHint uses hilite ... off cleanly
	set ::application::assistant::coach::Priv(drillHintSq) 12
	::application::assistant::coach::ClearDrillHint
	set hintCleared [expr {$::application::assistant::coach::Priv(drillHintSq) == -1}]

	# Assistant DoRepertoireProgress reads real deck file schema
	set fakeBase [file join $dir myrep.sci]
	set deckPath [::reptrainer::deckFile $fakeBase]
	set now [clock seconds]
	set deck [dict create version $::reptrainer::Version cards [dict create \
		k1 [dict create fen "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1" due [expr {$now - 10}] ease 180 reps 1] \
		k2 [dict create fen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" due [expr {$now + 99999}] ease 250 reps 4]]]
	::reptrainer::saveDeck $deck $deckPath
	set savedActiveBase [info body ::application::assistant::ActiveBase]
	proc ::application::assistant::ActiveBase {} [list return [list $fakeBase Normal]]
	set repAll [::application::assistant::DoRepertoireProgress "" ""]
	set repWhite [::application::assistant::DoRepertoireProgress "" "white"]
	proc ::application::assistant::ActiveBase {} $savedActiveBase
	catch { file delete -force $deckPath }

	list $joOk $rcNl $rc7 $secretLeaked $tsKeyName $tsHasKey $tierUp $pats $hintCleared \
		[expr {[string first "2 card(s), 1 due now, 1 mastered, 1 weak" $repAll] >= 0}] \
		[expr {[string first "1 card(s), 0 due now, 1 mastered, 0 weak" $repWhite] >= 0}]
} -cleanup {
	::scidb::test::audit3::cleanupDir
} -result {1 1 1 0 TYPESAFE_API_KEY 1 cloud {} 1 1 1}

# 14. Tcl core UI dialogs, widgets, clipboard, trash, tkdnd
tcltest::test audit3-tcl-core-ui-and-utils {
	progressbar destroys modal on error; ecotable closes cleanly via WM_DELETE_WINDOW;
	validate::spinboxDouble validates keystrokes; datebox handles '-';
	clipboard handles leading '-'; trash::Rollback uses {*}; tkdnd handles unset _drag_source.
} -setup {
	set dir [::scidb::test::audit3::setupDir]
	set tl [toplevel .__audit3_ui__]
	wm withdraw $tl
} -body {
	# (a) progressbar::Start cleans up window on error
	set pw [toplevel $tl.pb]
	wm withdraw $pw
	set rcPb [catch { ::dialog::progressbar::Start $pw {error "boom"} 1 }]
	set pbGone [expr {![winfo exists $pw]}]

	# (b) ecotable::open closed via WM_DELETE_WINDOW does not hang or leak grab
	::scidb::test::audit3::whenReady \
		[list apply {{parent} {
			set d $parent.__eco__
			expr {[winfo exists $d] && [wm protocol $d WM_DELETE_WINDOW] ne ""}
		}} $tl] \
		[list apply {{parent} {
			set d $parent.__eco__
			if {[winfo exists $d]} {
				set cmd [wm protocol $d WM_DELETE_WINDOW]
				if {$cmd ne ""} { uplevel #0 $cmd }
			}
		}} $tl]
	set ecoRes [::application::eco::open $tl]
	::scidb::test::audit3::cancelPoll
	set grabAfter [grab current]

	# (c) validate::spinboxDouble keystroke validation (accepts valid double, rejects non-numeric)
	set sb [ttk::spinbox $tl.sb -from 0.0 -to 10.0]
	::validate::spinboxDouble $sb
	$sb configure -validate key -invalidcommand {}
	$sb insert 0 "3.5"
	$sb insert end "abc"
	set sbVal [$sb get]

	# (d) datebox::CheckKey with '-' succeeds cleanly without bad-option error
	set db [::datebox::Build $tl.db]
	set rcDateKey [catch { ::datebox::CheckKey $db "-" 0 } dateKeyRes]

	# (e) clipboard::selectText with leading '-'
	::clipboard::selectText "-1.50"
	set clipRes [::clipboard::getSelection]

	# (f) trash::Rollback uses {*}
	set fA [file join $dir a.txt]
	set fB [file join $dir b.txt]
	set fh [open $fA w]; puts $fh hi; close $fh
	set rbRes [::trash::Rollback [list [list file rename $fA $fB]] failed]
	set rbMoved [file exists $fB]

	# (g) tkdnd _HandleXdndPosition when _drag_source is unset
	set hadDs [info exists ::tkdnd::xdnd::_drag_source]
	if {$hadDs} { set savedDs $::tkdnd::xdnd::_drag_source }
	unset -nocomplain ::tkdnd::xdnd::_drag_source
	set dndRes [::tkdnd::xdnd::_HandleXdndPosition $tl 0 0 ""]
	if {$hadDs} { set ::tkdnd::xdnd::_drag_source $savedDs }

	# (h) ExchangeMoves body has valid Tcl syntax (no stray ']' on WM_DELETE_WINDOW)
	set exSyntaxOk [info complete [info body ::application::pgn::ExchangeMoves]]

	list $rcPb $pbGone $ecoRes $grabAfter $sbVal $rcDateKey $dateKeyRes $clipRes $rbRes $rbMoved $dndRes $exSyntaxOk
} -cleanup {
	::scidb::test::audit3::cancelPoll
	catch { destroy .__audit3_ui__ }
	::scidb::test::audit3::cleanupDir
} -result {1 1 {} {} 3.5 0 {} -1.50 failed 1 refuse_drop 1}

::tcltest::cleanupTests
return
