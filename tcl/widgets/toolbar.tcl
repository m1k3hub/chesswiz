# ======================================================================
# Author : $Author$
# Version: $Revision: 1525 $
# Date   : $Date: 2018-09-18 06:54:18 -0400 (Tue, 18 Sep 2018) $
# Url    : $URL$
# ======================================================================

# ======================================================================
# Copyright: (C) 2009-2018 Gregor Cramer
# Modified for Chesswiz, 2026; see docs/UPSTREAM.md
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

package require Tk 8.5
package provide toolbar 1.0

namespace eval toolbar {

namespace eval mc {

set IconSize		"Icon Size"
set Default			"Default"
set Small			"Small"
set Medium			"Medium"
set Large			"Large"
set Flat				"Flat"
set Hidden			"Hide"
set Floating		"Floating"
set Top				"Top"
set Bottom			"Bottom"
set Left				"Left"
set Right			"Right"
set Center			"Center"
set Expand			"Expand"
set Toolbar			"Toolbar"
set Orientation	"Orientation"
set Alignment		"Alignment"

} ;# namespace mc

namespace import ::tcl::mathfunc::max
namespace import ::tcl::mathfunc::min

variable iconSizes {medium small large}

variable Counter	0
variable Initialize 1
variable HaveTooltips 1
variable Lookup [dict create]
variable Map [dict create]
variable Keyed

set Specs(toolbars) {}
set Specs(repeat) {}
set Specs(setup) {}

if {[catch {package require tooltip}]} { set HaveTooltips 0 }

array set Defaults {
	button:selectcolor			#e0e0e0
	toolbar:padding				2
	toolbar:activebackground	#cfcfda
	toolbar:overrelief			solid
	toolbar:relief					flat
	toolbarframe:alignment		left
	toolbarframe:iconsize		false
	toolbarframe:padding			1
	handle:size						6
	handle:doubleclick			false
	handle:color:dark				#000000
	handle:color:lite				#ffffff
	handle:color:gray				#efefef
	flathandle:relief				flat
	flathandle:width				30
	floating:frame:background	#ffdd76
	floating:frame:foreground	black
	floating:frame:activebg		#4590db
	floating:frame:activefg		white
	floating:overrideredirect	false
	floating:focusmodel			active
	drag:color:snapping			red
	drag:color:floating			black
	icons:x11Hack					false
	dialog:class					*Dialog*
	dialog:snapping:x				35
	dialog:snapping:y				35
}
# button:selectcolor #d1dbe0
if {[tk windowingsystem] eq "x11" && [info tclversion] <= "8.6"} {
	set Defaults(icons:x11Hack) true
}

array set Options {
	icons:size medium
}


event add <<ToolbarHide>>		ToolbarHide
event add <<ToolbarFlat>>		ToolbarFlat
event add <<ToolbarShow>>		ToolbarShow
event add <<ToolbarIcon>>		ToolbarIcon
event add <<ToolbarDisabled>>	ToolbarDisabled
event add <<ToolbarEnabled>>	ToolbarEnabled


proc mc {tok} { return [tk::msgcat::mc [set $tok]] }
proc makeStateSpecificIcons {img} { return $img }
proc configureCheckEntry {m} { return $m }
proc configureRadioEntry {m} { return $m }


proc setup {parent args} {
	variable Specs

	foreach {arg val} $args {
		switch -- $arg {
			-id {
				set Specs(id:$parent) $val
				set Specs(parent:$val) $parent
				if {$val ni $Specs(setup)} {
					lappend Specs(setup) $val
				}
			}
			-layout {
				if {![info exists Specs($val)] || $parent ni $Specs($val)} {
					lappend Specs(layout:$val) $parent
				}
			}
		}
	}
}


proc removeFromLayout {id value} {
	variable Specs

	if {[info exists Specs($value)]} {
		lremove Specs(layout:$value) $Specs(parent:$id)
	}
}


proc toolbar {parent args} {
	variable Specs
	variable Initialize
	variable Defaults
	variable Options
	variable Counter
	variable Lookup
	variable Map

	set path $parent
	if {$path ne "."} { set path "$path." }

	set haveId false

	foreach {arg val} $args {
		if {$arg eq "-id"} {
			set id $val
			set haveId true
		}
	}

	if {!$haveId} { set id [incr Counter] }

	set toolbar ${path}__tb__${id}
	set handle $toolbar.handle

	array set Specs [list                           \
		packed:$toolbar		0                       \
		expandable:$toolbar	0                       \
		hide:$toolbar			0                       \
		flat:$toolbar			1                       \
		float:$toolbar			1                       \
		small:$toolbar			0                       \
		medium:$toolbar		0                       \
		large:$toolbar			0                       \
		icon:$toolbar			0                       \
		finish:$toolbar		0                       \
		hidden:$toolbar		0                       \
		takefocus:$toolbar	0                       \
		usehandle:$toolbar	1                       \
		padx:$toolbar			0                       \
		pady:$toolbar			0                       \
		keepoptions:$toolbar	1                       \
		enabled:$toolbar		1                       \
		side:$toolbar			top                     \
		state:$toolbar			show                    \
		default:$toolbar		$Options(icons:size)    \
		iconsize:$toolbar		default                 \
		id:$toolbar				$id                     \
		position:$toolbar		{}                      \
		variables:$toolbar	{}                      \
		title:$toolbar			{}                      \
		titlevar:$toolbar		{}                      \
		allow:$toolbar			{left right top bottom} \
		justify:$toolbar		left                    \
		avoidconfigurehack:$toolbar 0                \
                                                   \
		tooltipvar:$handle:$toolbar	{}             \
		tooltip:$handle:$toolbar		{}             \
	]

	set options {}
	set alignment $Defaults(toolbarframe:alignment)

	foreach {arg val} $args {
		switch -- $arg {
			-hide				{ set Specs(hide:$toolbar) $val }
			-flat				{ set Specs(flat:$toolbar) $val }
			-float			{ set Specs(float:$toolbar) $val }
			-side				{ set Specs(side:$toolbar) $val }
			-tooltip			{ if {[llength $val]} { set Specs(tooltip:$handle:$toolbar) $val } }
			-tooltipvar		{ if {[llength $val]} { set Specs(tooltipvar:$handle:$toolbar) $val } }
			-title			{ set Specs(title:$toolbar) $val }
			-titlevar		{ set Specs(titlevar:$toolbar) $val }
			-orientation	{ set Specs(orientation:$toolbar) $val }
			-alignment		{ set alignment $val }
			-iconsize		{ set Specs(iconsize:$toolbar) $val }
			-state			{ set Specs(state:$toolbar) $val }
			-allow			{ set Specs(allow:$toolbar) $val }
			-justify			{ set Specs(justify:$toolbar) $val }
			-expandable		{ set Specs(expandable:$toolbar) $val }
			-usehandle		{ set Specs(usehandle:$toolbar) $val }
			-padx				{ set Specs(padx:$toolbar) $val }
			-pady				{ set Specs(pady:$toolbar) $val }
			-keepoptions	{ set Specs(keepoptions:$toolbar) $val }
			-enabled			{ set Specs(enabled:$toolbar) $val }
			-id				{ ;# skip }
			-avoidconfigurehack { set Specs(avoidconfigurehack:$toolbar) $val }
			default			{ lappend options $arg $val }
		}
	}

	if {!$haveId} { set Specs(keepoptions:$toolbar) 0 }
	lappend Specs(count:$parent) $toolbar
	lappend Specs(remember:$parent) $toolbar
	if {$Specs(state:$toolbar) eq "hide"} { set Specs(hidden:$toolbar) 1 }
	set Specs(children:$toolbar) {}

	if {$haveId} {
		dict set Lookup $Specs(id:$toolbar) $toolbar
		dict set Map $toolbar $Specs(id:$toolbar)
		set frameId $Specs(id:$parent)
		if {![info exists Specs(idlist:$parent)]} {
			PrepareFrameOptions $frameId
		}
		PrepareToolbarOptions $toolbar $frameId
		lappend Specs(idlist:$parent) $id
		if {[info exists Specs(options:$id)]} {
			set alignment ""
		}
	}

	set Specs(lookup:$Specs(id:$toolbar):$toolbar) $toolbar
	if {[llength $Specs(tooltip:$handle:$toolbar)] == 0} {
		set Specs(tooltip:$handle:$toolbar) $Specs(title:$toolbar)
	}
	if {[llength $Specs(tooltipvar:$handle:$toolbar)] == 0} {
		set Specs(tooltipvar:$handle:$toolbar) $Specs(titlevar:$toolbar)
	}
	if {[llength $Specs(title:$toolbar)] == 0} {
		set Specs(title:$toolbar) $Specs(tooltip:$handle:$toolbar)
	}
	if {[llength $Specs(titlevar:$toolbar)] == 0} {
		set Specs(titlevar:$toolbar) $Specs(tooltipvar:$handle:$toolbar)
	}
	if {[llength $Specs(title:$toolbar)] == 0 && [llength $Specs(titlevar:$toolbar)] == 0} {
		set Specs(hide:$toolbar) 0
		set Specs(float:$toolbar) 0
		set Specs(flat:$toolbar) 0
	}
	if {$Specs(hide:$toolbar)} { lappend Specs(toolbars:$parent) $toolbar }
	set Specs(menu:$toolbar) $Specs(state:$toolbar)

	tk::frame $toolbar -relief $Defaults(toolbar:relief) -borderwidth 0 -class Toolbar {*}$options
	set Specs(frame:background) [$toolbar cget -background]
	bind $toolbar <Destroy> [namespace code [list Cleanup $toolbar]]
	bind $toolbar <<ThemeChanged>> [namespace code [list ThemeChanged $toolbar]]

	if {$Specs(side:$toolbar) eq "top" || $Specs(side:$toolbar) eq "bottom"} {
		switch $Specs(justify:$toolbar) {
			top		{ set Specs(justify:$toolbar) left }
			bottom	{ set Specs(justify:$toolbar) right }
		}
		set Specs(orientation:$toolbar) horz
		set widgetOptions [list -side left -padx $Defaults(toolbar:padding)]
		set handleOptions {-side left -fill y -expand yes}
	} else {
		switch $Specs(justify:$toolbar) {
			left		{ set Specs(justify:$toolbar) top }
			right		{ set Specs(justify:$toolbar) bottom }
		}
		set Specs(orientation:$toolbar) vert
		set widgetOptions [list -side top -pady $Defaults(toolbar:padding)]
		set handleOptions {-side top -fill x -expand yes}
	}
	
	set widgets [tk::frame $toolbar.widgets -borderwidth 0 -takefocus 0]
	set tbf [Join $parent __tbf__$Specs(side:$toolbar)]
	bind $toolbar <Configure> [namespace code [list Resize $toolbar $tbf]]

	if {$Specs(usehandle:$toolbar)} {
		CreateHandle $toolbar $toolbar.handle
		pack $handle {*}$handleOptions
		bind $widgets <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
		bind $toolbar <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
	}

	if {$Specs(enabled:$toolbar)} {
		pack $widgets {*}$widgetOptions
	}

	switch $Specs(state:$toolbar) {
		flat - hide	{ Hide $toolbar $Specs(state:$toolbar) }
		show			{ Show $toolbar $alignment }
	}

	if {$Initialize} {
		trace add variable [namespace current]::Options(icons:size) write [namespace code SetIconSize]
		set Initialize 0
	}

	lappend Specs(toolbars) $toolbar

	if {![info exists Specs(activated:$parent)]} {
		set Specs(activated:$parent) 0
	}

	return $toolbar
}


proc add {args} {
	variable Specs

	if {[llength $args] > 1} { return [Add {*}$args] }

	set widget [lindex $args 0]
	set toolbar [winfo parent $widget]

	if {$widget ni [pack slaves $toolbar]} {
		PackWidget $toolbar $widget
		if {[winfo exists $toolbar.floating.frame]} { CloneWidget $toolbar $widget }
	}
}


proc addSeparator {toolbar} {
	variable Counter
	variable Defaults
	variable Specs

	set w $toolbar.__tbs__[incr Counter]
	lappend Specs(children:$toolbar) $w
	set Specs(visible:$w:$toolbar) 1
	tk::frame $w -class ToolbarSeparator -relief sunken -borderwidth 1
	if {$Specs(usehandle:$toolbar)} {
		bind $w <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
	}
	set Specs(float:$w:$toolbar) 1
	PackWidget $toolbar $w
	if {[winfo exists $toolbar.floating.frame]} { CloneWidget $toolbar $w }
	return $w
}


proc remove {widget} {
	variable Specs

	# A toolbar can be rebuilt at the same path after its dialog is
	# destroyed; callers may still hold the old widget path.
	if {![winfo exists $widget]} { return }

	set toolbar [winfo parent $widget]
	pack forget $widget
	catch { pack forget $Specs(child:$widget:$toolbar.floating.frame) }
}


proc forget {widget} {
	variable Specs

	if {[winfo exists $widget]} {
		set toolbar [winfo parent $widget]
		destroy $widget
		catch { destroy $Specs(child:$widget:$toolbar.floating.frame) }
		array unset Specs *:$widget:$toolbar
		set i [lsearch $Specs(children:$toolbar) $widget]
		if {$i >= 0} { set Specs(children:$toolbar) [lreplace $Specs(children:$toolbar) $i $i] }
	}
}


proc children {toolbar} {
	return [pack slaves $toolbar.widgets]
}


proc childconfigure {w args} {
	variable Specs
	variable HaveTooltips

	set toolbar [winfo parent $w]

	foreach {key val} $args {
		switch -- $key {
			-tooltip - -tooltipvar {
				set key [string range $key 1 end]
				set Specs($key:$w:$toolbar) $val
				set v Specs(child:$w:$toolbar.floating.frame)
				if {[info exists $v]} {
					set Specs($key:[set $v]:$toolbar.floating.frame) $val
				}
			}

			-state {
				if {$Specs(state:$w:$toolbar) ne $val} {
					set Specs(state:$w:$toolbar) $val
				}
			}

			-visible {
				if {!$Specs(visible:$w:$toolbar) != !$val} {
					SetVisibility $toolbar $w $val
				}
			}

			-image {
				SetupIcons $toolbar $w $val
				KeyIconStates $toolbar $w
				set size $Specs(iconsize:$toolbar)
				if {$size eq "default"} { set size $Specs(default:$toolbar) }
				if {[info exists Specs($size:$w:$toolbar)] && [llength $Specs($size:$w:$toolbar)]} {
					set state $Specs(state:$w:$toolbar)
					set icon $Specs($size-$state:$w:$toolbar)
					if {[$w cget -image] ne $icon} {
						$w configure -image $icon
						if {[info exists Specs(child:$w:$toolbar.floating.frame)]} {
							$Specs(child:$w:$toolbar.floating.frame) configure -image $icon
						}
					}
				}
			}

			default {
				$w configure $key $val
				if {[info exists Specs(child:$w:$toolbar.floating.frame)]} {
					$Specs(child:$w:$toolbar.floating.frame) configure $key $val
				}
			}
		}
	}

	if {$HaveTooltips} {
		SetupTooltips $w
		if {"-state" in $args} { Tooltip hide $w }
	}
	# A state change (8x per move step) can only have changed this button's
	# label (a toggle sets its tooltip variable, then configures the button).
	set labelKeys {-tooltip -tooltipvar -text -textvariable}
	set all 0
	foreach {key val} $args { if {$key in $labelKeys} { set all 1 } }
	if {$all} { RefreshRegistryLabels } else { RefreshRegistryLabels $w }
}


proc childcget {w key} {
	variable Specs

	set toolbar [winfo parent $w]
	switch -- $key {
		-state - -tooltip - -tooltipvar {
			set key [string range $key 1 end]
			return $Specs($key:$w:$toolbar)
		}
	}
	return -code error "unknown option '$key'"
}


proc deactivate {parent} {
	activate $parent 0
}


proc activate {parent {flag 1}} {
	variable Specs

	if {$flag} { set state normal } else { set state withdrawn }
	set Specs(activated:$parent) $flag

	foreach dir {top bottom left right} {
		set tbf [Join $parent __tbf__$dir]
		set childs {}
		if {[info exists Specs(childs:$tbf)]} {
			foreach toolbar $Specs(childs:$tbf) {
				if {[winfo exists $toolbar.floating]} {
					wm state $toolbar.floating $state
				}
			}
		}
	}
}


proc activeParents {} {
	variable Specs

	set result {}

	foreach entry [array names Specs activated:*] {
		set parent [string range $entry 10 end]
		if {$Specs(activated:$parent)} {
			set use 0
			if {[winfo ismapped $parent]} {
				foreach dir {top left right bottom} {
					set tbf [Join $parent __tbf__$dir]
					if {[info exists Specs(childs:$tbf)]} {
						foreach toolbar $Specs(childs:$tbf) {
							if {$Specs(hide:$toolbar)} {
								set use 1
							}
						}
					}
				}
			}
			if {$use} {
				lappend result $parent
			}
		}
	}

	return $result
}


proc toolbarIds {} {
	variable Specs
	return $Specs(setup)
}


proc getIdsForLayout {layout} {
	variable Specs

	set result {}

	if {[info exists Specs(layout:$layout)]} {
		foreach parent $Specs(layout:$layout) {
			if {[info exists Specs(id:$parent)]} {
				lappend result $Specs(id:$parent)
			}
		}
	}

	return $result
}


proc compare {layout} {
	variable Specs

	if {[info exists Specs(layout:$layout)]} {
		foreach parent $Specs(layout:$layout) {
			if {[info exists Specs(id:$parent)]} {
				set id $Specs(id:$parent)
				if {![ArrayEqual $Specs(options:$id) [getOptions $id]]} {
					return false
				}
			}
		}
	}

	return true
}


proc save {layout} {
	variable Specs

	if {[info exists Specs(layout:$layout)]} {
		foreach parent $Specs(layout:$layout) {
			if {[info exists Specs(id:$parent)]} {
				set id $Specs(id:$parent)
				set Specs(options:$id) [getOptions $id]
			}
		}
	}

	return true
}


proc restore {layout} {
	variable Specs

	if {[info exists Specs(layout:$layout)]} {
		foreach parent $Specs(layout:$layout) {
			if {[info exists Specs(id:$parent)]} {
				set id $Specs(id:$parent)
				if {![compare $id]} {
					setOptions $id $Specs(options:$id)
				}
			}
		}
	}

	return true
}


proc getOptions {id} {
	variable Specs
	variable Lookup
	variable Map

	if {![info exists Specs(parent:$id)]} { return $Specs(options:$id) }
	set parent $Specs(parent:$id)
	if {![info exists Specs(count:$parent)]} { return $Specs(options:$id) }
	set options {}

	if {[info exists Specs(frame:order:$parent)]} {
		lappend options frame:order $Specs(frame:order:$parent)
	}

	foreach dir {top bottom left right} {
		set tbf [Join $parent __tbf__$dir]
		set childs {}
		if {[info exists Specs(childs:$tbf)]} {
			lappend options alignment:$dir $Specs(alignment:$tbf)
			foreach toolbar $Specs(childs:$tbf) {
				if {[dict exists $Map $toolbar]} { lappend childs [dict get $Map $toolbar] }
			}
			lappend options frame:childs:$dir $childs
		}
	}

	if {[info exists Specs(idlist:$parent)]} {
		foreach tbid $Specs(idlist:$parent) {
			set toolbar [dict get $Lookup $tbid]
			foreach {key val} [array get Specs *:$toolbar] {
				if {![string match *:*:* $key]} {
					switch -glob $key {
						side:* - iconsize:* - position:* - justify:* {
							set key [string range $key 0 [expr {[string first : $key] - 1}]]
							lappend options $key:$tbid $val
						}
						state:* {
							if {$Specs(finish:$toolbar)} {
								lappend options state:$tbid float
							} else {
								lappend options state:$tbid $val
							}
						}
					}
				}
			}
		}
	}

	return $options
}


proc setOptions {id options} {
	variable Specs
	variable Lookup

	set Specs(options:$id) $options
	if {$id ni $Specs(setup)} { lappend Specs(setup) $id }
	if {![info exists Specs(parent:$id)]} { return }
	set parent $Specs(parent:$id)

	if {[info exists Specs(idlist:$parent)]} {
		PrepareFrameOptions $id

		foreach tbId $Specs(idlist:$parent) {
			set toolbar [dict get $Lookup $tbId]
			if {[info exists Specs(keepoptions:$toolbar)] && $Specs(keepoptions:$toolbar)} {
				if {$Specs(state:$toolbar) in {flat show}} {
					RemoveFlatHandle $toolbar
					Forget $toolbar
				}
			}
		}

		foreach dir {top left right bottom} {
			set tbf [Join $parent __tbf__$dir]
			catch { destroy $tbf }
		}

		foreach tbId $Specs(idlist:$parent) {
			set toolbar [dict get $Lookup $tbId]
			if {[info exists Specs(keepoptions:$toolbar)] && $Specs(keepoptions:$toolbar)} {
				PrepareToolbarOptions $toolbar $id
				ChangeIcons $toolbar
				setState $toolbar $Specs(state:$toolbar)
			}
		}
	}
}


proc show {toolbar} {
	Show $toolbar
}


proc getState {toolbar} {
	return [set [namespace current]::Specs(state:$toolbar)]
}



proc setState {toolbar state} {
	variable Specs

	switch $state {
		enabled - normal {
			if {$Specs(enabled:$toolbar)} { return }
			set Specs(enabled:$toolbar) 1
			set state $Specs(state:$toolbar)
			if {$Specs(finish:$toolbar) && $state eq "hide"} { set state float }

			switch $state {
				flat	{ Hide $toolbar flat }
				show	{ Show $toolbar }
				float	{
					if {[info exists Specs(position:$toolbar)] && [llength $Specs(position:$toolbar)] == 2} {
						set tl [winfo toplevel $toolbar]
						lassign $Specs(position:$toolbar) x y
						set x [expr {$x + [winfo rootx $tl]}]
						set y [expr {$y + [winfo rooty $tl]}]
					} else {
						set x [winfo rootx $toolbar]
						set y [winfo rooty $toolbar]
					}
					UndockToolbar $toolbar $x $y
				}
			}

			event generate $toolbar <<ToolbarEnabled>>
		}

		disabled {
			if {$Specs(enabled:$toolbar)} {
				set Specs(enabled:$toolbar) 0
				set state $Specs(state:$toolbar)
				if {[winfo exists $toolbar.floating]} {
					destroy $toolbar.floating
				}
				RemoveFlatHandle $toolbar
				Forget $toolbar
				set Specs(state:$toolbar) $state
				event generate $toolbar <<ToolbarDisabled>>
			}
		}

		float	{ UndockToolbar $toolbar [winfo rootx $toolbar] [winfo rooty $toolbar] }
		flat	{ Hide $toolbar flat }
		hide	{ Hide $toolbar hide }
		show	{ show $toolbar }
	}
}



proc addToolbarMenu {menu parent {index -1} {var {}}} {
	variable Specs

	if {![info exists Specs(toolbars:$parent)]} { return -1 }
	if {[string length $var] == 0} { set var [namespace current]::mc::Toolbar }

	if {$index eq "end" || $index eq "last"} {
		set m [menu $menu.__tb__Toolbar -tearoff false]
		$menu add cascade -menu $m
		set index [$menu index last]
		if {$index eq "none"} { set index -1 }
	} elseif {[string is integer -strict $index] && $index >= 0} {
		set m [menu $menu.__tb__Toolbar -tearoff false]
		$menu insert cascade $index -menu $m
	} else {
		set m $menu
	}

	if {$index >= 0} {
		set cmd "[namespace current]::SetMenuLabel $menu $index"
		trace add variable $var write $cmd
		bind $menu <Destroy> +[list trace remove variable $var write $cmd]
		SetMenuLabel $menu $index $var
	}

	set i [$m index last]
	if {$i eq "none"} { set i -1}
	incr i

	foreach tb $Specs(toolbars:$parent) {
		$m add checkbutton \
			-onvalue 0 \
			-offvalue 1 \
			-variable [namespace current]::Specs(hidden:$tb) \
			-command "[namespace current]::ShowToolbar $tb" \
			;

		if {[llength $Specs(titlevar:$tb)]} {
			set var $Specs(titlevar:$tb)
			SetMenuLabel $m $i $var
			set cmd "[namespace current]::SetMenuLabel $m $i"
			trace add variable $var write $cmd
			bind $m <Destroy> +[list trace remove variable $var write $cmd]
		} else {
			$m entryconfigure $i -label $Specs(title:$tb)
		}

		configureCheckEntry $m
		incr i
	}

	return $index
}



proc realpath {toolbar} {
	variable Specs

	if {[winfo exists $toolbar.floating.frame]} { return $toolbar.floating.frame }
	return $toolbar
}


proc lookupChild {child} {
	variable Specs

	set toolbar [winfo parent $child]
	if {![info exists Specs(child:$child:$toolbar.floating.frame)]} { return $child }
	return $Specs(child:$child:$toolbar.floating.frame)
}


proc lookupClone {toolbar w} {
	variable Specs

	if {![winfo exists $toolbar.floating]} { return "" }
	if {![info exists Specs(clone:$toolbar:$w)]} { return "" }
	return $Specs(clone:$toolbar:$w)
}


proc requestedHeight {parent} {
	set slaves [pack slaves $parent]
	set height 0

	foreach side {left right flat} {
		set tbf [Join $parent __tbf__$side]
		if {$tbf in $slaves && [winfo exists $tbf.frame.scrolled]} {
			incr height [winfo reqheight $tbf.frame.scrolled]
		}
	}

	return $height
}


proc totalHeight {parent} {
	set slaves [pack slaves $parent]
	set height 0

	foreach side {top bottom flat} {
		set tbf [Join $parent __tbf__$side]
		if {$tbf in $slaves && [winfo exists $tbf.frame.scrolled]} {
			incr height [winfo reqheight $tbf.frame.scrolled]
		}
	}

	return $height
}


proc totalWidth {parent} {
	set slaves [pack slaves $parent]
	set width 0

	foreach side {left right} {
		set tbf [Join $parent __tbf__$side]
		if {$tbf in $slaves && [winfo exists $tbf.frame.scrolled]} {
			incr width [winfo reqwidth $tbf.frame.scrolled]
		}
	}

	return $width
}


# Every toolbar button is a registry action (VAL-REG-002). The command
# stays the handler, and the widget's -command becomes ::action::run so
# the static walk sees one dispatch contract for menus and toolbars.
proc ::toolbar::InvokeCommand {command argsDict} {
	return [uplevel #0 $command]
}

# Custom toolbar checkbuttons are Buttons. Keep their variable mutation
# and callback together inside the action, including keyboard invocation.
proc ::toolbar::InvokeCheckbutton {toolbar w variable command} {
	variable Specs
	if {$Specs(state:$w:$toolbar) eq "disabled"} {return}
	CheckButtonPressed $toolbar $w $variable
	if {$command ne ""} {uplevel #0 $command}
}

# True while a live widget still maps this action id. Closing a pane
# removes its toolbar widgets; reopening the pane must then reuse the
# stable id instead of registering a duplicate. A second open instance of
# the same toolbar keeps its old id while its widget exists.
proc ::toolbar::ActionIdLive {id} {
	variable Specs

	foreach key [array names Specs registry:*] {
		if {$Specs($key) ne $id} { continue }
		set rest [string range $key 9 end]
		set colon [string last : $rest]
		if {$colon <= 0} { continue }
		if {[winfo exists [string range $rest 0 [expr {$colon - 1}]]]} { return 1 }
	}
	return 0
}

proc ::toolbar::RegistryCommand {toolbar w command {label ""}} {
	if {![info exists ::action::Registry]} { return $command }
	set command [string trim $command]
	if {$command eq "" || [string match "::action::run *" $command]} {
		return $command
	}
	# The registry id must not encode volatile widget-path counters (a
	# pane's frame number), or the generated knowledge pack would differ
	# between layouts. Use the toolbar's stable -id and its row order.
	set tid ""
	if {[info exists ::toolbar::Specs(id:$toolbar)]} {
		set tid $::toolbar::Specs(id:$toolbar)
	}
	if {$tid eq ""} { set tid $w }
	set id "toolbar."
	append id [string map {. _ - _ : _ / _ { } _} $tid]
	set base $id
	set seq 0
	if {[info exists ::toolbar::Specs(children:$toolbar)]} {
		set seq [llength $::toolbar::Specs(children:$toolbar)]
	}
	set id "$base.$seq"
	if {[dict exists $::action::Registry $id] && ![ActionIdLive $id] \
	 && [::action::UpdateToolbarHandler $id [list ::toolbar::InvokeCommand $command]]} {
		set ::toolbar::Specs(registry:$w:$toolbar) $id
		return [list ::action::run $id]
	}
	set n 0
	while {[dict exists $::action::Registry $id]} {
		incr n
		set id "${base}.${seq}_$n"
	}
	set knowledge {}
	if {[dict exists $::toolbar::Knowledge "$base.$seq"]} {
		set knowledge [dict get $::toolbar::Knowledge "$base.$seq"]
		if {$label eq ""} { set label [dict get $knowledge label] }
	}
	if {$label eq ""} { set label "Toolbar action" }
	::action::register $id [dict merge $knowledge [dict create \
		label $label \
		object {} \
		args {} \
		handler [list ::toolbar::InvokeCommand $command] \
		what $label \
		ai 0 \
		doc $label \
	]]
	set ::toolbar::Specs(registry:$w:$toolbar) $id
	return [list ::action::run $id]
}

# Resolve the native tooltip after mc has finished updating derived variables.
# Some tooltips are replaced at runtime (start/stop, enable/disable).
proc ::toolbar::RefreshRegistryLabels {{only {}}} {
	variable Specs
	set changed 0
	set pattern children:*
	if {$only ne ""} { set pattern children:[winfo parent $only] }
	foreach children [array names Specs $pattern] {
		set toolbar [string range $children 9 end]
		foreach w $Specs($children) {
			if {$only ne "" && $w ne $only} { continue }
			set key registry:$w:$toolbar
			if {![info exists Specs($key)] || ![winfo exists $w]} { continue }
			set label ""
			set var $Specs(tooltipvar:$w:$toolbar)
			if {$var ne "" && [info exists $var]} {
				set label [set $var]
			} else {
				set label $Specs(tooltip:$w:$toolbar)
			}
			if {$label eq ""} { catch {set label [$w cget -text]} }
			# Called on every childconfigure (8x per move step): convert and
			# publish only labels that changed since the last refresh.
			set id $Specs($key)
			if {[info exists Specs(rawlabel:$key)] && $Specs(rawlabel:$key) eq $label
				&& [dict exists $::action::Registry $id label]
				&& [dict get $::action::Registry $id label] eq $Specs(plainlabel:$key)} { continue }
			if {$label ne "" && [dict exists $::action::Registry $id]} {
				set plain [::action::plainText [string trim $label]]
				set Specs(rawlabel:$key) $label
				set Specs(plainlabel:$key) $plain
				if {![dict exists $::action::Registry $id label]
					|| [dict get $::action::Registry $id label] ne $plain} {
					dict set ::action::Registry $id label $plain
					set changed 1
				}
			}
		}
	}
	if {$changed && [llength [info commands ::action::NoteRegistryChange]]} {
		::action::NoteRegistryChange
	}
}

proc Add {toolbar widgetCommand args} {
	variable Counter
	variable Defaults
	variable HaveTooltips
	variable Specs

	if {$widgetCommand eq "separator"} { return [addSeparator $toolbar] }

	set w $toolbar.__tbw__[incr Counter]
	set variable ""
	set value ""
	set state normal
	set widgetType $widgetCommand
	set packOpts {}
	array set options { -takefocus 0 }

	array set Specs [list                                       \
		visible:$w:$toolbar			1                             \
		float:$w:$toolbar				1                             \
		padx:$w:$toolbar				1                             \
		onvalue:$w:$toolbar			1                             \
		offvalue:$w:$toolbar			0                             \
		tooltip:$w:$toolbar			{}                            \
		tooltipvar:$w:$toolbar		{}                            \
		arrowttip:$w:$toolbar		{}                            \
		arrowttipvar:$w:$toolbar	{}                            \
		default:$w:$toolbar			{}                            \
		small:$w:$toolbar				{}                            \
		medium:$w:$toolbar			{}                            \
		large:$w:$toolbar				{}                            \
		state:$w:$toolbar				normal                        \
		overrelief:$w:$toolbar		$Defaults(toolbar:overrelief) \
		relief:$w:$toolbar			$Defaults(toolbar:relief)     \
		menucmd:$w:$toolbar			{}                            \
	]

	foreach {arg val} $args {
		switch -- $arg {
			-after			{ lappend packOpts -after $val }
			-before			{ lappend packOpts -before $val }
			-image			{ set options(-image) [SetupIcons $toolbar $w $val] }
			-state			{ set state $val }
			-overrelief		{ set Specs(overrelief:$w:$toolbar) $val }
			-relief			{ set Specs(relief:$w:$toolbar) $val }
			-tooltip			{ if {[llength $val]} { set Specs(tooltip:$w:$toolbar) $val } }
			-tooltipvar		{ if {[llength $val]} { set Specs(tooltipvar:$w:$toolbar) $val } }
			-arrowttip		{ if {[llength $val]} { set Specs(arrowttip:$w:$toolbar) $val } }
			-arrowttipvar	{ if {[llength $val]} { set Specs(arrowttipvar:$w:$toolbar) $val } }
			-value			{ set value $val }
			-variable		{ set variable $val }
			-visible			{ set Specs(visible:$w:$toolbar) $val }
			-float			{ set Specs(float:$w:$toolbar) $val }
			-padx				{ set Specs(padx:$w:$toolbar) $val }
			-onvalue			{ set Specs(onvalue:$w:$toolbar) $val }
			-offvalue		{ set Specs(offvalue:$w:$toolbar) $val }
			-menucmd			{ set Specs(menucmd:$w:$toolbar) $val }
			default			{ set options($arg) $val }
		}
	}

	if {![info exists options(-background)] && [string match *button* $widgetCommand]} {
		set options(-background) [$toolbar cget -background]
	}
	if {![info exists options(-activebackground)]} {
		set options(-activebackground) $Defaults(toolbar:activebackground)
	}

	if {[string match *ttk::spinbox $widgetCommand]} { set options(-state) $state }
	if {$widgetCommand eq "spinbox"} { set options(-state) $state }
	if {$widgetCommand eq "checkbutton"} { set widgetCommand "button" }
	if {$widgetCommand ne "button" && $widgetCommand ne "dropdownbutton"} {
		unset options(-activebackground)
	}
	if {$widgetCommand eq "dropdownbutton"} { set options(-menucmd) $Specs(menucmd:$w:$toolbar) }
	if {$widgetCommand eq "frame"} { set options(-relief) $Specs(relief:$w:$toolbar) }
	if {![string match *ttk* $widgetCommand] && $widgetCommand ne "searchentry"} {
		set options(-relief) $Specs(relief:$w:$toolbar)
	}
	if {[string match *entry $widgetCommand]} { set Specs(takefocus:$toolbar) 1 }
	if {[string match *spinbox $widgetCommand]} { set variable {} }

	if {$widgetType eq "checkbutton" && $variable ne ""} {
		set callback ""
		if {[info exists options(-command)]} {set callback $options(-command)}
		set options(-command) [list ::toolbar::InvokeCheckbutton $toolbar $w $variable $callback]
	}
	if {[info exists options(-command)] && [string trim $options(-command)] ne ""} {
		set label $Specs(tooltip:$w:$toolbar)
		set labelvar $Specs(tooltipvar:$w:$toolbar)
		if {$labelvar ne "" && [info exists $labelvar]} { set label [set $labelvar] }
		if {$label eq "" && [info exists options(-text)]} { set label $options(-text) }
		set label [::action::plainText [string trim $label]]
		set options(-command) \
			[::toolbar::RegistryCommand $toolbar $w $options(-command) $label]
	}

	eval $widgetCommand $w [array get options]
	lappend Specs(children:$toolbar) $w

	set class [winfo class $w]
	if {$class eq "Label" && [::theme::isDark]} {
		if {![info exists options(-background)]} {
			catch { $w configure -background [$toolbar cget -background] }
		}
		if {![info exists options(-foreground)]} {
			set fg [::ttk::style lookup [::theme::currentTheme] -foreground]
			if {[string length $fg]} { catch { $w configure -foreground $fg } }
		}
	}
	if {$class eq "Button" || $class eq "DropdownButton"} {
		set Specs(command:$w:$toolbar) [$w cget -command]
		set Specs(active:$w:$toolbar) [$w cget -activebackground]
		set Specs(button1:$w:$toolbar) ::tooltip::hide
		set Specs(entercmd:$w:$toolbar) {}
		set Specs(leavecmd:$w:$toolbar) {}
		if {[$w cget -state] eq "normal"} {
			$w configure -overrelief $Specs(overrelief:$w:$toolbar)
		}
		bind $w <ButtonPress-1> $Specs(button1:$w:$toolbar)
	}

	if {[llength $variable]} {
		if {$widgetType eq "checkbutton"} {
			set Specs(checkvar:$w:$toolbar) $variable
			set traceCmd [list [namespace current]::Trace(checkbutton:value) $toolbar $w $variable]
			trace add variable $variable write $traceCmd
			bind $w <Destroy> +[list trace remove variable $variable write $traceCmd]
			ConfigureCheckButton $toolbar $w $w $variable
			# Stop the Button class binding from invoking the same action again.
			bind $w <ButtonRelease-1> "$options(-command)\nbreak"
		} else {
			if {![info exists $variable]} { set $variable $value }
			if {[llength $value]} {
				set Specs(value:$variable:$w:$toolbar) $value
			} else {
				set Specs(value:$variable:$w:$toolbar) [set $variable]
			}
			if {[info exists Specs(variable:$variable:$toolbar)]} {
				lappend Specs(variable:$variable:$toolbar) $w
			} elseif {[llength $value]} {
				set Specs(variable:$variable:$toolbar) $w
				if {$variable ni $Specs(variables:$toolbar)} {
					lappend Specs(variables:$toolbar) $variable
				}
			}
			if {[llength $value]} {
				set Specs(onvalue:$w:$toolbar) $value
				set bg [$w cget -background]
				set activebg [$w cget -activebackground]
				set traceCmd \
					[list [namespace current]::Trace(radiobutton:value) $toolbar $variable $bg $activebg]
				bind $w <Destroy> +[list trace remove variable $variable write $traceCmd]
				trace add variable $variable write $traceCmd
				set v [namespace current]::Specs(state:$w:$toolbar)
				set traceCmd [list [namespace current]::Trace(radiobutton:state) $toolbar $w $variable]
				trace add variable $v write $traceCmd
				bind $w <Destroy> +[list trace remove variable $v write $traceCmd]

				if {[set $variable] eq $value} {
					$w configure -relief solid -background [$w cget -activebackground]
				}
			}
		}
		bind $w <Leave> [namespace code [list LeaveButton $toolbar $w $variable $value]]
		set Specs(leavecmd:$w:$toolbar) [bind $w <Leave>]
	} elseif {[info exists options(-relief)]} {
		bind $w <Leave> [namespace code [list LeaveButton $toolbar $w]]
		set Specs(leavecmd:$w:$toolbar) [bind $w <Leave>]
	}

	set variable [namespace current]::Specs(state:$w:$toolbar)
	set traceCmd [list [namespace current]::Trace(widget:state) $toolbar $w $variable]
	trace add variable $variable write $traceCmd
	bind $w <Destroy> +[list trace remove variable $variable write $traceCmd]

	set variable [namespace current]::Specs(state:$toolbar)
	set traceCmd [list [namespace current]::Trace(toolbar:state) $toolbar $variable]
	trace add variable $variable write $traceCmd
	bind $toolbar <Destroy> +[list trace remove variable $variable write $traceCmd]

	if {$HaveTooltips} {
		SetupTooltips $w
	}
	if {$widgetCommand eq "button"} {
		bind $w <Enter> +[namespace code [list EnterButton $toolbar $w]]
		set Specs(entercmd:$w:$toolbar) [bind $w <Enter>]
	}
	if {$Specs(usehandle:$toolbar)} {
		bind $w <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
		if {[string match *frame $widgetCommand]} {
			bind $w <Configure> [namespace code [list BindMenuToChilds $toolbar $w]]
		}
	}

	KeyIconStates $toolbar $w
	PackWidget $toolbar $w {*}$packOpts
	if {[winfo exists $toolbar.floating.frame]} { CloneWidget $toolbar $w }

	set parent [winfo parent $toolbar]
	if {![info exists Specs(configure:$parent)]} {
		#bind $parent <Map> [namespace code { Finish %W }]
		bind $toolbar <Map> [namespace code [list Finish $parent $toolbar]]
	}

	if {$state ne "normal"} { set Specs(state:$w:$toolbar) $state }

	return $w
}


proc PrepareFrameOptions {id} {
	variable Specs

	if {![info exists Specs(options:$id)]} { return }
	set parent $Specs(parent:$id)
	array set opts $Specs(options:$id)

	if {[info exists opts(frame:order)]} {
		set Specs(frame:order:$parent) $opts(frame:order)
	}

	foreach dir {top left right bottom} {
		if {[info exists opts(frame:childs:$dir)]} {
			set tbf $parent.__tbf__$dir
			set Specs(childs:id:$tbf) $opts(frame:childs:$dir)
			set Specs(alignment:$tbf) $opts(alignment:$dir)
		}
	}
}


proc PrepareToolbarOptions {toolbar frameId} {
	variable Specs
	variable Lookup

	if {![info exists Specs(options:$frameId)]} { return }

	array set opts $Specs(options:$frameId)
	set parent $Specs(parent:$frameId)
	set id $Specs(id:$toolbar)

	if {[info exists opts(state:$id)]} {
		foreach key {iconsize position side state} {
			set Specs($key:$toolbar) $opts($key:$id)
		}
	}
	if {$Specs(state:$toolbar) eq "float"} {
		set Specs(state:$toolbar) "hide"
		set Specs(finish:$toolbar) 1
	}
	set dir $Specs(side:$toolbar)
	set tbf [Join $parent __tbf__$Specs(side:$toolbar)]
	if {[info exists Specs(childs:$tbf)]} {
		set childs $Specs(childs:$tbf)
	} else {
		set childs {}
	}
	if {[info exists Specs(childs:id:$tbf)]} {
		set index -1
		foreach i $Specs(childs:id:$tbf) {
			if {[dict exists $Lookup $i]} { 
				set child [dict get $Lookup $i]
				set order([incr index]) $child
				if {$child ni $childs} { lappend childs $child }
			}
		}
		set Specs(childs:$tbf) {}
		set n [llength $Specs(childs:id:$tbf)]
		for {set i 0} {$i < $n} {incr i} {
			if {[info exists order($i)] && $order($i) in $childs} {
				lappend Specs(childs:$tbf) $order($i)
			}
		}
	}
}


proc ThemeChanged {toolbar} {
	if {![::theme::needsPaletteRefresh $toolbar]} { return }
	if {![winfo exists $toolbar]} { return }
	variable Specs
	variable Defaults

	if {[namespace exists ::theme] && [info procs ::theme::isDark] ne "" && [::theme::isDark]} {
		set Defaults(toolbar:activebackground) #3b4252
		set Defaults(button:selectcolor) #2f6feb
		set Defaults(handle:color:dark) #0d0f13
		set Defaults(handle:color:lite) #3d444d
		set Defaults(handle:color:gray) #23272e
		set Defaults(floating:frame:background) #28354a
		set Defaults(floating:frame:foreground) #e6edf3
	} else {
		set Defaults(toolbar:activebackground) #cfcfda
		set Defaults(button:selectcolor) #e0e0e0
		set Defaults(handle:color:dark) #000000
		set Defaults(handle:color:lite) #ffffff
		set Defaults(handle:color:gray) #efefef
		set Defaults(floating:frame:background) #ffdd76
		set Defaults(floating:frame:foreground) black
	}

	set bg [::ttk::style lookup [::theme::currentTheme] -background]
	set fg [::ttk::style lookup [::theme::currentTheme] -foreground]
	if {[string length $fg] == 0} { set fg #000000 }
	set Specs(frame:background) $bg

	catch { $toolbar configure -background $bg }
	catch { $toolbar.widgets configure -background $bg }
	if {[info exists Specs(frame:$toolbar)] && [winfo exists $Specs(frame:$toolbar)]} {
		set tbf $Specs(frame:$toolbar)
		catch { $tbf configure -background $bg }
		catch { $tbf.frame configure -background $bg }
		catch { $tbf.frame.scrolled configure -background $bg }
	}
	if {[winfo exists $toolbar.handle]} {
		catch { $toolbar.handle configure -background $bg }
		if {[winfo exists $toolbar.handle.c]} {
			catch {
				$toolbar.handle.c configure -background $Defaults(handle:color:gray)
				ConfigureHandle $toolbar.handle [winfo width $toolbar.handle.c] [winfo height $toolbar.handle.c]
			}
		}
	}

	if {[info exists Specs(children:$toolbar)]} {
		foreach w $Specs(children:$toolbar) {
			if {![winfo exists $w]} { continue }
			set cls [winfo class $w]
			if {$cls eq "Button" || $cls eq "DropdownButton"} {
				set Specs(active:$w:$toolbar) $Defaults(toolbar:activebackground)
				catch {
					$w configure \
						-background $bg \
						-foreground $fg \
						-activebackground $Defaults(toolbar:activebackground) \
						-activeforeground $fg
				}
				KeyIconStates $toolbar $w
				if {[info exists Specs(state:$w:$toolbar)]} {
					SetState $toolbar $w $w $Specs(state:$w:$toolbar)
				}
				foreach var $Specs(variables:$toolbar) {
					if {[info exists Specs(value:$var:$w:$toolbar)] && [info exists $var]} {
						if {![info exists Specs(state:$w:$toolbar)] || $Specs(state:$w:$toolbar) eq "normal"} {
							if {[set $var] eq $Specs(value:$var:$w:$toolbar)} {
								$w configure -relief solid -background $Defaults(toolbar:activebackground)
							} else {
								$w configure -relief flat -background $bg
							}
						}
					}
				}
				if {[info exists Specs(checkvar:$w:$toolbar)]} {
					ConfigureCheckButton $toolbar $w $w $Specs(checkvar:$w:$toolbar)
				}
			} elseif {$cls eq "ToolbarSeparator" || $cls eq "Frame"} {
				catch { $w configure -background $bg }
			} elseif {$cls eq "Label"} {
				catch {
					$w configure -background $bg -foreground $fg
				}
			}
		}
	}
}


proc SetIconSize {args} {
	variable Specs
	variable Options

	foreach toolbar $Specs(toolbars) {
		set Specs(default:$toolbar) $Options(icons:size)
		ChangeIcons $toolbar
	}
}


proc SetupTooltips {w} {
	variable Specs

	set toolbar [winfo parent $w]
	if {![info exists Specs(tooltip:$w:$toolbar)]} { return }

	if {![info exists Specs(tooltip-init:$w:$toolbar)]} {
		if {[llength $Specs(tooltip:$w:$toolbar)] || [llength $Specs(tooltipvar:$w:$toolbar)]} {
			::tooltip::init
			set entercmd {}; catch { set entercmd $Specs(entercmd:$w:$toolbar) }
			set leavecmd {}; catch { set leavecmd $Specs(leavecmd:$w:$toolbar) }
			bind $w <Leave> $entercmd
			bind $w <Leave> $leavecmd
			bind $w <Enter> +[namespace code { Tooltip show %W }]
			bind $w <Leave> +[namespace code { Tooltip hide %W }]
		}
	}

	if {[winfo class $w] eq "DropdownButton"} {
		$w configure -arrowttipvar $Specs(arrowttipvar:$w:$toolbar)
		$w configure -arrowttip $Specs(arrowttip:$w:$toolbar)
		$w configure -tooltipvar $Specs(tooltipvar:$w:$toolbar)
		$w configure -tooltip $Specs(tooltip:$w:$toolbar)
	}
}


proc EnterButton {toolbar w} {
	variable Specs

	if {![winfo exists $w]} { return }

	if {$Specs(state:$w:$toolbar) eq "normal"} {
		set relief $Specs(overrelief:$w:$toolbar)
		$w configure -relief $relief -overrelief $relief

		if {[winfo exists $toolbar.floating]} {
			$Specs(child:$w:$toolbar.floating.frame) configure -relief $relief -overrelief $relief
		}
	}
}

proc LeaveButton {toolbar w {var {}} {value {}}} {
	variable Specs

	if {$Specs(state:$w:$toolbar) eq "normal"} {
		if {[llength $var] == 0 || [set $var] ne $value} {
			$w configure -relief $Specs(relief:$w:$toolbar)

			if {[winfo exists $toolbar.floating]} {
				$Specs(child:$w:$toolbar.floating.frame) configure -relief $Specs(relief:$w:$toolbar)
			}
		}
	}
}


proc SetMenuLabel {m index var {unused {}} {unused {}}} {
	$m entryconfigure $index -label [set $var]
}


proc BindMenuToChilds {toolbar w} {
	foreach child [winfo children $w] {
		bind $child <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
	}
	bind $w <Configure> {#}
}


proc OnFloatingDestroy {toolbar win target} {
	if {$target eq $win} {
		DockToolbar $toolbar
	}
}


proc Cleanup {toolbar} {
	variable Specs

	if {[winfo exists $toolbar.floating]} {
		bind $toolbar.floating <Destroy> {}
		catch { destroy $toolbar.floating }
	}

	set parent [winfo parent $toolbar]

	if {$Specs(hide:$toolbar)} {
		set index [lsearch -exact $Specs(toolbars:$parent) $toolbar]
		set Specs(toolbars:$parent) [lreplace $Specs(toolbars:$parent) $index $index]
		if {[llength $Specs(toolbars:$parent)] == 0} {
			unset -nocomplain Specs(toolbars:$parent)
			unset -nocomplain Specs(configure:$parent)
		}
	}

	set i [lsearch -exact $Specs(count:$parent) $toolbar]
	set Specs(count:$parent) [lreplace $Specs(count:$parent) $i $i]
	if {[llength $Specs(count:$parent)] == 0} {
		set id ""
		if {$Specs(keepoptions:$toolbar) && [info exists Specs(id:$parent)]} { set id $Specs(id:$parent) }
		if {[info exists Specs(idlist:$parent)]} {
			set idlist $Specs(idlist:$parent)
		}
		if {[string length $id]} { set options [getOptions $id] }
		foreach tb $Specs(remember:$parent) { array unset Specs *:$tb }
		set order {}
		if {[info exists Specs(frame:order:$parent)]} { set order $Specs(frame:order:$parent) }
		array unset Specs *:$parent
		set Specs(frame:order:$parent) $order
		if {[string length $id]} {
			set Specs(options:$id) $options
			if {[info exists idlist]} {
				set Specs(idlist:$parent) $idlist
			}
		}
	}

	set i [lsearch -exact $Specs(toolbars) $toolbar]
	set Specs(toolbars) [lreplace $Specs(toolbars) $i $i]
}


proc PackWidget {toolbar w args} {
	variable Specs

	if {!$Specs(visible:$w:$toolbar)} { return }

	if {$Specs(orientation:$toolbar) eq "horz"} {
		set side left; set fill y; set width -width
	} else {
		set side top; set fill x; set width -height
	}

	if {[string match *.floating.frame $toolbar]} {
		set tb [string range $toolbar 0 end-15]
	} else {
		set tb $toolbar
	}

	lappend options -side $side
	set cls [winfo class $w]

	if {$cls eq "ToolbarSeparator"} {
		set pady 3; set padx 3
		$w configure $width 3
		lappend options -fill $fill
	} elseif {$Specs(padx:$w:$toolbar)} {
		set pady 1; set padx $Specs(padx:$w:$toolbar)
	} elseif {[string match T* $cls]} {
		set pady 1; set padx 3
	} else {
		set pady 1; set padx 0
	}

	pack $w -in $toolbar.widgets -pady $pady -padx $padx {*}$options {*}$args
}


proc PackToolbarFrame {tbf side} {
	variable Specs
	variable Defaults

	set parent [winfo parent $tbf]
	set slaves [pack slaves $parent]
	set before {}
	if {[info exists Specs(frame:order:$parent)]} {
		set order $Specs(frame:order:$parent)
		set i [lsearch -exact $order $side]
		if {$i >= 0} {
			for {set k 0} {$k < $i} {incr k} {
				lappend before "$parent.__tbf__[lindex $order $k]"
			}
		}
	}
	set index 0
	set firstSlave [lindex $slaves $index]
	if {[string match *__tbf__flat $firstSlave]} {
		set firstSlave [lindex $slaves [incr index]]
	}
	while {	[llength $firstSlave]
			&& (	[string match $Defaults(dialog:class) [winfo class $firstSlave]]
				|| $firstSlave in $before)} {
		set firstSlave [lindex $slaves [incr index]]
	}
	set fill [expr {$Specs(orientation:$tbf) eq "horz" ? "x" : "y"}]
	if {[llength $firstSlave]} {
		if {	[winfo class $firstSlave] eq "ToolbarFrame"
			&& [info exists Specs(frame:order:$parent)]
			&& $side ni $Specs(frame:order:$parent)} {
			pack $tbf -after $firstSlave -side $side -fill $fill
			set slaves [linsert $slaves [expr {$index + 1}] $tbf]
		} else {
			pack $tbf -before $firstSlave -side $side -fill $fill
			set slaves [linsert $slaves $index $tbf]
		}
	} else {
		pack $tbf -side $side -fill $fill
		lappend slaves $tbf
	}
	if {![info exists Specs(frame:order:$parent)]} {
		set Specs(frame:order:$parent) $side
	} elseif {$side ni $Specs(frame:order:$parent)} {
		set Specs(frame:order:$parent) {}
		foreach slave $slaves {
			if {[winfo class $slave] eq "ToolbarFrame"} {
				if {![string match *__tbf__flat $slave]} {
					lappend Specs(frame:order:$parent) [lindex [split $slave __] end]
				}
			}
		}
	}
}


proc PackToolbar {toolbar {before {}} {alignment {}}} {
	variable Specs
	variable Defaults

	if {!$Specs(enabled:$toolbar)} { return }
	set parent [winfo parent $toolbar]
	if {![info exists Specs(side:$toolbar)]} { return }
	set tbf [Join $parent __tbf__$Specs(side:$toolbar)]

	if {![winfo exists $tbf]} {
		set Specs(orientation:$tbf) $Specs(orientation:$toolbar)
		set Specs(side:$tbf) $Specs(side:$toolbar)
		set Specs(offset:$tbf) 0
		set Specs(pos:$tbf) 0
		set Specs(after:$tbf) {}
		tk::frame $tbf -class ToolbarFrame -borderwidth 0 -takefocus 0
		tk::frame $tbf.frame -borderwidth 0 -takefocus 0
		tk::frame $tbf.frame.scrolled -borderwidth 1 -relief raised -takefocus 0
		grid $tbf.frame -row 1 -column 1 -sticky ewns
		# A pane can be unmapped and reparented by a native layout load
		# without changing its final size. Recompute the viewport grid on
		# remap as well as Configure, so its packed toolbar becomes visible.
		bind $tbf <Map> [list after idle [namespace code [list RemapFrame $tbf]]]
		if {$Specs(orientation:$toolbar) eq "horz"} {
			grid columnconfigure $tbf {1} -weight 1
		} else {
			grid rowconfigure $tbf {1} -weight 1
		}
		place $tbf.frame.scrolled -x 0 -y 0
		bind $tbf <Configure> [namespace code [list Resize $toolbar $tbf]]
		bind $tbf.frame.scrolled <Configure> [namespace code [list Resize $toolbar $tbf]]
#		bind $tbf <Destroy> [list catch [list array unset [namespace current]::Specs *:$tbf]]
		if {$Specs(usehandle:$toolbar)} {
			bind $tbf.frame.scrolled <ButtonPress-3> [namespace code [list ToolbarMenu $tbf]]
		}
		if {![info exists Specs(alignment:$tbf)]} {
			if {$alignment eq ""} { set alignment $Defaults(toolbarframe:alignment) }
			set Specs(alignment:$tbf) $alignment
		}
	} 

	# Move drops the list of a frame its last toolbar left, but the frame
	# stays: a toolbar coming back must find the list again
	if {![info exists Specs(childs:$tbf)]} { set Specs(childs:$tbf) {} }

	if {[llength [pack slaves $tbf.frame.scrolled]] == 0} {
		PackToolbarFrame $tbf $Specs(side:$toolbar)
	} elseif {$Defaults(toolbarframe:iconsize)} {
		set Specs(iconsize:$toolbar) $Specs(iconsize:[lindex [pack slaves $tbf.frame.scrolled] 0])
	}

	set nextSlave ""
	if {[llength $before] == 0} {
		set slaves [pack slaves $tbf.frame.scrolled]
		set childs $Specs(childs:$tbf)
		set index [lsearch -exact $childs $toolbar]

		while {$nextSlave eq "" && $index >= 0 && $index < [llength $childs]} {
			if {[lsearch -exact $slaves [lindex $childs $index]] == -1} {
				incr index
			} else {
				set nextSlave [lindex $childs $index]
			}
		}
	} elseif {$before eq "last"} {
		set before {}
	} else {
		set nextSlave $before
	}

	set oldFrame ""
	if {[info exists Specs(frame:$toolbar)]} { set oldFrame $Specs(frame:$toolbar) }

	set index [lsearch -exact $Specs(childs:$tbf) $toolbar]
	if {[llength $before]} {
		if {$index >= 0} { set Specs(childs:$tbf) [lreplace $Specs(childs:$tbf) $index $index] }
		set index [lsearch -exact $Specs(childs:$tbf) $before]
		set Specs(childs:$tbf) [linsert $Specs(childs:$tbf) $index $toolbar]
	} elseif {$index == -1} {
		lappend Specs(childs:$tbf) $toolbar
	} elseif {[llength $nextSlave] == 0} {
		set i -1
		foreach child [pack slaves $tbf.frame.scrolled] {
			set i [max $i [lsearch -exact $Specs(childs:$tbf) $child]]
		}
		if {$i > $index} {
			set Specs(childs:$tbf) [lreplace $Specs(childs:$tbf) $index $index]
			set Specs(childs:$tbf) [linsert $Specs(childs:$tbf) [expr {$i + 1}] $toolbar]
		}
	}

	if {[llength $nextSlave]} { lappend options -before $nextSlave }

#	if {$Specs(alignment:$tbf) eq "right" && $Specs(justify:$toolbar) eq "right"} {
#		set justify left
#	} else {
#		set justify $Specs(justify:$toolbar)
#	}
	set justify $Specs(justify:$toolbar)
	if {$Specs(orientation:$tbf) eq "horz"} {
		lappend options -side $justify -padx 0 -pady 1 -fill y -ipady $Defaults(toolbarframe:padding)
	} else {
		lappend options -side $justify -padx 1 -pady 0 -fill x -ipadx $Defaults(toolbarframe:padding)
	}

	set Specs(frame:$toolbar) $tbf
	set Specs(packed:$toolbar) 1

	if {[string length $oldFrame] && $oldFrame != $tbf} {
		set index [lsearch -exact $Specs(childs:$oldFrame) $toolbar]
		set Specs(childs:$oldFrame) [lreplace $Specs(childs:$oldFrame) $index $index]
		if {[llength $Specs(childs:$oldFrame)] == 0} { array unset Specs childs:$oldFrame }
	}

	pack $toolbar -in $tbf.frame.scrolled {*}$options
	raise $toolbar
	RaiseArrows $toolbar
	DoAlignment $tbf
	ReplaceIcons $toolbar
}


proc RemapFrame {tbf} {
	if {![winfo exists $tbf] || ![winfo ismapped $tbf]} { return }
	grid remove $tbf.frame
	grid $tbf.frame -row 1 -column 1 -sticky ewns
}


proc Resize {toolbar tbf} {
	variable Specs

	if {![winfo exists $tbf]} { return }

	if {$Specs(orientation:$tbf) eq "horz"} {
		if {[winfo width $tbf] == 1 || [winfo reqwidth $tbf.frame.scrolled] == 1} { return }
		$tbf.frame configure -height [winfo reqheight $tbf.frame.scrolled]
		PlaceToolbarFrame $toolbar $tbf r 0
	} else {
		if {[winfo height $tbf] == 1 || [winfo reqheight $tbf.frame.scrolled] == 1} { return }
		$tbf.frame configure -width [winfo reqwidth $tbf.frame.scrolled]
		PlaceToolbarFrame $toolbar $tbf b 0
	}
}


proc PlaceToolbarFrame {toolbar tbf dir incr} {
	variable Specs

	set parent [winfo parent $tbf]
	set side $Specs(side:$tbf)
	after cancel $Specs(after:$tbf)

	switch $dir {
		l - r {
			set offset [min 0 [expr {$Specs(offset:$tbf) - $incr*max(5, (2*[winfo width $tbf.frame])/3)}]]
			set rheight [winfo reqheight $tbf.frame.scrolled]
			set rwidth [winfo reqwidth $tbf.frame.scrolled]
			set width [winfo width $tbf]

			if {$offset != 0 && $incr != 0} {
				if {$incr < 0} {
					set x [expr {-$rwidth}]
					foreach w [lreverse [pack slaves $tbf.frame.scrolled]] {
						set x1 [expr {$x + [winfo width $w]}]
						if {$x1 > $Specs(offset:$tbf)} { break }
						set x $x1
					}
					if {$offset > $x && $x > $Specs(offset:$tbf)} { set offset $x }
				} else {
					set x 0
					foreach w [pack slaves $tbf.frame.scrolled] {
						set x1 [expr {$x - [winfo width $w]}]
						if {$x1 < $Specs(offset:$tbf)} { break }
						set x $x1
					}
					if {$offset < $x && $x < $Specs(offset:$tbf)} { set offset $x }
				}
			}

			set rarrow $parent.__tba__${side}_r
			set larrow $parent.__tba__${side}_l

			# A widget placed over the row's right end (the board pane's Media
			# button) hides whatever lies under it, and the scroll arrow with it.
			# Keep the usable width and the arrows clear of that button.
			set reserved [ReservedRight $tbf]
			grid columnconfigure $tbf 3 -minsize $reserved
			incr width [expr {-$reserved}]

			if {$width < $rwidth} {
				MakeArrow $toolbar $tbf r +1
				MakeArrow $toolbar $tbf l -1
				incr width [expr {-([winfo reqwidth $larrow] + [winfo reqwidth $rarrow])}]
				set offset [max $offset [expr {$width - $rwidth}]]
				if {$rarrow ni [grid slaves $tbf]} {
					grid $larrow -in $tbf -row 1 -column 0 -sticky ns
					grid $rarrow -in $tbf -row 1 -column 2 -sticky ns
				}
			} else {
				if {$rarrow in [grid slaves $tbf]} {
					grid forget $rarrow
					grid forget $larrow
					if {!$Specs(avoidconfigurehack:$toolbar)} {
						# we need this trick to force a Configure event
						$tbf configure -width [expr {$width - 1}]
						after idle [list $tbf configure -width $width]
					}
				}
				set offset 0
			}

			if {[winfo exists $rarrow]} {
				if {$width < $rwidth + $offset} { set state normal } else { set state disabled }
				$rarrow configure -state $state
				if {$offset < 0} { set state normal } else { set state disabled }
				$larrow configure -state $state
			}

			set Specs(offset:$tbf) $offset
			PlaceHorzFrame $tbf $rheight [max $width $rwidth]

			if {[winfo exists $rarrow]} {
				raise $rarrow
				raise $larrow
			}
		}

		t - b {
			set offset [min 0 [expr {$Specs(offset:$tbf) - $incr*max(5, [winfo height $tbf.frame]/2)}]]
			set rwidth [winfo reqwidth $tbf.frame.scrolled]
			set rheight [winfo reqheight $tbf.frame.scrolled]
			set height [winfo height $tbf]

			if {$offset != 0 && $incr != 0} {
				if {$incr < 0} {
					set y [expr {-$rheight}]
					foreach w [lreverse [pack slaves $tbf.frame.scrolled]] {
						set y1 [expr {$y + [winfo height $w]}]
						if {$y1 > $Specs(offset:$tbf)} { break }
						set y $y1
					}
					if {$offset > $y && $y > $Specs(offset:$tbf)} { set offset $y }
				} else {
					set y 0
					foreach w [pack slaves $tbf.frame.scrolled] {
						set y1 [expr {$y - [winfo height $w]}]
						if {$y1 < $Specs(offset:$tbf)} { break }
						set y $y1
					}
					if {$offset < $y && $y < $Specs(offset:$tbf)} { set offset $y }
				}
			}

			set tarrow $parent.__tba__${side}_t
			set barrow $parent.__tba__${side}_b

			if {$height < $rheight} {
				MakeArrow $toolbar $tbf b +1
				MakeArrow $toolbar $tbf t -1
				incr height [expr {-([winfo reqheight $tarrow] + [winfo reqheight $barrow])}]
				set offset [max $offset [expr {$height - $rheight}]]
				if {$barrow ni [grid slaves $tbf]} {
					grid $tarrow -in $tbf -row 0 -column 1 -sticky ew
					grid $barrow -in $tbf -row 2 -column 1 -sticky ew
				}
			} else {
				if {$tarrow in [grid slaves $tbf]} {
					grid forget $tarrow
					grid forget $barrow
					if {!$Specs(avoidconfigurehack:$toolbar)} {
						# we need this trick to force a Configure event
						$tbf configure -height [expr {$height - 1}]
						after idle [list $tbf configure -height $height]
					}
				}
				set offset 0
			}

			if {[winfo exists $tarrow]} {
				if {$height < $rheight + $offset} { set state normal } else { set state disabled }
				$barrow configure -state $state
				if {$offset < 0} { set state normal } else { set state disabled }
				$tarrow configure -state $state
			}

			set Specs(offset:$tbf) $offset
			PlaceVertFrame $tbf [max $height $rheight] $rwidth

			if {[winfo exists $barrow]} {
				raise $barrow
				raise $tarrow
			}
		}
	}
}


# Pixels at the right end of a horizontal toolbar row that the board pane's
# placed Media button covers; 0 when it does not overlap this row.
proc ReservedRight {tbf} {
	set button [winfo parent $tbf].mediaButton
	if {![winfo exists $button] || [winfo manager $button] ne "place" || ![winfo ismapped $button]} {
		return 0
	}
	set top [winfo rooty $tbf]
	set bottom [expr {$top + [winfo height $tbf]}]
	set y [winfo rooty $button]
	if {$y >= $bottom || $y + [winfo height $button] <= $top} { return 0 }
	return [expr {max(0, [winfo rootx $tbf] + [winfo width $tbf] - [winfo rootx $button] + 4)}]
}


proc PlaceHorzFrame {tbf height width} {
	variable Specs

	if {![winfo exists $tbf]} { return }

	set x $Specs(pos:$tbf)
	set offs $Specs(offset:$tbf)
	if {$x < $offs} { set dir +1 } elseif {$x > $offs} { set dir -1 } else { set dir 0 }
	incr x $dir
	place $tbf.frame.scrolled -x $x -y 0 -height $height -width $width
	set Specs(pos:$tbf) $x

	if {$x != $offs} {
		set Specs(after:$tbf) [after 20 [namespace code [list PlaceHorzFrame $tbf $height $width]]]
	}
}


proc PlaceVertFrame {tbf height width} {
	variable Specs

	if {![winfo exists $tbf]} { return }

	set y $Specs(pos:$tbf)
	set offs $Specs(offset:$tbf)
	if {$y < $offs} { set dir +1 } elseif {$y > $offs} { set dir -1 } else { set dir 0 }
	incr y $dir
	place $tbf.frame.scrolled -x 0 -y $y -height $height -width $width
	set Specs(pos:$tbf) $y

	if {$y != $offs} {
		set Specs(after:$tbf) [after 20 [namespace code [list PlaceVertFrame $tbf $height $width]]]
	}
}


proc MakeArrow {toolbar tbf dir incr} {
	variable Specs

	set parent [winfo parent $tbf]
	set arrow $parent.__tba__$Specs(side:$tbf)_${dir}
	if {[winfo exists $arrow]} { return }
	ttk::style configure _toolbar_arrow.TButton -padding 0
	ttk::button $arrow \
		-style _toolbar_arrow.TButton \
		-takefocus 0 \
		-image [makeStateSpecificIcons $icon::8x16::arrow($dir)] \
		-command [namespace code [list PlaceToolbarFrame $toolbar $tbf $dir $incr]] \
		;
	bind $arrow <ButtonPress-1> [namespace code [list InvokeRepeat $arrow]]
}


proc InvokeRepeat {w} {
	variable Specs

	after cancel $Specs(repeat)
	set Specs(repeat) [after 300 [namespace code [list Repeat $w]]]
}


proc Repeat {w} {
	variable Specs

	if {![winfo exists $w]} { return }
	$w instate disabled { $w state !pressed } ;# looks like a Tk bug
	$w instate !pressed { return }
	set Specs(repeat) [after 100 [namespace code [list Repeat $w]]]
	eval [$w cget -command]
}


proc Finish {parent toolbar} {
	variable Specs

	if {![info exists Specs(configure:$parent)]} { return }

	bind $toolbar <Map> {}
	unset Specs(configure:$parent)

	foreach toolbar $Specs(count:$parent) {
		if {$Specs(enabled:$toolbar) && $Specs(finish:$toolbar)} {
			lassign $Specs(position:$toolbar) fx fy
			if {[llength $fy] == 0} { set fx 500; set fy 500 }
			set tl [winfo toplevel $parent]
			UndockToolbar $toolbar [expr {[winfo rootx $tl] + $fx}] [expr {[winfo rooty $tl] + $fy}]
		}
	}
}


proc DoAlignment {tbf} {
	variable Specs

	set slaves [pack slaves $tbf.frame.scrolled]
	if {[llength $slaves] == 0} { return }

	switch $Specs(orientation:$tbf) {
		horz { lassign {w e} w e }
		vert { lassign {n s} w e }
	}

	switch $Specs(alignment:$tbf) {
		left {
			pack configure {*}$slaves -expand 0 -anchor $w
		}
		right {
			pack configure {*}$slaves -expand 0 -anchor $e
			set i 0
			while {$i < [llength $slaves] && $Specs(justify:[lindex $slaves $i]) eq "right"} {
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
				pack configure {*}$slaves -expand 0 -anchor $w
				set i 0
				while {$i < [llength $slaves] && $Specs(justify:[lindex $slaves $i]) eq "right"} {
					incr i
				}
				if {$i < [llength $slaves]} {
					pack configure [lindex $slaves $i] -expand 1 -anchor $e
				}
				set i [expr {[llength $slaves] - 1}]
				while {$i >= 0 && $Specs(justify:[lindex $slaves $i]) ne "right"} {
					incr i -1
				}
				if {$i < 0} { set i end }
				pack configure [lindex $slaves $i] -expand 1 -anchor $w
			}
		}
	}
}


proc Forget {toolbar} {
	variable Specs

	if {!$Specs(packed:$toolbar)} { return }
	pack forget $toolbar
	set tbf $Specs(frame:$toolbar)
	after idle [namespace code [list Resize $toolbar $tbf]]
	if {[llength [pack slaves $tbf.frame.scrolled]] == 0} {
		pack forget $tbf
		set parent [winfo parent $tbf]
		set side [lindex [split $tbf __] end]
		set i [lsearch -exact $Specs(frame:order:$parent) $side]
		if {$i >= 0} {
			set Specs(frame:order:$parent) [lreplace $Specs(frame:order:$parent) $i $i]
		}
	} else {
		DoAlignment $tbf
	}
	set Specs(packed:$toolbar) 0
}


proc PackFlatHandle {toolbar} {
	variable Specs
	variable Counter
	variable Defaults

	set parent [winfo parent $toolbar]
	set flattoolbar [Join $parent __tbf__flat]

	if {![winfo exists $flattoolbar]} {
		tk::frame $flattoolbar -class ToolbarHandle -borderwidth 2 -relief $Defaults(flathandle:relief)
		set firstSlave [lindex [pack slaves $parent] 0]
		if {[llength $firstSlave]} {
			pack $flattoolbar -side top -fill x -before $firstSlave
		} else {
			pack $flattoolbar -side top -fill x
		}
	}

	set handle $flattoolbar.handle[incr Counter]
	set Specs(flathandle:$toolbar) $handle
	set Specs(tooltip:$handle:$flattoolbar) $Specs(tooltip:$toolbar.handle:$toolbar)
	set Specs(tooltipvar:$handle:$flattoolbar) $Specs(tooltipvar:$toolbar.handle:$toolbar)
	set Specs(orientation:$flattoolbar) vert

	CreateHandle $toolbar $handle $Defaults(flathandle:width)
	pack $handle -side left -padx 5
	bind $handle <Destroy> +[list array unset [namespace current]::Specs *:$handle:$flattoolbar]
}


proc CheckIfOn {toolbar w var} {
	variable Specs

	set x [set $var]
	set y $Specs(onvalue:$w:$toolbar)

	if {[string is boolean -strict $x]} { set x [expr {!!$x}] }
	if {[string is boolean -strict $y]} { set y [expr {!!$y}] }

	return [expr {$x == $y}]
}


proc Trace(radiobutton:value) {toolbar var bg activebg args} {
	variable Specs

	ConfigureWidget $toolbar $var $bg $activebg
	if {[winfo exists $toolbar.floating]} {
		ConfigureWidget $toolbar.floating.frame $var $bg $activebg
	}
}


proc Trace(widget:state) {toolbar w args} {
	variable Specs

	set state $Specs(state:$w:$toolbar)
	SetState $toolbar $w $w $state

	if {[winfo exists $toolbar.floating]} {
		SetState $toolbar $w $Specs(child:$w:$toolbar.floating.frame) $state
	}
}


proc Trace(toolbar:state) {toolbar args} {
	variable Specs

	if {$Specs(state:$toolbar) eq "hide"} {
		set Specs(hidden:$toolbar) 1
	} else {
		set Specs(hidden:$toolbar) 0
	}
}


proc Trace(checkbutton:value) {toolbar w var args} {
	variable Specs

	ConfigureCheckButton $toolbar $w $w $var

	if {[winfo exists $toolbar.floating]} {
		set v $Specs(child:$w:$toolbar.floating.frame)
		ConfigureCheckButton $toolbar $w $v $var
	} else {
		set v $w
	}

	if {$Specs(state:$w:$toolbar) eq "disabled"} { return }

	if {[winfo containing {*}[winfo pointerxy .]] eq $v} {
		EnterButton $toolbar $w
		if {[CheckIfOn $toolbar $w $var]} {
			after idle [list $w configure -relief sunken -overrelief sunken]
		}
	}
}


proc Trace(radiobutton:state) {toolbar w var args} {
	variable Specs
	variable Defaults

	if {[winfo exists $toolbar.floating]} {
		set v $Specs(child:$w:$toolbar.floating.frame)
	} else {
		set v $w
	}

	if {$Specs(state:$w:$toolbar) eq "disabled" || ![CheckIfOn $toolbar $w $var]} {
		$w configure -background $Specs(frame:background)
	} else {
		$w configure -relief solid -overrelief solid -background $Defaults(button:selectcolor)
	}

	if {[winfo containing {*}[winfo pointerxy .]] eq $v} {
		after idle [namespace code [list EnterButton $toolbar $w]]
	}
}


proc CheckButtonPressed {toolbar w var} {
	variable Specs

	if {$Specs(state:$w:$toolbar) eq "disabled"} { return }

	if {[CheckIfOn $toolbar $w $var]} {
		set $var $Specs(offvalue:$w:$toolbar)
	} else {
		set $var $Specs(onvalue:$w:$toolbar)
	}
}


proc ConfigureCheckButton {toolbar v w var args} {
	variable Specs
	variable Defaults

	if {[CheckIfOn $toolbar $v $var]} {
		set relief sunken
		set overrelief sunken
		set color $Defaults(button:selectcolor)
	} else {
		set relief flat
		set overrelief solid
		set color $Specs(frame:background)
	}

	set Specs(relief:$v:$toolbar) $relief
	set Specs(overrelief:$v:$toolbar) $overrelief
	$w configure -relief $relief -overrelief $overrelief -background $color
}


proc ConfigureWidget {toolbar var bg activebg} {
	variable Specs

	set value [set $var]

	foreach w $Specs(variable:$var:$toolbar) {
		if {[info exists Specs(value:$var:$w:$toolbar)]} {
			if {![info exists Specs(state:$w:$toolbar)] || $Specs(state:$w:$toolbar) eq "normal"} {
				if {$Specs(value:$var:$w:$toolbar) eq $value} {
					$w configure -background $activebg -relief solid
				} else {
					$w configure -background $bg -relief flat
				}
			}
		}
	}
}


proc SetState {toolbar v w state} {
	variable Specs

	switch [winfo class $w] {
		Button - DropdownButton {
			if {$state eq "normal"} {
				set relief $Specs(relief:$w:$toolbar)
				set overrelief $Specs(overrelief:$v:$toolbar)
				set activebackground $Specs(active:$v:$toolbar)
				set command $Specs(command:$v:$toolbar)
				bind $w <ButtonPress-1> $Specs(button1:$v:$toolbar)
				bind $w <Enter> $Specs(entercmd:$v:$toolbar)
			} else {
				set relief flat
				set overrelief flat
				set activebackground [$w cget -background]
				set command {}
				bind $w <ButtonPress-1> { break }
				bind $w <Enter> { break }
			}
			set iconsize $Specs(iconsize:$toolbar)
			if {$iconsize eq "default"} { set iconsize $Specs(default:$toolbar) }
			set icon $Specs($iconsize-$state:$v:$toolbar)
			$w configure \
				-image $icon \
				-relief $relief \
				-overrelief $overrelief \
				-activebackground $activebackground \
				-command $command \
				;
			if {[winfo class $w] eq "DropdownButton"} {
				$w configure -arrowstate $state
			}
		}

		default {
			$w configure -state $state
		}
	}
}


# A toolbar button paints the icon itself with its own background behind it.
# Tk has no RGBA renderer on Windows (tkImgPhInstance.c defines
# TK_CAN_RENDER_RGBA for X11 only), so a photo with partial transparency is
# composited against a copy of the screen read back from the widget
# (XGetImage in tkImgPhInstance.c): where that read-back fails - the window is
# not visible yet, and that is what happens to the first toolbar painted while
# the application is still starting up - Tk leaves black behind, and the
# button shows a black square instead of its icon (G27: the first button of
# the board toolbar, -image image462).  A photo whose alpha is only 0 or 255
# is drawn with a clip mask instead, which reads nothing back on any platform.
# The icon is therefore keyed once: the semi-transparent edge pixels are
# composited here with the colour the button paints behind them, everything
# else stays transparent, so the active, checked and disabled backgrounds
# still shine through the icon as before.
proc IsIconPhoto {img} {
	if {[llength $img] != 1} { return 0 }
	if {[catch {image type $img} type]} { return 0 }
	if {$type ne "photo"} { return 0 }
	return [expr {[image width $img] > 0 && [image height $img] > 0}]
}


proc KeyIcon {w img bg} {
	variable Keyed

	if {![IsIconPhoto $img]} { return $img }

	# winfo rgb, not the name: the background may be a system colour name
	# such as SystemButtonFace, which the image helper does not know
	if {[catch {winfo rgb $w $bg} rgb]} { return $img }
	lassign $rgb r g b
	set bg [format "#%02x%02x%02x" [expr {$r >> 8}] [expr {$g >> 8}] [expr {$b >> 8}]]

	set key [list $img $bg]

	if {[info exists Keyed($key)]} {
		if {![catch {image width $Keyed($key)}]} { return $Keyed($key) }
		unset Keyed($key)
	}

	if {![info exists Keyed($key)]} {
		set width [image width $img]
		set height [image height $img]
		set keyed [image create photo -width $width -height $height]
		$keyed copy $img -to 0 0 $width $height

		if {[catch {::scidb::tk::image keyalpha $bg $keyed}]} {
			image delete $keyed
			return $img
		}

		set Keyed($key) $keyed
	}

	return $Keyed($key)
}


# Key the icons of one toolbar widget: the one it is showing now, and the ones
# it switches to for another icon size or state (see SetupIcons, SetState).
proc KeyIconStates {toolbar w} {
	variable Specs
	variable iconSizes

	if {[catch {set image [$w cget -image]}]} { return }
	if {[catch {set bg [$w cget -background]}]} { return }

	foreach size $iconSizes {
		foreach state {"" -normal -disabled} {
			set key $size$state:$w:$toolbar
			if {[info exists Specs($key)] && [llength $Specs($key)]} {
				set Specs($key) [KeyIcon $w $Specs($key) $bg]
			}
		}
	}

	if {[llength $image]} {
		catch { $w configure -image [KeyIcon $w $image $bg] }
	}
}


proc SetupIcons {toolbar w icons} {
	variable Specs
	variable Defaults
	variable iconSizes

	set i -1
	foreach size $iconSizes {
		set Specs($size:$w:$toolbar) [lindex $icons [incr i]]
	}

	if {$Defaults(icons:x11Hack)} {
		variable Images

		# we need a hack to center the image inside a button:
		# we make a slightly bigger icon that has the required padding
		# (see Tk Toolkit - Bug #2433781; it seems that hobbs does not
		# like to fix the problem.)

		foreach size $iconSizes {
			set imageList {}
			set images $Specs($size:$w:$toolbar)
			for {set i 0} {$i < [llength $images]} {incr i 1} {
				set img [lindex $images $i]
				if {![info exists Images($img)]} {
					set wd [image width $img]
					set ht [image height $img]
					set ic [image create photo -width [expr {$wd + 2}] -height [expr {$ht + 2}]]
					$ic blank ;# ensure alpha channel
					$ic copy $img -to 0 0 $wd $ht
					set Images($img) $ic
				}
				lappend imageList $Images($img)
				if {[incr i] < [llength $images]} { lappend imageList [lindex $images $i] }
			}
			set Specs($size:$w:$toolbar) $imageList
		}
	}

	set count 0
	foreach size $iconSizes {
		set Specs($size-disabled:$w:$toolbar) {}
		set Specs($size-normal:$w:$toolbar) {}

		if {[llength $Specs($size:$w:$toolbar)]} {
			incr count
			set images $Specs($size:$w:$toolbar)
			set Specs($size:$w:$toolbar) [lindex $images 0]
			set Specs($size-normal:$w:$toolbar) [lindex $images 0]
			if {[llength $images] >= 3} { set i 2 } else { set i 0 }
			set Specs($size-disabled:$w:$toolbar) [lindex $images $i]
		}
	}

	if {$count > 1} {
		set Specs(icon:$toolbar) 1
		foreach size $iconSizes {
			if {[llength $Specs($size:$w:$toolbar)]} { set Specs($size:$toolbar) 1 }
		}
	}

	set size $Specs(iconsize:$toolbar)
	if {$size eq "default"} { set size $Specs(default:$toolbar) }

	return $Specs($size:$w:$toolbar)
}


proc ChangeIcons {toolbar} {
	variable Specs
	variable Defaults

	set iconsize $Specs(iconsize:$toolbar)

	if {[winfo exists $toolbar.floating] || !$Defaults(toolbarframe:iconsize)} {
		ReplaceIcons $toolbar
	} else {
		foreach toolbar [pack slaves $Specs(frame:$toolbar)] {
			set Specs(iconsize:$toolbar) $iconsize
			ReplaceIcons $toolbar
		}
	}
}


proc ReplaceIcons {toolbar} {
	variable Specs

	set resize 0
	set size $Specs(iconsize:$toolbar)
	if {$size eq "default"} { set size $Specs(default:$toolbar) }

	foreach child $Specs(children:$toolbar) {
		if {[info exists Specs($size:$child:$toolbar)] && [llength $Specs($size:$child:$toolbar)]} {
			set state $Specs(state:$child:$toolbar)
			if {[$child cget -image] ne $Specs($size-$state:$child:$toolbar)} {
				$child configure -image $Specs($size-$state:$child:$toolbar)
				set resize 1
			}
		}
	}

	if {$resize} { Resize $toolbar $Specs(frame:$toolbar) }

	set win $toolbar.floating.frame
	if [winfo exists $win] {
		foreach child $Specs(children:$win) {
			if {[info exists Specs($size:$child:$win)] && [llength $Specs($size:$child:$win)]} {
				$child configure -image $Specs($size:$child:$win)
			}
		}
	}

	if {$resize && $Specs(enabled:$toolbar) && $Specs(state:$toolbar) eq "show"} {
		event generate $toolbar <<ToolbarIcon>> -data $size
	}
}


proc CreateHandle {toolbar handle {size 0}} {
	variable Specs
	variable Defaults
	variable HaveTooltips

	if {[namespace exists ::theme] && [info procs ::theme::isDark] ne "" && [::theme::isDark]} {
		set Defaults(handle:color:dark) #0d0f13
		set Defaults(handle:color:lite) #3d444d
		set Defaults(handle:color:gray) #23272e
	} else {
		set Defaults(handle:color:dark) #000000
		set Defaults(handle:color:lite) #ffffff
		set Defaults(handle:color:gray) #efefef
	}

	tk::frame $handle -class ToolbarHandle -borderwidth 0

	# The canvas shows the handle's dot pattern once it is configured (see
	# ConfigureHandle). Until then it has no content: with the widget
	# default background it would show as a foreign rectangle at the left
	# end of the toolbar strip (run 2 report: cosmetic black rectangle), so
	# the canvas has the toolbar's own background color from the start.
	set bg $Defaults(handle:color:gray)

	if {$Specs(orientation:[winfo parent $handle]) eq "horz"} {
		set decor [tk::canvas $handle.c -width $Defaults(handle:size) -height $size -borderwidth 0 -highlightthickness [expr {[::theme::isDark] ? 0 : 1}] -background $bg]
		pack $decor -fill y -side left -expand yes
	} else {
		set decor [tk::canvas $handle.c -width $size -height $Defaults(handle:size) -borderwidth 0 -highlightthickness [expr {[::theme::isDark] ? 0 : 1}] -background $bg]
		pack $decor -fill x -side top -expand yes
	}

	if {$HaveTooltips} {
		bind $handle <Enter> [namespace code { Tooltip show %W }]
		bind $handle <Leave> [namespace code { Tooltip hide %W }]
	}
	bind $decor <Configure> [namespace code [list ConfigureHandle $handle %w %h]]

	if {$size == 0} {
		foreach w [list $handle $decor] {
			bind $w <ButtonPress-1>		[namespace code [list Grab $toolbar %X %Y 1]]
			bind $w <ButtonPress-2>		[namespace code [list ChangeState $toolbar flat]]
			bind $w <ButtonPress-3>		[namespace code [list Menu $toolbar %X %Y]]
			bind $w <ButtonRelease-1>	[namespace code [list Ungrab $toolbar %X %Y]]
			bind $w <B1-Motion>			[namespace code [list Drag $toolbar %X %Y]]
		}
	} else {
		foreach w [list $handle $decor] {
			bind $w <ButtonPress-1> [namespace code [list show $toolbar]]
			bind $w <ButtonPress-2> [namespace code [list show $toolbar]]
		}
	}
}


proc SetVisibility {toolbar w val} {
	variable Specs

	if {[set Specs(visible:$w:$toolbar) $val]} {
		set slaves [pack slaves $toolbar]
		set children $Specs(children:$toolbar)
		set i [lsearch -exact $children $w]
		set before [expr {$i - 1}]
		set after [expr {$i + 1}]
		set options {}
		while {$before >= 0 && [lindex $children $before] ni $slaves} {
			incr before -1
		}
		if {$before >= 0} {
			lappend options -after [lindex $children $before]
		} else {
			while {$after < [llength $children] && [lindex $children $after] ni $slaves} {
				incr after
			}
			if {$after < [llength $children]} {
				lappend options -before [lindex $children $after]
			}
		}
		PackWidget $toolbar $w {*}$options
	} else {
		pack forget $w
	}

	if {[info exists Specs(child:$w:$toolbar.floating.frame)]} {
		set floatingToolbar $toolbar.floating.frame
		set v $Specs(child:$w:$floatingToolbar)

		if {[set Specs(visible:$v:$floatingToolbar) $val]} {
			set options {}
			if {$before >= 0} {
				lappend options -after [lindex $Specs(children:$floatingToolbar) $before]
			} elseif {$after < [llength $children]} {
				lappend options -before [lindex $Specs(children:$floatingToolbar) $after]
			}
			PackWidget $floatingToolbar $v {*}$options
		} else {
			pack forget $v
		}
	}
}


proc Show {toolbar {alignment ""}} {
	variable Specs

	if {[winfo exists $toolbar.floating]} { return }

	if {$Specs(enabled:$toolbar)} {
		RemoveFlatHandle $toolbar
		PackToolbar $toolbar "" $alignment
	}
	set Specs(state:$toolbar) "show"
#	set Specs(position:$toolbar) {}

	if {$Specs(enabled:$toolbar)} {
		event generate $toolbar <<ToolbarShow>>
	}
}


proc RemoveFlatHandle {toolbar} {
	variable Specs

	if {![info exists Specs(flathandle:$toolbar)]} { return }
	set flattoolbar [winfo parent $Specs(flathandle:$toolbar)]
	destroy $Specs(flathandle:$toolbar)
	unset Specs(flathandle:$toolbar)
	if {[llength [pack slaves $flattoolbar]] == 0} { destroy $flattoolbar }
}


proc Grab {toolbar x y time} {
	variable Specs
	variable Defaults

	if {![winfo exists $toolbar]} { return }

	# in rare cases we do not receive a ButtonRelease event. tk bug?
	if {[winfo exists $toolbar.__t__]} {
		ttk::setCursor $toolbar {}
		foreach dir {l r t b} { destroy $toolbar.__${dir}__ }
		if {![info exists Specs(drag:after)]} { array unset Specs drag:* }
		::tooltip::tooltip on
	}

	if {[llength $Specs(allow:$toolbar)] <= 1} { return }

	if {$Defaults(handle:doubleclick) && $Specs(float:$toolbar)} {
		if {![winfo exists $toolbar]} { return }

		if {$time == 1} {
			if {[info exists Specs(drag:after)]} {
				after cancel $Specs(drag:after)
				unset Specs(drag:after)
				unset Specs(drag:click)
				UndockToolbar $toolbar [winfo rootx $toolbar] [winfo rooty $toolbar]
			} else {
				# in rare cases we do not receive a ButtonRelease-1 event. tk bug?
				set Specs(drag:after) [after 500 [namespace code [list Grab $toolbar $x $y 2]]]
				set Specs(drag:click) 1
			}
			return
		} elseif {$Specs(drag:click) == 2} {
			unset Specs(drag:after)
			unset Specs(drag:click)
			return
		}

		unset Specs(drag:after)
		unset Specs(drag:click)
	}

	::tooltip::tooltip off
	ttk::setCursor $toolbar link

	set Specs(drag:directions) {}
	foreach dir $Specs(allow:$toolbar) { lappend Specs(drag:directions) [string range $dir 0 0] }

	set parent [winfo parent $Specs(frame:$toolbar)]
	set slaves [pack slaves $parent]
	set decrH 0
	set decrW 0
	foreach slave $slaves {
		if {[string match $Defaults(dialog:class) [winfo class $slave]]} {
			if {[winfo x $slave] < [winfo width $parent]} {
				incr decrH [winfo height $slave]
			} else {
				incr decrW [winfo width $slave]
			}
		}
	}

	set h [Join $parent __tbf__flat]
	set t [Join $parent __tbf__top]
	set b [Join $parent __tbf__bottom]
	set l [Join $parent __tbf__left]
	set r [Join $parent __tbf__right]
	foreach dir {t b l r} {
		if {![IsUsed [set $dir]]} { set $dir "" }
	}
	set dx $Defaults(dialog:snapping:x)
	set dy $Defaults(dialog:snapping:y)
	set tw [expr {[winfo width $parent] - $decrW}]
	set th [expr {[winfo height $parent] - $decrH}]
	set tx0 [winfo rootx $parent]
	set ty0 [winfo rooty $parent]
	set tx1 [expr {$tx0 + $tw}]
	set ty1 [expr {$ty0 + $th}]

	if {[string length $l]} { set ix0 [expr {$tx0 + [winfo x $l] + [winfo width $l]}] }
	if {[string length $r]} { set ix1 [expr {$tx0 + [winfo x $r]}] }
	if {[string length $t]} { set iy0 [expr {$ty0 + [winfo y $t] + [winfo height $t]}] }
	if {[string length $b]} { set iy1 [expr {$ty0 + [winfo y $b]}] }

	if {[winfo exists $h]} { incr ty0 [winfo height $h] }

	if {![string length $l]} { set ix0 [expr {$tx0 + $dx}] }
	if {![string length $r]} { set ix1 [expr {$tx1 - $dx}] }
	if {![string length $t]} { set iy0 [expr {$ty0 + $dy}] }
	if {![string length $b]} { set iy1 [expr {$ty1 - $dy}] }

	set preferToverL [expr {[string length $t] && [winfo x $t] <= 1}]
	set preferBoverL [expr {[string length $b] && [winfo x $b] <= 1}]
	set preferToverR [expr {[string length $t] && [winfo x $t] + [winfo width $t] >= $tw - 1}]
	set preferBoverR [expr {[string length $b] && [winfo x $b] + [winfo width $b] >= $tw - 1}]

	if {"left" ni $Specs(allow:$toolbar)} {
		set preferToverL 1
		set preferBoverL 1
	}
	if {"right" ni $Specs(allow:$toolbar)} {
		set preferToverR 1
		set preferBoverR 1
	}
	if {"top" ni $Specs(allow:$toolbar)} {
		set preferToverL 0
		set preferToverR 0
	}
	if {"bottom" ni $Specs(allow:$toolbar)} {
		set preferBoverL 0
		set preferBoverR 0
	}

	incr tx0 [expr {-$dx/2}]
	incr tx1 [expr { $dx/2}]
	incr ty0 [expr {-$dy/2}]
	incr ty1 [expr { $dy/2}]

	set Specs(drag:l:x0) $tx0
	set Specs(drag:l:x1) $ix0
	set Specs(drag:l:y0) [expr {$preferToverL ? $iy0 : $ty0}]
	set Specs(drag:l:y1) [expr {$preferBoverL ? $iy1 : $ty1}]
	set Specs(drag:r:x0) $ix1
	set Specs(drag:r:x1) $tx1
	set Specs(drag:r:y0) [expr {$preferToverR ? $iy0 : $ty0}]
	set Specs(drag:r:y1) [expr {$preferBoverR ? $iy1 : $ty1}]
	set Specs(drag:t:x0) [expr {$preferToverL ? $tx0 : $ix0}]
	set Specs(drag:t:x1) [expr {$preferToverR ? $tx1 : $ix1}]
	set Specs(drag:t:y0) $ty0
	set Specs(drag:t:y1) $iy0
	set Specs(drag:b:x0) [expr {$preferBoverL ? $tx0 : $ix0}]
	set Specs(drag:b:x1) [expr {$preferBoverR ? $tx1 : $ix1}]
	set Specs(drag:b:y0) $iy1
	set Specs(drag:b:y1) $ty1
	set Specs(drag:mx)   [expr {$x - [winfo rootx $toolbar]}]
	set Specs(drag:my)   [expr {$y - [winfo rooty $toolbar]}]

	set sw [winfo width  $toolbar]
	set sh [winfo height $toolbar]

	if {$Specs(orientation:$toolbar) eq "vert"} {
		set Specs(drag:orientation) vert
		set Specs(drag:sw:vert) $sw
		set Specs(drag:sh:vert) $sh
		set Specs(drag:sw:horz) [expr {min($sh, max($dx, $tw - $dx))}]
		set Specs(drag:sh:horz) $sw
	} else {
		set Specs(drag:orientation) horz
		set Specs(drag:sw:horz) $sw
		set Specs(drag:sh:horz) $sh
		set Specs(drag:sw:vert) $sh
		set Specs(drag:sh:vert) [expr {min($sw, max($dy, $th - $dy))}]
	}

	set Specs(drag:color) $Defaults(drag:color:snapping)
	set options [list -background $Specs(drag:color) -borderwidth 0 -relief flat -highlightthickness 0]
	set top [winfo toplevel $toolbar]
	tk::toplevel $toolbar.__l__ -width 1 -height $sh {*}$options
	tk::toplevel $toolbar.__r__ -width 1 -height $sh {*}$options
	tk::toplevel $toolbar.__t__ -width $sw -height 1 {*}$options
	tk::toplevel $toolbar.__b__ -width $sw -height 1 {*}$options
	foreach dir {l r t b} {
		wm transient $toolbar.__${dir}__ $top
		wm overrideredirect $toolbar.__${dir}__ true
	}
	MoveFrame $toolbar $x $y
}


proc Ungrab {toolbar x y} {
	variable Specs

	ttk::setCursor $toolbar {}

	if {[winfo exists $toolbar.__t__]} {
		foreach dir {l r t b} { destroy $toolbar.__${dir}__ }
	}

	if {[info exists Specs(drag:after)]} {
		set Specs(drag:click) 2
	} elseif {[info exists Specs(drag:mx)]} {
		set region [FindRegion $toolbar $x $y]
		if {[llength $region]} {
			switch $region {
				l { set Specs(side:$toolbar) left }
				r { set Specs(side:$toolbar) right }
				t { set Specs(side:$toolbar) top }
				b { set Specs(side:$toolbar) bottom }
			}
			set nearest [FindNearest $toolbar $Specs(side:$toolbar) $x $y $region]
			if {[llength $nearest] == 0} { set nearest last }
			if {$nearest ne $toolbar} { Move $toolbar "" $nearest }
		} elseif {$Specs(float:$toolbar)} {
			UndockToolbar $toolbar [expr {$x - $Specs(drag:mx)}] [expr {$y - $Specs(drag:my)}]
		}
		array unset Specs drag:*
		::tooltip::tooltip on
	}
}


proc Drag {toolbar x y} {
	variable Specs
	if {[info exists Specs(drag:mx)]} { MoveFrame $toolbar $x $y }
}


proc MoveFrame {toolbar x y} {
	variable Specs
	variable Defaults

	set lrsize ""
	set tbsize ""
	set region [FindRegion $toolbar $x $y]

	if {[llength $region]} {
		set color $Defaults(drag:color:snapping)
		if {$region eq "l" || $region eq "r"} { set orientation vert } else { set orientation horz }
	} else {
		set color $Defaults(drag:color:floating)
		set orientation horz
	}

	if {$orientation ne $Specs(drag:orientation)} {
		set Specs(drag:orientation) $orientation
		set lrsize 1x$Specs(drag:sh:$orientation)
		set tbsize $Specs(drag:sw:$orientation)x1
	}

	if {$color ne $Specs(drag:color)} {
		foreach dir {l r t b} { $toolbar.__${dir}__ configure -background $color }
		set Specs(drag:color) $color
	}

	set x0 [expr {$x  - $Specs(drag:mx)}]
	set y0 [expr {$y  - $Specs(drag:my)}]
	set x1 [expr {$x0 + $Specs(drag:sw:$orientation)}]
	set y1 [expr {$y0 + $Specs(drag:sh:$orientation)}]

	wm geometry $toolbar.__l__ $lrsize+$x0+$y0
	wm geometry $toolbar.__t__ $tbsize+$x0+$y0
	wm geometry $toolbar.__r__ $lrsize+$x1+$y0
	wm geometry $toolbar.__b__ $tbsize+$x0+$y1
}


proc FindRegion {toolbar x y} {
	variable Specs

	foreach dir $Specs(drag:directions) {
		if {	$x >= $Specs(drag:$dir:x0) && $x <= $Specs(drag:$dir:x1)
			&& $y >= $Specs(drag:$dir:y0) && $y <= $Specs(drag:$dir:y1)} {
			return $dir
		}
	}
	return ""
}


proc FindNearest {toolbar dir x y region} {
	variable Specs

	set parent [winfo parent $Specs(frame:$toolbar)]
	set tbf [Join $parent __tbf__$dir]
	if {![winfo exists $tbf]} { return "" }
	set childs [pack slaves $tbf.frame.scrolled]
	if {[llength $childs] == 0} { return "" }
	set sx [winfo rootx $parent]
	set sy [winfo rooty $parent]

	if {$dir eq "left" || $dir eq "right"} {
		if {$y < [winfo rooty [lindex $childs 0]]} { return [lindex $childs 0] }
	} else {
		if {$x < [winfo rootx [lindex $childs 0]]} { return [lindex $childs 0] }
	}

	for {set i 0} {$i < [llength $childs]} {incr i} {
		scan [winfo geometry [lindex $childs $i]] "%dx%d+%d+%d" tw th tx ty
		incr tx $sx
		incr ty $sy

		if {$dir eq "left" || $dir eq "right"} {
			if {$y >= $ty} {
				if {$y <= [expr {$ty + $th/2}]} { return [lindex $childs $i] }
				if {$y <= [expr {$ty + $th  }]} { return [lindex $childs [expr {$i+1}]] }
			}
		} else {
			if {$x >= $tx} {
				if {$x <= [expr {$tx + $tw/2}]} { return [lindex $childs $i] }
				if {$x <= [expr {$tx + $tw  }]} { return [lindex $childs [expr {$i+1}]] }
			}
		}
	}

	return ""
}


proc ConfigureHandle {handle w h} {
	variable Specs
	variable Defaults

	if {$h <= 1 || $w <= 1} { return }

	if {[namespace exists ::theme] && [info procs ::theme::isDark] ne "" && [::theme::isDark]} {
		set Defaults(handle:color:dark) #0d0f13
		set Defaults(handle:color:lite) #3d444d
		set Defaults(handle:color:gray) #23272e
	} else {
		set Defaults(handle:color:dark) #000000
		set Defaults(handle:color:lite) #ffffff
		set Defaults(handle:color:gray) #efefef
	}

	set toolbar [winfo parent $handle]
	set canv $handle.c
	if {[::theme::isDark]} {
		catch { $canv configure -background $Defaults(handle:color:gray) -highlightbackground $Defaults(handle:color:gray) -highlightthickness 0 }
		$canv delete all
	} else {
		$canv delete rect
	}

	if {$Specs(orientation:$toolbar) eq "horz"} {
		set n [expr {$h/3}]
		set y0 [expr {($h - 3*$n)/2}]
		set x0 0 ;#[expr {($w - 6)/2}]
		set xi $x0

		for {set i 0} {$i < $n} {incr i; incr y0 3} {
			foreach k {1 2 3} { set x$k [expr {$x0 + $k}]; set y$k [expr {$y0 + $k}] }
			$canv create rectangle $x0 $y0 $x2 $y2 -fill $Defaults(handle:color:dark) -outline {} -tag rect
			$canv create rectangle $x1 $y1 $x3 $y3 -fill $Defaults(handle:color:lite) -outline {} -tag rect
			$canv create rectangle $x1 $y1 $x2 $y2 -fill $Defaults(handle:color:gray) -outline {} -tag rect
			if {$x0 == $xi} { incr x0 3 } else { set x0 $xi }
		}
	} else {
		set n [expr {$w/3}]
		set x0 [expr {($w - 3*$n)/2}]
		set y0 0 ;#[expr {($h - 6)/2}]
		set yi $y0

		for {set i 0} {$i < $n} {incr i; incr x0 3} {
			foreach k {1 2 3} { set x$k [expr {$x0 + $k}]; set y$k [expr {$y0 + $k}] }
			$canv create rectangle $x0 $y0 $x2 $y2 -fill $Defaults(handle:color:lite) -outline {} -tag rect
			$canv create rectangle $x1 $y1 $x3 $y3 -fill $Defaults(handle:color:dark) -outline {} -tag rect
			$canv create rectangle $x1 $y1 $x2 $y2 -fill $Defaults(handle:color:gray) -outline {} -tag rect
			if {$y0 == $yi} { incr y0 3 } else { set y0 $yi }
		}
	}
}


proc Tooltip {mode w} {
	variable Specs

	set toolbar [winfo parent $w]

	if {![info exists Specs(tooltip:$w:$toolbar)]} { return }
	if {![llength $Specs(tooltip:$w:$toolbar)] && ![llength $Specs(tooltipvar:$w:$toolbar)]} { return }

	if {	$mode eq "show"
		&& [info exists Specs(state:$w:$toolbar)]
		&& $Specs(state:$w:$toolbar) eq "disabled"} {

		return
	}

#	if {![string match *floating.frame $toolbar]} {
#		set focus [focus]
#		if {[llength $focus] == 0 || [winfo toplevel $w] ne [winfo toplevel $focus]} {
#			set mode hide
#		}
#	}

	lassign [winfo pointerxy $w] mx my
	if {$mx < 0 || $my < 0} { set mode hide }

	set rx [winfo rootx $w]
	set ry [winfo rooty $w]
	if {$mx < $rx || $my < $ry || $mx > $rx + [winfo width $w] || $my > $ry + [winfo height $w]} {
		set mode hide
	}

	switch $mode {
		show {
			if {[string length $Specs(tooltipvar:$w:$toolbar)]} {
				::tooltip::showvar $w $Specs(tooltipvar:$w:$toolbar)
			} elseif {[string length $Specs(tooltip:$w:$toolbar)]} {
				::tooltip::show $w $Specs(tooltip:$w:$toolbar)
			}
		}

		hide {
			::tooltip::hide true
		}
	}
}


proc Move {toolbar oldSide {before {}}} {
	variable Specs

	if {$Specs(side:$toolbar) eq $oldSide} { return }
	Forget $toolbar
	Repack $toolbar
	PackToolbar $toolbar $before
	event generate $toolbar <<ToolbarShow>>
	after idle [namespace code [list Resize $toolbar $Specs(frame:$toolbar)]]
}


proc Repack {toolbar} {
	variable Specs
	variable Defaults

	if {$Specs(side:$toolbar) in {top bottom}} { set orientation horz } else { set orientation vert }
	if {$Specs(orientation:$toolbar) eq $orientation} { return }
	set Specs(orientation:$toolbar) $orientation

	switch $Specs(justify:$toolbar) {
		left		{ set Specs(justify:$toolbar) top }
		right		{ set Specs(justify:$toolbar) bottom }
		top		{ set Specs(justify:$toolbar) left }
		bottom	{ set Specs(justify:$toolbar) right }
	}

	if {$Specs(usehandle:$toolbar)} {
		pack forget $toolbar.handle.c
		pack forget $toolbar.handle $toolbar.widgets
	}

	set childs [pack slaves $toolbar.widgets]
	pack forget {*}$childs

	if {$orientation eq "horz"} {
		if {$Specs(usehandle:$toolbar)} {
			$toolbar.handle.c configure -width $Defaults(handle:size) -height 0
			pack $toolbar.handle.c -fill y -side left -expand yes
			pack $toolbar.handle -fill y -side left -expand yes
		}
		pack $toolbar.widgets -side left -padx $Defaults(toolbar:padding)
		foreach w $childs { PackWidget $toolbar $w }
	} else {
		if {$Specs(usehandle:$toolbar)} {
			$toolbar.handle.c configure -width 0 -height $Defaults(handle:size)
			pack $toolbar.handle.c -fill x -side top -expand yes
			pack $toolbar.handle -fill x -side top -expand yes
		}
		pack $toolbar.widgets -side top -pady $Defaults(toolbar:padding)
		foreach w $childs { PackWidget $toolbar $w }
	}

	raise $toolbar
	RaiseArrows $toolbar
}


proc RaiseArrows {toolbar} {
	variable Specs

	set tbf $Specs(frame:$toolbar)

	if {[winfo exists $tbf]} {
		set parent [winfo parent $tbf]
		foreach dir {l r t b} {
			set arrow $parent.${dir}arrow
			if {[winfo exists $arrow]} { raise $arrow }
		}
	}
}


proc MoveCmd {toolbar side oldSide} {
	variable Specs

	set Specs(side:$toolbar) $side

	if {[winfo exists $toolbar.floating]} {
		Repack $toolbar
		destroy $toolbar.floating
	} elseif {$side ne $oldSide} {
		Move $toolbar $oldSide
	}
}


proc ToolbarMenu {tbf} {
	variable Defaults

	set menu $tbf.frame.scrolled.menu
	catch { destroy $menu }
	menu $menu -tearoff 0

	set parent [winfo parent $tbf]
	set count 0

	MenuAlignment $tbf $menu
	if {$Defaults(toolbarframe:iconsize) && [UseIconSizeMenu $tbf]} {
		MenuIconSize [lindex [pack slaves $tbf.frame.scrolled] 0] $menu
		incr count
	}
	if {[addToolbarMenu $menu $parent end] >= 0} { incr count }
	if {$count == 0} { set menu $menu.mAlignment }

	MenuExpand $tbf $menu
	tk_popup $menu {*}[winfo pointerxy .]
}


proc MenuOrientation {toolbar menu} {
	variable Specs

	if {$Specs(float:$toolbar)} {
		$menu add checkbutton \
			-label [Tr Floating] \
			-onvalue float \
			-offvalue [expr {$Specs(state:$toolbar) eq "float" ? "" : "float"}] \
			-variable [namespace current]::Specs(menu:$toolbar) \
			-command [namespace code [list ChangeState $toolbar float]] \
			;
		configureCheckEntry $menu
	}

	if {$Specs(flat:$toolbar)} {
		$menu add checkbutton \
			-label [Tr Flat] \
			-onvalue flat \
			-offvalue show \
			-variable [namespace current]::Specs(menu:$toolbar) \
			-command [namespace code [list ChangeState $toolbar flat]] \
			;
		configureCheckEntry $menu
	}

	if {$Specs(hide:$toolbar)} {
		$menu add checkbutton \
			-label [Tr Hide] \
			-onvalue hide \
			-offvalue show \
			-variable [namespace current]::Specs(menu:$toolbar) \
			-command [namespace code [list ChangeState $toolbar hide]] \
			;
		configureCheckEntry $menu
	}

	if {[llength $Specs(allow:$toolbar)] > 1} {
		if {$Specs(float:$toolbar) || $Specs(flat:$toolbar)} { $menu add separator }

		foreach side {top left right bottom} {
			if {$side in $Specs(allow:$toolbar)} {
				set prev $Specs(side:$toolbar)
				$menu add radiobutton \
					-label [Tr [string toupper $side 0 0]] \
					-variable [namespace current]::Specs(side:$toolbar) \
					-value $side \
					-command [namespace code [list MoveCmd $toolbar $side $prev]] \
					;
				configureRadioEntry $menu
			}
		}
	}
}


proc MenuExpand {tbf menu} {
	variable Specs
	variable Defaults

	set orient $Specs(orientation:$tbf)
	if {$orient eq "horz"} { set dim width } else { set dim height }
	set size [winfo $dim $tbf]
	set parent [winfo parent $tbf]

	foreach slave [pack slaves $parent] {
		if {[string match $Defaults(dialog:class) [winfo class $slave]]} {
			if {[winfo x $slave] < [winfo width $parent]} {
				if {$orient eq "vert"} { incr size [winfo height $slave] }
			} else {
				if {$orient eq "horz"} { incr size [winfo width $slave] }
			}
		}
	}

	if {$size + 2 < [winfo $dim $parent]} {
		$menu add separator
		$menu add command -label [Tr Expand] -command [namespace code [list Expand $tbf]]
	}
}


proc UseIconSizeMenu {tbf} {
	variable Specs
	variable iconSizes

	foreach size $iconSizes { set $size 0 }

	foreach toolbar [pack slaves $tbf.frame.scrolled] {
		foreach size $iconSizes {
			if {$Specs($size:$toolbar)} { set $size 1 }
		}
	}

	if {$small + $medium + $large <= 1} { return false }
	return true
}


proc MenuIconSize {toolbar menu} {
	variable iconSizes
	variable Specs

	set m [menu $menu.mIconSize -tearoff false]
	$menu add cascade -menu $m -label [Tr IconSize]

	set usedSizes {}
	foreach size $iconSizes {
		if {$Specs($size:$toolbar)} { lappend usedSizes $size }
	}

	foreach size [list default {*}$usedSizes] {
		$m add radiobutton \
			-label [Tr [string toupper $size 0 0]] \
			-value $size \
			-variable [namespace current]::Specs(iconsize:$toolbar) \
			-command [namespace code [list ChangeIcons $toolbar]] \
			;
		configureRadioEntry $m
	}
}


proc MenuAlignment {tbf menu} {
	variable Specs

	set m [menu $menu.mAlignment -tearoff false]
	$menu add cascade -menu $m -label [Tr Alignment]

	if {$Specs(orientation:$tbf) eq "horz"} {
		set params {left Left center Center right Right}
	} else {
		set params {left Top center Center right Bottom}
	}

	foreach {align text} $params {
		$m add radiobutton \
			-label [Tr $text] \
			-value $align \
			-variable [namespace current]::Specs(alignment:$tbf) \
			-command [namespace code [list DoAlignment $tbf]] \
			;
		configureRadioEntry $m
	}
}


proc Menu {toolbar x y} {
	variable Specs
	variable Defaults

	if {[winfo exists $toolbar.__t__]} { return }

	set parent [winfo parent $toolbar]
	set Specs(menu:$toolbar) $Specs(state:$toolbar)
	set useToolbar [info exists Specs(toolbars:$parent)]
	set useAlignment [expr ![winfo exists $toolbar.floating]]
	set useCascade false

	if {[winfo exists $toolbar.floating] || $Specs(icon:$toolbar)} {
		set useIconSize $Specs(icon:$toolbar)
	} elseif {$Defaults(toolbarframe:iconsize)} {
		set useIconSize [UseIconSizeMenu $Specs(frame:$toolbar)]
	} else {
		set useIconSize 0
	}

	if {$useToolbar || $useIconSize || $useAlignment} { set useCascade true }

	set menu $toolbar.menu
	catch { destroy $menu }
	menu $menu -tearoff 0

	if {$useCascade} {
		set m [menu $menu.mOrientation -tearoff false]
		$menu add cascade -menu $m -label [Tr Orientation]
	} else {
		set m $menu
	}
	MenuOrientation $toolbar $m

	if {$useAlignment} {
		MenuAlignment $Specs(frame:$toolbar) $menu
	}

	if {$useIconSize} {
		MenuIconSize $toolbar $menu
	}

	if {$useToolbar} {
		addToolbarMenu $menu $parent end
	}

	if {![winfo exists $toolbar.floating]} {
		MenuExpand $Specs(frame:$toolbar) $menu
	}

	tk_popup $menu $x $y
}


proc Expand {tbf} {
	variable Specs

	pack forget $tbf
	set parent [winfo parent $tbf]
	set side [lindex [split $tbf __] end]
	set i [lsearch -exact $Specs(frame:order:$parent) $side]
	if {$i >= 0} {
		set Specs(frame:order:$parent) [lreplace $Specs(frame:order:$parent) $i $i]
		set Specs(frame:order:$parent) [linsert $Specs(frame:order:$parent) 0 $side]
	}
	PackToolbarFrame $tbf $Specs(side:[lindex [pack slaves $tbf.frame.scrolled] 0])
}


proc Hide {toolbar event} {
	variable Specs
	variable Counter

	if {[winfo exists $toolbar.floating]} {
		destroy $toolbar.floating
	}

	set Specs(state:$toolbar) $event

	if {$Specs(enabled:$toolbar)} {
		RemoveFlatHandle $toolbar
		Forget $toolbar
	}

	if {$event == "flat"} {
		PackFlatHandle $toolbar
		set ev <<ToolbarFlat>>
	} else {
		set ev <<ToolbarHide>>
	}

	if {$Specs(enabled:$toolbar)} {
		event generate $toolbar $ev
	}
}


proc ChangeState {toolbar event {caller menu}} {
	variable Specs

	switch $event {
		float {
			if {$Specs(float:$toolbar)} {
				UndockToolbar $toolbar [winfo rootx $toolbar] [winfo rooty $toolbar]
			} elseif {$Specs(flat:$toolbar)} {
				Hide $toolbar flat
			}
		}

		flat {
			if {$Specs(flat:$toolbar)} {
				Hide $toolbar flat
			}
		}

		hide {
			if {$Specs(hide:$toolbar)} {
				Hide $toolbar hide
			}
		}

		show {
			Show $toolbar
		}
	}
}


proc ShowToolbar {toolbar} {
	variable Specs

	if {$Specs(enabled:$toolbar)} {
		if {$Specs(hidden:$toolbar)} {
			Hide $toolbar hide
		} else {
			set Specs(menu:$toolbar) show
			set Specs(state:$toolbar) show
			ChangeState $toolbar show
		}
	}
}


proc DockToolbar {toolbar} {
	variable Specs

	if {[winfo exists [winfo parent $toolbar]] && $Specs(state:$toolbar) ne "show"} {
		show $toolbar
	}
}


proc UndockToolbar {toolbar x y} {
	variable Specs
	variable Defaults
	variable iconSizes

	if {!$Specs(enabled:$toolbar)} { return }

	set haveMakeToolbar false
	if {[tk windowingsystem] eq "x11"} {
		set haveMakeToolbar [llength [info procs x11MakeToolbar]]
	}
	set win $toolbar.floating
	if [winfo exists $win] { return }

	Forget $toolbar
	set Specs(state:$toolbar) "float"

	tk::toplevel $win -relief solid
	bind $win <Destroy> [namespace code [list OnFloatingDestroy $toolbar $win %W]]

	set floatingToolbar \
		[tk::frame $win.frame -class ToolbarFloat -relief raised -borderwidth 2 -takefocus 0]
	bind $floatingToolbar <Destroy>  [namespace code [list array unset Specs *:$floatingToolbar]]
	bind $floatingToolbar <ButtonPress-3> [namespace code [list Menu $toolbar %X %Y]]
	pack $floatingToolbar -fill both -expand yes
	bind $floatingToolbar <Configure> [namespace code [list TracePosition $floatingToolbar $toolbar]]

	if {	$Defaults(floating:overrideredirect)
		|| [tk windowingsystem] eq "aqua"
		|| $haveMakeToolbar} {

		set decor [tk::label $floatingToolbar.decor \
			-justify left \
			-background $Defaults(floating:frame:background) \
			-foreground $Defaults(floating:frame:foreground) \
			-font TkSmallCaptionFont \
			-textvar $Specs(titlevar:$toolbar) \
			-text $Specs(title:$toolbar)] \
			;
		set font [$decor cget -font]
		$decor configure -font [list [font configure $font -family] [font configure $font -size] bold]
		pack $decor -fill x -expand yes

		bind $decor <Double-Button-1>	[list destroy $win]
		bind $decor <ButtonPress-3>	[namespace code [list Menu $toolbar %X %Y]]
		bind $decor <ButtonPress-1>	[namespace code [list StartMotion $floatingToolbar %X %Y]]
		bind $decor <ButtonRelease-1>	[namespace code [list TracePosition $floatingToolbar $toolbar]]
		bind $decor <Button1-Motion>	[namespace code [list Motion $floatingToolbar %X %Y]]
	}

	set Specs(finish:$toolbar) 0
	set Specs(children:$floatingToolbar) {}
	set Specs(orientation:$floatingToolbar) horz
	set Specs(icon:$floatingToolbar) $Specs(icon:$toolbar)
	set padx $Specs(padx:$toolbar)
	set pady $Specs(pady:$toolbar)
	pack [tk::frame $floatingToolbar.widgets -borderwidth 0 -takefocus 0] -padx $padx -pady $pady

	foreach child $Specs(children:$toolbar) {
		if {$Specs(float:$child:$toolbar)} { CloneWidget $toolbar $child }
		if {[string match *Frame [winfo class $child]]} {
			bind $child <Configure> [namespace code [list BindMenuToChilds $toolbar $child]]
		}
	}

	wm withdraw $win
	wm transient $win [winfo toplevel $toolbar]
	catch { wm attributes $win -type toolbar }
	wm focusmodel $win $Defaults(floating:focusmodel)
#	NOTE: we cannot handle WM_TAKE_FOCUS correctly (we need the X server time stamp to set the focus)
#	if {$Specs(takefocus:$toolbar)} {
#		wm protocol $win WM_TAKE_FOCUS { ??? }
#	}
	::update idletasks
	set rw [winfo reqwidth $win]
	set rh [winfo reqheight $win]
	set sw [winfo workareawidth $win]
	set sh [winfo workareaheight $win]
	set rx [expr {max(min($x, $sw - $rw), 0)}]
	set ry [expr {max(min($y, $sh - $rh), 0)}]
	wm geometry $win +$rx+$ry
	if {[tk windowingsystem] eq "aqua"} {
		::tk::unsupported::MacWindowStyle style $win plain {}
#		::tk::unsupported::MacWindowStyle style $win toolbar {noTitleBar}
	} elseif {[tk windowingsystem] eq "win32"} {
		wm attributes $win -toolwindow
		if {[llength $Specs(titlevar:$toolbar)]} {
			wm title $win [set $Specs(titlevar:$toolbar)]
		} else {
			wm title $win $Specs(title:$toolbar)
		}
	} elseif {$haveMakeToolbar} {
		if {$Defaults(floating:overrideredirect)} {
			wm overrideredirect $win true
		} else {
#			bind $win <FocusIn>  [namespace code [list Focus $win in]]
#			bind $win <FocusOut> [namespace code [list Focus $win out]]
		}
		x11MakeToolbar $win
	} elseif {$Defaults(floating:overrideredirect)} {
		wm overrideredirect $win true
	} else {
		wm resizable $win 0 0
		if {[llength $Specs(titlevar:$toolbar)]} {
			wm title $win [set $Specs(titlevar:$toolbar)]
		} else {
			wm title $win $Specs(title:$toolbar)
		}
		bind $win <FocusIn>  [namespace code [list Focus $win in]]
		bind $win <FocusOut> [namespace code [list Focus $win out]]
	}
	wm deiconify $win

	event generate $toolbar <<ToolbarShow>>
}


proc TracePosition {floating toolbar} {
	variable Specs

	set fx [winfo rootx $floating]
	set fy [winfo rooty $floating]
	set tx [winfo rootx [winfo toplevel $toolbar]]
	set ty [winfo rooty [winfo toplevel $toolbar]]

	set Specs(position:$toolbar) [list [expr {$fx - $tx}] [expr {$fy - $ty}]]
}


proc StartMotion {toolbar x y} {
	variable Specs

	set win [winfo parent $toolbar]
	set Specs(x:$toolbar) [expr {[winfo rootx $win] - $x}]
	set Specs(y:$toolbar) [expr {[winfo rooty $win] - $y}]
}


proc Motion {toolbar x y} {
	variable Specs

	if {![info exists Specs(x:$toolbar)]} { return }	;# this may happen during a double click

	incr x $Specs(x:$toolbar)
	incr y $Specs(y:$toolbar)
	wm geometry [winfo parent $toolbar] +$x+$y
}


proc CloneWidget {toolbar child} {
	variable Counter
	variable Specs
	variable HaveTooltips
	variable iconSizes

	set floatingToolbar $toolbar.floating.frame
	set clone $floatingToolbar.__tbw__[incr Counter]
	MakeClone $toolbar $floatingToolbar $clone $child

	set Specs(child:$child:$floatingToolbar) $clone
	set Specs(visible:$clone:$floatingToolbar) $Specs(visible:$child:$toolbar)
	lappend Specs(children:$floatingToolbar) $clone

	if {[info exists Specs(padx:$child:$toolbar)]} {
		set Specs(padx:$clone:$floatingToolbar) $Specs(padx:$child:$toolbar)
	}

	if {[llength $clone]} {
		bind $clone <Destroy> [namespace code [list array unset Specs *:$clone:$floatingToolbar]]

		if {[info exists Specs(default:$child:$toolbar)]} {
			foreach attr [list default {*}$iconSizes tooltip tooltipvar] {
				set Specs($attr:$clone:$floatingToolbar) $Specs($attr:$child:$toolbar)
			}
		}
		if {$HaveTooltips && [info exists Specs(tooltip:$clone:$floatingToolbar)]} {
			if {	[llength $Specs(tooltip:$clone:$floatingToolbar)]
				|| [llength $Specs(tooltipvar:$clone:$floatingToolbar)]} {
				bind $clone <Enter> +[namespace code { Tooltip show %W }]
				bind $clone <Leave> +[namespace code { Tooltip hide %W }]
			}
		}
		set class [winfo class $child]
		if {$class eq "Button" || $class eq "DropdownButton"} {
			foreach attr {relief overrelief active command} {
				set Specs($attr:$clone:$floatingToolbar) $Specs($attr:$child:$toolbar)
			}
		}

		foreach var $Specs(variables:$toolbar) {
			if {[info exists Specs(value:$var:$child:$toolbar)]} {
				set Specs(value:$var:$clone:$floatingToolbar) $Specs(value:$var:$child:$toolbar)
				lappend Specs(variable:$var:$floatingToolbar) $clone
			}
		}
	}

	PackWidget $floatingToolbar $clone
	if {[winfo class $child] eq "ToolbarSeparator"} { return "" }
	return $clone
}


proc MakeClone {toolbar parent clone w} {
	variable Specs

	set class [winfo class $w]
	set Specs(clone:$toolbar:$w) $clone

	switch $class {
		ToolbarSeparator	{ frame $clone -class ToolbarSeparator -relief sunken -borderwidth 1 }
		TCombobox			{ ttk::combobox $clone }
		TTCombobox			{ ttk::tcombobox $clone; $clone clone $w }
		TEntry				{ ttk::entry $clone }
		TSpinbox				{ ttk::spinbox $clone; $clone set [$w get] }
		SearchEntry -
		TSearchEntry		{ $w clone $clone }
		DropdownButton		{ $w clone $clone }
		Frame					{ CloneFrame $toolbar $parent $clone $w }
		default				{ catch {[string tolower $class] $clone} }
	}

	foreach option [$w configure] {
		set spec [lindex $option 0]
		catch { $clone configure $spec [$w cget $spec] }
	}

	foreach Tag [bind $w] {
		# The search entry builds its own focus and destruction bindings.
		# Copying them redirects focus and deletes the original namespace.
		if {$class in {SearchEntry TSearchEntry} && $Tag in {<FocusIn> <Destroy>}} { continue }
		bind $clone $Tag [bind $w $Tag]
	}

	if {$class eq "Menubutton"} {
		set menu [$w cget -menu]
		$menu clone $clone.menu
		$clone configure -menu $clone.menu
	}
}


proc CloneFrame {toolbar parent f w} {
	variable Counter
	variable Specs

	tk::frame $f

	foreach child [winfo children $w] {
		set clone $f.__tbw__[incr Counter]
		MakeClone $toolbar $parent $clone $child
	}

	if {[llength [grid slaves $w]]} {
		set maxcol 0
		set maxrow 0

		foreach child [grid slaves $w] {
			array set opts [grid info $child]
			unset opts(-in)
			set maxcol [max $maxcol $opts(-column)]
			set maxrow [max $maxrow $opts(-row)]
			grid $Specs(clone:$toolbar:$child) {*}[array get opts]
		}

		incr maxcol
		incr maxrow

		grid anchor $f [grid anchor $w]
		grid propagate $f [grid propagate $w]

		foreach option {-minsize -weight -uniform -pad} {
			for {set i 0} {$i <= $maxcol} {incr i} {
				grid columnconfigure $f $i $option [grid columnconfigure $w $i $option]
			}
			for {set i 0} {$i <= $maxrow} {incr i} {
				grid rowconfigure $f $i $option [grid rowconfigure $w $i $option]
			}
		}
	} else {
		foreach child [pack slaves $w] {
			pack $Specs(clone:$toolbar:$child) {*}[pack info $child]
		}
	}
}


proc IsUsed {toolbarFrame} {
	return [expr {[winfo exists $toolbarFrame] && [llength [pack slaves $toolbarFrame]] > 0}]
}


proc Join {parent name} {
	if {$parent eq "."} { return ".$name" }
	return "${parent}.${name}"
}


proc Focus {win mode} {
	variable Defaults

	if {$mode eq "in"} {
		set bg $Defaults(floating:frame:activebg)
		set fg $Defaults(floating:frame:activefg)
	} else {
		set bg $Defaults(floating:frame:background)
		set fg $Defaults(floating:frame:foreground)
	}

	$win.frame.decor configure -background $bg -foreground $fg
}


proc ArrayEqual {lhs rhs} {
	array set bar $lhs
	array set foo $rhs

	if {[array size foo] != [array size bar]} { return 0 }
	if {[array size foo] == 0} { return 1 }
	set keys [lsort -unique [concat [array names foo] [array names bar]]]
	if {[llength $keys] != [array size foo]} { return 0 }
	foreach key $keys { if {$foo($key) ne $bar($key)} { return 0 } }
	return 1
}


proc Tr {tok} { return [mc [namespace current]::mc::$tok] }

namespace eval icon {
namespace eval 8x16 {

set arrow(l) [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAAAgAAAAQCAYAAAArij59AAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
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
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAAAhUlEQVR4nGNg
	oCr4//8/I3mS9fX1TFBFvP///2f5//8/I1wDjPH//3+rnskLth84djoOm/FehdWd58KTiz/9//8/
	7f///3z////nZWBgYGD8//9/fPfk+bPnL1vP6u5k9YSJienJp0/fGNVU5N6W5iZVMxHrPZxWEOdI
	vN4kKqBIUkQyAABZZnArknCg+AAAAABJRU5ErkJggg==
}]

set arrow(r) [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAAAgAAAAQCAYAAAArij59AAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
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
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAAApElEQVR4nK2Q
	oQrCABRF7xtLwlbEsc/Q6if4BWowqV2MhgUxCGvr4ifYtAgLsjK1GQSTf6A/cCwiLChTPHDTe7zL
	edLfAez7JcCecQFPkqIociTJlSQzQ5LSLO/uD6cOMDWz7HUJ8AAfGLb74/toMj8CLUlygXqcLGbn
	y7Xq+xXCILhttrtGGNRWwMApq/a2okCa5b04Wa6BZkH3k2a5R5Ue/sQD7ldznEn4Tc8AAAAASUVO
	RK5CYII=
}]

set arrow(t) [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAYAAADwdn+XAAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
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
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAABAElEQVR4nHWR
	sUoDYRCEZ9Y0FhYpBK0tRKuLpjCKL2BvH2ysbA7shP+uUFCuEVvPQiQE7MXGMthYWPkGwSMKJ1oY
	CGQsvMTjj9lqGGa/hVnAG0l0TlbopqQmADjnTBL9fMU3oihiHMdDSTtn5+mlfkE9kncADICmAiTR
	jENJjfDo9Pj+oTMDAFnv/URSbmaPkkhyDGF5maQkzSUXV7dPzy9biwvzOQC8Zm/V9WC1c3iwt0vy
	qwyxMemP2t+o11rtNAnN2DVjt50mYaNeawHoe9nJDkgOAFxLms0/PvcL+2Z7c+3bz/4LKDVdWVle
	ykZ65JevT50iTEmBpKDQEy8EgB+cDHuiSi3OlwAAAABJRU5ErkJggg==
}]

set arrow(b) [image create photo -data {
	iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAYAAADwdn+XAAAE5mlUWHRMaWNlbnNlAAAAAABUYWJs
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
	RSBVU0UgT1IgT1RIRVIgREVBTElOR1MgSU4gVEhFClNPRlRXQVJFLgp7oPpaAAAA2UlEQVR4nH2P
	sWoCYRCEZyWChYh2gk9gZ6mvINiriBF8gQSstPibFJciYpFSyLMEQUEkp4WFhW9h53Gfzf0g5s6p
	ht2Z2R0pBYBJMqABNBJuadqXDLOA4tf3z0fCe5IugJkZTwO8AIiOp3M1GUePRo9cygf539XuVdKg
	Ui5dK+XSVdJgtf4bAvnMgLuOhW146HXHk3kcU4tjat3xZL7ZhX1JhQft//5mEtB6nwVhvdmh3uzw
	Ng32QMvMss0ezrlcEtb+XCyjYLGMgPb97ikAcw4fMgJG3px2/QZ6Y32oqYPb9gAAAABJRU5ErkJg
	gg==
}]

} ;# namespace 8x16
} ;# namespace icon
} ;# namespace toolbar

# vi:set ts=3 sw=3:

# Operation-specific knowledge for the shipped toolbar controls.
# Stable toolbar ids and row positions retain saved bindings. Labels describe
# each native callback; repeated pane instances use the same description.
namespace eval ::toolbar {
 variable Knowledge [dict create \
	toolbar.board_tools.0 [dict create label {Set up engine} purpose {Open the engine manager to choose and configure analysis engines.} when {Use this before analysing with an engine that has not been configured.} examples {{Open the engine manager to choose and configure analysis engines} {I want to open the engine manager to choose and configure analysis engines}}] \
	toolbar.board_layout.0 [dict create label {Rotate board} purpose {Turn the displayed board so the other colour is at the bottom.} when {Use this when reviewing the position from your opponent's side.} examples {{Turn the displayed board so the other colour is at the bottom} {I want to turn the displayed board so the other colour is at the bottom}}] \
	toolbar.board_layout.1 [dict create label {Suggested move} purpose {Toggle suggested-move highlighting on the board.} when {Use this to show or hide the suggested move.} examples {{Show suggested moves on the board} {Hide the suggested move}}] \
	toolbar.board_layout.2 [dict create label {Side-to-move indicator} purpose {Apply the selected visibility of the board side-to-move indicator.} when {Use this when you want to see or hide whose turn it is beside the board.} examples {{Apply the selected visibility of the board side-to-move indicator} {I want to apply the selected visibility of the board side-to-move indicator}}] \
	toolbar.board_database.0 [dict create label {Previous database game} purpose {Load the preceding game from the current database selection.} when {Use this while reviewing games in database order.} examples {{Load the preceding game from the current database selection} {I want to load the preceding game from the current database selection}}] \
	toolbar.board_database.1 [dict create label {Next database game} purpose {Load the following game from the current database selection.} when {Use this after finishing the game currently on the board.} examples {{Load the following game from the current database selection} {I want to load the following game from the current database selection}}] \
	toolbar.board_database.2 [dict create label {First database game} purpose {Load the first game from the current database selection.} when {Use this to begin reviewing a database selection from its beginning.} examples {{Load the first game from the current database selection} {I want to load the first game from the current database selection}}] \
	toolbar.board_database.3 [dict create label {Last database game} purpose {Load the last game from the current database selection.} when {Use this to inspect the end of a database selection.} examples {{Load the last game from the current database selection} {I want to load the last game from the current database selection}}] \
	toolbar.board_database.4 [dict create label {Game navigation source} purpose {Switch game navigation between the game list and the whole database.} when {Use this when next and previous should follow either your filtered list or every database game.} examples {{Switch game navigation between the game list and the whole database} {I want to switch game navigation between the game list and the whole database}}] \
	toolbar.board_database.5 [dict create label {Random database game} purpose {Load a randomly selected game from the current database selection.} when {Use this for an unplanned game to study.} examples {{Load a randomly selected game from the current database selection} {I want to load a randomly selected game from the current database selection}}] \
	toolbar.board_database.7 [dict create label {Replace saved game} purpose {Save the current edited game over its existing database entry.} when {Use this after correcting moves or annotations in a saved game.} examples {{Save the current edited game over its existing database entry} {I want to save the current edited game over its existing database entry}}] \
	toolbar.board_database.8 [dict create label {Add saved game} purpose {Append the current game as a new database entry.} when {Use this to keep a separate copy of the game you edited.} examples {{Append the current game as a new database entry} {I want to append the current game as a new database entry}}] \
	toolbar.board_control.0 [dict create label {Game start} purpose {Move the board to the starting position of the current game.} when {Use this before replaying the opening from the beginning.} examples {{Move the board to the starting position of the current game} {I want to move the board to the starting position of the current game}}] \
	toolbar.board_control.1 [dict create label {Back ten plies} purpose {Move backward ten half-moves in the current game.} when {Use this to revisit an earlier phase without clicking every move.} examples {{Move backward ten half-moves in the current game} {I want to move backward ten half-moves in the current game}}] \
	toolbar.board_control.2 [dict create label {Previous ply} purpose {Move backward by one half-move in the current game.} when {Use this to inspect the position before the last displayed move.} examples {{Move backward by one half-move in the current game} {I want to move backward by one half-move in the current game}}] \
	toolbar.board_control.3 [dict create label {Next ply} purpose {Move forward by one half-move in the current game.} when {Use this to replay a game one move at a time.} examples {{Move forward by one half-move in the current game} {I want to move forward by one half-move in the current game}}] \
	toolbar.board_control.4 [dict create label {Forward ten plies} purpose {Move forward ten half-moves in the current game.} when {Use this to skip ahead to a later phase of the game.} examples {{Move forward ten half-moves in the current game} {I want to move forward ten half-moves in the current game}}] \
	toolbar.board_control.5 [dict create label {Game end} purpose {Move the board to the final position of the current line.} when {Use this to inspect how the game or variation finishes.} examples {{Move the board to the final position of the current line} {I want to move the board to the final position of the current line}}] \
	toolbar.board_control.7 [dict create label {Enter variation} purpose {Enter a variation branching from the displayed game line.} when {Use this to examine an alternative continuation.} examples {{Enter a variation branching from the displayed game line} {I want to enter a variation branching from the displayed game line}}] \
	toolbar.board_control.8 [dict create label {Leave variation} purpose {Return from the current variation to its parent line.} when {Use this after reviewing an alternative to resume the enclosing line.} examples {{Return from the current variation to its parent line} {I want to return from the current variation to its parent line}}] \
	toolbar.editor_game.0 [dict create label {New game} purpose {Create an empty game for entering moves and game information.} when {Use this when recording a game that is not already in the database.} examples {{Create an empty game for entering moves and game information} {I want to create an empty game for entering moves and game information}}] \
	toolbar.editor_game.1 [dict create label {Import game text} purpose {Open the game-text import dialog for the notation editor.} when {Use this when you have a game copied as portable game notation text.} examples {{Open the game-text import dialog for the notation editor} {I want to open the game-text import dialog for the notation editor}}] \
	toolbar.editor_history.0 [dict create label {Remove history entry} purpose {Remove the selected game from the recent-game history.} when {Use this to remove one unwanted entry from your game history.} examples {{Remove the selected game from the recent-game history} {I want to remove the selected game from the recent-game history}}] \
	toolbar.editor_history.1 [dict create label {Clear game history} purpose {Remove all entries from the recent-game history.} when {Use this when you want to start a fresh browsing history.} examples {{Remove all entries from the recent-game history} {I want to remove all entries from the recent-game history}}] \
	toolbar.editor_display.0 [dict create label {Notation columns} purpose {Apply the selected column layout to the notation display.} when {Use this to choose how White and Black moves line up on the page.} examples {{Apply the selected column layout to the notation display} {I want to apply the selected column layout to the notation display}}] \
	toolbar.editor_display.1 [dict create label {Notation paragraph spacing} purpose {Apply the selected paragraph spacing to the notation display.} when {Use this when long annotations need a different amount of separation.} examples {{Apply the selected paragraph spacing to the notation display} {I want to apply the selected paragraph spacing to the notation display}}] \
	toolbar.editor_display.2 [dict create label {Show move information} purpose {Apply the selected visibility of supplemental move information in notation.} when {Use this to show or hide recorded move statistics beside the moves.} examples {{Apply the selected visibility of supplemental move information in notation} {I want to apply the selected visibility of supplemental move information in notation}}] \
	toolbar.editor_display.4 [dict create label {Fold variations} purpose {Collapse the displayed variation branches in the notation.} when {Use this to concentrate on the main continuation.} examples {{Collapse the displayed variation branches in the notation} {I want to collapse the displayed variation branches in the notation}}] \
	toolbar.editor_display.5 [dict create label {Expand variations} purpose {Expand the displayed variation branches in the notation.} when {Use this to read the alternative continuations and their annotations.} examples {{Expand the displayed variation branches in the notation} {I want to expand the displayed variation branches in the notation}}] \
	toolbar.editor_languages.0 [dict create label {All comment languages} purpose {Apply the all-languages setting when displaying game comments.} when {Use this to read annotations written in several languages instead of filtering them to selected languages.} examples {{Apply the all-languages setting when displaying game comments} {I want to apply the all-languages setting when displaying game comments}}] \
	toolbar.tree_control.0 [dict create label {Automatic tree search} purpose {Apply the automatic-search setting to the opening tree.} when {Use this when the tree should follow each newly displayed board position.} examples {{Apply the automatic-search setting to the opening tree} {I want to apply the automatic-search setting to the opening tree}}] \
	toolbar.tree_control.1 [dict create label {Search opening tree} purpose {Search the tree database for the displayed board position.} when {Use this after changing the board while automatic tree searching is off.} examples {{Search the tree database for the displayed board position} {I want to search the tree database for the displayed board position}}] \
	toolbar.tree_switcher.0 [dict create label {Lock tree database} purpose {Apply the tree-database lock setting to the current tree selection.} when {Use this when database switching should leave the tree source unchanged.} examples {{Apply the tree-database lock setting to the current tree selection} {I want to apply the tree-database lock setting to the current tree selection}}] \
	toolbar.tree_control.3 [dict create label {Tree exact search} purpose {Invalidate cached opening-tree results after selecting exact search.} when {Use this when the opening tree should use the exact search method for its next query.} examples {{Invalidate cached opening-tree results after selecting exact search} {I want to invalidate cached opening-tree results after selecting exact search}}] \
	toolbar.tree_control.4 [dict create label {Tree fast search} purpose {Invalidate cached opening-tree results after selecting fast search.} when {Use this when the opening tree should use the fast search method for its next query.} examples {{Invalidate cached opening-tree results after selecting fast search} {I want to invalidate cached opening-tree results after selecting fast search}}] \
	toolbar.analysis_control.0 [dict create label {Pause analysis} purpose {Pause or resume the engine search in this analysis pane.} when {Use this to hold the current engine results while examining them.} examples {{Pause or resume the engine search in this analysis pane} {I want to pause or resume the engine search in this analysis pane}}] \
	toolbar.analysis_control.1 [dict create label {Lock analysis position} purpose {Apply the position-lock setting for this engine analysis pane.} when {Use this when analysis should stay on one position while you browse moves.} examples {{Apply the position-lock setting for this engine analysis pane} {I want to apply the position-lock setting for this engine analysis pane}}] \
	toolbar.analysis_control.2 [dict create label {Opponent analysis} purpose {Restart analysis with the selected opponent-view setting.} when {Use this to examine the position from the other side's perspective.} examples {{Restart analysis with the selected opponent-view setting} {I want to restart analysis with the selected opponent-view setting}}] \
	toolbar.analysis_control.3 [dict create label {Start analysis} purpose {Start the engine search in this analysis pane.} when {Use this when an attached engine is ready but not searching.} examples {{Start the engine search in this analysis pane} {I want to start the engine search in this analysis pane}}] \
	toolbar.analysis_control.4 [dict create label {Stop analysis} purpose {Stop the current engine search while retaining the engine attachment.} when {Use this when you have enough analysis for the displayed position.} examples {{Stop the current engine search while retaining the engine attachment} {I want to stop the current engine search while retaining the engine attachment}}] \
	toolbar.analysis_control.5 [dict create label {Close analysis engine} purpose {Detach and close the engine assigned to this analysis pane.} when {Use this when that engine is no longer needed for the session.} examples {{Detach and close the engine assigned to this analysis pane} {I want to detach and close the engine assigned to this analysis pane}}] \
	toolbar.analysis_control.7 [dict create label {Pin best line to repertoire} purpose {Save the best engine continuation in a compatible repertoire database.} when {Use this to retain the strongest current analysis line for later practice.} examples {{Save the best engine continuation in a compatible repertoire database} {I want to save the best engine continuation in a compatible repertoire database}}] \
	toolbar.analysis_control.8 [dict create label {Multiple principal variations} purpose {Apply the multi-variation setting to the engine search.} when {Use this when you want the engine to compare several candidate moves.} examples {{Apply the multi-variation setting to the engine search} {I want to apply the multi-variation setting to the engine search}}] \
	toolbar.analysis_control.9 [dict create label {Best-first analysis order} purpose {Apply best-first or unordered display of engine principal variations.} when {Use this when the strongest candidate should lead the list or variations should retain engine order.} examples {{Apply best-first or unordered display of engine principal variations} {I want to apply best-first or unordered display of engine principal variations}}] \
	toolbar.analysis_control.12 [dict create label {Number of analysis lines} purpose {Apply the selected number of principal variations for the engine.} when {Use this to control how many candidate continuations the engine searches.} examples {{Apply the selected number of principal variations for the engine} {I want to apply the selected number of principal variations for the engine}}] \
	toolbar.analysis_info.2 [dict create label {Engine information} purpose {Toggle the extra engine information shown in this analysis pane.} when {Use this to inspect engine statistics or recover display space.} examples {{Toggle the extra engine information shown in this analysis pane} {I want to toggle the extra engine information shown in this analysis pane}}] \
	toolbar.games_control.0 [dict create label {First game-list row} purpose {Scroll the game list to its first row.} when {Use this to return to the beginning of a long list of games.} examples {{Scroll the game list to its first row} {I want to scroll the game list to its first row}}] \
	toolbar.games_control.1 [dict create label {Game-list page backward} purpose {Scroll backward through the game list.} when {Use this to browse earlier rows without changing the board game.} examples {{Scroll backward through the game list} {I want to scroll backward through the game list}}] \
	toolbar.games_control.2 [dict create label {Selected game-list row} purpose {Scroll the game list to its current selection.} when {Use this after scrolling away from the selected game.} examples {{Scroll the game list to its current selection} {I want to scroll the game list to its current selection}}] \
	toolbar.games_control.3 [dict create label {Game-list page forward} purpose {Scroll forward through the game list.} when {Use this to browse later rows without changing the board game.} examples {{Scroll forward through the game list} {I want to scroll forward through the game list}}] \
	toolbar.games_control.4 [dict create label {Last game-list row} purpose {Scroll the game list to its last row.} when {Use this to inspect the end of a long list of games.} examples {{Scroll the game list to its last row} {I want to scroll the game list to its last row}}] \
	toolbar.games_layout.0 [dict create label {Preview beside game list} purpose {Place the game preview to the right of the game list.} when {Use this when the database pane has room for a side-by-side arrangement.} examples {{Place the game preview to the right of the game list} {I want to place the game preview to the right of the game list}}] \
	toolbar.games_layout.1 [dict create label {Preview below game list} purpose {Place the game preview below the game list.} when {Use this when a vertical arrangement fits the database pane better.} examples {{Place the game preview below the game list} {I want to place the game preview below the game list}}] \
	toolbar.playertable_options.0 [dict create label {Player information source} purpose {Refresh player details using the selected player-information source.} when {Use this to include or exclude supplemental information from the player database.} examples {{Refresh player details using the selected player-information source} {I want to refresh player details using the selected player-information source}}] \
	toolbar.database_switcher.0 [dict create label {Create database} purpose {Open the dialog to create a new normal-chess database.} when {Use this when starting a separate collection of games.} examples {{Open the dialog to create a new normal-chess database} {I want to open the dialog to create a new normal-chess database}}] \
	toolbar.database_switcher.1 [dict create label {Open database} purpose {Open the database chooser for an existing database file.} when {Use this to work with a saved collection of games.} examples {{Open the database chooser for an existing database file} {I want to open the database chooser for an existing database file}}] \
	toolbar.database_switcher.2 [dict create label {Search current database} purpose {Open a search scoped to the currently selected database.} when {Use this to find games matching criteria within the active collection.} examples {{Open a search scoped to the currently selected database} {I want to open a search scoped to the currently selected database}}] \
	toolbar.database_switcher.3 [dict create label {Close current database} purpose {Close the active database.} when {Use this when you have finished working with that collection.} examples {{Close the database shown in the switcher} {Stop working with the active collection}}] \
	toolbar.database_switcher.4 [dict create label {Save database changes} purpose {Write pending changes in the active database to disk.} when {Use this after editing games or database contents that have not been saved.} examples {{Write pending changes in the active database to disk} {I want to write pending changes in the active database to disk}}] \
	toolbar.database_switcher.5 [dict create label {Database read-only mode} purpose {Apply the selected write-protection setting to the active database.} when {Use this to protect a collection from accidental changes or enable editing.} examples {{Apply the selected write-protection setting to the active database} {I want to apply the selected write-protection setting to the active database}}] \
	toolbar.database_clipbase.0 [dict create label {Normal-chess clipboard} purpose {Switch the game clipboard to normal chess.} when {Use this when collecting ordinary chess games in the clipboard.} examples {{Switch the game clipboard to normal chess} {I want to switch the game clipboard to normal chess}}] \
	toolbar.database_clipbase.1 [dict create label {Three-check clipboard} purpose {Switch the game clipboard to three-check chess.} when {Use this when collecting games where giving three checks wins.} examples {{Switch the game clipboard to three-check chess} {I want to switch the game clipboard to three-check chess}}] \
	toolbar.database_clipbase.2 [dict create label {Bughouse clipboard} purpose {Switch the game clipboard to bughouse chess.} when {Use this when collecting bughouse games.} examples {{Switch the game clipboard to bughouse chess} {I want to switch the game clipboard to bughouse chess}}] \
	toolbar.database_clipbase.3 [dict create label {Crazyhouse clipboard} purpose {Switch the game clipboard to crazyhouse chess.} when {Use this when collecting crazyhouse games with piece drops.} examples {{Switch the game clipboard to crazyhouse chess} {I want to switch the game clipboard to crazyhouse chess}}] \
	toolbar.database_clipbase.4 [dict create label {Antichess clipboard} purpose {Switch the game clipboard to antichess.} when {Use this when collecting games played under antichess rules.} examples {{Switch the game clipboard to antichess} {I want to switch the game clipboard to antichess}}] \
	toolbar.database_clipbase.5 [dict create label {Losers-chess clipboard} purpose {Switch the game clipboard to losers chess.} when {Use this when collecting games played under losers-chess rules.} examples {{Switch the game clipboard to losers chess} {I want to switch the game clipboard to losers chess}}] \
]
}
