# ======================================================================
# Author : $Author$
# Version: $Revision: 1519 $
# Date   : $Date: 2018-09-11 07:41:52 -0400 (Tue, 11 Sep 2018) $
# Url    : $URL$
# ======================================================================

# ======================================================================
# Copyright: (C) 2009-2013 Gregor Cramer
# Modified for Chesswiz, 2026; see docs/UPSTREAM.md
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

::util::source miscellaneous-widget-functions

namespace eval widget {
namespace eval mc {

set Label(ok)			"&OK"
set Label(cancel)		"&Cancel"
set Label(apply)		"&Apply"
set Label(reset)		"&Reset"
set Label(close)		"&Close"
set Label(clear)		"C&lear"
set Label(import)		"&Import"
set Label(revert)		"&Revert"
set Label(update)		"&Update"
set Label(previous)	"&Previous"
set Label(next)		"&Next"
set Label(last)		"Las&t"
set Label(first)		"&First"
set Label(help)		"&Help"
set Label(start)		"&Start"
set Label(new)			"&New"
set Label(save)		"&Save"
set Label(delete)		"&Delete"

set Control(minimize)	"Minimize"
set Control(restore)		"Leave Full-screen"
set Control(close)		"Close"

} ;# namespace mc

set Priv(busy:state) 0
set Priv(busy:locked) 0


set ButtonOrder \
	{ new delete save previous next clear update close ok apply cancel revert reset help hlp }
	

proc focusNext {w next} { set [namespace current]::Priv(next:$w) $next }
proc focusPrev {w prev} { set [namespace current]::Priv(prev:$w) $prev }


proc bindMouseWheel {w {number 5} {units "units"}} {
	switch [tk windowingsystem] {
		x11 {
			bind $w <Button-4> [list %W yview scroll -$number $units]
			bind $w <Button-5> [list %W yview scroll +$number $units]
		}
		aqua {
			bind $w <MouseWheel> "%W yview scroll \[expr {-(%D)}\] $units"
		}
		win32 {
			bind $w <MouseWheel> "%W yview scroll \[expr {-(%D/120)*max(1,$number - 1)}\] $units"
		}
	}
	if {[string first . $w] >= 0} {
		if {[tk windowingsystem] eq "x11"} {
			bind $w <Button-4> {+ break }
			bind $w <Button-5> {+ break }
		} else {
			bind $w <MouseWheel> {+ break }
		}
	}
}


proc showTrace {path text useHorzScroll closeCmd} {
	set txt $path.f.text

	if {[winfo exists $path]} {
		$txt configure -state normal
		$txt delete 1.0 end
	} else {
		tk::toplevel $path -class Scidb
		set f [::ttk::frame $path.f -takefocus 0]

		if {$useHorzScroll} {
			set wrap none
			set xscrollcommand [list -xscrollcommand [list $f.hsb set]]
		} else {
			set wrap word
			set xscrollcommand {}
		}
		tk::text $f.text \
			-width 100 \
			-height 40 \
			-yscrollcommand [list $f.vsb set] \
			{*}$xscrollcommand \
			-wrap $wrap \
			-setgrid 1 \
			;
		if {$useHorzScroll} {
			ttk::scrollbar $f.hsb -orient horizontal -command [list $f.text xview]
		}
		ttk::scrollbar $f.vsb -orient vertical -command [list ::widget::textLineScroll $f.text]
		pack $f -expand yes -fill both
		grid $f.text -row 1 -column 1 -sticky nsew
		if {$useHorzScroll} {
			grid $f.hsb  -row 2 -column 1 -sticky ew
		}
		grid $f.vsb  -row 1 -column 2 -sticky ns
		grid rowconfigure $f 1 -weight 1
		grid columnconfigure $f 1 -weight 1
		dialogButtons $path close
		if {[llength $closeCmd]} {
			$path.close configure -command $closeCmd
		}
#		::util::place $path -parent $w -position center
		wm protocol $path WM_DELETE_WINDOW $closeCmd
		wm deiconify $path
	}

	$txt insert end $text
	$txt configure -state disabled
}


proc textIsEmpty? {w} {
	if {[$w compare end > 2.0]} { return 0 }
	return [expr {[$w count -chars 1.0 2.0] <= 1}]
}


proc textLineScroll {w cmd args} {
	switch $cmd {
		moveto {
			lassign $args fraction
			set fraction [expr {min(1.0, max(0.0, $fraction))}]
			lassign [$w yview] first last

			set incr     [font metrics [$w cget -font] -linespace]
			set height   [expr {max(1, [winfo height $w] - 2*([$w cget -borderwidth] + [$w cget -pady]))}]
			set visible  [expr {double($height)/$incr}]
			set total    [expr {int($visible/($last - $first) + 0.5)}]
			set topline  [expr {int($fraction*double($total) + 0.5)}]

			if {$total > 0} {
				$w yview moveto [expr {double($topline)/double($total)}]
			}
		}

		default {
			$w yview $cmd {*}$args
		}
	}
}


proc textPreventSelection {w} {
	bind $w <Double-1>			{ break }
	bind $w <Triple-1>			{ break }
	bind $w <B1-Motion>			{ break }
	bind $w <B2-Motion>			{ break }
	bind $w <ButtonPress-2>		{ break }
	bind $w <ButtonRelease-2>	{ break }
}


proc notebookSetLabel {nb id text} {
	lassign [::tk::UnderlineAmpersand $text] text idx
	$nb tab $id -text [::mc::stripAmpersand $text] -underline $idx
}


proc notebookTextvarHook {nb id var {args {}}} {
	SetNotebookLabel $nb $id $var $args
	set cmd [list [namespace current]::SetNotebookLabel $nb $id $var $args]
	trace add variable $var write $cmd
	bind $nb <Destroy> "+
		if {{$nb} eq {%W}} { trace remove variable $var write {$cmd} }
	"
}


proc menuTextvarHook {m index var {args {}}} {
	SetMenuLabel $m $index $var $args
	set cmd [list [namespace current]::SetMenuLabel $m $index $var $args]
	trace add variable $var write $cmd
	# A later language switch must not call entryconfigure on a menu that a
	# popup or a board rebuild has already destroyed. Remove the trace with
	# its menu; SetMenuLabel also drops it defensively when it sees a dead
	# path (a copy operation can report Destroy before the widget is gone).
	bind $m <Destroy> "+
		if {{$m} eq {%W}} { catch { trace remove variable $var write {$cmd} } }
	"
}


proc dialogWatch {dlg} {
	variable Priv
	bind $dlg <Visibility> [namespace code [list Visibility %W $dlg %s]]
}


proc dialogGeometry {dlg parent args} {
	uplevel 1 { set ::widget::ns_ [namespace current] }
	variable ns_
	array set opts { -init "" -widthincr 0 -heightincr 0 }
	array set opts $args
	set gvar ${ns_}::widget:Geometry
	if {![info exists $gvar]} {
		if {[scan $opts(-init) "%dx%d%d%d" tw th tx ty] == 4} {
			set $gvar [list $tx $ty $tw $th]
		} elseif {[scan $opts(-init) "%dx%d" tw th] == 2} {
			set $gvar [list $tw $th]
		} else {
			set $gvar {}
		}
	}
	bind $dlg <Configure> +[list ::widget::RecordGeometry $dlg \
		[winfo toplevel $parent] $gvar $opts(-widthincr) $opts(-heightincr)]
	if {[llength $gvar] == 0} { return }
	if {[scan [wm geometry [winfo toplevel $parent]] "%dx%d%d%d" tw th tx ty] != 4} { return }
	if {[llength [set $gvar]] == 4} {
		lassign [set $gvar] gx gy gw gh
		set rx [expr {$tx + $gx}]
		set ry [expr {$ty + $gy}]
		set rw [winfo reqwidth $dlg]
		set rh [winfo reqheight $dlg]
		lassign [::util::place::clampRoot $rx $ry $rw $rh [winfo workarea $dlg]] rx ry
		set wd [expr {max(1, $gw)}]
		set ht [expr {max(1, $gh)}]
		wm geometry $dlg ${wd}x${ht}+${rx}+${ry}
	} elseif {[llength [set $gvar]] == 2} {
		lassign [set $gvar] gw gh
		set wd [expr {max(1, $gw)}]
		set ht [expr {max(1, $gh)}]
		wm geometry $dlg ${wd}x${ht}
	} else {
		::util::place $dlg -parent $parent -position center
	}
}


proc dialogRaise {dlg} {
	variable Priv

	switch [wm state $dlg] {
		withdrawn - iconic - icon {
			wm deiconify $dlg
		}

		default {
			if {[checkIsKDE]} {
				if {	![info exists Priv(visibility:$dlg)]
					|| $Priv(visibility:$dlg) ne "VisibilityUnobscured"} {
					# stupid handling of KDE: without withdrawing
					# the window will not be raised
					set geom [wm geometry $dlg]
					if {[string length $geom]} {
						set geom [string range $geom [string first + $geom] end]
						catch { wm geometry $dlg $geom }
					}
					wm withdraw $dlg
				}
			}
			wm deiconify $dlg
		}
	}

	raise $dlg
	focus -force $dlg
}


proc dialogButtons {dlg buttons args} {
	variable ButtonOrder
	variable Specs

	array set opts {
		-default 	{}
		-icons		yes
		-alignment	center
		-justify		center
	}
	array set opts $args

	if {![winfo exists $dlg.__buttons]} {
		if {[llength $opts(-default)] == 0} { set opts(-default) [lindex $buttons 0 0] }
		bind $dlg <Alt-Key> [list tk::AltKeyInDialog $dlg %A]
		::ttk::separator $dlg.__sep -class Dialog
		tk::frame $dlg.__buttons -class Dialog -takefocus 0
		set slaves [pack slaves $dlg]
		if {[llength $slaves]} {
			pack $dlg.__sep -fill x -side bottom -before [lindex $slaves 0]
		} else {
			pack $dlg.__sep -fill x -side bottom
		}
		pack $dlg.__buttons -anchor center -side bottom -before $dlg.__sep -fill x -expand 0
	}

	set entries {}
	foreach entry $buttons {
		set icon {}
		lassign $entry type var icon
		lappend entries [list $type $var $icon [lsearch -exact $ButtonOrder $type]]
	}
	set entries [lsort -index 3 -integer $entries]
	set Specs(alignment:$dlg) $opts(-alignment)

	foreach entry $entries {
		lassign $entry type var icon
		set w [::ttk::button $dlg.$type -class TButton]

		switch -- $type {
			ok {
				set n [llength [pack slaves $dlg.__buttons]]
				if {$n > 0} {
					set sep [tk::frame $dlg.sep$n -borderwidth 0 -takefocus 0 -width 20]
					PackDialogButton $dlg $sep left
					set Specs(justify:$sep) $opts(-justify)
				}
				set var [namespace current]::mc::Label(ok)
			}

			help - hlp {
				set n [llength [pack slaves $dlg.__buttons]]
				if {$n > 0} { dialogButtonAddSeparator $dlg }
				set var [namespace current]::mc::Label(help)
			}

			default {
				set var [namespace current]::mc::Label($type)
			}
		}

		dialogButtonsSetup $dlg $type $var $opts(-default)
		bind $w <Return> "event generate $w <Key-space>; break"
		set Specs(justify:$w) $opts(-justify)
		PackDialogButton $dlg $w left
	}

	DoAlignment $dlg
	if {$opts(-icons)} { dialogButtonSetIcons $dlg }
}


proc dialogButtonReplace {dlg type iconType} {
	$dlg.$type configure -image [GetIcon $iconType]
}


proc dialogButtonSetIcons {dlg} {
	foreach w [winfo children $dlg] {
		if {[winfo class $w] eq "TButton"} {
			set type [lindex [split $w .] end]
			set icon [GetIcon $type]
			if {$type eq "hlp"} { set compound image } else { set compound left }
			if {[llength $icon]} { $w configure -compound $compound -image $icon }
		}
	}
}


proc dialogButtonAddSeparator {dlg args} {
	variable Specs

	array set opts {
		-justify		center
		-side			left
		-position	end
	}
	array set opts $args

	if {![winfo exists $dlg.__buttons]} { dialogButtons $dlg {} }
	set index 0
	while {[winfo exists $dlg.sep$index]} { incr index }
	set sep [tk::frame $dlg.sep$index -borderwidth 0 -takefocus 0 -width 10]
	PackDialogButton $dlg $sep $opts(-side) $opts(-position)
	set Specs(justify:$sep) $opts(-justify)
}


proc dialogButtonAdd {dlg type labelvar icon args} {
	variable Specs

	array set opts {
		-justify		center
		-side			left
		-position	end
	}
	array set opts $args

	if {![winfo exists $dlg.__buttons]} { dialogButtons $dlg {} }
	set w [::ttk::button $dlg.$type -class TButton]
	if {[llength $icon]} { $w configure -compound left -image $icon }
	set Specs(justify:$w) $opts(-justify)
	dialogButtonsSetup $dlg $type $labelvar
	bind $w <Return> "event generate $w <Key-space>; break"
	PackDialogButton $dlg $w $opts(-side) $opts(-position)
	DoAlignment $dlg
}


proc dialogButtonsPack {w args} {
	variable Specs

	array set opts {
		-justify		center
		-side			left
		-position	end
	}
	array set opts $args

	set dlg [winfo parent $w]
	if {![winfo exists $dlg.__buttons]} { dialogButtons $dlg {} }
	set Specs(justify:$w) $opts(-justify)
	PackDialogButton $dlg $w $opts(-side) $opts(-position)
	DoAlignment $dlg
}


proc dialogButtonsSetup {parent type var {dflt {}}} {
	set w $parent.$type

	if {$type eq $dflt} {
		$w configure -default active
		bind $parent <Return> "
			if {\[winfo exists $w\] && \[$w cget -state\] eq {normal}} {
				focus $w
				event generate $w <Key-space>
			}"
	} elseif {[llength $dflt]} {
		bind $w <FocusIn>		"$parent.$dflt configure -default normal; $w configure -default active"
		bind $w <FocusOut>	"$parent.$dflt configure -default active; $w configure -default normal"
	} else {
		bind $w <FocusIn>		"$w configure -default active"
		bind $w <FocusOut>	"$w configure -default normal"
	}

	buttonSetText $w $var
}


proc dialogButtonInvoke {parent} {
	foreach w [winfo children $parent] {
		if {[winfo class $w] eq "TButton"} {
			if {[$w cget -default] eq "active"} {
				focus $w
				event generate $w <Key-space>
				return
			}
		}
	}
}


proc dialogSetTitle {dlg cmd} {
	SetDialogTitle $dlg $cmd
	bind $dlg <<LanguageChanged>> [namespace code [list SetDialogTitle $dlg $cmd]]
}


proc dialogFullscreenButtons {parent} {
	tk::frame $parent.__control__ -borderwidth 0 -takefocus 0

	tk::button $parent.__control__.minimize \
		-image $icon::12x12::minimize \
		-relief flat \
		-overrelief raised \
		-borderwidth 1 \
		-takefocus 0 \
		;
	::tooltip::tooltip $parent.__control__.minimize [namespace current]::mc::Control(minimize)

	tk::button $parent.__control__.restore \
		-image $icon::12x12::restore \
		-relief flat \
		-overrelief raised \
		-borderwidth 1 \
		-takefocus 0 \
		;
	::tooltip::tooltip $parent.__control__.restore [namespace current]::mc::Control(restore)

	tk::button $parent.__control__.close \
		-image $icon::12x12::close \
		-relief flat \
		-overrelief raised \
		-borderwidth 1 \
		-takefocus 0 \
		;
	FullscreenSetupCloseButton $parent

	bind $parent.__control__.close <<LanguageChanged>> \
		[namespace code [list FullscreenSetupCloseButton $parent]]

	pack $parent.__control__.minimize -side left -fill y -expand yes
	pack $parent.__control__.restore -side left -fill y -expand yes
	pack $parent.__control__.close -side left -fill y -expand yes

	return $parent.__control__
}


proc buttonSetText {w var args} {
	if {![winfo exists $w]} { return }
	set type [lindex [split $w .] end]

	if {$type eq "hlp"} {
		# $var may be an array element (Label(help)); mc::stripped installs
		# a scalar write trace, which cannot watch an element and breaks the
		# next language switch. Strip for display and keep $var itself so
		# the binding below refreshes the tooltip.
		set text [::mc::stripAmpersand [set $var]]
		::tooltip::tooltip $w "$text <F1>"
		if {[llength $args] == 0} {
			bind $w <<LanguageChanged>> [list [namespace current]::buttonSetText $w $var update]
		}
	} else {
		if {[$w cget -compound] eq "left"} {
			::tk::SetAmpText $w " [set $var]"
		} else {
			::tk::SetAmpText $w [set $var]
		}

		if {[llength $args] == 0} {
			set cmd [list [namespace current]::buttonSetText $w $var]
			trace add variable $var write $cmd
			bind $w <Destroy> +[list [namespace current]::ButtonClearTrace $w %W $var $cmd]
		}
	}
}


proc ButtonClearTrace {w target var cmd} {
	if {$w eq $target} {
		catch { trace remove variable $var write $cmd }
	}
}



proc busyCursor {w {state on}} {
	variable Priv

	if {$w eq "clear"} {
		set Priv(busy:state) 0
		if {[info exists Priv(busy:widget)]} {
			set w $Priv(busy:widget)
		} else {
			set w --
		}
		set action forget
	} else {
		if {$Priv(busy:locked)} { return }

		if {[string index $w 0] ne "."} {
			set state $w
			set w --
		}

		if {$state eq "on"} {
			if {[incr Priv(busy:state)] != 1} { return }
			set action hold
		} else {
			if {[incr Priv(busy:state) -1] != 0} { return }
			set action forget
		}

		set Priv(busy:locked) 1
	}

	::update

	foreach toplevel {.application .setupEngine .help .playerDict .mergeDialog} {
		if {[winfo exists $toplevel]} {
			if {[tk windowingsystem] eq "x11"} {
				if {[string index $w 0] eq "."} {
					catch { ::scidb::tk::busy ${action}tree $toplevel $w }
				} else {
					catch { ::scidb::tk::busy ${action}tree $toplevel }
				}
			} else {
				catch { ::scidb::tk::busy $action $toplevel }
			}
		}
	}

	if {$action eq "hold"} { ::update }
	set Priv(busy:locked) 0
}


proc unbusyCursor {{w {}}} {
	busyCursor {*}$w off
}


proc busyOperation {cmd} {
	busyCursor on
	set rc [catch {uplevel 1 $cmd} result options]
	busyCursor off
	if {$rc != 1} { return $result }
	array set opts $options
	return \
		-code $opts(-code) \
		-errorinfo $opts(-errorinfo) \
		-errorcode $opts(-errorcode) \
		-rethrow 1 \
		$result \
		;
}


proc menuItemHighlightSecond {menu} {
	##	NOTE: the menu is flickering a lot!
	##  ----------------------------------
	set active [$menu index active]
	set numEntries [expr {[$menu index last] + 1}]

	if {$active eq "none"} {
		set index -1
	} else {
		set index [expr {($active + $numEntries/2) % $numEntries}]
	}

	for {set i 0} {$i < $numEntries} {incr i} {
		if {$i != $active && $i != $index} {
			if {[llength [$menu entrycget $i -background]]} {
				$menu entryconfigure $i -background {} -foreground {}
			}
		}
	}

	if {$index != -1} {
		$menu entryconfigure $index \
			-background [option get $menu activeBackground Menu] \
			-foreground [option get $menu activeForeground Menu]
	}
}


proc RecordGeometry {dlg parent gvar widthincr heightincr} {
	if {[scan [wm geometry $dlg] "%dx%d%d%d" fw fh fx fy] == 4} {
		if {[scan [wm geometry [winfo toplevel $parent]] "%dx%d%d%d" tw th tx ty] == 4} {
			incr fw $widthincr
			incr fh $heightincr
			if {$fx == 0 || $fy == 0} {
				set tx [expr {[winfo rootx $dlg] - [winfo rootx $parent]}]
				set ty [expr {[winfo rooty $dlg] - [winfo rooty $parent]}]
			} else {
				set tx [expr {$fx - $tx}]
				set ty [expr {$fy - $ty}]
			}
			set $gvar [list $tx $ty $fw $fh]
		}
	}
}


proc FullscreenSetupCloseButton {parent} {
	::tooltip::tooltip $parent.__control__.close "$mc::Control(close) ($::mc::Key(Alt)+F4)"
}


proc Visibility {w dialog state} {
	variable Priv
	if {$dialog eq $w} { set Priv(visibility:$w) $state }
}


proc PackDialogButton {dlg btn side {position {}}} {
	set slaves [pack slaves $dlg.__buttons]
	set options {}
	if {[llength $slaves]} {
		switch $position {
			start	{ lappend options -before [lindex $slaves 0] }
			end	{ lappend options -after [lindex $slaves end] }
		}
	}
	pack $btn -in $dlg.__buttons -pady $::theme::pady -padx $::theme::padx -side $side {*}$options
	raise $btn
}


proc DoAlignment {dlg} {
	variable Specs

	set slaves [pack slaves $dlg.__buttons]
	if {[llength $slaves] == 0} { return }

	switch $Specs(alignment:$dlg) {
		left {
			pack configure {*}$slaves -expand 0 -anchor w
			set i 0
			while {$i < [llength $slaves] && $Specs(justify:[lindex $slaves $i]) eq "right"} {
				incr i
			}
			if {$i < [llength $slaves]} {
				pack configure [lindex $slaves $i] -expand 1
			}
		}
		right {
			pack configure {*}$slaves -expand 0 -anchor e
			set i 0
			while {$i < [llength $slaves] && $Specs(justify:[lindex $slaves $i]) eq "left"} {
				incr i
			}
			if {$i < [llength $slaves]} {
				pack configure [lindex $slaves $i] -expand 1
			}
		}
		center {
			if {[llength $slaves] == 1} {
				pack configure {*}$slaves -expand 1 -anchor center
			} else {
				pack configure {*}$slaves -expand 0 -anchor w
				set i 0
				while {$i < [llength $slaves] && $Specs(justify:[lindex $slaves $i]) eq "right"} {
					incr i
				}
				if {$i < [llength $slaves]} {
					pack configure [lindex $slaves $i] -expand 1 -anchor e
				}
				set i [expr {[llength $slaves] - 1}]
				while {$i >= 0 && $Specs(justify:[lindex $slaves $i]) ne "right"} {
					incr i -1
				}
				if {$i < 0} { set i end }
				pack configure [lindex $slaves $i] -expand 1 -anchor w
			}
		}
	}
}


proc GetIcon {type} {
	switch $type {
		ok				{ return $::icon::iconOk }
		cancel		{ return $::icon::iconCancel }
		apply			{ return $::icon::iconApply }
		update		{ return $::icon::iconUpdate }
		reset			{ return $::icon::iconSetup }
		clear			{ return $::icon::iconClear }
		close			{ return $::icon::iconClose }
		revert		{ return $::icon::iconReset }
		previous		{ return $::icon::iconBackward }
		next			{ return $::icon::iconForward }
		first			{ return $::icon::iconFirst }
		last			{ return $::icon::iconLast }
		new			{ return $::icon::16x16::plus }
		save			{ return $::icon::iconSave }
		delete		{ return $::icon::16x16::delete }
		help - hlp	{ return $::icon::16x16::help }
		start			{ return $::icon::16x16::run }
	}
}


proc BusyCursor {action w ignore} {
	if {$w ne $ignore} {
		if {[winfo toplevel $w] eq $w} {
			catch { ::scidb::tk::busy $action $w }
		}
		foreach tlv [winfo children $w] {
			BusyCursor $action $tlv $ignore
		}
	}
}


proc SetNotebookLabel {nb id var args} {
	lassign [::tk::UnderlineAmpersand [set $var]] text idx
	$nb tab $id -text [format $text {*}$args] -underline $idx
}


proc SetMenuLabel {m index var args} {
	if {![winfo exists $m]} {
		catch { trace remove variable $var write [list ::widget::SetMenuLabel $m $index $var {*}$args] }
		return
	}
	lassign [::tk::UnderlineAmpersand [format [set $var] {*}$args]] text ul
	set text " $text"
	incr ul

	if {$ul > 0} {
		$m entryconfigure $index -label $text -underline $ul
	} else {
		$m entryconfigure $index -label $text
	}
}


proc SetDialogTitle {dlg cmd} {
	wm title $dlg [eval $cmd]
}


proc checkIsKDE {} {
	variable IsKde_

	if {![info exists IsKde_]} {
		if {[tk windowingsystem] eq "x11"} {
			set atoms {}
			catch { set atoms [exec /bin/sh -c "xlsatoms | grep _KDE_RUNNING"] }
			set IsKde_ [expr {[string length $atoms] > 0}]
		} else {
			set IsKde_ 0
		}
	}

	return $IsKde_
}


proc WriteOptionsRecursive {chan ns} {
	foreach ns [namespace children $ns] {
		if {[namespace exists $ns]} {
			if {[info exists ${ns}::widget:Geometry]} {
				::options::writeList $chan ${ns}::widget:Geometry
			}
			WriteOptionsRecursive $chan $ns
		}
	}
}
proc WriteOptions {chan} { WriteOptionsRecursive $chan :: }
::options::hookWriter [namespace current]::WriteOptions


namespace eval icon {
namespace eval 12x12 {

set restore [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
	ZXIgSWNvbnMgdjMuMzEuMDogaHR0cHM6Ly9jb2RlbG9hZC5naXRodWIuY29tL3RhYmxlci90YWJs
	ZXItaWNvbnMvdGFyLmd6L3JlZnMvdGFncy92My4zMS4wClNIQTI1NjogNmNhZTU3YzFjMTdmNjIz
	MjY3OTQ1ZmM0ODFjODExYzNkODg3ZjMzYTU1MWE2MmI2ZjBlYTdhNDFiNWEzZWYxZgoKTUlUIExp
	Y2Vuc2UKCkNvcHlyaWdodCAoYykgMjAyMC0yMDI0IFBhd2XFgiBLdW5hCgpQZXJtaXNzaW9uIGlz
	IGhlcmVieSBncmFudGVkLCBmcmVlIG9mIGNoYXJnZSwgdG8gYW55IHBlcnNvbiBvYnRhaW5pbmcg
	YSBjb3B5Cm9mIHRoaXMgc29mdHdhcmUgYW5kIGFzc29jaWF0ZWQgZG9jdW1lbnRhdGlvbiBmaWxl
	cyAodGhlICJTb2Z0d2FyZSIpLCB0byBkZWFsCmluIHRoZSBTb2Z0d2FyZSB3aXRob3V0IHJlc3Ry
	aWN0aW9uLCBpbmNsdWRpbmcgd2l0aG91dCBsaW1pdGF0aW9uIHRoZSByaWdodHMKdG8gdXNlLCBj
	b3B5LCBtb2RpZnksIG1lcmdlLCBwdWJsaXNoLCBkaXN0cmlidXRlLCBzdWJsaWNlbnNlLCBhbmQv
	b3Igc2VsbApjb3BpZXMgb2YgdGhlIFNvZnR3YXJlLCBhbmQgdG8gcGVybWl0IHBlcnNvbnMgdG8g
	d2hvbSB0aGUgU29mdHdhcmUgaXMKZnVybmlzaGVkIHRvIGRvIHNvLCBzdWJqZWN0IHRvIHRoZSBm
	b2xsb3dpbmcgY29uZGl0aW9uczoKClRoZSBhYm92ZSBjb3B5cmlnaHQgbm90aWNlIGFuZCB0aGlz
	IHBlcm1pc3Npb24gbm90aWNlIHNoYWxsIGJlIGluY2x1ZGVkIGluIGFsbApjb3BpZXMgb3Igc3Vi
	c3RhbnRpYWwgcG9ydGlvbnMgb2YgdGhlIFNvZnR3YXJlLgoKVEhFIFNPRlRXQVJFIElTIFBST1ZJ
	REVEICJBUyBJUyIsIFdJVEhPVVQgV0FSUkFOVFkgT0YgQU5ZIEtJTkQsIEVYUFJFU1MgT1IKSU1Q
	TElFRCwgSU5DTFVESU5HIEJVVCBOT1QgTElNSVRFRCBUTyBUSEUgV0FSUkFOVElFUyBPRiBNRVJD
	SEFOVEFCSUxJVFksCkZJVE5FU1MgRk9SIEEgUEFSVElDVUxBUiBQVVJQT1NFIEFORCBOT05JTkZS
	SU5HRU1FTlQuIElOIE5PIEVWRU5UIFNIQUxMIFRIRQpBVVRIT1JTIE9SIENPUFlSSUdIVCBIT0xE
	RVJTIEJFIExJQUJMRSBGT1IgQU5ZIENMQUlNLCBEQU1BR0VTIE9SIE9USEVSCkxJQUJJTElUWSwg
	V0hFVEhFUiBJTiBBTiBBQ1RJT04gT0YgQ09OVFJBQ1QsIFRPUlQgT1IgT1RIRVJXSVNFLCBBUklT
	SU5HIEZST00sCk9VVCBPRiBPUiBJTiBDT05ORUNUSU9OIFdJVEggVEhFIFNPRlRXQVJFIE9SIFRI
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAACFklEQVR4nE2S
	z0uTcRzH35+vz9Z8LBn+mGtZYSwZgyIMZE0XpJGX0MAQqSwqEYJR0UWhQwgdjKA6FJF4UAwFxUPq
	yUuHpS0rf1zMcvSLtak5k2qP0+nz7mBB73/gBa/XWwBAKQFJAALTNAsAOLG1uFKySAIkRUSokcwO
	hScas7P0tM1m3WhuvV8X+fRlnxDc794bmZmde+YpdveISIKkCMnDZ5qah6OxebtF05hYXsl0FuT9
	yFCSEVtIZOuZNty40tBRW32iRUQSIFlae+HaV6+/hqWV9cmn/cNdJI+T9IVevm2tqLmU8Fed3Xz3
	/uNVi6ZBAUhn6fqaEgUjtaaHxt4EAERFJFzuK7nd2hJ88NtIqfauvrr1dNqlAVg6X18dOVZeauzY
	rr9yOvJmASwAEBFJkxzyFhcFo/HFXQDyNQA5Tzr7PRlK6b0ddx+JyDQAIWkfDU9cHBgc8VRVlM3v
	LnTGACxrAL67djq+PQ+9LnsRnqwmOSMiaQCO7r6h4Oj4dBEAlBz06JVHfXnKarXEmhpO92fpNvNW
	28PrY+NTN0keAbAn4C8J6TarYZomkoaxDYBFAIBk7sDgSNu9x92NxmoKroLcn5smzfjCkj0/x766
	vrEhhS7nSk/7nZPa34IJki0HvO7pzt6hmg+Rz24RyKHKwOTlc6f6fhkpSzJpWADM/SOIiFAAmKTj
	v2vMKyWL2FIG0yT+AOCN7+0bhEfgAAAAAElFTkSuQmCC
}]

set minimize [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
	ZXIgSWNvbnMgdjMuMzEuMDogaHR0cHM6Ly9jb2RlbG9hZC5naXRodWIuY29tL3RhYmxlci90YWJs
	ZXItaWNvbnMvdGFyLmd6L3JlZnMvdGFncy92My4zMS4wClNIQTI1NjogNmNhZTU3YzFjMTdmNjIz
	MjY3OTQ1ZmM0ODFjODExYzNkODg3ZjMzYTU1MWE2MmI2ZjBlYTdhNDFiNWEzZWYxZgoKTUlUIExp
	Y2Vuc2UKCkNvcHlyaWdodCAoYykgMjAyMC0yMDI0IFBhd2XFgiBLdW5hCgpQZXJtaXNzaW9uIGlz
	IGhlcmVieSBncmFudGVkLCBmcmVlIG9mIGNoYXJnZSwgdG8gYW55IHBlcnNvbiBvYnRhaW5pbmcg
	YSBjb3B5Cm9mIHRoaXMgc29mdHdhcmUgYW5kIGFzc29jaWF0ZWQgZG9jdW1lbnRhdGlvbiBmaWxl
	cyAodGhlICJTb2Z0d2FyZSIpLCB0byBkZWFsCmluIHRoZSBTb2Z0d2FyZSB3aXRob3V0IHJlc3Ry
	aWN0aW9uLCBpbmNsdWRpbmcgd2l0aG91dCBsaW1pdGF0aW9uIHRoZSByaWdodHMKdG8gdXNlLCBj
	b3B5LCBtb2RpZnksIG1lcmdlLCBwdWJsaXNoLCBkaXN0cmlidXRlLCBzdWJsaWNlbnNlLCBhbmQv
	b3Igc2VsbApjb3BpZXMgb2YgdGhlIFNvZnR3YXJlLCBhbmQgdG8gcGVybWl0IHBlcnNvbnMgdG8g
	d2hvbSB0aGUgU29mdHdhcmUgaXMKZnVybmlzaGVkIHRvIGRvIHNvLCBzdWJqZWN0IHRvIHRoZSBm
	b2xsb3dpbmcgY29uZGl0aW9uczoKClRoZSBhYm92ZSBjb3B5cmlnaHQgbm90aWNlIGFuZCB0aGlz
	IHBlcm1pc3Npb24gbm90aWNlIHNoYWxsIGJlIGluY2x1ZGVkIGluIGFsbApjb3BpZXMgb3Igc3Vi
	c3RhbnRpYWwgcG9ydGlvbnMgb2YgdGhlIFNvZnR3YXJlLgoKVEhFIFNPRlRXQVJFIElTIFBST1ZJ
	REVEICJBUyBJUyIsIFdJVEhPVVQgV0FSUkFOVFkgT0YgQU5ZIEtJTkQsIEVYUFJFU1MgT1IKSU1Q
	TElFRCwgSU5DTFVESU5HIEJVVCBOT1QgTElNSVRFRCBUTyBUSEUgV0FSUkFOVElFUyBPRiBNRVJD
	SEFOVEFCSUxJVFksCkZJVE5FU1MgRk9SIEEgUEFSVElDVUxBUiBQVVJQT1NFIEFORCBOT05JTkZS
	SU5HRU1FTlQuIElOIE5PIEVWRU5UIFNIQUxMIFRIRQpBVVRIT1JTIE9SIENPUFlSSUdIVCBIT0xE
	RVJTIEJFIExJQUJMRSBGT1IgQU5ZIENMQUlNLCBEQU1BR0VTIE9SIE9USEVSCkxJQUJJTElUWSwg
	V0hFVEhFUiBJTiBBTiBBQ1RJT04gT0YgQ09OVFJBQ1QsIFRPUlQgT1IgT1RIRVJXSVNFLCBBUklT
	SU5HIEZST00sCk9VVCBPRiBPUiBJTiBDT05ORUNUSU9OIFdJVEggVEhFIFNPRlRXQVJFIE9SIFRI
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAACEklEQVR4nFWS
	T0jTYRyHP9/3ffdXnIvNcmKktjXxUPYHRiaBiNAhiIIID0qQUYQGnYIuXcJrNMusFQzSgjyYh+jg
	sIuwEVaoYA5dqTjG2tZGtTnn7/f7dsgOPffn9DwEAMysAPgB2AAw/kcAKAGIE5GmmNk8v7h8ffjZ
	qxvfM7kaIQiGwYKIoOu6zszw1O39OdjfM8LMjwUA74PQ+GB0bt4PYkPTNAhJle1KpbLH6bC5XU5T
	bG7BHwyNDQDwKQD2TOaHw9vYkJoaf9gLoGkpvtrV6vemhu6Huj37agWYKZXOVgOoUgBYKqmzzmYA
	6afhiY7nLyd7WnyN2dnoZ/eV3guLBkMKEtsADAFAFIsl069iUQKA2aL2E4g/fFx0dwSO5u7cujqd
	yRV+SykVACgA+XNnOr8azFYAzYeamxo13SCHoxrLq2uupfiqx2o1gQ1mAFC5QqEtky84VhIb9e97
	bz66dvliNjh0O5JY2/hWLm8nW/3eTW1H61RK/RUiM7HuianploY690Y6m/eMhl/TmxfDd9sDbeu7
	TWqFEKzrhgRAqlTekialcP5sd3TybSRgt9pqg0/G7k29m6mvstuIiCqJ9aTn5PHDKwBKytd8IFnj
	qNJGwxOXdjQNpwLHvoCoLKXSpJSs6wa1nzgSH+jvGQGwQsx8cDb2qS+xtumxWSxG1+lAxOVyLgCo
	AaDvrrH1b40/I/bk6urd+bcAAAAASUVORK5CYII=
}]

set close [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
	ZXIgSWNvbnMgdjMuMzEuMDogaHR0cHM6Ly9jb2RlbG9hZC5naXRodWIuY29tL3RhYmxlci90YWJs
	ZXItaWNvbnMvdGFyLmd6L3JlZnMvdGFncy92My4zMS4wClNIQTI1NjogNmNhZTU3YzFjMTdmNjIz
	MjY3OTQ1ZmM0ODFjODExYzNkODg3ZjMzYTU1MWE2MmI2ZjBlYTdhNDFiNWEzZWYxZgoKTUlUIExp
	Y2Vuc2UKCkNvcHlyaWdodCAoYykgMjAyMC0yMDI0IFBhd2XFgiBLdW5hCgpQZXJtaXNzaW9uIGlz
	IGhlcmVieSBncmFudGVkLCBmcmVlIG9mIGNoYXJnZSwgdG8gYW55IHBlcnNvbiBvYnRhaW5pbmcg
	YSBjb3B5Cm9mIHRoaXMgc29mdHdhcmUgYW5kIGFzc29jaWF0ZWQgZG9jdW1lbnRhdGlvbiBmaWxl
	cyAodGhlICJTb2Z0d2FyZSIpLCB0byBkZWFsCmluIHRoZSBTb2Z0d2FyZSB3aXRob3V0IHJlc3Ry
	aWN0aW9uLCBpbmNsdWRpbmcgd2l0aG91dCBsaW1pdGF0aW9uIHRoZSByaWdodHMKdG8gdXNlLCBj
	b3B5LCBtb2RpZnksIG1lcmdlLCBwdWJsaXNoLCBkaXN0cmlidXRlLCBzdWJsaWNlbnNlLCBhbmQv
	b3Igc2VsbApjb3BpZXMgb2YgdGhlIFNvZnR3YXJlLCBhbmQgdG8gcGVybWl0IHBlcnNvbnMgdG8g
	d2hvbSB0aGUgU29mdHdhcmUgaXMKZnVybmlzaGVkIHRvIGRvIHNvLCBzdWJqZWN0IHRvIHRoZSBm
	b2xsb3dpbmcgY29uZGl0aW9uczoKClRoZSBhYm92ZSBjb3B5cmlnaHQgbm90aWNlIGFuZCB0aGlz
	IHBlcm1pc3Npb24gbm90aWNlIHNoYWxsIGJlIGluY2x1ZGVkIGluIGFsbApjb3BpZXMgb3Igc3Vi
	c3RhbnRpYWwgcG9ydGlvbnMgb2YgdGhlIFNvZnR3YXJlLgoKVEhFIFNPRlRXQVJFIElTIFBST1ZJ
	REVEICJBUyBJUyIsIFdJVEhPVVQgV0FSUkFOVFkgT0YgQU5ZIEtJTkQsIEVYUFJFU1MgT1IKSU1Q
	TElFRCwgSU5DTFVESU5HIEJVVCBOT1QgTElNSVRFRCBUTyBUSEUgV0FSUkFOVElFUyBPRiBNRVJD
	SEFOVEFCSUxJVFksCkZJVE5FU1MgRk9SIEEgUEFSVElDVUxBUiBQVVJQT1NFIEFORCBOT05JTkZS
	SU5HRU1FTlQuIElOIE5PIEVWRU5UIFNIQUxMIFRIRQpBVVRIT1JTIE9SIENPUFlSSUdIVCBIT0xE
	RVJTIEJFIExJQUJMRSBGT1IgQU5ZIENMQUlNLCBEQU1BR0VTIE9SIE9USEVSCkxJQUJJTElUWSwg
	V0hFVEhFUiBJTiBBTiBBQ1RJT04gT0YgQ09OVFJBQ1QsIFRPUlQgT1IgT1RIRVJXSVNFLCBBUklT
	SU5HIEZST00sCk9VVCBPRiBPUiBJTiBDT05ORUNUSU9OIFdJVEggVEhFIFNPRlRXQVJFIE9SIFRI
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAABKUlEQVR4nJ2S
	P0/CUBTF76m0Rv0WjWPdOlRxIXFSQ2Ax0ckvYGoAcTGAJg4QCH8GXYwjA2HADiyYMGmMsKkrn8KQ
	CNrjYEuqgoNnevnl3HvPu++J/BBJTDv/EkmdpO4bfXOQi4iEfHhyXquP3scgmQBw5/FwOlcqa6rq
	ktwDMAj5lW+j8Vyr3TXhSoXkgYjIUbZUabW7Zmwz0p9MIAkAA5K2IlJtOB1zcWnhSoHCpnNr7EQ3
	+vnTpO158O1yJK2zwuXTynqcRjjGXOHimeRq0KPM3MIM+ZFIcu04W6o2nI6xvxt9UaDwun5jDF+H
	NZI2gPtgJD2VKfaWzS2mM8UeSYuk5bPUF9MnaxURmdfUj/h25DGfTSYAPHiNDgEpa6rq/vvhphX+
	+TU+ATnOwZHwhhzKAAAAAElFTkSuQmCC
}]

} ;# namespace 12x12
} ;# namespace icon
} ;# namespace widget


# NOTE: we have to stipulate tk_focusNext before renaming is possibe!
tk_focusNext .
tk_focusPrev .
rename tk_focusNext tk_focusNext_widget_
rename tk_focusPrev tk_focusPrev_widget_


proc ::tk_focusNext {w} {
	variable widget::Priv

	if {[info exists Priv(next:$w)]} { return $Priv(next:$w) }
	return [tk_focusNext_widget_ $w]
}


proc ::tk_focusPrev {w} {
	variable widget::Priv

	if {[info exists Priv(prev:$w)]} { return $Priv(prev:$w) }
	return [tk_focusPrev_widget_ $w]
}

# vi:set ts=3 sw=3:
