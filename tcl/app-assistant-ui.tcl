# ======================================================================
# ::application::assistant -- assistant pane UI, prompt history, and remote terminal transport
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-assistant-ui
}

namespace eval ::application::assistant {}

# ----------------------------------------------------------------------
# The pane, built by ::application::BuildPane.
# ======================================================================
proc ::application::assistant::build {frame width height} {
	variable Priv
	variable PaneTitle
	variable mc

	set PaneTitle $::application::twm::mc::Pane(assistant)

	set bottom [ttk::frame $frame.bottom]
	set entry [ttk::entry $bottom.entry]
	set send [ttk::button $bottom.send -text $mc::Send -command [namespace code SendEntry]]
	set stop [ttk::button $bottom.stop -text $mc::Stop -state disabled -command [namespace code cancel]]
	set clear [ttk::button $bottom.clear -text $mc::Clear -command [namespace code clear]]
	# One click collapses the startup panel and clears its option (VAL-AI-011).
	set hide [ttk::button $bottom.hide -text $::application::assistant::panel::mc::Hide \
		-command ::application::assistant::panel::Hide]
	pack $hide -side right -padx {2 4} -pady 4
	pack $clear -side right -padx {2 4} -pady 4
	pack $stop -side right -padx 2 -pady 4
	pack $send -side right -padx 2 -pady 4
	pack $entry -side left -fill x -expand yes -padx {4 2} -pady 4
	# Speech input enters only through the Ask field (VAL-AI-005); the
	# assistant pane keeps no microphone of its own. Older builds without
	# the Ask field still get the voice button.
	set mic {}
	if {[llength [info commands ::application::ask::Entry]] == 0 \
	 && [llength [info commands ::application::voice::toggle]]} {
		set mic [ttk::button $bottom.mic -text $::application::voice::mc::Speak \
			-command ::application::voice::toggle]
		pack $mic -side right -padx 2 -pady 4
	}

	set status [ttk::label $frame.status -anchor w -relief sunken -borderwidth 1]

	set sw [ttk::frame $frame.sw]
	set text [tk::text $sw.text -wrap word -width 1 -height 1 -state disabled \
		-borderwidth 0 -padx 6 -pady 4]
	ttk::scrollbar $sw.sb -command [list $text yview]
	$text configure -yscrollcommand [list $sw.sb set]
	pack $sw.sb -side right -fill y
	pack $text -side left -fill both -expand yes

	ConfigureTags $text
	bind $text <<ThemeChanged>> [namespace code [list ConfigureTags $text]]

	pack $status -side bottom -fill x
	pack $bottom -side bottom -fill x
	pack $sw -fill both -expand yes
	# the offers of the moment (app-assistant-offers.tcl)
	if {[llength [info commands ::application::assistant::offers::attach]]} {
		::application::assistant::offers::attach $frame
	}
	# startup suggestions, chosen from the registry (app-assistant-panel.tcl)
	if {[llength [info commands ::application::assistant::panel::Attach]]} {
		::application::assistant::panel::Attach $frame
	}

	bind $entry <Return> [namespace code SendEntry]
	bind $entry <Escape> [namespace code { if {$::application::assistant::Priv(busy)} { ::application::assistant::cancel; break } }]
	bind $text <Escape> [namespace code { if {$::application::assistant::Priv(busy)} { ::application::assistant::cancel; break } }]
	# history: Up/Down step through earlier requests that start with what
	# is typed; Tab (or Right at the end) takes the suggested completion
	bind $entry <Up> "[namespace code [list HistoryStep -1]]; break"
	bind $entry <Down> "[namespace code [list HistoryStep 1]]; break"
	bind $entry <Tab> "[namespace code HistoryAccept]; break"
	bind $entry <Right> "if {\[[namespace code HistoryAccept]\]} break"
	bind $entry <KeyRelease> [namespace code [list HistorySuggest %K]]

	set Priv(window) $frame
	set Priv(text) $text
	set Priv(entry) $entry
	set Priv(send) $send
	set Priv(stop) $stop
	set Priv(clear) $clear
	set Priv(mic) $mic
	set Priv(status) $status
	set Priv(hide) $hide
	if {[llength $mic]} { ::application::voice::attach $mic $status }

	# a rebuilt pane (layout change) replays the conversation
	set replay 0
	foreach m $Priv(messages) {
		switch -- [dict get $m role] {
			user		{ Append user [dict get $m content]; set replay 1 }
			assistant {
				if {[dict exists $m content] && [string length [dict get $m content]]} {
					Append assistant [dict get $m content]
				}
			}
		}
	}
	if {!$replay} { Greet }
	SetBusy $Priv(busy)
	# a language switch relabels the pane in place, without rebuilding the
	# conversation; the offers frame relabels itself (app-assistant-offers.tcl)
	bind $frame <<LanguageChanged>> [namespace code Relabel]
}


proc ::application::assistant::ConfigureTags {text} {
	if {![winfo exists $text]} { return }
	if {[namespace exists ::theme] && [info procs ::theme::isDark] ne "" && [::theme::isDark]} {
		$text configure -background #1b1f27 -foreground #e6edf3
		$text tag configure user -foreground #79c0ff -spacing1 6
		$text tag configure assistant -foreground #e6edf3 -spacing1 2
		$text tag configure tool -foreground #9ca3af -font TkFixedFont
		$text tag configure error -foreground #ff7b72
		$text tag configure info -foreground #9ca3af
	} else {
		$text tag configure user -foreground #1f4e8c -spacing1 6
		$text tag configure assistant -foreground {} -spacing1 2
		$text tag configure tool -foreground #707070 -font TkFixedFont
		$text tag configure error -foreground darkred
		$text tag configure info -foreground #707070
	}
	if {[llength [info commands ::application::assistant::ConfigureLinkTags]]} {
		ConfigureLinkTags $text
	}
}


proc ::application::assistant::activate {frame flag} {}


proc ::application::assistant::closed {frame} {
	variable Priv

	if {$frame ne $Priv(window)} { return }
	foreach key {window text entry send stop clear mic status} { set Priv($key) {} }
}


proc ::application::assistant::Greet {} {
	variable Priv
	variable mc

	if {[info exists Priv(startup)] && $Priv(startup)
	 && [llength [info commands ::application::assistant::panel::StartupGreeting]]} {
		Append info [::application::assistant::panel::StartupGreeting]
	} else {
		Append info $mc::Greeting
	}
	# no local model is connected on its own: the default is the cloud pick
	# (::ai::provider::frontier); a local model is the user's choice
	if {[info exists Priv(startup)] && $Priv(startup)
	 && [llength [info commands ::application::setupscan::firstStart]]} {
		after idle { catch { ::application::setupscan::firstStart } }
	}
	if {[llength [info commands ::application::assistant::panel::AfterGreeting]]} {
		catch { ::application::assistant::panel::AfterGreeting }
	}
	if {[info exists ::application::onboarding::Options(username)]
	 && [string trim $::application::onboarding::Options(username)] eq ""
	 && [llength [info commands ::application::assistant::AppendChips]]} {
		catch {
			AppendChips [list \
				[list "Connect Lichess / Chess.com\u2026" [list ::application::onboarding::open .application]] \
				[list "Review my last game" [list ::application::assistant::QuickAsk "Review my last game"]]]
		}
	}
	if {$Priv(debug)} { Append info $mc::DebugGreeting }
}


proc ::application::assistant::SendEntry {} {
	variable Priv

	if {![winfo exists $Priv(entry)]} { return }
	set request [$Priv(entry) get]
	if {![string length [string trim $request]] || $Priv(busy)} { return }
	# Offline-first Tier-0: run local deterministic commands, engine checks and
	# built-in grammar commands immediately without requiring a cloud API key.
	set localOk [expr {[llength [info commands ::application::assistant::CanHandleLocally]]
		&& [CanHandleLocally $request]}]
	if {!$localOk && [llength [info commands ::application::assistant::ModelConfigured?]]
	 && ![ModelConfigured?]} {
		$Priv(entry) delete 0 end
		HistoryAdd $request
		ShowOfflineGuidance $request
		return
	}
	if {!$localOk && ![::application::ai::cloudReady $Priv(window)]} { return }
	$Priv(entry) delete 0 end
	HistoryAdd $request
	ask $request
}


# ----------------------------------------------------------------------
# Input history, newest last, saved in the options file.
# ======================================================================
# (the options file may have set it already)
if {![info exists ::application::assistant::History]} { set ::application::assistant::History {} }
variable ::application::assistant::HistoryMax 200


proc ::application::assistant::HistoryAdd {request} {
	variable History
	variable HistoryMax
	variable Priv

	set request [string trim $request]
	set i [lsearch -exact $History $request]
	if {$i >= 0} { set History [lreplace $History $i $i] }
	lappend History $request
	if {[llength $History] > $HistoryMax} { set History [lrange $History end-[expr {$HistoryMax - 1}] end] }
	set Priv(histPos) -1
}


# The earlier requests that start with <prefix>, newest first, no repeats.
proc ::application::assistant::HistoryMatches {prefix} {
	variable History
	set result {}
	foreach h [lreverse $History] {
		if {[string equal -nocase -length [string length $prefix] $prefix $h] && $h ne $prefix} {
			lappend result $h
		}
	}
	return $result
}


# Up (-1) / Down (1): the previous / next earlier request starting with the
# text typed before the first step; Down past the newest restores it.
proc ::application::assistant::HistoryStep {dir} {
	variable Priv

	set e $Priv(entry)
	if {$Priv(histPos) < 0} {
		$e selection clear
		set Priv(histPrefix) [string range [$e get] 0 [expr {[$e index insert] - 1}]]
	}
	set matches [HistoryMatches $Priv(histPrefix)]
	set pos [expr {$Priv(histPos) - $dir}]
	if {$pos >= [llength $matches]} { bell; return }
	set Priv(histPos) [expr {$pos < 0 ? -1 : $pos}]
	set text [expr {$pos < 0 ? $Priv(histPrefix) : [lindex $matches $pos]}]
	$e delete 0 end
	$e insert 0 $text
	$e icursor end
	$e xview end
}


# While typing at the end of the line, show the newest matching request's
# rest as a selection; typing on simply replaces it.
proc ::application::assistant::HistorySuggest {key} {
	variable Priv

	set e $Priv(entry)
	if {$key in {Up Down Left Right Home End Tab Return Escape Shift_L Shift_R
			Control_L Control_R Alt_L Alt_R BackSpace Delete}} { return }
	set Priv(histPos) -1
	set typed [$e get]
	if {[$e index insert] != [$e index end] || [string length [string trim $typed]] < 2} { return }
	set match [lindex [HistoryMatches $typed] 0]
	if {$match eq ""} { return }
	set n [string length $typed]
	$e insert end [string range $match $n end]
	$e selection range $n end
	$e icursor $n
}


# Take the suggestion shown; 1 when there was one.
proc ::application::assistant::HistoryAccept {} {
	variable Priv

	set e $Priv(entry)
	if {![$e selection present] || [$e index sel.last] != [$e index end]} { return 0 }
	$e selection clear
	$e icursor end
	$e xview end
	return 1
}


proc ::application::assistant::WriteHistory {chan} {
	puts $chan [list set ::application::assistant::History $::application::assistant::History]
}
if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::application::assistant::WriteHistory
}


# A language switch: the pane's own widgets take their text in the new
# language -- Send, Clear, the status line (Ready/Thinking, or the voice's
# Listening while it records), the voice button and the pane's name, which
# the notebook tab and the floating window are titled from (PaneTitle is
# the pane's name variable, see ::application::nameVarFromUid). The
# conversation is left as it is: what the model wrote stays in the
# language it was written in.
proc ::application::assistant::Relabel {} {
	variable Priv
	variable PaneTitle
	variable mc

	if {[info exists ::application::twm::mc::Pane(assistant)]} {
		set PaneTitle $::application::twm::mc::Pane(assistant)
	}
	if {![winfo exists $Priv(window)]} { return }
	if {[winfo exists $Priv(send)]} { $Priv(send) configure -text $mc::Send }
	if {[winfo exists $Priv(clear)]} { $Priv(clear) configure -text $mc::Clear }
	SetBusy $Priv(busy)
	# the voice button takes its own labels and, while it records, it owns
	# the status line the SetBusy above just wrote
	if {[winfo exists $Priv(mic)] && [llength [info commands ::application::voice::Refresh]]} {
		catch { ::application::voice::Refresh }
	}
	return
}


proc ::application::assistant::SetBusy {flag} {
	variable Priv
	variable mc

	set Priv(busy) $flag
	if {![winfo exists $Priv(window)]} { return }
	$Priv(send) configure -state [expr {$flag ? "disabled" : "normal"}]
	if {[info exists Priv(stop)] && $Priv(stop) ne "" && [winfo exists $Priv(stop)]} {
		$Priv(stop) configure -state [expr {$flag ? "normal" : "disabled"}]
	}
	$Priv(status) configure -text [expr {$flag ? $mc::Thinking : $mc::Ready}]
}


proc ::application::assistant::Append {tag text} {
	variable Priv

	if {![winfo exists $Priv(text)]} { return }
	set prefix [expr {$tag eq "user" ? "> " : ""}]
	$Priv(text) configure -state normal
	set startIdx [$Priv(text) index "end - 1 char"]
	$Priv(text) insert end "$prefix$text\n" $tag
	set endIdx [$Priv(text) index "end - 1 char"]
	if {$tag eq "assistant" && [llength [info commands ::application::assistant::DecorateAssistantLine]]} {
		catch { DecorateAssistantLine $Priv(text) $startIdx $endIdx "$prefix$text" }
	}
	$Priv(text) configure -state disabled
	$Priv(text) see end
}

# ----------------------------------------------------------------------
# Terminal sessions (--ask, --chat): the server end of the protocol in
# ::remote (tcl/exec.tcl). Requests share the conversation with the pane;
# confirmations are asked in the terminal.
# ======================================================================
proc ::application::assistant::attach {chan} {
	variable ::application::ai::Config
	variable Priv

	fconfigure $chan -blocking 0 -buffering line -encoding utf-8
	set Priv(answer:$chan) {}
	Send $chan hello $Config(model) $Priv(debug)
	fileevent $chan readable [namespace code [list RemoteRead $chan]]
}


proc ::application::assistant::Send {chan args} {
	catch { puts $chan [::remote::encodeLine {*}$args] }
}


proc ::application::assistant::RemoteRead {chan} {
	variable Priv

	if {[catch { gets $chan line } n] || $n < 0} {
		if {[catch { eof $chan } eof] || $eof} { RemoteClosed $chan }
		return
	}
	if {[catch { set args [lassign [::remote::decodeLine $line] kind] }]} {
		Send $chan error "garbled request"
		Send $chan ready
		return
	}

	switch -- $kind {
		ask {
			set request [lindex $args 0]
			if {![string length [string trim $request]]} {
				Send $chan error "empty request"
				Send $chan ready
			} elseif {![ask $request \
					-observer [namespace code [list RemoteEvent $chan]] \
					-confirm [namespace code [list RemoteConfirm $chan]]]} {
				Send $chan error "the assistant is busy with another request"
				Send $chan ready
			}
		}
		confirm {
			set Priv(answer:$chan) [expr {[string is true -strict [lindex $args 0]] ? 1 : 0}]
		}
		clear {
			clear
			Send $chan ready
		}
		default {
			Send $chan error "unknown request '$kind'"
			Send $chan ready
		}
	}
}


proc ::application::assistant::RemoteEvent {chan kind args} {
	Send $chan $kind {*}$args
	if {$kind in {reply error}} { Send $chan ready }
}


proc ::application::assistant::RemoteConfirm {chan what} {
	variable Priv

	if {$chan ni [chan names]} { return 0 }
	set Priv(answer:$chan) {}
	if {[catch { puts $chan [::remote::encodeLine confirm $what] }]} {
		RemoteClosed $chan
		return 0
	}
	# wait for the terminal; a closed connection counts as "no"
	while {[info exists Priv(answer:$chan)] && $Priv(answer:$chan) eq ""} {
		vwait [namespace current]::Priv(answer:$chan)
	}
	if {![info exists Priv(answer:$chan)]} { return 0 }
	return $Priv(answer:$chan)
}


proc ::application::assistant::RemoteClosed {chan} {
	variable Priv

	catch { close $chan }
	if {[info exists Priv(answer:$chan)] && $Priv(answer:$chan) eq ""} {
		set Priv(answer:$chan) 0
	}
	# let a pending request finish without reporting to a dead channel
	if {[string match *RemoteEvent*$chan* $Priv(observer)]} { set Priv(observer) {} }
	if {[string match *RemoteConfirm*$chan* $Priv(reqconfirm)]} {
		set Priv(reqconfirm) {apply {{w} {return 0}}}
	}
	after idle [list array unset [namespace current]::Priv answer:$chan]
}


# --chat when no instance was running: this instance chats with itself
# from the terminal it was started in, once it is ready.
proc ::application::assistant::StartTerminalChat {} {
	if {![::application::ready?]} {
		after 500 [namespace code StartTerminalChat]
		return
	}
	::remote::assistantClient $::remote::Vars(port) chat {} \
		[list apply {{status args} { puts "(chat closed; $::scidb::app keeps running)" }}]
}

if {[llength [info commands ::process::testOption]] && [::process::testOption chat]} {
	after 1000 ::application::assistant::StartTerminalChat
}

# vi:set ts=3 sw=3:
