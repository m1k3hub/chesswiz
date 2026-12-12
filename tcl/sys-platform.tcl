# ======================================================================
# ::platform::sys -- Cross-platform OS helpers for Chesswiz
#
# Routes platform-specific process, CPU, URL/file opening, and speech
# commands across Linux, Windows, and macOS based on tcl_platform.
# ======================================================================

namespace eval ::util {

# Robust foreground exec wrapper.
# The engine SIGCHLD handler once reaped every child with waitpid(-1), so an
# exec running while an engine changed state could fail with "child process
# lost" (POSIX ECHILD); the handler now waits for its own processes only.
#
# ::util::execSafe runs foreground commands redirecting output to a temporary file
# (> $tmp), which avoids pipe buffering races in Tcl. If the exit status is
# lost (ECHILD) it raises an error: the command may have failed.
# Real non-zero exit statuses (CHILDSTATUS), signals (CHILDKILLED), and missing
# commands (POSIX ENOENT) are preserved and raised normally.
proc execSafe {args} {
	set switches {}
	set cmdArgs {}
	set parsingSwitches 1
	for {set i 0} {$i < [llength $args]} {incr i} {
		set a [lindex $args $i]
		if {$parsingSwitches && [string match "-*" $a]} {
			if {$a eq "--"} {
				set parsingSwitches 0
				continue
			} elseif {$a in {-keepnewline -ignorestderr}} {
				lappend switches $a
				continue
			}
		}
		set parsingSwitches 0
		lappend cmdArgs $a
	}

	# Background commands (& at end) return PID list immediately; run directly
	if {[lindex $cmdArgs end] eq "&"} {
		return [exec {*}$switches {*}$cmdArgs]
	}

	# Check if caller already specified 2>@1 at the end
	set had2at1 0
	if {[lindex $cmdArgs end] eq "2>@1"} {
		set had2at1 1
		set cmdArgs [lrange $cmdArgs 0 end-1]
	}

	# Check if caller already has stdout redirection (> or >& or >>)
	set hasStdoutRedir 0
	foreach token $cmdArgs {
		if {[string match ">*" $token]} {
			set hasStdoutRedir 1
			break
		}
	}

	# Check if caller already has stderr redirection (2> or 2>>)
	set hasStderrRedir 0
	foreach token $cmdArgs {
		if {[string match "2>*" $token]} {
			set hasStderrRedir 1
			break
		}
	}

	set tmp {}
	set errTmp {}
	if {!$hasStdoutRedir} {
		if {[catch { close [file tempfile tmp] }]} {
			set tmp [file join [expr {[info exists ::env(TEMP)] ? $::env(TEMP) : "/tmp"}] "exec_[pid]_[clock microseconds]"]
		}
		lappend cmdArgs ">" $tmp
		# stderr stays out of the output unless the caller merged it; a
		# warning there does not fail a command that exits 0, but goes into
		# the error message of one that fails
		if {$had2at1} {
			lappend cmdArgs "2>@1"
		} elseif {!$hasStderrRedir && !("-ignorestderr" in $switches)} {
			set errTmp $tmp.err
			lappend cmdArgs "2>" $errTmp
		}
	} elseif {$had2at1} {
		# the caller redirects stdout itself: keep its stderr redirection
		lappend cmdArgs "2>@1"
	}

	try {
		set rc [catch {exec {*}$switches {*}$cmdArgs} out opts]
		set captured ""
		if {$tmp ne ""} {
			if {[file exists $tmp]} {
				set fh [open $tmp r]
				if {"-keepnewline" in $switches} {
					set captured [read $fh]
				} else {
					set captured [read -nonewline $fh]
				}
				close $fh
			}
		} else {
			set captured $out
		}

		if {$rc == 0} {
			return $captured
		}

		set ec {}
		if {[dict exists $opts -errorcode]} {
			set ec [dict get $opts -errorcode]
		}

		# ECHILD: something else took the child's exit status, so whether it
		# succeeded is unknown; that is an error, not a success. (The engine
		# reaper used to do this with waitpid(-1); it now waits by pid.)
		if {[lindex $ec 0] eq "POSIX" && [lindex $ec 1] eq "ECHILD"} {
			return -code error -errorcode {CHESSWIZ EXEC STATUS_LOST} \
				"the exit status of \"[lindex $cmdArgs 0]\" was lost"
		}

		# Real failure: preserve CHILDSTATUS, CHILDKILLED, POSIX ENOENT, etc.
		set stderr ""
		if {$errTmp ne "" && [file exists $errTmp]} {
			set fh [open $errTmp r]
			set stderr [read -nonewline $fh]
			close $fh
		}
		if {$tmp ne "" && ($captured ne "" || $stderr ne "")} {
			set msg [join [lsearch -all -inline -not -exact [list $captured $stderr] ""] \n]
			dict set opts -errorinfo $msg
			return -options $opts $msg
		}
		return -options $opts $out
	} finally {
		if {$tmp ne ""} {
			catch {file delete -force $tmp}
		}
		if {$errTmp ne ""} {
			catch {file delete -force $errTmp}
		}
	}
}

} ;# namespace ::util

namespace eval util {
	namespace export execSafe
}

namespace eval ::platform::sys {

# Number of available logical processor cores.
# Linux: exec nproc (identical to legacy behavior)
# Windows: $::env(NUMBER_OF_PROCESSORS)
# macOS: sysctl -n hw.ncpu
proc cpus {} {
	if {$::tcl_platform(platform) eq "windows"} {
		if {[info exists ::env(NUMBER_OF_PROCESSORS)] && [string is integer -strict $::env(NUMBER_OF_PROCESSORS)]} {
			return $::env(NUMBER_OF_PROCESSORS)
		}
		return 2
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		if {![catch { ::util::execSafe sysctl -n hw.ncpu } out] && [string is integer -strict [string trim $out]]} {
			return [string trim $out]
		}
		return 2
	} else {
		# Linux as now
		return [string trim [::util::execSafe nproc]]
	}
}

# Terminate process(es) by PID.
# Windows: taskkill /PID pid /F
# Linux/macOS: exec kill ?signal? pid...
proc kill {pid {signal ""}} {
	if {$::tcl_platform(platform) eq "windows"} {
		set cmd [auto_execok taskkill]
		if {$cmd eq {}} { set cmd "taskkill" }
		foreach p $pid {
			if {[string length $p]} {
				catch { ::util::execSafe {*}$cmd /PID $p /F }
			}
		}
	} else {
		set sigArgs {}
		if {$signal ne ""} {
			if {[string index $signal 0] eq "-"} {
				set sigArgs [list $signal]
			} else {
				set sigArgs [list -$signal]
			}
		}
		set pids {}
		foreach p $pid {
			if {[string length $p]} {
				lappend pids $p
			}
		}
		if {[llength $pids]} {
			::util::execSafe kill {*}$sigArgs {*}$pids
		}
	}
}

# Test whether a process is alive.
# Returns 1 if running, 0 otherwise.
proc alive {pid} {
	if {![string length $pid] || ![string is integer -strict $pid]} {
		return 0
	}
	if {$::tcl_platform(platform) eq "windows"} {
		set cmd [auto_execok tasklist]
		if {$cmd eq {}} { set cmd "tasklist" }
		if {[catch { ::util::execSafe {*}$cmd /FI "PID eq $pid" /NH } out]} {
			return 0
		}
		if {[string match "*INFO:*" $out]} {
			return 0
		}
		foreach line [split $out "\n"] {
			set trimmed [string trim $line]
			if {[regexp "^\[^ \t\r\n\]+\[ \t\]+$pid\[ \t\]" $trimmed]} {
				return 1
			}
		}
		return 0
	} else {
		# Linux / Unix as now
		return [expr {![catch { ::util::execSafe kill -0 $pid }]}]
	}
}

# Open a URL or file path in the default desktop handler / browser.
# Windows: exec {*}[auto_execok start] "" $x &
# macOS: exec open $x &
# Linux: exec xdg-open $x &
proc openURL {x} {
	if {[string match -* $x] || [regexp {[\r\n\x00]} $x]} {
		error "refusing unsafe URL or path: $x"
	}
	if {$::tcl_platform(platform) eq "windows"} {
		set rundll [auto_execok rundll32.exe]
		if {$rundll eq {}} {
			set rundll [auto_execok rundll32]
		}
		if {$rundll ne {}} {
			exec {*}$rundll url.dll,FileProtocolHandler $x &
		} else {
			if {[regexp {[&|<>^%"\r\n]} $x]} {
				error "refusing to pass unsafe URL to Windows shell"
			}
			set start [auto_execok start]
			if {$start eq {}} {
				if {[info exists ::env(COMSPEC)]} {
					set start [list $::env(COMSPEC) /c start]
				} else {
					set start [list cmd.exe /c start]
				}
			}
			exec {*}$start "" $x &
		}
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		exec open -- $x &
	} else {
		# Linux as now
		exec xdg-open $x &
	}
}

# Windows helper scripts run by the Windows Script Host.
#
# tkchesswiz.exe is a GUI-subsystem program, so Tcl's exec starts console
# programs detached (no console); powershell.exe then exits at once without
# running anything. wscript.exe is a GUI program and cscript.exe works
# without a console, so the Windows helpers are VBScript. Each script is
# written once per session into a directory of this process alone, so two
# instances (or two versions) never rewrite a script the other is running.
proc WinScript {name body} {
	variable WinScripts
	variable WinScriptDir
	if {[info exists WinScripts($name)] && [file isfile $WinScripts($name)]} {
		return $WinScripts($name)
	}
	if {![info exists WinScriptDir] || ![file isdirectory $WinScriptDir]} {
		set base ""
		foreach var {TEMP TMP} {
			if {[info exists ::env($var)] && [file isdirectory $::env($var)]} {
				set base $::env($var)
				break
			}
		}
		# never the working directory: these are scripts that get run
		if {$base eq ""} { error "no temporary directory for the helper scripts" }
		set n 0
		while {[file exists [set dir [file join $base chesswiz-[pid]-[incr n]]]]} {}
		file mkdir $dir
		set WinScriptDir $dir
	}
	set path [file join $WinScriptDir $name.vbs]
	set chan [open $path {WRONLY CREAT EXCL}]
	try { puts -nonewline $chan $body } finally { close $chan }
	return [set WinScripts($name) $path]
}

# SAPI voice; the text comes from CHESSWIZ_TTS_TEXT, so no quoting can
# break it; an optional argument is a WAV file to write instead of playing.
variable SpeakVbs {Set v = CreateObject("SAPI.SpVoice")
t = CreateObject("WScript.Shell").Environment("PROCESS")("CHESSWIZ_TTS_TEXT")
If WScript.Arguments.Count > 0 Then
	Set st = CreateObject("SAPI.SpFileStream")
	st.Open WScript.Arguments(0), 3
	Set v.AudioOutputStream = st
End If
v.Speak t
If WScript.Arguments.Count > 0 Then st.Close
}

proc WinSpeak {text wav async} {
	variable SpeakVbs
	set argv [list wscript //nologo //B [file nativename [WinScript speak $SpeakVbs]]]
	if {$wav ne ""} { lappend argv [file nativename $wav] }
	set ::env(CHESSWIZ_TTS_TEXT) $text
	try {
		if {$async} { exec {*}$argv & } else { ::util::execSafe {*}$argv }
	} finally {
		unset -nocomplain ::env(CHESSWIZ_TTS_TEXT)
	}
	return 1
}

# Text-to-speech synthesis.
# Windows: SAPI through wscript (see WinScript)
# macOS: say
# Linux: espeak-ng
# If wav is specified, writes audio to the specified WAV file.
proc speak {text {wav ""}} {
	set text [string trim $text]
	if {![string length $text]} { return 0 }
	if {$::tcl_platform(platform) eq "windows"} {
		return [WinSpeak $text $wav 0]
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		if {$wav ne ""} {
			::util::execSafe say -o $wav --data-format=LEI16@22050 -- $text
		} else {
			::util::execSafe say -- $text
		}
		return 1
	} else {
		# Linux as now
		if {$wav ne ""} {
			::util::execSafe espeak-ng -w $wav -s 165 -- $text
		} else {
			::util::execSafe espeak-ng -s 165 -- $text
		}
		return 1
	}
}

# Speak through the OS voice without blocking the GUI.
# Windows: SAPI through wscript; macOS: say.
# Returns 0 where there is no OS voice (Linux).
proc speakAsync {text} {
	set text [string trim $text]
	if {![string length $text]} { return 0 }
	if {$::tcl_platform(platform) eq "windows"} {
		return [WinSpeak $text "" 1]
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		exec say -- $text &
		return 1
	}
	return 0
}

variable ChildrenVbs {Set w = GetObject("winmgmts:\\.\root\cimv2")
For Each p In w.ExecQuery("SELECT ProcessId, CommandLine FROM Win32_Process WHERE ParentProcessId = " & WScript.Arguments(0))
	WScript.Echo p.ProcessId & " " & p.CommandLine
Next
}

# List child process lines for a given parent PID.
# Linux: exec pgrep -a -P pid
# macOS: exec pgrep -l -P pid
# Windows: WMI query through cscript (see WinScript)
proc children {{pid ""}} {
	variable ChildrenVbs
	if {$pid eq ""} { set pid [pid] }
	if {$::tcl_platform(platform) eq "windows"} {
		if {[catch {
			set out [::util::execSafe cscript //nologo [file nativename [WinScript children $ChildrenVbs]] $pid]
			set out [string trim $out]
		} res] || $out eq ""} {
			return "no child processes"
		}
		return $out
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		if {[catch { ::util::execSafe pgrep -l -P $pid } out]} { return "no child processes" }
		return [string trim $out]
	} else {
		# Linux as now
		if {[catch { ::util::execSafe pgrep -a -P $pid } out]} { return "no child processes" }
		return [string trim $out]
	}
}

# Read target of symbolic link (or Windows file link).
# Linux / macOS: exec readlink $path
# Windows: file readlink $path
proc readlink {path} {
	if {$::tcl_platform(platform) eq "windows"} {
		return [file readlink $path]
	} else {
		# Linux / Unix as now
		return [::util::execSafe readlink $path]
	}
}

# Find a working Python interpreter binary (python3, python, py).
proc python {} {
	if {![catch { ::util::execSafe python3 -c {import sys} }]} {
		return "python3"
	} elseif {![catch { ::util::execSafe python -c {import sys} }]} {
		return "python"
	}
	if {$::tcl_platform(platform) eq "windows"} {
		if {![catch { ::util::execSafe py -c {import sys} }]} {
			return "py"
		}
	}
	return ""
}

# Find a Python interpreter capable of importing the given module.
proc hasPythonModule {module} {
	set candidates {python3 python}
	if {$::tcl_platform(platform) eq "windows"} { lappend candidates py }
	set null [expr {$::tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}]
	foreach py $candidates {
		if {![llength [auto_execok $py]]} { continue }
		if {![catch { ::util::execSafe $py -c "import $module" 2> $null }]} {
			return $py
		}
	}
	return ""
}

# Run a command piping 'yes' on stdin for confirmations (such as xdg-mime).
proc execWithYes {args} {
	if {$::tcl_platform(platform) eq "windows"} {
		catch { ::util::execSafe cmd /c "echo y | {*}$args" }
	} else {
		# Linux as now
		::util::execSafe yes | {*}$args
	}
}

# Are file names case-insensitive on this system?
# Windows always is; macOS' default volumes are, but a volume may be
# case-sensitive, so the answer is only a first step (see sameFile).
proc caseInsensitivePaths? {} {
	if {$::tcl_platform(platform) eq "windows"} { return 1 }
	if {$::tcl_platform(os) eq "Darwin"} { return 1 }
	return 0
}

# Do two spellings name the same file?
# Paths reach the application in whatever form the source gave them: the
# file dialog, a drop, the single-instance hand-off, an options file
# written by an older build. On Windows the drive letter's case and the
# separators are not part of the name, and a link or a hard link is the
# same database. Used by the recent list, which must not lose an entry
# because it was written down differently.
proc sameFile {a b} {
	if {[string equal $a $b]} { return 1 }
	if {![string length $a] || ![string length $b]} { return 0 }

	if {[catch { set a [file normalize $a]; set b [file normalize $b] }]} {
		return 0
	}
	if {[string equal $a $b]} { return 1 }

	if {[caseInsensitivePaths?] && [string equal -nocase $a $b]} {
		# Same name up to case: the same file, unless the volume is
		# case-sensitive and both spellings really exist (two files).
		if {[catch { file stat $a sa }] || [catch { file stat $b sb }]} {
			return 1
		}
		return [expr {$sa(dev) == $sb(dev) && $sa(ino) == $sb(ino)}]
	}

	# Different spelling of one path (a link, a hard link, "x/../x"):
	# the disk decides, one inode is one database.
	if {[catch { file stat $a sa }] || [catch { file stat $b sb }]} { return 0 }
	if {!$sa(ino) || !$sb(ino)} { return 0 } ;# no usable identity here
	return [expr {$sa(dev) == $sb(dev) && $sa(ino) == $sb(ino)}]
}

# Touch a file (update mtime or create if absent).
proc touch {path} {
	if {$::tcl_platform(platform) eq "unix"} {
		::util::execSafe touch $path
	} else {
		if {[file exists $path]} {
			file mtime $path [clock seconds]
		} else {
			close [open $path a]
		}
	}
}

# Call after `package require tls`, before https requests. Packaged Windows
# and Aqua builds carry Mozilla roots for their private OpenSSL library;
# Unix/Linux builds use SSL_CERT_FILE/SSL_CERT_DIR or the system CA store.
# Preserve an explicit -cafile/-cadir already configured by a caller or test.
proc tlsInit {} {
	set cur {}
	if {[info exists ::tls::defaults]} {
		set cur $::tls::defaults
	}
	if {("-cafile" in $cur) || ("-cadir" in $cur)} {
		if {"-require" ni $cur} {
			::tls::init {*}$cur -require 1
		}
		return
	}

	set cafile ""
	set cadir ""
	if {$::tcl_platform(platform) eq "windows"} {
		set cafile [file join [file dirname [info nameofexecutable]] cacert.pem]
	} elseif {$::tcl_platform(os) eq "Darwin"} {
		set cafile [file join [file dirname [info nameofexecutable]] .. Resources cacert.pem]
	}
	if {$cafile eq "" || ![file isfile $cafile]} {
		set cafile ""
		if {[info exists ::env(SSL_CERT_FILE)] && [file isfile $::env(SSL_CERT_FILE)]} {
			set cafile $::env(SSL_CERT_FILE)
		} elseif {[info exists ::env(SSL_CERT_DIR)] && [file isdirectory $::env(SSL_CERT_DIR)]} {
			set cadir $::env(SSL_CERT_DIR)
		} else {
			foreach candidate {
				/etc/ssl/certs/ca-certificates.crt
				/etc/pki/tls/certs/ca-bundle.crt
				/etc/ssl/ca-bundle.pem
				/etc/ssl/cert.pem
			} {
				if {[file isfile $candidate]} {
					set cafile $candidate
					break
				}
			}
			if {$cafile eq "" && [file isdirectory /etc/ssl/certs]} {
				set cadir /etc/ssl/certs
			}
		}
	}

	if {$cafile ne ""} {
		::tls::init -cafile $cafile -require 1
	} elseif {$cadir ne ""} {
		::tls::init -cadir $cadir -require 1
	} else {
		::tls::init -require 1
	}
}

# HTTP invokes this command as ?socket options? host port. Derive SNI for
# each connection: the protocol registry is global, not specific to a host.
# Always pass -require 1 so peer certificate verification stays enforced
# even if another caller resets ::tls::init defaults.
proc tlsSocket {args} {
	set host [lindex $args end-1]
	set port [lindex $args end]
	set opts [lrange $args 0 end-2]
	return [::tls::socket -require 1 -servername $host {*}$opts $host $port]
}

# Call immediately before each HTTPS request. Other users of the global
# HTTP registry may replace or remove the handler; no module-local flag
# can establish that the current registration is still valid.
proc tlsRegister {} {
	package require http
	package require tls
	tlsInit
	::http::register https 443 ::platform::sys::tlsSocket
	if {$::tcl_platform(platform) eq "windows"} { PolledHttpWrite }
}

# On Windows, tcltls 1.7 stops raising writable events once a non-blocking
# write fills its 64 KB buffer, so http hangs on request bodies above 64 KB
# (multi-round assistant turns) until the timeout. Writing in blocking mode
# would freeze the event loop, request timeouts included, while a peer
# does not read (review finding NET-10). Instead a timer stands in for the
# missing events: it flushes what is buffered and, once that is gone,
# runs the writable handler for the next block. Nothing ever blocks.
proc PolledHttpWrite {} {
	if {[llength [info commands ::http::Write_unpolled]]} { return }
	rename ::http::Write ::http::Write_unpolled
	proc ::http::Write {token} {
		::http::Write_unpolled $token
		::platform::sys::HttpWritePoll $token
	}
}

variable HttpWriteTimer
array set HttpWriteTimer {}

proc HttpWritePoll {token} {
	variable HttpWriteTimer
	if {[info exists HttpWriteTimer($token)]} {
		after cancel $HttpWriteTimer($token)
		unset HttpWriteTimer($token)
	}
	upvar 0 $token state
	if {![info exists state(sock)]} { return }
	set sock $state(sock)
	if {$sock ni [chan names] || [catch { chan event $sock writable } script] || $script eq ""} {
		return ;# the body is sent or the request is over
	}
	set HttpWriteTimer($token) [after 20 [list ::platform::sys::HttpWriteTick $token $sock]]
}

proc HttpWriteTick {token sock} {
	variable HttpWriteTimer
	unset -nocomplain HttpWriteTimer($token)
	upvar 0 $token state
	if {![info exists state(sock)] || $state(sock) ne $sock || $sock ni [chan names]} { return }
	if {[catch { chan event $sock writable } script] || $script eq ""} { return }
	catch { flush $sock } ;# non-blocking: writes what the channel takes now
	if {[chan pending output $sock] > 0} {
		HttpWritePoll $token
	} else {
		uplevel #0 $script ;# the next block; http::Write schedules the next tick
	}
}

} ;# namespace ::platform::sys
