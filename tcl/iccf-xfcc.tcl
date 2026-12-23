# ======================================================================
# Author : $Author$
# Version: $Revision: 2 $
# Date   : $Date: 2026-08-24 $
# Url    : $URL$
# ======================================================================

# ======================================================================
#    _/|            __
#   // o\         /    )           ,        /    /
#   || ._)    ----\---------__----------__-/----/__-
#   //__\          \      /   '  /    /   /    /   )
#   )___(     _(____/____(___ __/____(___/____(___/_
# ======================================================================

# ======================================================================
# Copyright: (C) 2026 chesswiz
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

# ======================================================================
# ICCF XFCC (XML-Friendly Chess Connection) Protocol Client
#
# SOAP web service at https://www.iccf.com/XfccBasic.asmx
# Spec: http://www.bennedik.de/xfcc/ (XFCC Basic Specification v1.0)
# Reference impl: https://github.com/hauva69/go-chess-xfcc
#
# Operations:
#   GetMyGames  — fetch player's correspondence games
#   MakeAMove   — submit a move (basic)
#   MakeAMove2  — submit a move (with conditional moves)
#
# Authentication: ICCF username + password in SOAP body (not HTTP Basic)
# ======================================================================

::util::source iccf-xfcc

namespace eval iccf {
namespace eval xfcc {
namespace eval mc {

set NotConfigured		"ICCF XFCC client is not configured. Set your ICCF username and password."
set ConnectionFailed	"Failed to connect to ICCF server: %s"
set SubmitFailed		"Failed to submit move to ICCF server: %s"
set SyncFailed			"Failed to sync games from ICCF server: %s"
set AuthFailed			"ICCF authentication failed. Check your username and password."
set TlsNotAvailable	"TLS package not available. Install tcl-tls for HTTPS support."

} ;# namespace mc

variable Config
array set Config {
	username		""
	password		""
	endpoint		"https://www.iccf.com/XfccBasic.asmx"
	host			"www.iccf.com"
	configured	0
	initialized	0
}

# XFCC namespace URI
variable NS "http://www.bennedik.com/webservices/XfccBasic"


# ======================================================================
# Initialization — load TLS and HTTP, register HTTPS
# ======================================================================

proc initTls {} {
	variable Config
	variable mc::TlsNotAvailable

	# Step 1: Try direct package require (works when auto_path is correct)
	if {[catch {package require tls} version] == 0} {
		set tlsOk 1
	} else {
		# Step 2: Search common TLS package paths across distros
		set tlsOk 0
		set searchPaths {
			/usr/lib/tcltk/x86_64-linux-gnu
			/usr/lib/tcltk/aarch64-linux-gnu
			/usr/lib/tcltk/arm-linux-gnueabihf
			/usr/lib/tcl/tls1.8.0
			/usr/lib/tcl/tls1.7
			/usr/lib64/tcl/tls1.8.0
			/usr/local/lib/tls1.8.0
			/usr/local/lib/tcltls1.8.0
			/opt/local/lib/tls1.8.0
			/Library/Tcl/tls1.8.0
			/Library/Tcl/tls1.7
		}
		# Also check TCLLIBPATH env var (user-set package search path)
		if {[info exists ::env(TCLLIBPATH)]} {
			foreach p $::env(TCLLIBPATH) {
				lappend searchPaths $p
			}
		}
		# Try each path
		foreach path $searchPaths {
			if {![file isdirectory $path]} { continue }
			if {$path ni $::auto_path} { lappend ::auto_path $path }
		}
		# Retry package require with expanded auto_path
		if {[catch {package require tls} version] == 0} {
			set tlsOk 1
		}
	}

	if {!$tlsOk} {
		puts stderr $TlsNotAvailable
		return 0
	}
	if {[catch {package require http}]} {
		puts stderr "HTTP package not available"
		return 0
	}

	::platform::sys::tlsRegister
	set Config(initialized) 1
	return 1
}


# ======================================================================
# Configuration
# ======================================================================

proc ValidateEndpoint {endpoint} {
	set url [string trim $endpoint]
	if {[regexp -nocase {^https://[^/\s]+(?:/.*)?$} $url]} {
		return $url
	}
	# Allow loopback http:// for local testing, or explicit opt-in via env.
	if {[regexp -nocase {^http://(?:127\.0\.0\.1|localhost|\[::1\])(?::[0-9]+)?(?:/.*)?$} $url]} {
		return $url
	}
	if {[info exists ::env(SCIDB_ICCF_ALLOW_INSECURE_HTTP)]
	 && $::env(SCIDB_ICCF_ALLOW_INSECURE_HTTP) ne ""
	 && $::env(SCIDB_ICCF_ALLOW_INSECURE_HTTP) ne "0"
	 && [regexp -nocase {^http://[^/\s]+(?:/.*)?$} $url]} {
		return $url
	}
	error "ICCF XFCC endpoint must use https:// (got '$url')"
}


proc ExtractHost {endpoint} {
	if {[regexp -nocase {^https?://([^/\s]+)} [string trim $endpoint] -> host]} {
		return $host
	}
	return ""
}


proc configure {username password {endpoint ""}} {
	variable Config

	if {[string length $endpoint]} {
		set validUrl [ValidateEndpoint $endpoint]
		set Config(endpoint) $validUrl
		set Config(host) [ExtractHost $validUrl]
	}
	set Config(username) $username
	set Config(password) $password
	set Config(configured) [expr {[string length $username] && [string length $password]}]
	if {$Config(configured)} { initTls }
}


proc configured? {} {
	variable Config
	return $Config(configured)
}


# ======================================================================
# SOAP envelope builders
# ======================================================================

variable NS "http://www.bennedik.com/webservices/XfccBasic"

proc soapEnvelope {body} {
	variable NS
	return "<?xml version=\"1.0\" encoding=\"utf-8\"?>
<soap:Envelope xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\" xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">
  <soap:Body>
$body
  </soap:Body>
</soap:Envelope>"
}


proc buildGetMyGames {} {
	variable Config
	variable NS
	return [soapEnvelope "    <GetMyGames xmlns=\"$NS\">
      <username>[xmlEncode $Config(username)]</username>
      <password>[xmlEncode $Config(password)]</password>
    </GetMyGames>"]
}


proc buildMakeAMove {gameId move movecount args} {
	variable Config
	variable NS

	array set opts {
		resign		0
		acceptDraw	0
		offerDraw		0
		claimDraw		0
		message		""
	}
	array set opts $args

	return [soapEnvelope "    <MakeAMove xmlns=\"$NS\">
      <username>[xmlEncode $Config(username)]</username>
      <password>[xmlEncode $Config(password)]</password>
      <gameId>[xmlEncode $gameId]</gameId>
      <resign>$opts(resign)</resign>
      <acceptDraw>$opts(acceptDraw)</acceptDraw>
      <movecount>$movecount</movecount>
      <myMove>[xmlEncode $move]</myMove>
      <offerDraw>$opts(offerDraw)</offerDraw>
      <claimDraw>$opts(claimDraw)</claimDraw>
      <myMessage>[xmlEncode $opts(message)]</myMessage>
    </MakeAMove>"]
}


# ======================================================================
# HTTP request
# ======================================================================

proc soapRequest {soapAction body} {
	variable Config
	variable ReqSeq
	variable mc::ConnectionFailed
	variable mc::TlsNotAvailable

	if {[catch { set endpoint [ValidateEndpoint $Config(endpoint)] } err]} {
		error [format $ConnectionFailed $err]
	}
	if {[string match -nocase https://* $endpoint] && ![initTls]} {
		error $TlsNotAvailable
	}

	set headers [list \
		"Content-Type" "text/xml; charset=utf-8" \
		"SOAPAction" "$soapAction" \
	]

	set waitVar [namespace current]::_soapDone_[incr ReqSeq]
	set $waitVar ""
	set token ""
	if {[catch {
		set token [::http::geturl $endpoint \
			-timeout 15000 \
			-headers $headers \
			-query [encoding convertto utf-8 $body] \
			-command [list apply {{var tok} {
				if {[info exists $var]} { set $var $tok }
			}} $waitVar] \
		]
	} err]} {
		unset -nocomplain $waitVar
		error [format $ConnectionFailed $err]
	}

	set timer [after 16000 [list apply {{var tok} {
		if {[info exists $var] && [set $var] eq ""} {
			catch { ::http::reset $tok timeout }
			if {[info exists $var] && [set $var] eq ""} { set $var timeout }
		}
	}} $waitVar $token]]

	try {
		if {[set $waitVar] eq ""} {
			vwait $waitVar
		}
		set doneVal [set $waitVar]
		if {$doneVal eq "" || $doneVal eq "timeout"} {
			error [format $ConnectionFailed "request timed out"]
		}
		set status [::http::status $token]
		set code [::http::ncode $token]
		set data [::http::data $token]
	} finally {
		catch { after cancel $timer }
		unset -nocomplain $waitVar
		if {$token ne ""} { catch { ::http::cleanup $token } }
	}

	if {$status ne "ok" || ($code != 200 && $code != 500)} {
		error [format $ConnectionFailed "HTTP $code $status"]
	}

	return $data
}


# ======================================================================
# API: GetMyGames
# ======================================================================

proc getGames {} {
	variable NS
	variable mc::SyncFailed
	variable mc::AuthFailed

	if {![configured?]} { error $mc::NotConfigured }

	set request [buildGetMyGames]
	set action "${NS}/GetMyGames"

	if {[catch {soapRequest $action $request} response]} {
		error [format $SyncFailed $response]
	}

	# Check for SOAP fault
	set fault [extractFault $response]
	if {[string length $fault]} {
		if {[string match -nocase "*auth*" $fault]} {
			error $AuthFailed
		}
		error [format $SyncFailed $fault]
	}

	return [parseGamesResponse $response]
}


# ======================================================================
# API: MakeAMove
# ======================================================================

proc submitMove {gameId move movecount args} {
	variable NS
	variable mc::SubmitFailed

	if {![configured?]} { error $mc::NotConfigured }

	set request [buildMakeAMove $gameId $move $movecount {*}$args]
	set action "${NS}/MakeAMove"

	if {[catch {soapRequest $action $request} response]} {
		error [format $SubmitFailed $response]
	}

	set fault [extractFault $response]
	if {[string length $fault]} {
		error [format $SubmitFailed $fault]
	}

	return [parseMoveResult $response]
}


# ======================================================================
# Response parsing
# ======================================================================

proc extractFault {xml} {
	# Check for SOAP fault
	if {[regexp {<faultstring>(.*?)</faultstring>} $xml -> fault]} {
		return $fault
	}
	return ""
}


proc parseGamesResponse {xml} {
	# Parse the GetMyGames SOAP response.
	# Extract all XfccGame elements and return a list of dicts.
	set result {}
	set offset 0

	while {1} {
		set start [string first "<XfccGame" $xml $offset]
		if {$start == -1} { break }
		set end [string first "</XfccGame>" $xml $start]
		if {$end == -1} { break }
		set gameXml [string range $xml $start $end]
		incr end [string length "</XfccGame>"]
		incr end -1

		set game [parseGameFields $gameXml]
		if {[llength $game]} { lappend result $game }

		set offset [expr {$end + 1}]
	}

	return $result
}


proc parseGameFields {xml} {
	# Parse individual game fields from XML text.
	# Returns a dict with known XFCC field names.
	set fields {
		id white black event site date eventDate myTurn hasWhite moves
		drawOffered message whiteTitle blackTitle whiteElo blackElo
		whiteNA blackNA eventSponsor section stage board timeControl
		setup fen result variant gameLink serverInfo
		daysPlayer hoursPlayer minutesPlayer
		daysOpponent hoursOpponent minutesOpponent
	}

	set game {}

	foreach field $fields {
		set value ""
		if {[regexp "<$field>(.*?)</$field>" $xml -> value]} {
			# Decode XML entities
			set value [xmlDecode $value]
		}
		lappend game $field $value
	}

	return $game
}


proc parseMoveResult {xml} {
	# Parse MakeAMove response — returns the result string.
	if {[regexp {<MakeAMoveResult>(.*?)</MakeAMoveResult>} $xml -> result]} {
		return [string trim $result]
	}
	if {[regexp {<MakeAMove2Result>(.*?)</MakeAMove2Result>} $xml -> result]} {
		return [string trim $result]
	}
	return "Unknown"
}


proc xmlDecode {s} {
	# Decode basic XML entities
	set s [string map {
		"&lt;" "<" "&gt;" ">" "&amp;" "&" "&quot;" "\"" "&apos;" "'"
	} $s]
	return $s
}


proc xmlEncode {s} {
	# Encode basic XML entities for SOAP requests
	set s [string map {
		"&" "&amp;" "<" "&lt;" ">" "&gt;" "\"" "&quot;" "'" "&apos;"
	} $s]
	return $s
}


# ======================================================================
# Result enum helpers
# ======================================================================

proc resultToPgn {result} {
	# Convert XFCC result enum to PGN result string
	switch -- $result {
		"Ongoing"				{ return "*" }
		"WhiteWins"				{ return "1-0" }
		"BlackWins"				{ return "0-1" }
		"Draw"					{ return "1/2-1/2" }
		"WhiteWinAdjudicated"	{ return "1-0" }
		"BlackWinAdjudicated"	{ return "0-1" }
		"DrawAdjudicated"		{ return "1/2-1/2" }
		"WhiteDefaulted"			{ return "0-1" }
		"BlackDefaulted"			{ return "1-0" }
		default					{ return "*" }
	}
}



# ======================================================================
# Credential persistence (options file)
# ======================================================================


proc WriteOptions {chan} {
	variable Config
	::options::writeItem $chan [namespace current]::Config(username)
	::options::writeItem $chan [namespace current]::Config(password)
	::options::writeItem $chan [namespace current]::Config(endpoint)
}


proc obfuscate {s} {
	# Simple obfuscation (not encryption — system provides security)
	set result {}
	foreach c [split $s ""] {
		scan $c %c code
		append result [format %04x [expr {$code ^ 0x5A}]]
	}
	return $result
}


proc deobfuscate {s} {
	set result {}
	for {set i 0} {$i + 3 < [string length $s]} {incr i 4} {
		if {[scan [string range $s $i [expr {$i + 3}]] %x code] != 1} { continue }
		append result [format %c [expr {$code ^ 0x5A}]]
	}
	return $result
}


proc SecretPath {} {
	if {[info exists ::scidb::dir::user] && $::scidb::dir::user ne ""} {
		return [file join $::scidb::dir::user iccf-credentials]
	}
	return ""
}


proc SaveSecret {password} {
	set path [SecretPath]
	if {$path eq ""} { return }
	catch {
		file mkdir [file dirname $path]
		if {$password eq ""} {
			file delete -force -- $path
			return
		}
		set tmp "${path}.tmp.[pid]"
		set ch [::open $tmp {WRONLY CREAT TRUNC} 0600]
		try {
			fconfigure $ch -encoding utf-8
			puts -nonewline $ch [obfuscate $password]
		} finally {
			catch { close $ch }
		}
		catch { file attributes $tmp -permissions 0600 }
		file rename -force -- $tmp $path
		catch { file attributes $path -permissions 0600 }
	}
}


proc LoadSecret {} {
	set path [SecretPath]
	if {$path eq "" || ![file readable $path]} { return "" }
	set data ""
	catch {
		set ch [::open $path r]
		try {
			fconfigure $ch -encoding utf-8
			set data [read $ch]
		} finally {
			catch { close $ch }
		}
	}
	return [deobfuscate [string trim $data]]
}


proc loadCredentials {username password {endpoint ""}} {
	# Called from options file source — password may be stored in 0600 secret file
	variable Config
	set Config(username) $username
	if {[string length $password]} {
		set Config(password) [deobfuscate $password]
	} else {
		set Config(password) [LoadSecret]
	}
	if {[string length $endpoint]} {
		if {![catch { ValidateEndpoint $endpoint } validUrl]} {
			set Config(endpoint) $validUrl
		}
	}
	set Config(host) [ExtractHost $Config(endpoint)]
	set Config(configured) [expr {[string length $Config(username)] && [string length $Config(password)]}]
}


# Register with options system — keep password out of world-readable options.dat
proc WriteConfig {chan} {
	variable Config
	SaveSecret $Config(password)
	puts $chan [list ::iccf::xfcc::loadCredentials $Config(username) "" $Config(endpoint)]
}
::options::hookWriter [namespace current]::WriteConfig


# ======================================================================
# Settings dialog
# ======================================================================


proc openSettings {parent} {
	variable Config
	variable Draft
	variable mc

	set dlg [expr {$parent eq "." ? ".iccfSettings" : "$parent.iccfSettings"}]
	if {[winfo exists $dlg]} {
		raise $dlg
		return $dlg
	}

	set Draft(username) $Config(username)
	set Draft(password) $Config(password)
	set Draft(endpoint) $Config(endpoint)

	tk::toplevel $dlg -class Dialog
	wm title $dlg "ICCF XFCC Settings"
	wm transient $dlg [winfo toplevel $parent]
	wm resizable $dlg false false

	set f [ttk::frame $dlg.f -padding 12]

	ttk::label $f.userlbl -text "ICCF Username:"
	ttk::entry $f.user -width 30 -textvariable [namespace current]::Draft(username)
	ttk::label $f.passlbl -text "ICCF Password:"
	ttk::entry $f.pass -width 30 -textvariable [namespace current]::Draft(password) -show "*"
	ttk::label $f.endptlbl -text "Endpoint:"
	ttk::entry $f.endpt -width 40 -textvariable [namespace current]::Draft(endpoint)

	grid $f.userlbl -row 1 -column 1 -sticky w -pady 2
	grid $f.user    -row 1 -column 2 -sticky ew -pady 2
	grid $f.passlbl -row 2 -column 1 -sticky w -pady 2
	grid $f.pass    -row 2 -column 2 -sticky ew -pady 2
	grid $f.endptlbl -row 3 -column 1 -sticky w -pady 2
	grid $f.endpt   -row 3 -column 2 -sticky ew -pady 2
	grid columnconfigure $f 2 -weight 1

	set btns [ttk::frame $dlg.btns -padding {0 8 0 0}]
	ttk::button $btns.ok -text "OK" -command [namespace code [list SaveAndClose $dlg]]
	ttk::button $btns.cancel -text "Cancel" -command [list destroy $dlg]
	pack $btns.ok -side left -padx 4
	pack $btns.cancel -side left -padx 4

	pack $f -fill x -expand yes
	pack $btns -side bottom -anchor e

	wm protocol $dlg WM_DELETE_WINDOW [list destroy $dlg]
	::util::place $dlg -parent $parent -position center
	wm deiconify $dlg
	focus $f.user
	return $dlg
}


proc SaveAndClose {dlg} {
	variable Config
	variable Draft
	if {[catch { ValidateEndpoint $Draft(endpoint) } validUrl]} {
		if {[llength [info commands ::dialog::warning]]} {
			::dialog::warning -parent $dlg -message $validUrl
		}
		return
	}
	set Config(username) $Draft(username)
	set Config(password) $Draft(password)
	set Config(endpoint) $validUrl
	set Config(host) [ExtractHost $validUrl]
	set Config(configured) [expr {[string length $Config(username)] && [string length $Config(password)]}]
	SaveSecret $Config(password)
	if {$Config(configured)} { initTls }
	destroy $dlg
}

} ;# namespace xfcc
} ;# namespace iccf

# vi:set ts=3 sw=3:
