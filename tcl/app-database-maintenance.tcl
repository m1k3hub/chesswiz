# ======================================================================
# Author : $Author$
# Version: $Revision$
# Date   : $Date$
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
# Copyright: (C) 2009-2018 Gregor Cramer
# Copyright: (C) 2026 Michael Thomas (Chesswiz)
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

::util::source database-maintenance

namespace eval application {
namespace eval database {
namespace eval mc {
set MaintenanceReport				"Maintenance Report"
set MaintenanceOverview			"Overview"
set MaintenanceOpenings			"Openings"
set MaintenanceDuplicates		"Duplicates"
set DuplicatesTitle					"Duplicate Games in '%s'"
set DuplicatesGroup					"Group %s (%s games)"
set NoDuplicatesFound				"No duplicate games found."
set EcoStatsTitle					"Opening Report for '%s'"
set MaintenanceReportTitle		"Maintenance Report for '%s'"
set EcoColEco						"ECO"
set EcoColTotal					"Games"
set EcoColWhite					"White"
set EcoColDraw						"Draw"
set EcoColBlack					"Black"
set EcoColWhitePct				"White %"
set EcoColDrawPct					"Draw %"
set EcoColBlackPct				"Black %"
set EcoColTrend					"Trend"
set FixPlayerNames				"Fix player names…"
set Refresh							"Refresh"
set CopySummary					"Copy Summary"
set ReviewDuplicates				"Review Duplicates"
set CheckDuplicateGroup			"Check Group (AI)"
set DuplicateVerdict				"Game %s: %s"
set CompactNow						"Compact Now"
set ScidbBases						"Scidb databases"
set ConvertDatabase					"Convert Version"
set ConvertQuestion				"Convert this database to the legacy SCI format (version 95) for use with older scidb releases?\n\nAnswer No to convert to the current format (version 96, native correspondence clock storage)."
set ConvertTitle					"Convert Database Version"
set ConvertDestination			"Destination of the converted database"
set ConvertDone						"Conversion complete: %s games written to %s"
set OpeningsCovered				"Opening codes"
set DuplicateGroups				"Duplicate groups"
set DuplicateGames				"Games in duplicate groups"
set DeletedGames					"Deleted games"
set LargestGroup					"Largest group"
set TopOpening						"Top opening"
set CompactionStatus				"Compaction"
set CompactionNeeded				"Recommended"
set CompactionNotNeeded			"Not needed"
set NoOpeningsFound				"No openings found."
set DuplicateColSize				"Size"
set DuplicateColGames				"Games"
set DuplicateSummary				"%s groups, %s games"
set SelectExtraGames				"Select Extras"
set WhiteTrend						"White-leaning"
set DrawTrend						"Draw-heavy"
set BlackTrend						"Black-leaning"
set BalancedTrend					"Balanced"
set MarkDeleted					"Mark as deleted"

set ::application::database::MaintenanceDefaultMC {}
foreach _name {
	MaintenanceReport MaintenanceOverview MaintenanceOpenings MaintenanceDuplicates
	DuplicatesTitle DuplicatesGroup NoDuplicatesFound EcoStatsTitle
	MaintenanceReportTitle EcoColEco EcoColTotal EcoColWhite EcoColDraw
	EcoColBlack EcoColWhitePct EcoColDrawPct EcoColBlackPct EcoColTrend
	FixPlayerNames Refresh CopySummary ReviewDuplicates CheckDuplicateGroup
	DuplicateVerdict CompactNow ScidbBases ConvertDatabase ConvertQuestion
	ConvertTitle ConvertDestination ConvertDone OpeningsCovered DuplicateGroups
	DuplicateGames DeletedGames LargestGroup TopOpening CompactionStatus
	CompactionNeeded CompactionNotNeeded NoOpeningsFound DuplicateColSize
	DuplicateColGames DuplicateSummary SelectExtraGames WhiteTrend DrawTrend
	BlackTrend BalancedTrend MarkDeleted
} {
	lappend ::application::database::MaintenanceDefaultMC $_name [set $_name]
}
unset _name

} ;# namespace mc

proc ResetMaintenanceMC {} {
	foreach {name value} $::application::database::MaintenanceDefaultMC {
		set ::application::database::mc::$name $value
	}
	return
}
if {[llength [info commands ::mc::addDefaultReset]]} {
	::mc::addDefaultReset ::application::database::ResetMaintenanceMC
}

proc MaintenanceDialogName {file} {
	# The window path also prefixes a glob used to clear ReportData. Keep
	# every filename distinct and leave no glob or Tk metacharacters in it.
	return .maintenance_[binary encode hex [encoding convertto utf-8 $file]]
}


proc SelectedMaintenanceEco {dlg {warn 1}} {
	variable ReportData
	variable mc

	if {![winfo exists $dlg]} { return {} }
	set ecoTv $ReportData($dlg,ecoTv)
	set selection [$ecoTv selection]
	if {[llength $selection] == 0} {
		if {$warn} {
			::dialog::info -parent $dlg -message $mc::RepertoireNoEcoSelection
		}
		return {}
	}

	set item [lindex $selection 0]
	return [lindex [$ecoTv item $item -values] 0]
}


proc OpenMaintenanceEcoInSwitcher {dlg} {
	variable ReportData

	set eco [SelectedMaintenanceEco $dlg]
	if {![string length $eco]} { return 0 }

	set file $ReportData($dlg,file)
	set variant $ReportData($dlg,variant)
	set view $ReportData($dlg,ecoView)

	::scidb::view::search $file $variant $view null none [list eco $eco]
	return [OpenFilteredViewInSwitcher $dlg $file $variant $view maintenance-eco $eco]
}


proc SaveMaintenanceEcoWorkingSet {dlg} {
	variable ReportData

	set eco [SelectedMaintenanceEco $dlg]
	if {![string length $eco]} { return 0 }

	set file $ReportData($dlg,file)
	set variant $ReportData($dlg,variant)
	set view $ReportData($dlg,ecoView)

	::scidb::view::search $file $variant $view null none [list eco $eco]
	return [SaveFilteredViewAsWorkingSet $dlg $file $variant $view maintenance-eco $eco]
}


# Both jobs use saved data in a separate instance of the native database code.
# One pipe per job keeps scans and copy progress independent.
proc MaintenanceWorker {dlg job args} {
	variable ReportData
	set script [file join [file dirname [info nameofexecutable]] .. scripts chesswiz-maintain.tcl]
	if {![file isfile $script]} {
		set script [file join $::scidb::dir::share scripts chesswiz-maintain.tcl]
	}
	if {![file isfile $script]} { error "Cannot find the maintenance script." }
	set file $ReportData($dlg,file)
	if {![file isfile $file] || [::scidb::db::get unsaved? $file]} {
		error "Save the database before running maintenance on a copy."
	}
	set cmd [list [info nameofexecutable] -encoding utf-8 $script --pipe]
	set ch [open [list | {*}$cmd 2>@stderr] r+]
	try {
		fconfigure $ch -blocking 0 -buffering line -encoding utf-8
		set request [list $file {*}$args expected [::scidb::db::count total $file]]
		lappend request eco [file join $::scidb::dir::data eco.bin]
		puts $ch [binary encode base64 -maxlen 0 [encoding convertto utf-8 $request]]
		set ReportData($dlg,$job) $ch
		fileevent $ch readable [namespace code [list MaintenanceReply $dlg $job $ch]]
	} on error {msg opts} {
		catch {close $ch}
		return -options $opts $msg
	}
}

proc CloseMaintenanceWorker {dlg job} {
	variable ReportData
	if {[info exists ReportData($dlg,$job)]} {
		set ch $ReportData($dlg,$job)
		unset ReportData($dlg,$job)
		fileevent $ch readable {}
		catch {close $ch}
	}
}

proc MaintenanceReply {dlg job ch} {
	variable ReportData
	if {[gets $ch line] < 0} {
		if {![eof $ch]} { return }
		set kind error
		set value "Maintenance stopped unexpectedly."
	} else {
		if {![regexp {^(done|stage|error) (.*)$} $line -> kind payload]} { return }
		set value [encoding convertfrom utf-8 [binary decode base64 $payload]]
	}
	if {$kind ne "stage"} { CloseMaintenanceWorker $dlg $job }
	if {$job eq "scan"} {
		if {$kind eq "stage"} { return }
		if {$kind eq "done" && [MaintenanceStamp $dlg] ne $ReportData($dlg,stamp)} {
			set kind error
			set value "Database changed. Refresh to scan again."
		}
		if {$kind eq "error"} {
			MaintenanceScanError $dlg $value
		} else {
			SetDuplicateCounts ReportData($dlg,data) $value
			PopulateMaintenanceReport $dlg 1
		}
		return
	}
	set w $dlg.nb.automate
	if {$kind ne "stage"} { MaintenanceRunning $w 0 }
	if {$kind eq "done"} {
		set files [dict get $value databases]
		$w.open configure -state normal -command [namespace code [list OpenMaintenanceCopies $files]]
		set location [lindex $files 0]
		if {[llength $files] > 1} { set location "[llength $files] files in [file dirname $location]" }
		set value [format "Games verified  %s     Exact duplicates marked  %s     Names corrected  %s\n%s" \
			[dict get $value saved] [dict get $value duplicates] [dict get $value renamed] $location]
	}
	$w.status configure -text $value
}

proc OpenMaintenanceCopies {files} {
	foreach file $files { openBase .application $file no }
}

proc BuildAutomation {dlg file} {
	variable ReportData
	variable MoveInfoAttrs
	variable Types
	set w [ttk::frame $dlg.nb.automate -padding 12]
	$dlg.nb add $w -text "Automate"
	set prefix [namespace current]::ReportData
	set ReportData($dlg,out) "[file rootname $file]-clean"
	set ReportData($dlg,encoding) [::scidb::db::get usedencoding $file]
	set ReportData($dlg,type) [::scidb::db::get type $file]
	if {$ReportData($dlg,type) ni $Types(sci) || $ReportData($dlg,type) eq "PGNFile"} {
		set ReportData($dlg,type) Unspecific
	}
	set ReportData($dlg,version) 96
	set ReportData($dlg,tags) {}
	ttk::label $w.title -text "Create a clean copy of the saved database" -font TkHeadingFont
	ttk::label $w.note -text "Choose a new folder for one file per variant. The original stays unchanged."
	grid $w.title -row 0 -columnspan 4 -sticky w
	grid $w.note -row 1 -columnspan 4 -sticky w -pady {3 10}
	set row 2
	foreach {key label} {out {New folder} encoding {Source encoding} type {Database icon} version {Native version} tags {Extra PGN tags to remove}} {
		ttk::label $w.l$key -text $label
		set var ${prefix}($dlg,$key)
		switch $key {
			out - tags { ttk::entry $w.$key -textvariable $var }
			type { ttk::combobox $w.$key -textvariable $var -values $Types(sci) -state readonly }
			version { ttk::combobox $w.$key -textvariable $var -values {96 95} -state readonly }
			encoding { ttk::combobox $w.$key -textvariable $var -values {auto utf-8 iso8859-1 cp1252} }
		}
		grid $w.l$key -row $row -column 0 -sticky w -pady 3
		grid $w.$key -row $row -column 1 -columnspan 3 -sticky ew -padx 6
		incr row
	}
	ttk::label $w.hint -text "Separate tag names with spaces. Leave blank to keep all tags."
	grid $w.hint -row $row -column 1 -columnspan 3 -sticky w -padx 6
	ttk::labelframe $w.moves -text "Move information to remove" -padding 6
	grid $w.moves -row [incr row] -columnspan 4 -sticky ew -pady 8
	set i 0
	foreach key $MoveInfoAttrs {
		set ReportData($dlg,$key) 0
		ttk::checkbutton $w.moves.$key -text $mc::MoveInfo($key) -variable ${prefix}($dlg,$key)
		grid $w.moves.$key -row [expr {$i / 3}] -column [expr {$i % 3}] -sticky w
		incr i
	}
	grid columnconfigure $w.moves {0 1 2} -weight 1
	foreach {key label} {
		names {Apply linked player spellings with matching surnames}
		dedup {Mark exact duplicate games, keeping the first copy}
		compact {Compact the copy and permanently remove marked games}
	} {
		set ReportData($dlg,$key) [expr {$key eq "compact"}]
		ttk::checkbutton $w.$key -text $label -variable ${prefix}($dlg,$key)
		grid $w.$key -row [incr row] -columnspan 4 -sticky w -pady 2
	}
	ttk::button $w.schedule -text "Create routine…" -command [namespace code [list ScheduleMaintenance $dlg]]
	ttk::button $w.run -text "Run maintenance" -command [namespace code [list RunMaintenance $dlg]]
	ttk::button $w.stop -text "Cancel" -state disabled -command [namespace code [list CancelMaintenance $dlg]]
	ttk::button $w.open -text "Open copy" -state disabled
	grid $w.run -row [incr row] -column 0 -sticky w -pady 10
	grid $w.stop -row $row -column 1 -sticky w
	grid $w.schedule -row $row -column 2
	grid $w.open -row $row -column 3 -sticky e
	grid columnconfigure $w 2 -weight 1
	ttk::label $w.status -text "Ready" -wraplength 700 -anchor w
	grid $w.status -row [incr row] -columnspan 4 -sticky ew
}

proc MaintenanceRunning {w active} {
	set state [expr {$active ? "disabled" : "!disabled"}]
	foreach field {run schedule out encoding type version tags names dedup compact} {
		$w.$field state $state
	}
	foreach child [winfo children $w.moves] { $child state $state }
	$w.stop state [expr {$active ? "!disabled" : "disabled"}]
}

proc CancelMaintenance {dlg} {
	variable ReportData
	if {[info exists ReportData($dlg,copy)]} {
		catch {puts $ReportData($dlg,copy) cancel}
		$dlg.nb.automate.stop configure -state disabled
		$dlg.nb.automate.status configure -text "Cancelling…"
	}
}

proc MaintenanceOptions {dlg} {
	variable ReportData
	variable MoveInfoAttrs
	set opts {}
	foreach key {encoding type version compact dedup} {
		dict set opts $key $ReportData($dlg,$key)
	}
	dict set opts tags [regexp -all -inline {\S+} $ReportData($dlg,tags)]
	foreach attr $MoveInfoAttrs {
		if {$ReportData($dlg,$attr)} { dict lappend opts moveInfo $attr }
	}
	if {$ReportData($dlg,names)} {
		foreach row [::playerdata::NameProposals $ReportData($dlg,file)] {
			lassign $row variant index old new games source tick
			if {$tick} { dict set opts linked $variant $old $new }
		}
	}
	return $opts
}

proc ScheduleMaintenance {dlg} {
	variable ReportData
	if {[catch {
		::automation::fromMaintenance $ReportData($dlg,file) $ReportData($dlg,out) [MaintenanceOptions $dlg]
	} msg]} { $dlg.nb.automate.status configure -text $msg }
}

proc RunMaintenance {dlg} {
	variable ReportData
	if {[info exists ReportData($dlg,copy)]} { return }
	set w $dlg.nb.automate
	$w.open configure -state disabled
	try {
		set opts [MaintenanceOptions $dlg]
		MaintenanceWorker $dlg copy $ReportData($dlg,out) {*}$opts
		MaintenanceRunning $w 1
		$w.status configure -text "Starting maintenance…"
	} on error {msg} {
		$w.status configure -text $msg
	}
}

proc MaintenanceStamp {dlg} {
	variable ReportData
	set file $ReportData($dlg,file)
	return [list $file $ReportData($dlg,variant) [::scidb::db::get lastChange $file $ReportData($dlg,variant)] \
		[::scidb::db::count total $file] [::scidb::db::get unsaved? $file]]
}

proc SetDuplicateCounts {var groups} {
	upvar 1 $var data
	set count 0
	set largest 0
	foreach group $groups {
		incr count [llength $group]
		set largest [expr {max($largest, [llength $group])}]
	}
	dict set data groups $groups
	dict set data duplicateGroups [llength $groups]
	dict set data duplicateGames $count
	dict set data largestGroup $largest
}

proc CollectMaintenanceData {file variant {scan 1}} {
	set rows [::scidb::db::ecoStats $file $variant]
	set deleted [lindex [::scidb::db::get stats $file] 0]
	set active [::scidb::db::count games $file $variant]
	set total [::scidb::db::count total $file]
	if {[::scidb::db::get compact? $file $variant]} {
		set compact $mc::CompactionNeeded
	} else {
		set compact $mc::CompactionNotNeeded
	}

	set topEco "?"
	set topTotal 0
	foreach row $rows {
		lassign $row eco totalEco
		if {$totalEco > $topTotal} {
			set topTotal $totalEco
			set topEco $eco
		}
	}
	if {$topTotal > 0} {
		set topEco "$topEco ($topTotal)"
	} else {
		set topEco $mc::NoOpeningsFound
	}

	set data [dict create \
		file $file \
		variant $variant \
		rows $rows \
		deleted $deleted \
		active $active \
		total $total \
		openings [llength $rows] \
		topEco $topEco \
		compact $compact]
	SetDuplicateCounts data {}
	if {$scan} { SetDuplicateCounts data [::scidb::db::findDuplicates $file $variant] }
	return $data
}


proc OpenMaintenanceReport {parent file variant {tab overview}} {
	variable ReportData

	set dlg [MaintenanceDialogName $file]
	set isNew [expr {![winfo exists $dlg]}]
	set resetEcoView 0
	set oldVariant {}

	if {!$isNew && [info exists ReportData($dlg,ecoView)]} {
		if {[info exists ReportData($dlg,variant)]} {
			set oldVariant $ReportData($dlg,variant)
		}
		if {![info exists ReportData($dlg,variant)] || $ReportData($dlg,variant) ne $variant} {
			set resetEcoView 1
		}
	}

	if {$isNew} {
		toplevel $dlg -class Scidb
		wm transient $dlg [winfo toplevel $parent]
		wm protocol $dlg WM_DELETE_WINDOW [list destroy $dlg]
		wm resizable $dlg true true

		set actions [ttk::frame $dlg.actions]
		pack $actions -side top -fill x -padx 6 -pady {6 2}

		ttk::button $actions.names -text $mc::FixPlayerNames \
			-command [list ::playerdata::fixNames $dlg $file]
		pack $actions.names -side left -padx 4
		ttk::button $actions.duplicates -text $mc::ReviewDuplicates \
			-command [namespace code [list SelectMaintenanceTab $dlg duplicates]]
		ttk::button $actions.compact -text $mc::CompactNow \
			-command [namespace code [list CompactReportDatabase $dlg]]
		ttk::button $actions.convert -text $mc::ConvertDatabase \
			-command [namespace code [list ConvertReportDatabase $dlg]]
		ttk::button $actions.copy -text $mc::CopySummary \
			-command [namespace code [list CopyMaintenanceSummary $dlg]]
		ttk::button $actions.refresh -text $mc::Refresh \
			-command [namespace code [list RefreshMaintenanceReport $dlg]]
		ttk::button $actions.close -text $mc::Close -command [list destroy $dlg]
		pack $actions.duplicates -side left -padx {0 4}
		pack $actions.compact -side left -padx 4
		pack $actions.convert -side left -padx 4
		pack $actions.copy -side left -padx 4
		pack $actions.refresh -side left -padx 4
		pack $actions.close -side right

		set nb [ttk::notebook $dlg.nb -takefocus 1]
		::ttk::notebook::enableTraversal $nb
		pack $nb -fill both -expand yes -padx 6 -pady 6

		set overview [ttk::frame $nb.overview]
		set duplicates [ttk::frame $nb.duplicates]
		set openings [ttk::frame $nb.openings]
		$nb add $overview -text $mc::MaintenanceOverview
		$nb add $duplicates -text $mc::MaintenanceDuplicates
		$nb add $openings -text $mc::MaintenanceOpenings
		bind $nb <<NotebookTabChanged>> [namespace code [list ResumeDuplicateRows $dlg]]

		BuildAutomation $dlg $file

		set summary [ttk::labelframe $overview.summary -text $mc::MaintenanceOverview]
		pack $summary -fill x -expand no -padx 2 -pady 2
		foreach {key label row} [list \
			total $mc::EcoColTotal 0 \
			deleted $mc::DeletedGames 1 \
			groups $mc::DuplicateGroups 2 \
			dupgames $mc::DuplicateGames 3 \
			largest $mc::LargestGroup 4 \
			openings $mc::OpeningsCovered 5 \
			topEco $mc::TopOpening 6 \
			compact $mc::CompactionStatus 7] {
			ttk::label $summary.l_$key -text $label
			ttk::label $summary.v_$key -anchor w
			grid $summary.l_$key -row $row -column 0 -sticky w -padx 6 -pady 2
			grid $summary.v_$key -row $row -column 1 -sticky ew -padx 6 -pady 2
		}
		grid columnconfigure $summary 1 -weight 1

		set dupSummary [ttk::label $duplicates.summary -anchor w]
		pack $dupSummary -side top -fill x -padx 2 -pady {2 4}

		set dupBody [ttk::frame $duplicates.body]
		pack $dupBody -side top -fill both -expand yes
		set dupTv [ttk::treeview $dupBody.tv \
			-columns {index size games} \
			-displaycolumns {size games} \
			-show {tree headings} \
			-selectmode extended \
			-yscrollcommand [list $dupBody.vsb set]]
		$dupTv heading #0 -text "Group"
		$dupTv column index -width 0 -stretch 0
		$dupTv heading size -text $mc::DuplicateColSize -anchor e
		$dupTv heading games -text $mc::DuplicateColGames -anchor w
		$dupTv column #0 -width 240
		$dupTv column size -width 70 -anchor e
		$dupTv column games -width 280 -anchor w
		ttk::scrollbar $dupBody.vsb -orient vertical -command [list $dupTv yview]
		grid $dupTv -row 0 -column 0 -sticky nsew
		grid $dupBody.vsb -row 0 -column 1 -sticky ns
		grid rowconfigure $dupBody 0 -weight 1
		grid columnconfigure $dupBody 0 -weight 1

		set dupButtons [ttk::frame $duplicates.buttons]
		pack $dupButtons -side bottom -fill x -pady {4 0}
		ttk::button $dupButtons.browse -text $::browser::mc::BrowseGame
		ttk::button $dupButtons.select -text $mc::SelectExtraGames \
			-command [namespace code [list SelectDuplicateExtras $dupTv]]
		ttk::button $dupButtons.mark -text $mc::MarkDeleted
		pack $dupButtons.browse -side left -padx {0 4}
		pack $dupButtons.select -side left -padx {0 4}
		pack $dupButtons.mark -side left
		if {[llength [info commands ::ai::duplicate::reviewGroup]]} {
			ttk::button $dupButtons.check -text $mc::CheckDuplicateGroup
			ttk::label $dupButtons.verdict -anchor w
			pack $dupButtons.check -side left -padx {8 4}
			pack $dupButtons.verdict -side left -padx {4 0} -fill x -expand yes
		}

		set ecoSummary [ttk::label $openings.summary -anchor w]
		pack $ecoSummary -side top -fill x -padx 2 -pady {2 4}

		set ecoButtons [ttk::frame $openings.buttons]
		pack $ecoButtons -side bottom -fill x -pady {4 0}
		ttk::button $ecoButtons.switcher -text $mc::RepertoireOpenInSwitcher \
			-command [namespace code [list OpenMaintenanceEcoInSwitcher $dlg]]
		ttk::button $ecoButtons.savews -text $mc::SaveWorkingSet \
			-command [namespace code [list SaveMaintenanceEcoWorkingSet $dlg]]
		pack $ecoButtons.switcher -side left -padx {0 4}
		pack $ecoButtons.savews -side left

		set ecoBody [ttk::frame $openings.body]
		pack $ecoBody -side top -fill both -expand yes
		set ecoTv [ttk::treeview $ecoBody.tv \
			-columns {eco total white draw black whitepct drawpct blackpct trend} \
			-displaycolumns {eco total white draw black whitepct drawpct blackpct trend} \
			-show headings \
			-selectmode browse \
			-yscrollcommand [list $ecoBody.vsb set]]
		foreach {col label anchor width} [list \
			eco $mc::EcoColEco w 70 \
			total $mc::EcoColTotal e 70 \
			white $mc::EcoColWhite e 70 \
			draw $mc::EcoColDraw e 70 \
			black $mc::EcoColBlack e 70 \
			whitepct $mc::EcoColWhitePct e 75 \
			drawpct $mc::EcoColDrawPct e 75 \
			blackpct $mc::EcoColBlackPct e 75 \
			trend $mc::EcoColTrend w 120] {
			$ecoTv heading $col -text $label -anchor $anchor \
				-command [namespace code [list SortMaintenanceEco $dlg $col]]
			$ecoTv column $col -width $width -anchor $anchor
		}
		ttk::scrollbar $ecoBody.vsb -orient vertical -command [list $ecoTv yview]
		grid $ecoTv -row 0 -column 0 -sticky nsew
		grid $ecoBody.vsb -row 0 -column 1 -sticky ns
		grid rowconfigure $ecoBody 0 -weight 1
		grid columnconfigure $ecoBody 0 -weight 1

		set ReportData($dlg,nb) $nb
		set ReportData($dlg,dupTv) $dupTv
		set ReportData($dlg,ecoTv) $ecoTv
		set ReportData($dlg,ecoView) \
			[::scidb::view::new $file $variant unused unused unused unused master slave]
		set ReportData($dlg,ecoSortColumn) total
		set ReportData($dlg,ecoSortDirection) decreasing
		bind $ecoTv <Double-1> [namespace code [list OpenMaintenanceEcoInSwitcher $dlg]]
		bind $ecoTv <Return> [namespace code [list OpenMaintenanceEcoInSwitcher $dlg]]
		bind $dlg <Destroy> [namespace code [list CloseMaintenanceReport %W]]
	}

	set ReportData($dlg,file) $file
	set ReportData($dlg,variant) $variant
	if {$resetEcoView} {
		catch {
			::scidb::view::close \
				$file \
				$oldVariant \
				$ReportData($dlg,ecoView)
		}
		set ReportData($dlg,ecoView) \
			[::scidb::view::new $file $variant unused unused unused unused master slave]
	}
	$dlg.nb.duplicates.buttons.browse configure \
		-command [namespace code [list BrowseDuplicateSelection $ReportData($dlg,dupTv) $file $variant]]
	$dlg.nb.duplicates.buttons.mark configure \
		-command [namespace code [list MarkDuplicates $ReportData($dlg,dupTv) $file $variant]]
	if {[winfo exists $dlg.nb.duplicates.buttons.check]} {
		$dlg.nb.duplicates.buttons.check configure \
			-command [namespace code [list CheckDuplicateGroup \
				$ReportData($dlg,dupTv) $file $variant $dlg.nb.duplicates.buttons.verdict]]
	}
	bind $ReportData($dlg,dupTv) <Double-1> \
		[namespace code [list BrowseDuplicateSelection $ReportData($dlg,dupTv) $file $variant]]
	bind $ReportData($dlg,dupTv) <Return> \
		[namespace code [list BrowseDuplicateSelection $ReportData($dlg,dupTv) $file $variant]]

	RefreshMaintenanceReport $dlg
	SelectMaintenanceTab $dlg $tab

	wm title $dlg [format $mc::MaintenanceReportTitle [::util::databaseName $file]]
	if {$isNew} {
		::util::place $dlg -parent $parent -position center
		wm deiconify $dlg
		focus $ReportData($dlg,nb)
	} else {
		raise $dlg
	}
	return $dlg
}


proc CloseMaintenanceReport {dlg} {
	variable ReportData

	if {![string match .maintenance_* $dlg]} { return }
	foreach job {scan copy} { CloseMaintenanceWorker $dlg $job }
	if {[info exists ReportData($dlg,fill)]} { after cancel $ReportData($dlg,fill) }
	if {[info exists ReportData($dlg,ecoView)]} {
		catch {
			::scidb::view::close \
				$ReportData($dlg,file) \
				$ReportData($dlg,variant) \
				$ReportData($dlg,ecoView)
		}
	}
	foreach key [array names ReportData $dlg,*] {
		unset ReportData($key)
	}
}


proc SelectMaintenanceTab {dlg tab} {
	variable ReportData

	set nb $ReportData($dlg,nb)
	switch -- $tab {
		automate { $nb select $nb.automate }
		duplicates	{ $nb select $nb.duplicates }
		openings		{ $nb select $nb.openings }
		default		{ $nb select $nb.overview }
	}
}


proc FormatPercent {value total} {
	if {$total <= 0} { return "0.0" }
	return [format %.1f [expr {100.0*$value/double($total)}]]
}


proc EcoTrend {white draws black} {
	if {$white > $draws && $white > $black} { return $mc::WhiteTrend }
	if {$black > $white && $black > $draws} { return $mc::BlackTrend }
	if {$draws > $white && $draws > $black} { return $mc::DrawTrend }
	return $mc::BalancedTrend
}


proc MaintenanceSummaryText {data} {
	return [join [list \
		"[::locale::formatNumber [dict get $data total]] $mc::EcoColTotal" \
		"[::locale::formatNumber [dict get $data deleted]] $mc::DeletedGames" \
		"[::locale::formatNumber [dict get $data duplicateGroups]] $mc::DuplicateGroups" \
		"[::locale::formatNumber [dict get $data duplicateGames]] $mc::DuplicateGames" \
		"$mc::TopOpening: [dict get $data topEco]" \
		"$mc::CompactionStatus: [dict get $data compact]"] "\n"]
}


proc CopyMaintenanceSummary {dlg} {
	variable ReportData
	clipboard clear
	clipboard append [MaintenanceSummaryText $ReportData($dlg,data)]
}


proc CompactReportDatabase {dlg} {
	variable ReportData
	Compact $dlg $ReportData($dlg,file)
	after idle [namespace code [list RefreshMaintenanceReport $dlg]]
}


proc ConvertReportDatabase {dlg} {
	variable ReportData
	ConvertDatabase $dlg $ReportData($dlg,file) $ReportData($dlg,variant)
}


proc ConvertDatabase {parent file variant {format ""}} {
	variable mc

	if {[::scidb::db::get unsaved? $file]} {
		::dialog::error -parent $parent -message $mc::UnsavedFiles
		return
	}

	set title $mc::ConvertTitle
	set format [string tolower $format]
	if {$format ni {"" sci cbh}} {
		::dialog::error -parent $parent -title $title -message "Unknown conversion format '$format'."
		return
	}
	if {$format eq "sci"} {
		set filetypes [list [list $mc::ScidbBases {.sci}]]
	} elseif {$format eq "cbh"} {
		set filetypes [list [list $::menu::mc::ChessBaseBases {.cbh}]]
	} else {
		set filetypes [list \
			[list $mc::ScidbBases {.sci}] \
			[list $::menu::mc::ChessBaseBases {.cbh}] \
		]
	}
	set dstFile [::dialog::saveFile \
		-parent $parent \
		-class database \
		-filetypes $filetypes \
		-geometry last \
		-defaultextension .sci \
		-title $title \
		-customicon $::icon::16x16::filetypeArchive]
	if {[llength $dstFile] == 0} { return }
	lassign $dstFile dst dstEncoding

	set ext [::util::fileExtension $dst]
	if {$format eq "sci" && $ext ne ".sci"} {
		::dialog::error -parent $parent -title $title -message "Choose a Scidb (.sci) destination for a SCDB conversion."
		return
	}
	if {$format eq "cbh" && $ext ne ".cbh"} {
		::dialog::error -parent $parent -title $title -message "Choose a ChessBase (.cbh) destination for a CBH conversion."
		return
	}

	# docs/formats/SCI_CORRESPONDENCE_FORMAT.md §3: SCI databases default to
	# v96 (native correspondence clock storage); offer legacy v95 explicitly.
	# The choice only applies to an SCI destination.
	set version 96
	if {$ext eq ".sci"} {
		set reply [::dialog::question -parent $parent -message $mc::ConvertQuestion -default no]
		if {$reply eq "yes"} { set version 95 }
	}

	if {[file exists $dst]} {
		::dialog::error -parent $parent -title $title \
			-message [format $mc::DatabaseAlreadyOpen [::util::databaseName $dst]]
		return
	}

	# Re-encoding games into CBH is not supported yet: only a raw copy from
	# another ChessBase database can be written. Tell the user before the
	# copy starts instead of failing halfway through.
	if {$ext eq ".cbh" && [::scidb::db::get codec $file $variant] ne "cbh"} {
		::dialog::error -parent $parent -title $title \
			-message "Only ChessBase (.cbh) databases can be copied into a .cbh database.\n\nChoose a Scidb (.sci) destination for other formats."
		return
	}

	if {$version != 96} { ::scidb::db::setcreationversion $version }
	try {
		::scidb::db::new $dst $variant [::application::database::lookupType Unspecific]
		::scidb::db::attach $dst $dst
	} finally {
		# restore the default creation version even if db::new fails
		if {$version != 96} { ::scidb::db::setcreationversion 96 }
	}

	# The copy takes a progress and a log callback (7 arguments); called
	# with 3 it always failed, so every conversion aborted.
	set copyResult {}
	set cmd [list ::scidb::db::copy $file $dst {}]
	set progressOpts [list -message $mc::ConvertTitle -interrupt yes]
	set cmd [list ::progress::start $parent $cmd [list [namespace current]::LogConvert {}] $progressOpts 0]
	set rc [catch { ::util::catchException $cmd copyResult } err opts]
	::progress::close
	if {$rc != 0} {
		::log::error $::import::mc::AbortedDueToInternalError
		::dialog::error -parent $parent -title $title -message $err
		catch { ::scidb::db::close $dst }
		return
	}
	if {$err != 0} {
		# catchException reported the I/O error itself (it returns 2)
		::log::error $::import::mc::AbortedDueToIoError
		catch { ::scidb::db::close $dst }
		return
	}
	lassign $copyResult total illegal accepted rejected

	# save takes a progress callback too
	set cmd [list ::progress::start $parent [list ::scidb::db::save $dst] {} {} 1]
	set rc [catch { ::util::catchException $cmd } err opts]
	::progress::close
	if {$rc != 0 || $err != 0} {
		::log::error $::import::mc::AbortedDueToIoError
		if {$rc != 0} { ::dialog::error -parent $parent -title $title -message $err }
		catch { ::scidb::db::close $dst }
		return
	}

	::scidb::db::close $dst

	::dialog::info -parent $parent -title $mc::ConvertTitle \
		-message [format $mc::ConvertDone $total [::util::databaseName $dst]]
}


proc LogConvert {sink arguments} {
	lassign $arguments type code gameNo
	set var [string toupper $type 0 0]
	append line $::import::mc::GameNumber " " [::locale::formatNumber $gameNo] ": "
	append line [set ::import::mc::${var}($code)]
	::log::${type} $line
}


proc MaintenanceScanError {dlg msg} {
	$dlg.nb.duplicates.summary configure -text $msg
	foreach field {groups dupgames largest} {
		$dlg.nb.overview.summary.v_$field configure -text "Scan unavailable"
	}
}

proc RefreshMaintenanceReport {dlg} {
	variable ReportData

	if {![winfo exists $dlg]} { return }

	set file $ReportData($dlg,file)
	set variant $ReportData($dlg,variant)
	CloseMaintenanceWorker $dlg scan
	set ReportData($dlg,stamp) [MaintenanceStamp $dlg]
	set async [expr {[::scidb::db::count games $file $variant] >= 1000
		&& [file isfile $file] && ![::scidb::db::get unsaved? $file]}]
	set ReportData($dlg,data) [CollectMaintenanceData $file $variant [expr {!$async}]]
	PopulateMaintenanceReport $dlg
	if {$async} {
		foreach field {groups dupgames largest} {
			$dlg.nb.overview.summary.v_$field configure -text "Scanning…"
		}
		$dlg.actions.copy configure -state disabled
		$dlg.nb.duplicates.summary configure -text "Scanning games in the background…"
		if {[catch {MaintenanceWorker $dlg scan {} scan $variant encoding [::scidb::db::get usedencoding $file]} msg]} {
			MaintenanceScanError $dlg $msg
		}
	}
}


proc PopulateMaintenanceReport {dlg {scanComplete 0}} {
	variable ReportData

	set data $ReportData($dlg,data)
	set dupTv $ReportData($dlg,dupTv)

	$dlg.nb.overview.summary.v_total configure \
		-text [::locale::formatNumber [dict get $data total]]
	$dlg.nb.overview.summary.v_deleted configure \
		-text [::locale::formatNumber [dict get $data deleted]]
	$dlg.nb.overview.summary.v_groups configure \
		-text [::locale::formatNumber [dict get $data duplicateGroups]]
	$dlg.nb.overview.summary.v_dupgames configure \
		-text [::locale::formatNumber [dict get $data duplicateGames]]
	$dlg.nb.overview.summary.v_largest configure \
		-text [::locale::formatNumber [dict get $data largestGroup]]
	$dlg.nb.overview.summary.v_openings configure \
		-text [::locale::formatNumber [dict get $data openings]]
	$dlg.nb.overview.summary.v_topEco configure -text [dict get $data topEco]
	$dlg.nb.overview.summary.v_compact configure -text [dict get $data compact]

	$dlg.nb.duplicates.summary configure -text [format $mc::DuplicateSummary \
		[::locale::formatNumber [dict get $data duplicateGroups]] \
		[::locale::formatNumber [dict get $data duplicateGames]]]

	$dupTv delete [$dupTv children {}]
	$dlg.actions.copy configure -state normal
	if {[info exists ReportData($dlg,fill)]} { after cancel $ReportData($dlg,fill) }
	unset -nocomplain ReportData($dlg,resume)
	FillDuplicateRows $dlg 0 0

	# Preserve a selection made while the background scan was running.
	if {!$scanComplete} { SortMaintenanceEco $dlg $ReportData($dlg,ecoSortColumn) 1 }

	set writable [expr {![::scidb::db::get readonly? $ReportData($dlg,file)]}]
	set state [expr {$writable && [dict get $data deleted] > 0 ? "normal" : "disabled"}]
	$dlg.actions.compact configure -state $state
	set state [expr {[dict get $data duplicateGroups] > 0 ? "normal" : "disabled"}]
	$dlg.actions.duplicates configure -state $state
	$dlg.nb.duplicates.buttons.browse configure -state $state
	if {$state eq "disabled" || [info exists ReportData($dlg,fill)] || [info exists ReportData($dlg,resume)]} {
		foreach button {select mark check} {
			if {[winfo exists $dlg.nb.duplicates.buttons.$button]} {
				$dlg.nb.duplicates.buttons.$button configure -state disabled
			}
		}
	}
	set state [expr {[llength [dict get $data rows]] > 0 ? "normal" : "disabled"}]
	$dlg.nb.openings.buttons.switcher configure -state $state
	$dlg.nb.openings.buttons.savews configure -state $state
}


proc ResumeDuplicateRows {dlg} {
	variable ReportData
	if {[info exists ReportData($dlg,resume)] && [$dlg.nb select] eq "$dlg.nb.duplicates"} {
		set cursor $ReportData($dlg,resume)
		unset ReportData($dlg,resume)
		FillDuplicateRows $dlg {*}$cursor
	}
}

# Bound tree work even for a single enormous group. Keep bulk actions
# unavailable until every row in the selection has been materialised.
proc FillDuplicateRows {dlg g offset {gid {}}} {
	variable ReportData
	unset -nocomplain ReportData($dlg,fill)
	set groups [dict get $ReportData($dlg,data) groups]
	if {![llength $groups]} { return }
	if {[dict get $ReportData($dlg,data) duplicateGames] > 2000 && [$dlg.nb select] ne "$dlg.nb.duplicates"} {
		set ReportData($dlg,resume) [list $g $offset $gid]
		return
	}
	set tv $ReportData($dlg,dupTv)
	set budget 200
	set deadline [expr {[clock microseconds] + 4000}]
	while {$g < [llength $groups] && $budget > 0} {
		set group [lindex $groups $g]
		set n [llength $group]
		if {!$offset} {
			set labels [lmap i [lrange $group 0 11] {format "#%d" [expr {$i+1}]}]
			if {$n > 12} { lappend labels … }
			set gid [$tv insert {} end -text [format $mc::DuplicatesGroup [expr {$g+1}] $n] \
				-values [list {} $n [join $labels]] -open true]
		}
		while {$offset < $n && $budget > 0} {
			set number [expr {[lindex $group $offset]+1}]
			$tv insert $gid end -text "Game $number" -values [list $number {} "#$number"]
			incr offset
			incr budget -1
			if {($budget % 16) == 0 && [clock microseconds] >= $deadline} { set budget 0 }
		}
		if {$offset == $n} { incr g; set offset 0 }
	}
	if {$g < [llength $groups]} {
		set ReportData($dlg,fill) [after 1 [namespace code [list FillDuplicateRows $dlg $g $offset $gid]]]
		return
	}
	set buttons $dlg.nb.duplicates.buttons
	foreach name {select check mark} {
		if {![winfo exists $buttons.$name]} { continue }
		if {$name eq "mark" && [::scidb::db::get readonly? $ReportData($dlg,file)]} {
			$buttons.mark configure -state disabled
			continue
		}
		$buttons.$name configure -state normal
	}
}


proc SortMaintenanceEco {dlg column {preserveDirection 0}} {
	variable ReportData

	if {!$preserveDirection} {
		if {$ReportData($dlg,ecoSortColumn) eq $column} {
			set ReportData($dlg,ecoSortDirection) [expr {
				$ReportData($dlg,ecoSortDirection) eq "increasing" ? "decreasing" : "increasing"
			}]
		} else {
			set ReportData($dlg,ecoSortColumn) $column
			set ReportData($dlg,ecoSortDirection) [expr {$column eq "eco" || $column eq "trend" ? "increasing" : "decreasing"}]
		}
	}

	set rows [dict get $ReportData($dlg,data) rows]
	set cooked {}
	foreach row $rows {
		lassign $row eco total white draws black
		set whitePct [FormatPercent $white $total]
		set drawPct [FormatPercent $draws $total]
		set blackPct [FormatPercent $black $total]
		set trend [EcoTrend $white $draws $black]
		lappend cooked [list \
			eco $eco \
			total $total \
			white $white \
			draw $draws \
			black $black \
			whitepct $whitePct \
			drawpct $drawPct \
			blackpct $blackPct \
			trend $trend]
	}

	set numericColumns {total white draw black whitepct drawpct blackpct}
	if {$column in $numericColumns} {
		set option [expr {$ReportData($dlg,ecoSortDirection) eq "increasing" ? "-increasing" : "-decreasing"}]
		set cooked [lsort $option -real -index [expr {[lsearch {eco total white draw black whitepct drawpct blackpct trend} $column]*2 + 1}] $cooked]
	} else {
		set option [expr {$ReportData($dlg,ecoSortDirection) eq "increasing" ? "-increasing" : "-decreasing"}]
		set cooked [lsort $option -dictionary -index [expr {[lsearch {eco total white draw black whitepct drawpct blackpct trend} $column]*2 + 1}] $cooked]
	}

	set ecoTv $ReportData($dlg,ecoTv)
	$ecoTv delete [$ecoTv children {}]
	foreach row $cooked {
		array set item $row
		$ecoTv insert {} end -values [list \
			$item(eco) $item(total) $item(white) $item(draw) $item(black) \
			$item(whitepct) $item(drawpct) $item(blackpct) $item(trend)]
	}

	if {[llength $cooked] > 0} {
		set top [lindex $cooked 0]
		array set item $top
		$dlg.nb.openings.summary configure -text "$mc::TopOpening: $item(eco) ($item(total))"
	} else {
		$dlg.nb.openings.summary configure -text $mc::NoOpeningsFound
	}
}


proc SelectDuplicateExtras {tv} {
	set selected {}
	foreach group [$tv children {}] {
		lappend selected {*}[lrange [$tv children $group] 1 end]
	}
	$tv selection set $selected
}


proc BrowseDuplicateSelection {tv file variant} {
	set selected [$tv selection]
	if {[llength $selected] == 0} {
		set focus [$tv focus]
		if {[string length $focus]} {
			set selected [list $focus]
		}
	}
	if {[llength $selected] == 0} { return }

	set item [lindex $selected 0]
	if {[$tv parent $item] eq {}} {
		set children [$tv children $item]
		if {[llength $children] == 0} { return }
		set item [lindex $children 0]
	}

	set index [lindex [$tv item $item -values] 0]
	if {$index eq {}} { return }
	::game::new $tv -base $file -variant $variant -number [expr {$index - 1}]
}


# Audit A5: the first game of the selected duplicate group against each other
# one, labelled same / different / unsure by ::ai::duplicate. Advice only: it
# never marks, merges or deletes anything.
proc CheckDuplicateGroup {tv file variant label} {
	set item [lindex [$tv selection] 0]
	if {$item eq {}} { set item [$tv focus] }
	if {$item eq {}} { return }
	if {[$tv parent $item] ne {}} { set item [$tv parent $item] }

	set numbers {}
	foreach child [$tv children $item] {
		set index [lindex [$tv item $child -values] 0]
		if {$index ne {}} { lappend numbers [expr {$index - 1}] }
	}
	if {[llength $numbers] < 2} { return }

	$label configure -text "..."
	::ai::duplicate::reviewGroup $file $variant $numbers \
		[namespace code [list ShowDuplicateVerdicts $label]]
}


proc ShowDuplicateVerdicts {label results} {
	variable mc

	if {![winfo exists $label]} { return }
	set parts {}
	foreach r $results {
		lassign $r number verdict source
		lappend parts [format $mc::DuplicateVerdict [expr {$number + 1}] \
			[::ai::duplicate::describe $verdict]]
	}
	$label configure -text [join $parts "; "]
}


} ;# namespace database
} ;# namespace application

# vi:set ts=3 sw=3:
