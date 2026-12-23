# ======================================================================
# ::migrate -- ChessBase / PGN / Scid Folder Migration Wizard &
# Weekly Master Reference Database (TWIC) Auto-Sync.
#
# Lowers switching friction for players migrating from ChessBase, Scid,
# or folders of PGNs, and keeps a local Master Reference database
# automatically up to date with weekly TWIC issues.
#
# Public API:
#   ::migrate::open $parent ?-dir DIR?
#   ::migrate::close
#   ::migrate::scanFolder $dir ?maxDepth?
#   ::migrate::classifyFile $path
#   ::migrate::migrateFiles $parent $files $mode $destDir ?mergeName?
#   ::migrate::issuesToFetch $availableIssues $lastIssue ?defaultCount? ?maxCount?
#   ::migrate::updateMasterDb $parent ?doneCmd? ?statusCmd?
#   ::migrate::updateMasterFromAssistant
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-migrate
}

package require Tcl 8.5

namespace eval migrate {

namespace eval mc {
	set Title			"Migrate ChessBase & PGN Databases"
	set Subtitle		"Scan a folder for ChessBase (.cbh/.cbv), Scid (.si4/.si3/.sci), or PGN files and bring them into Chesswiz."
	set FolderLabel		"Source folder:"
	set BrowseBtn		"Browse\u2026"
	set ScanBtn			"Scan Folder"
	set ModeMerge		"Merge selected files into one Chesswiz database:"
	set ModeSeparate	"Convert / open each selected database separately in:"
	set StartBtn		"Migrate Selected"
	set CloseBtn		"Close"
	set SelectAll		"Select All"
	set SelectNone		"Select None"
	set EmptyScan		"Choose a folder and click Scan Folder to discover your databases."
	set NoneFound		"No supported chess database files (.cbh, .cbv, .si4, .si3, .sci, .pgn) found in that folder."
}

array set Options {
	lastSourceDir		""
	lastTwicIssue		0
	lastMasterSyncEpoch	0
	defaultTwicIssues	2
}

array set Priv {
	dialog		{}
	sourceDir	""
	destDir		""
	mode		merge
	mergeName	"Imported games.sci"
	files		{}
	checked		{}
	running		0
}

} ;# namespace migrate


# ----------------------------------------------------------------------
# Pure, UI-free helpers (covered by unit tests without Tk or network).
# ----------------------------------------------------------------------

proc ::migrate::FormatSize {bytes} {
	if {$bytes >= 1048576} {
		return [format "%.1f MB" [expr {$bytes / 1048576.0}]]
	}
	if {$bytes >= 1024} {
		return [format "%.0f KB" [expr {$bytes / 1024.0}]]
	}
	return "${bytes} B"
}


# Classify a file path into a supported chess database descriptor dict, or {}.
proc ::migrate::classifyFile {path} {
	set tail [file tail $path]
	set low  [string tolower $tail]
	if {[string match "*.pgn.gz" $low]} {
		set ext ".pgn.gz"
		set kind "PGN (gzip)"
	} else {
		set ext [string tolower [file extension $tail]]
		switch -- $ext {
			.cbh { set kind "ChessBase" }
			.cbv { set kind "ChessBase Archive" }
			.si4 { set kind "Scid 4" }
			.si3 { set kind "Scid 3" }
			.sci { set kind "Chesswiz / Scidb" }
			.pgn { set kind "PGN" }
			default { return {} }
		}
	}
	set sz 0
	catch { set sz [file size $path] }
	return [dict create \
		path      [file normalize $path] \
		name      $tail \
		ext       $ext \
		kind      $kind \
		sizeBytes $sz \
		sizeLabel [FormatSize $sz]]
}


# Recursively scan $dir (up to $maxDepth levels) for supported chess databases.
proc ::migrate::scanFolder {dir {maxDepth 4}} {
	if {$dir eq "" || ![file isdirectory $dir]} { return {} }
	set found {}
	ScanWalk [file normalize $dir] 0 $maxDepth found
	return [lsort -command [namespace current]::CompareEntries $found]
}


proc ::migrate::ScanWalk {dir depth maxDepth outVar} {
	upvar 1 $outVar found
	if {$depth > $maxDepth} { return }
	set entries [lsort [glob -nocomplain -directory $dir *]]
	foreach p $entries {
		if {[file isdirectory $p]} {
			set base [file tail $p]
			if {[string index $base 0] eq "."} { continue }
			ScanWalk $p [expr {$depth + 1}] $maxDepth found
		} elseif {[file isfile $p]} {
			set info [classifyFile $p]
			if {[dict size $info]} { lappend found $info }
		}
	}
}


proc ::migrate::CompareEntries {a b} {
	return [string compare -nocase [dict get $a path] [dict get $b path]]
}


# Compute how many newest TWIC issues should be fetched given available issue
# numbers (newest first) and the previously synced issue number.
proc ::migrate::issuesToFetch {availableIssues lastIssue {defaultCount 2} {maxCount 12}} {
	if {![llength $availableIssues]} { return 0 }
	if {![string is integer -strict $lastIssue] || $lastIssue <= 0} {
		set n [expr {min($defaultCount, [llength $availableIssues])}]
		return [expr {min($n, $maxCount)}]
	}
	set newer 0
	foreach num $availableIssues {
		if {[string is integer -strict $num] && $num > $lastIssue} {
			incr newer
		}
	}
	return [expr {min($newer, $maxCount)}]
}


proc ::migrate::DefaultDestDir {} {
	if {[llength [info commands ::application::onboarding::defaultDatabasesDir]]} {
		return [::application::onboarding::defaultDatabasesDir]
	}
	if {[info exists ::scidb::dir::home] && $::scidb::dir::home ne ""} {
		return [file join $::scidb::dir::home databases]
	}
	return [file join [pwd] databases]
}


# ----------------------------------------------------------------------
# Batch migration engine (works headlessly in tests and live in UI).
# ----------------------------------------------------------------------

proc ::migrate::BaseCount {base} {
	if {$base eq "" || [llength [info commands ::scidb::db::count]] == 0} { return 0 }
	if {[catch { ::scidb::db::count games $base Normal } n] || ![string is integer -strict $n]} {
		return 0
	}
	return $n
}


proc ::migrate::EnsureBase {parent path} {
	if {[llength [info commands ::application::onboarding::ensureDatabase]]} {
		return [::application::onboarding::ensureDatabase $parent $path]
	}
	set path [file normalize $path]
	file mkdir [file dirname $path]
	if {[file exists $path]} {
		::application::database::openBase $parent $path no -readonly 0 -switchToBase 1 -progress 0
	} else {
		::application::database::newBase $parent Normal $path
	}
	return $path
}


# Migrate a list of file paths in $mode ("merge" or "separate") into $destDir.
# Returns dict: {ok 0|1 imported N failed N gamesAdded M bases {...} errors {...}}
proc ::migrate::migrateFiles {parent files mode destDir {mergeName "Imported games.sci"}} {
	if {![llength $files]} {
		return [dict create ok 0 imported 0 failed 0 gamesAdded 0 bases {} errors {"no files selected"}]
	}
	if {$destDir eq ""} { set destDir [DefaultDestDir] }
	file mkdir $destDir

	set imported 0
	set failed 0
	set gamesAdded 0
	set bases {}
	set errors {}

	if {$mode eq "merge"} {
		if {![string match -nocase "*.sci" $mergeName]} { append mergeName ".sci" }
		set target [file join $destDir $mergeName]
		if {[catch { set target [EnsureBase $parent $target] } err]} {
			return [dict create ok 0 imported 0 failed [llength $files] gamesAdded 0 bases {} errors [list $err]]
		}
		lappend bases $target
		set before [BaseCount $target]
		foreach f $files {
			set info [classifyFile $f]
			set ext [expr {[dict exists $info ext] ? [dict get $info ext] : ""}]
			if {[catch { ImportOneInto $parent $target $f $ext } err]} {
				incr failed
				lappend errors "[file tail $f]: $err"
			} else {
				incr imported
			}
		}
		set after [BaseCount $target]
		set gamesAdded [expr {max(0, $after - $before)}]
		catch { ::application::database::refreshBase $target }
		catch { ::application::database::switchToBase $target }
	} else {
		foreach f $files {
			set info [classifyFile $f]
			set ext [expr {[dict exists $info ext] ? [dict get $info ext] : ""}]
			if {$ext eq ".sci"} {
				if {[catch {
					::application::database::openBase $parent $f no -readonly 0 -switchToBase 1 -progress 0
				} err]} {
					incr failed
					lappend errors "[file tail $f]: $err"
				} else {
					incr imported
					lappend bases [file normalize $f]
				}
				continue
			}
			set stem [file rootname [file tail $f]]
			if {[string match -nocase "*.pgn" $stem]} { set stem [file rootname $stem] }
			set target [file join $destDir "${stem}.sci"]
			if {[catch {
				set target [EnsureBase $parent $target]
				set before [BaseCount $target]
				ImportOneInto $parent $target $f $ext
				set after [BaseCount $target]
				incr gamesAdded [expr {max(0, $after - $before)}]
				catch { ::application::database::refreshBase $target }
				lappend bases $target
			} err]} {
				incr failed
				lappend errors "[file tail $f]: $err"
			} else {
				incr imported
			}
		}
	}

	return [dict create \
		ok         [expr {$imported > 0 && $failed == 0}] \
		imported   $imported \
		failed     $failed \
		gamesAdded $gamesAdded \
		bases      $bases \
		errors     $errors]
}


proc ::migrate::NoopProgress {args} { return 0 }
proc ::migrate::NoopLog {args} { return }


proc ::migrate::ImportOneInto {parent targetBase srcFile ext} {
	if {$ext in {.pgn .pgn.gz}} {
		::import::import $parent $targetBase [list $srcFile] "Migrate [file tail $srcFile]" utf-8
		return
	}
	# For .si4/.si3/.sci/.zip: ::import::import handles direct import.
	# For .cbh/.cbv (not accepted by ::scidb::db::import): open source read-only
	# and copy games into $targetBase via ::scidb::db::copy.
	if {[catch { ::import::import $parent $targetBase [list $srcFile] "Migrate [file tail $srcFile]" auto } err]} {
		if {[llength [info commands ::application::database::openBase]]} {
			set wasOpen 0
			catch { set wasOpen [::scidb::db::get open? $srcFile] }
			set opened $wasOpen
			if {!$wasOpen} {
				set opened [::application::database::openBase $parent $srcFile no -readonly 1 -switchToBase 0 -progress 0]
			}
			if {$opened} {
				set copyErr ""
				set copyRc [catch {
					::scidb::db::copy $srcFile $targetBase {} ::migrate::NoopProgress {} ::migrate::NoopLog {}
					::scidb::db::save $targetBase ::migrate::NoopProgress {}
				} copyErr]
				if {!$wasOpen} {
					catch { ::application::database::closeBase $srcFile }
				}
				if {$copyRc} {
					error $copyErr
				}
				return
			}
		}
		error $err
	}
}


# ----------------------------------------------------------------------
# Weekly Master Reference Database (TWIC) Auto-Sync.
# ----------------------------------------------------------------------

proc ::migrate::updateMasterDb {parent {doneCmd {}} {statusCmd {}}} {
	variable Options

	if {[llength [info commands ::application::onboarding::defaultMasterPath]]} {
		set mstPath [::application::onboarding::defaultMasterPath]
	} else {
		set mstPath [file join [DefaultDestDir] "Master games.sci"]
	}
	if {[catch { set mstPath [EnsureBase $parent $mstPath] } err]} {
		if {[llength $doneCmd]} {
			{*}$doneCmd [dict create ok 0 error "could not open Master games database: $err"]
		}
		return 0
	}
	set before [BaseCount $mstPath]
	set issues $Options(defaultTwicIssues)
	if {$Options(lastMasterSyncEpoch) > 0} {
		# Estimate weeks elapsed since last sync (min 1, max 12)
		set days [expr {([clock seconds] - $Options(lastMasterSyncEpoch)) / 86400}]
		set weeks [expr {max(1, min(12, ($days / 7) + 1))}]
		set issues $weeks
	}
	if {[llength $statusCmd]} {
		catch { {*}$statusCmd "Fetching latest $issues TWIC master issue(s) into [file tail $mstPath]\u2026" }
	}
	::application::download::run $mstPath \
		[dict create -source twic -issues $issues -statusCmd $statusCmd] \
		[namespace code [list OnMasterSyncDone $mstPath $before $issues $doneCmd]]
	return 1
}


proc ::migrate::OnMasterSyncDone {mstPath before issues doneCmd result} {
	variable Options
	set after [BaseCount $mstPath]
	set added [expr {max(0, $after - $before)}]
	if {[dict exists $result ok] && [dict get $result ok]} {
		set Options(lastMasterSyncEpoch) [clock seconds]
		set out [dict create ok 1 base $mstPath added $added total $after issues $issues]
	} else {
		set err [expr {[dict exists $result error] ? [dict get $result error] : "TWIC update failed"}]
		set out [dict create ok 0 base $mstPath added $added total $after error $err]
	}
	if {[llength $doneCmd]} { catch { {*}$doneCmd $out } }
}


proc ::migrate::updateMasterFromAssistant {} {
	updateMasterDb .application [namespace code OnAssistantMasterDone]
	return "Updating Master games.sci with the latest TWIC weekly master games\u2026"
}


proc ::migrate::OnAssistantMasterDone {res} {
	if {![llength [info commands ::application::assistant::Append]]} { return }
	if {[dict get $res ok]} {
		::application::assistant::Append assistant \
			"Master games updated: +[dict get $res added] games ([dict get $res total] total in [file tail [dict get $res base]])."
	} else {
		::application::assistant::Append error "Master database update failed: [dict get $res error]"
	}
}


# ----------------------------------------------------------------------
# Migration Wizard UI.
# ----------------------------------------------------------------------

proc ::migrate::open {parent args} {
	variable Options
	variable Priv
	variable mc

	package require Tk 8.5

	array set opts [list -dir $Options(lastSourceDir)]
	array set opts $args

	set dlg [winfo toplevel $parent].__migrate__
	if {[winfo exists $dlg]} {
		wm deiconify $dlg
		raise $dlg
		return $dlg
	}

	set Priv(dialog) $dlg
	set Priv(sourceDir) $opts(-dir)
	set Priv(destDir)   [DefaultDestDir]
	set Priv(files)     {}
	set Priv(checked)   {}

	toplevel $dlg -class Scidb
	wm title $dlg $mc::Title
	wm transient $dlg [winfo toplevel $parent]
	wm withdraw $dlg
	wm protocol $dlg WM_DELETE_WINDOW [namespace code close]
	bind $dlg <Escape> [namespace code close]

	set root [ttk::frame $dlg.root -padding {14 12}]
	pack $root -fill both -expand yes

	ttk::label $root.title -text $mc::Title -font {TkDefaultFont 13 bold}
	ttk::label $root.sub -text $mc::Subtitle -wraplength 600 -justify left
	pack $root.title -anchor w
	pack $root.sub -anchor w -pady {2 10}

	# Source folder row
	set src [ttk::frame $root.src]
	ttk::label $src.lbl -text $mc::FolderLabel
	ttk::entry $src.ent -width 40 -textvariable [namespace current]::Priv(sourceDir)
	ttk::button $src.br -text $mc::BrowseBtn -command [namespace code OnBrowse]
	ttk::button $src.sc -text $mc::ScanBtn   -command [namespace code OnScan]
	pack $src.lbl -side left -padx {0 6}
	pack $src.ent -side left -fill x -expand yes -padx {0 6}
	pack $src.br $src.sc -side left -padx {0 4}
	pack $src -fill x -pady {0 8}
	bind $src.ent <Return> [namespace code OnScan]

	# Discovered files treeview
	set tw [ttk::frame $root.tw]
	set tv [ttk::treeview $tw.tv -columns {use name kind size} -show headings -height 8]
	$tv heading use  -text "Use"
	$tv heading name -text "Database File"
	$tv heading kind -text "Format"
	$tv heading size -text "Size"
	$tv column use  -width 42  -anchor center -stretch 0
	$tv column name -width 260 -anchor w -stretch 1
	$tv column kind -width 145 -anchor w -stretch 0
	$tv column size -width 80  -anchor e -stretch 0
	ttk::scrollbar $tw.sb -orient vertical -command [list $tv yview]
	$tv configure -yscrollcommand [list $tw.sb set]
	pack $tv -side left -fill both -expand yes
	pack $tw.sb -side right -fill y
	pack $tw -fill both -expand yes
	set Priv(tree) $tv
	bind $tv <ButtonRelease-1> [namespace code { OnTreeClick %x %y }]

	set selr [ttk::frame $root.selr]
	ttk::button $selr.all -text $mc::SelectAll -command [namespace code { SetAllChecked 1 }]
	ttk::button $selr.non -text $mc::SelectNone -command [namespace code { SetAllChecked 0 }]
	pack $selr.all $selr.non -side left -padx {0 6}
	pack $selr -fill x -pady {6 8}

	# Destination mode
	set dst [ttk::labelframe $root.dst -text " Destination " -padding {10 8}]
	set m1 [ttk::frame $dst.m1]
	ttk::radiobutton $m1.rb -text $mc::ModeMerge -value merge -variable [namespace current]::Priv(mode)
	ttk::entry $m1.ent -width 24 -textvariable [namespace current]::Priv(mergeName)
	pack $m1.rb -side left -padx {0 6}
	pack $m1.ent -side left -fill x -expand yes
	pack $m1 -fill x -pady {0 4}

	set m2 [ttk::frame $dst.m2]
	ttk::radiobutton $m2.rb -text $mc::ModeSeparate -value separate -variable [namespace current]::Priv(mode)
	ttk::label $m2.dir -textvariable [namespace current]::Priv(destDir)
	pack $m2.rb -side left -padx {0 6}
	pack $m2.dir -side left
	pack $m2 -fill x
	pack $dst -fill x -pady {0 8}

	ttk::label $root.status -text $mc::EmptyScan -wraplength 600 -justify left
	pack $root.status -anchor w -fill x -pady {0 8}
	set Priv(statusLbl) $root.status

	set foot [ttk::frame $root.foot]
	ttk::button $foot.go  -text $mc::StartBtn -command [namespace code OnMigrate]
	ttk::button $foot.cls -text $mc::CloseBtn -command [namespace code close]
	pack $foot.cls -side right
	pack $foot.go  -side right -padx {0 8}
	pack $foot -fill x

	if {$Priv(sourceDir) ne "" && [file isdirectory $Priv(sourceDir)]} {
		OnScan
	}
	update idletasks
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
	wm deiconify $dlg
	return $dlg
}


proc ::migrate::OnBrowse {} {
	variable Priv
	set d [tk_chooseDirectory -parent $Priv(dialog) -title "Choose ChessBase / PGN Folder" -mustexist 1]
	if {$d ne ""} {
		set Priv(sourceDir) $d
		OnScan
	}
}


proc ::migrate::OnScan {} {
	variable Options
	variable Priv
	variable mc

	set dir [string trim $Priv(sourceDir)]
	if {$dir eq "" || ![file isdirectory $dir]} {
		$Priv(statusLbl) configure -text "Please choose a valid existing folder."
		return
	}
	set Options(lastSourceDir) $dir
	set Priv(files) [scanFolder $dir]
	set Priv(checked) {}
	$Priv(tree) delete [$Priv(tree) children {}]

	set i 0
	foreach info $Priv(files) {
		dict set Priv(checked) $i 1
		$Priv(tree) insert {} end -id "f$i" -values [list \
			"\u2611" \
			[dict get $info name] \
			[dict get $info kind] \
			[dict get $info sizeLabel]]
		incr i
	}
	if {$i == 0} {
		$Priv(statusLbl) configure -text $mc::NoneFound
	} else {
		$Priv(statusLbl) configure -text "Found $i database file(s). Click any row to toggle selection, then click Migrate Selected."
	}
}


proc ::migrate::OnTreeClick {x y} {
	variable Priv
	set iid [$Priv(tree) identify item $x $y]
	if {[regexp {^f(\d+)$} $iid -> idx]} {
		set cur [expr {[dict exists $Priv(checked) $idx] ? [dict get $Priv(checked) $idx] : 0}]
		set nxt [expr {!$cur}]
		dict set Priv(checked) $idx $nxt
		set vals [$Priv(tree) item $iid -values]
		lset vals 0 [expr {$nxt ? "\u2611" : "\u2610"}]
		$Priv(tree) item $iid -values $vals
	}
}


proc ::migrate::SetAllChecked {flag} {
	variable Priv
	for {set i 0} {$i < [llength $Priv(files)]} {incr i} {
		dict set Priv(checked) $i $flag
		set iid "f$i"
		if {[$Priv(tree) exists $iid]} {
			set vals [$Priv(tree) item $iid -values]
			lset vals 0 [expr {$flag ? "\u2611" : "\u2610"}]
			$Priv(tree) item $iid -values $vals
		}
	}
}


proc ::migrate::OnMigrate {} {
	variable Priv
	set chosen {}
	for {set i 0} {$i < [llength $Priv(files)]} {incr i} {
		if {[dict exists $Priv(checked) $i] && [dict get $Priv(checked) $i]} {
			lappend chosen [dict get [lindex $Priv(files) $i] path]
		}
	}
	if {![llength $chosen]} {
		$Priv(statusLbl) configure -text "Select at least one database file first."
		return
	}
	$Priv(statusLbl) configure -text "Migrating [llength $chosen] file(s)\u2026"
	update idletasks
	set res [migrateFiles $Priv(dialog) $chosen $Priv(mode) $Priv(destDir) $Priv(mergeName)]
	set msg "Done: migrated [dict get $res imported] file(s), [dict get $res gamesAdded] game(s) imported"
	if {[dict get $res failed] > 0} {
		append msg " ([dict get $res failed] skipped: [lindex [dict get $res errors] 0])"
	} else {
		append msg "."
	}
	if {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)] && [winfo exists $Priv(statusLbl)]} {
		$Priv(statusLbl) configure -text $msg
	}
}


proc ::migrate::close {} {
	variable Priv
	if {$Priv(dialog) ne "" && [winfo exists $Priv(dialog)]} {
		destroy $Priv(dialog)
	}
	set Priv(dialog) {}
}


proc ::migrate::WriteOptions {chan} {
	::options::writeItem $chan [namespace current]::Options
}

if {[llength [info commands ::options::hookWriter]]} {
	::options::hookWriter ::migrate::WriteOptions
}

# vi:set ts=3 sw=3:
