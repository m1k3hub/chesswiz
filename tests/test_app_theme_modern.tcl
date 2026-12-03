# ======================================================================
# Scidb App Test — Modern Light ttk Theme & Simple/Classic Workspace Mode
# (tcl/themes/ttk/modern.tcl, tcl/app-simple-mode.tcl)
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

tcltest::test modern-theme-registered {modern theme is loaded and registered in ttk} -body {
	set inTtk [expr {"modern" in [ttk::style theme names]}]
	set testMenu [menu .modernThemeTestMenu -tearoff 0]
	::menu::FillTheme $testMenu
	set found 0
	set end [$testMenu index end]
	if {$end ne "none"} {
		for {set i 0} {$i <= $end} {incr i} {
			if {[$testMenu type $i] eq "radiobutton" && [$testMenu entrycget $i -value] eq "modern"} {
				set found 1
				break
			}
		}
	}
	destroy $testMenu
	list $inTtk $found
} -result {1 1}

tcltest::test modern-theme-apply-and-switch {switching modern -> dark -> modern updates styles cleanly} -body {
	set prev [::theme::currentTheme]
	::theme::setTheme modern
	update
	set cur1 [::theme::currentTheme]
	set dark1 [::theme::isDark]
	set bg1 [ttk::style lookup TFrame -background]
	set fg1 [ttk::style lookup TLabel -foreground]
	set acc1 [ttk::style lookup TProgressbar -background]

	::theme::setTheme dark
	update
	set dark2 [::theme::isDark]

	::theme::setTheme $prev
	update
	list $cur1 $dark1 $bg1 $fg1 $acc1 $dark2
} -result {modern 0 #f6f8fa #1f2328 #2563eb 1}

tcltest::test simple-mode-toggle-and-restore {Simple Mode shows quick bar, hides secondary panes, and restores cleanly} -body {
	set wasOn [::simplemode::enabled?]
	set hasAction [dict exists $::action::Registry menu.view.simple_mode]
	set hasCap [::capability::present simplemode]

	::simplemode::setEnabled 1
	update
	set onState [::simplemode::enabled?]
	set barExists [winfo exists .application.nb.board.__simplebar__]
	set lblOn [::simplemode::menuLabel]

	::simplemode::setEnabled 0
	update
	set offState [::simplemode::enabled?]
	set barAfter [winfo exists .application.nb.board.__simplebar__]
	set lblOff [::simplemode::menuLabel]

	::simplemode::setEnabled $wasOn
	list $hasAction $hasCap $onState $barExists [string match "*Classic*" $lblOn] $offState $barAfter [string match "Simple*" $lblOff]
} -result {1 1 1 1 1 0 0 1}

tcltest::test simple-mode-tier0-routing {Assistant Tier-0 routes simple mode, classic mode, and modern theme offline} -body {
	set m1 [::application::assistant::MatchLocalTier0 "simple mode"]
	set m2 [::application::assistant::MatchLocalTier0 "focus mode"]
	set m3 [::application::assistant::MatchLocalTier0 "classic mode"]
	set m4 [::application::assistant::MatchLocalTier0 "modern theme"]
	list \
		[dict get $m1 kind]:[dict get $m1 enabled] \
		[dict get $m2 kind]:[dict get $m2 enabled] \
		[dict get $m3 kind]:[dict get $m3 enabled] \
		[dict get $m4 kind]:[dict get $m4 name]
} -result {simplemode:1 simplemode:1 simplemode:0 tool:configure_ui}

tcltest::cleanupTests
