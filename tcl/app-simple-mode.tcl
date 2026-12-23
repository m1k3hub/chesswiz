# ======================================================================
# ::simplemode -- Simple vs. Classic Workspace Mode.
#
# Gives newcomers and everyday improvers a calm, uncluttered workspace
# focused on the Board, Assistant/Notation, and 4 high-frequency actions
# (Visual Game Review, Play Engine, Sync Games, Switch to Classic Mode)
# while preserving the full Classic Scid/ChessBase workspace one click away.
#
# Public API:
#   ::simplemode::enabled?
#   ::simplemode::setEnabled $flag
#   ::simplemode::toggle
#   ::simplemode::menuLabel
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-simple-mode
}

package require Tcl 8.5

namespace eval simplemode {

namespace eval mc {
	set MenuSimple		"Simple Mode"
	set MenuClassic		"Classic Mode (Exit Simple Mode)"
	set ReviewBtn		"Visual Game Review"
	set PlayBtn			"Play Engine"
	set SyncBtn			"Sync Games"
	set ClassicBtn		"Classic Mode"
	set ModeBadge		"Simple Mode"
}

array set Options {
	enabled 0
}

array set Priv {
	bar			{}
	savedPanes	{}
	applied		0
}

} ;# namespace simplemode


proc ::simplemode::enabled? {} {
	variable Options
	return [expr {[string is true -strict $Options(enabled)] ? 1 : 0}]
}


proc ::simplemode::menuLabel {} {
	if {[llength [info commands ::menu::MC]]} {
		return [::menu::MC [expr {[enabled?] ? "ClassicMode" : "SimpleMode"}]]
	}
	return [expr {[enabled?] ? $::simplemode::mc::MenuClassic : $::simplemode::mc::MenuSimple}]
}


proc ::simplemode::toggle {} {
	return [setEnabled [expr {![enabled?]}]]
}


proc ::simplemode::setEnabled {flag} {
	variable Options
	variable Priv

	set on [expr {[string is true -strict $flag] ? 1 : 0}]
	set Options(enabled) $on

	if {$on} {
		ApplySimple
	} else {
		RestoreClassic
	}
	return $on
}


proc ::simplemode::ApplySimple {} {
	variable Priv

	if {[llength [info commands ::application::switchTab]]} {
		catch { ::application::switchTab board }
	}
	# Snapshot and gently tuck secondary panes (like Tree) in Simple Mode
	if {!$Priv(applied)} {
		set Priv(savedPanes) {}
		if {[info exists ::application::Vars(board:twm)]
		 && [winfo exists $::application::Vars(board:twm)]} {
			set twm $::application::Vars(board:twm)
			foreach p {tree explorer} {
				if {$p in [$twm leaves] && [$twm isdocked $p]} {
					lappend Priv(savedPanes) $p
					catch { ::application::twm::ChangeState $twm $p }
				}
			}
		}
		set Priv(applied) 1
	}
	# Ensure Assistant is visible beside the board
	if {[llength [info commands ::application::assistant::show]]} {
		catch { ::application::assistant::show }
	}
	ShowQuickBar
}


proc ::simplemode::RestoreClassic {} {
	variable Priv

	HideQuickBar
	if {$Priv(applied)} {
		if {[info exists ::application::Vars(board:twm)]
		 && [winfo exists $::application::Vars(board:twm)]} {
			set twm $::application::Vars(board:twm)
			foreach p $Priv(savedPanes) {
				if {$p ni [$twm leaves]} {
					catch { ::application::twm::ChangeState $twm $p }
				}
			}
		}
		set Priv(savedPanes) {}
		set Priv(applied) 0
	}
}


proc ::simplemode::ShowQuickBar {} {
	variable Priv
	variable mc

	if {![llength [info commands winfo]] || ![winfo exists .application]} { return }
	set host .application.nb.board
	if {![winfo exists $host]} { return }
	set bar $host.__simplebar__
	if {[winfo exists $bar]} {
		if {[winfo manager $bar] eq ""} {
			lassign [grid size $host] cols rows
			grid $bar -row $rows -column 0 -columnspan [expr {max(1, $cols)}] -sticky ew
		}
		return $bar
	}

	ttk::frame $bar -padding {10 3}
	ttk::button $bar.exit   -text $mc::ClassicBtn -command [list ::simplemode::setEnabled 0]
	ttk::button $bar.sync   -text $mc::SyncBtn   -command [namespace code OnSync]
	ttk::button $bar.play   -text $mc::PlayBtn   -command [namespace code OnPlay]
	ttk::button $bar.review -text $mc::ReviewBtn -command [namespace code OnReview]
	ttk::separator $bar.sep -orient vertical
	ttk::label $bar.badge -text $mc::ModeBadge -font {TkDefaultFont 9 bold}

	# Right-align quick actions so the bottom-left background toast never overlaps them
	pack $bar.exit -side right -padx {6 0}
	pack $bar.sync $bar.play $bar.review -side right -padx {4 0}
	pack $bar.sep -side right -fill y -padx 8
	pack $bar.badge -side right -padx {0 4}

	lassign [grid size $host] cols rows
	grid $bar -row $rows -column 0 -columnspan [expr {max(1, $cols)}] -sticky ew
	set Priv(bar) $bar
	return $bar
}


proc ::simplemode::HideQuickBar {} {
	variable Priv
	if {$Priv(bar) ne "" && [winfo exists $Priv(bar)]} {
		destroy $Priv(bar)
	}
	set Priv(bar) {}
}


proc ::simplemode::OnReview {} {
	if {[llength [info commands ::gamereview::run]]} {
		::gamereview::run .application
	}
}


proc ::simplemode::OnPlay {} {
	if {[llength [info commands ::playengine::open]]} {
		::playengine::open .application
	}
}


proc ::simplemode::OnSync {} {
	if {[llength [info commands ::application::onboarding::open]]} {
		::application::onboarding::open .application
	}
}


proc ::simplemode::WriteOptions {chan} {
	::options::writeItem $chan [namespace current]::Options
}

if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::simplemode::WriteOptions
}

# vi:set ts=3 sw=3:
