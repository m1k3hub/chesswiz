# ======================================================================
# Author : $Author$
# Version: $Revision: 1523 $
# Date   : $Date: 2018-09-17 08:11:58 -0400 (Mon, 17 Sep 2018) $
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
# Modified for Chesswiz, 2026; see docs/UPSTREAM.md
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

::util::source main-menu

namespace eval menu {
namespace eval mc {

set Theme							"Theme"
set Window							"&Window"
set MaximisePane					"&Maximise / Restore Pane"
set FocusZoom						"Focus &follows size"
set FocusZoomRatio				"Zoom &ratio"
set FocusZoomPinBoard			"&Pin board size"
set ColorScheme					"Color Scheme"
set CustomStyleMenu				"Chesswiz's Style Menu"
set DefaultStyleMenu				"Default Style Menu"
set OrdinaryMonitor				"Ordinary Monitor"
set HighQualityMonitor			"High Quality Monitor"
set RestartRequired				"A restart of the application is required before this change can be applied everyplace."

set AllScidbFiles					"All Chesswiz files"
set AllScidbBases					"All Chesswiz databases"
set HtmlFiles						"HTML documents"
set ScidBases						"Scid databases"
set ScidbBases						"Chesswiz databases"
set ChessBaseBases				"ChessBase databases"
set ScidbArchives					"Chesswiz archives"
set PGNFilesArchives				"PGN files/archives"
set PGNFiles						"PGN files"
set PGNFilesCompressed			"PGN files (compressed)"
set BPGNFilesArchives			"BPGN files/archives"
set BPGNFiles						"BPGN files"
set BPGNFilesCompressed			"BPGN files (compressed)"
set PGNArchives					"PGN archives"

set Language						"&Language"
set Toolbars						"&Toolbars"
set ShowLog							"&Show Log"
set AboutChesswiz						"&About Chesswiz"
set TipOfTheDay					"Tip of the &Day"
set Fullscreen						"&Full-Screen"
set LeaveFullscreen				"Leave &Full-Screen"
set Help								"&Help"
set Contact							"&Contact (Web Browser)"
set Quit								"&Quit"
set Tools							"&Tools"
set Search							"&Search"
set Extras							"&Extras"
set Setup							"Setu&p"
set Layout							"La&yout"

# Font Size
set IncrFontSize					"Increase All Font Sizes"
set DecrFontSize					"Decrease All Font Sizes"

# Contact
set ContactBugReport				"&Bug Report"
set ContactFeatureRequest		"&Feature Request"

# Extras
set InstallChessBaseFonts		"Install ChessBase &Fonts"
set OpenEngineLog					"Open Engine &Console"
set AssignFileTypes				"Assign File &Types"
set DiscoverDatabases			"Discover &Databases..."
set Open3DBoard					"Open &3D Board"
set OpenWebGL3DBoard				"Open &WebGL Real 3D Board"
set Embed3DBoard					"3D Board in &Main Window"
set AIExplain						"AI: &Explain Position"
set AIAssistant					"AI: A&ssistant"
set AIChooseModel				"Choose &Model..."
set AIAnnotateGame			"AI: &Annotate Game..."
set AIStudyPlan				"AI: &Study Plan..."
set AIOpponentBrief			"AI: Opponent &Brief..."
set AIFactCheck				"AI: Fact-Check &Annotations"
set AITrainingSet			"AI: Training Set from &Games"
set AICheckResults			"AI: Check Game &Results"
set AIEventTypes			"AI: Time &Controls"
set AIDatabaseTrend			"AI: Database &Trends"
set GuessTheMove				"Guess the &Move..."
set EndgameTrainer			"Endgame &Trainer..."
set PlayAgainstEngine			"Play Against &Engine..."
set PlayOnline					"Play &Online (FICS)..."
set PlayLichess				"Play Online (&Lichess)..."
set LichessSocial				"Lichess &Players..."
set LichessTv					"Lichess &TV..."
set LichessEvents				"Lichess T&ournaments..."
set LichessPuzzles			"Lichess Pu&zzles..."
set EngineMatch					"Engine Mat&ch..."

# Tools
set OpenEngineDictionary		"Open &Engine Dictionary"
set OpenPlayerDictionary		"Open &Player Dictionary"
set CompareEngines				"&Compare Engines"
set OpeningBookEditor		"Opening &Book Editor"
set CorrespondenceGames		"&Correspondence Games"
set ICCFSettings				"ICCF &Settings"

# Setup
set Engines							"&Engines"
set PgnOptions						"Setup &PGN export options"
set PrivatePlayerCard			"Private Player &Card"

set OpenFile						"Open a Chesswiz File"
set NewFile							"Create a Chesswiz File"
set Archiving						"Archiving"
set CreateArchive					"Create Archive"
set BuildArchive					"Create archive %s"
set Data								"%s data"

# Default Application
set Assign							"assign"
set FailedSettingDefaultApp	"Failed to set Chesswiz as a default application for %s."
set SuccessSettingDefaultApp	"Successfully set Chesswiz as a default application for %s."
set CommandFailed					"Command '%s' failed."

# does not need translation
set SettingsEnglish				"&English"

}

if {[info exists ::i18n::languages]} {
	foreach entry $::i18n::languages {
		set language [lindex $entry 0]
		if {[info exists ::mc::lang$language]} {
			set ::menu::mc::Settings$language "&$language"
		}
	}
}

# Contact rows open the feedback page on the Chesswiz website; an empty
# URL hides the row.
set BugTracker "https://chesswizapp.com/feedback.html#bug"
set FeatureRequestTracker "https://chesswizapp.com/feedback.html#feature"
set SupportURL "https://chesswizapp.com/support.html"
# the Donate button in the top strip offers these; an empty list hides it
set DonateURLs {
	PayPal	https://paypal.me/MGThomas
	Ko-fi	https://ko-fi.com/michaelthomas13477
}

variable Fullscreen			0
variable HideMenu				0
variable Theme					default
variable FileSelBoxInUse	0
variable Entry
variable SubMenu
variable MenuWidget


proc setup {} {
	bind .application <F1> [list ::help::open .application]
	bind .application <Control-l> [list ::log::show -force]
	bind .application <F11> [namespace code [list viewFullscreen toggle]]
	# Caps Lock or Shift turn the keysym into Q.
	bind .application <Control-q> ::application::shutdown
	bind .application <Control-Q> ::application::shutdown
	bind .application <Configure> [namespace code { CheckFullscreen %W }]

	if {[::process::testOption full-screen]} { viewFullscreen toggle }

	if {[tk windowingsystem] eq "aqua"} { InstallMacHooks }
}

# macOS application menu (decision 003): the system menu gets About,
# Preferences and Quit; no second copy of the drop-down is installed.
proc InstallMacHooks {} {
	catch {
		if {[llength [info commands ::tk::mac::ShowPreferences]] == 0} {
			proc ::tk::mac::ShowPreferences {} {
				catch { ::application::ShortcutPreferences .application }
			}
		}
	}
	catch {
		if {[llength [info commands ::tk::mac::Quit]] == 0} {
			proc ::tk::mac::Quit {} { ::application::shutdown }
		}
	}
	# the system menu's About item calls ::tkAboutDialog when it exists
	proc ::tkAboutDialog {} { ::menu::MacAbout }
	catch { InstallMacMenubar }
	# the shortcuts bound so far answer to Command as well
	after idle ::menu::MirrorCommandBindings
}

# Tk's default menubar carries a File menu with "Source..." (runs any Tcl
# file) and "Run Widget Demo", both meaningless here. Give the window its
# own bar with the standard Edit, Window and Help menus instead; the
# application menu (About, Preferences, Quit) is still supplied by Tk.
proc ::menu::InstallMacMenubar {} {
	set bar .application.macbar
	if {[winfo exists $bar]} { return }
	menu $bar -tearoff 0

	menu $bar.edit -tearoff 0
	foreach {label accel event} {
		Undo		Z	<<Undo>>
		Redo		Y	<<Redo>>
		-			-	-
		Cut		X	<<Cut>>
		Copy		C	<<Copy>>
		Paste		V	<<Paste>>
		{Select All}	A	<<SelectAll>>
	} {
		if {$label eq "-"} { $bar.edit add separator; continue }
		$bar.edit add command -label $label -accelerator Command-$accel \
			-command [list apply {{ev} {
				set w [focus]
				if {$w ne "" && [winfo exists $w]} { event generate $w $ev }
			}} $event]
	}
	$bar add cascade -label Edit -menu $bar.edit

	menu $bar.window -tearoff 0
	$bar add cascade -label Window -menu $bar.window

	menu $bar.help -tearoff 0
	$bar.help add command -label Help \
		-command {catch { ::action::run app-help }}
	$bar add cascade -label Help -menu $bar.help

	.application configure -menu $bar
}

proc ::menu::MacAbout {} {
	::info::openDialog .application
}

proc build {menu} {
	# Decision 003: the button stays; its entries are the task cascades
	# File..Help. See tcl/dropdown.tcl for the tree, state rules and dump.
	return [::menu::BuildDropdown $menu]
}


proc addVariantsToMenu {parent m {excludeNormal 0}} {
	set variants {}
	if {!$excludeNormal} { lappend variants Normal }
	lappend variants ThreeCheck Crazyhouse

	foreach variant $variants {
		$m add command \
			-label " $::mc::VariantName($variant)" \
			-image $::icon::16x16::variant($variant) \
			-compound left \
			-command [list ::menu::dbNew $parent $variant] \
			;
	}

	set lbl " $::mc::VariantName(Antichess) - $::mc::VariantName(Losers)"
	$m add command  \
		-label $lbl \
		-command [namespace code [list dbNew $parent Losers]] \
		-image $::icon::16x16::variant(Losers) \
		-compound left \
		;
	::tooltip::tooltip $m -index $lbl $::gamebar::mc::Tip(Losers)

	set lbl " $::mc::VariantName(Antichess) - $::mc::VariantName(Suicide)/$::mc::VariantName(Giveaway)"
	$m add command \
		-label $lbl \
		-command [namespace code [list dbNew $parent Antichess]] \
		-image $::icon::16x16::variant(Antichess) \
		-compound left \
		;
	::tooltip::tooltip $m -index $lbl $::gamebar::mc::Tip(Antichess)
}


proc setupPgnOptions {parent} {
	set dlg [tk::toplevel $parent.pgnOptions -class Dialog]
	::widget::dialogButtons $dlg {ok}
	$dlg.ok configure -command [list destroy $dlg]

	set top [::export::buildPgnOptionsFrame $dlg]
	pack $top -fill both

	wm protocol $dlg WM_DELETE_WINDOW [$dlg.ok cget -command]
	wm transient $dlg [winfo toplevel $parent]
	wm withdraw $dlg
	wm title $dlg [::mc::stripAmpersand $mc::PgnOptions]
	wm resizable $dlg false false
	::util::place $dlg -parent $parent -position center
	wm deiconify $dlg
	focus $top
	::ttk::grabWindow $dlg
	tkwait window $dlg
	::ttk::releaseGrab $dlg
}


proc dbNew {parent variant} {
	variable FileSelBoxInUse

	if {$FileSelBoxInUse} { return 0 }
	set FileSelBoxInUse 1

	set filetypes [list [list $mc::ScidbBases {.sci}]]
	if {$variant in {Normal Undetermined}} {
		lappend filetypes [list $mc::PGNFilesArchives {.pgn .pgn.gz}]
	}
	# CBH (ChessBase) databases are only meaningful for the main variant.
	if {$variant eq "Normal"} {
		lappend filetypes [list $mc::ChessBaseBases {.cbh}]
	}
	set result [::dialog::saveFile \
		-parent $parent \
		-class database \
		-filetypes $filetypes \
		-geometry last \
		-defaultextension .sci \
		-defaultencoding utf-8 \
		-needencoding 1 \
		-title "[set [namespace current]::mc::NewFile] ($::mc::VariantName($variant))" \
		-customicon $::icon::16x16::filetypeArchive \
		-customtooltip $mc::Archiving \
		-customcommand [namespace code [list CreateArchive]] \
		-customfiletypes {.sci .cbh .pgn .pgn.gz .bpgn .bpgn.gz} \
	]
	set FileSelBoxInUse 0

	if {[llength $result] == 0} { return 0 }
	lassign $result base encoding
	set ext [::util::fileExtension $base]
	if {$ext in {.pgn .pgn.gz .bpgn .bpgn.gz}} { set variant Undetermined }

	# A new ChessBase database is always a main-variant database and stores
	# its text in UTF-8; do not let a stale encoding selection corrupt it.
	if {$ext eq ".cbh"} {
		if {$variant ne "Normal"} {
			::dialog::error -parent $parent \
				-title [set [namespace current]::mc::NewFile] \
				-message "A ChessBase (.cbh) database can only be created for the normal variant."
			return 0
		}
		set encoding utf-8
	}

	# docs/formats/SCI_CORRESPONDENCE_FORMAT.md §3: new databases default to SCI v96
	# (native correspondence clock storage); offer legacy v95 explicitly.
	set version 96
	if {$ext eq ".sci"} {
		set msg "Create this database in legacy SCI format (version 95)?\n\nAnswer No (recommended) to use the current format (version 96), which stores correspondence clocks natively. Legacy databases are readable by older scidb releases."
		set reply [::dialog::question -parent $parent -message $msg -default no]
		if {$reply eq "yes"} { set version 95 }
	}

	return [::application::database::newBase $parent $variant $base $encoding $version]
}


proc dbOpen {parent} {
	variable FileSelBoxInUse

	if {$FileSelBoxInUse} { return 0 }
	set FileSelBoxInUse 1

#		[list $mc::AllScidbFiles	{.sci .si4 .si3 .cbh .cbf .scv .pgn .pgn.gz .bpgn .bpgn.gz .zip} \
#											{.CBF .PGN .ZIP}]
#		[list $mc::BPGNFilesArchives	{.bpgn .bpgn.gz .zip} {.ZIP}]
	set filetypes [list                                                                               \
		[list $mc::AllScidbFiles	{.sci .si4 .si3 .cbh .cbf .scv .pgn .pgn.gz .zip} {.CBF .PGN .ZIP}] \
		[list $mc::AllScidbBases	{.sci .si4 .si3 .cbh .cbf .scv} {.CBF}]                             \
		[list $mc::ScidbBases		{.sci}]                                                             \
		[list $mc::ScidBases			{.si4 .si3}]                                                        \
		[list $mc::ChessBaseBases	{.cbh .cbf} {.CBF}]                                                 \
		[list $mc::ScidbArchives	{.scv}]                                                             \
		[list $mc::PGNFilesArchives {.pgn .pgn.gz .zip} {.ZIP}]                                        \
		[list $mc::PGNArchives		{.zip} {.ZIP}]                                                      \
	]
	lappend filetypes [list $mc::HtmlFiles {.html} {.HTML}]
	set result [::dialog::openFile \
		-parent $parent \
		-class database \
		-filetypes $filetypes \
		-defaultextension .sci \
		-needencoding 1 \
		-geometry last \
		-title $mc::OpenFile \
		-customicon $::icon::16x16::filetypeArchive \
		-customtooltip $mc::Archiving \
		-customcommand [namespace code [list CreateArchive]] \
		-customfiletypes {.sci .si4 .si3 .cbh .cbf .pgn .pgn.gz .bpgn .bpgn.gz .zip .CBF .PGN .ZIP} \
	]
	set FileSelBoxInUse 0

	if {[llength $result] == 0} { return 0 }

	lassign $result file encoding

	# HTML documents are consumed natively: sanitized and displayed in
	# the report viewer (not opened as databases)
	if {[string equal -nocase [file extension $file] ".html"]} {
		return [::application::report::showFile $parent $file]
	}

	return [::application::database::openBase $parent $file yes -encoding $encoding]
}


proc dbCreateArchive {parent {base ""}} {
	if {[string length $base] == 0} { set base [::scidb::db::get name] }
	if {$base eq $::scidb::clipbaseName} { set name $::util::clipbaseName } else { set name $base}
	set filetypes [list	[list $mc::ScidbArchives {.scv}]]
	set result [::dialog::saveFile \
		-parent $parent \
		-class database \
		-filetypes $filetypes \
		-defaultextension .scv \
		-needencoding 0 \
		-geometry last \
		-title $mc::CreateArchive \
		-directory [file dirname $base] \
		-initialfile [file tail [file rootname $name]] \
		-customcommand {} \
	]
	if {[llength $result]} {
		set arch [lindex $result 0]
		set progress $parent.__p__
		if {[::scidb::db::get open? $base] && [::scidb::db::get memoryOnly? $base]} {
			::dialog::progressbar::open $progress \
				-mode indeterminate \
				-message [format $mc::BuildArchive [file rootname [file tail $arch]]] \
				;
			set streams {}
			foreach ext [::scidb::misc::suffixes "$base.sci"] { lappend streams "$base.$ext" }
			set cmd [list ::archive::packStreams \
				$arch \
				[file dirname $base] \
				$streams \
				{sci} \
				zlib \
				[clock seconds] \
				[::scidb::db::count total $base] \
				[namespace current]::archive::Write \
				[namespace current]::archive::getName \
				$progress \
			]
		} else {
			::dialog::progressbar::open $progress \
				-mode determinate \
				-message [format $mc::BuildArchive [file rootname [file tail $arch]]] \
				;
			set files {}
			set rootname [file rootname $base]
			foreach ext [::scidb::misc::suffixes $base] {
				set f "$rootname.$ext"
				if {[file exists $f]} { lappend files [file tail $f] }
			}
			set cmd [list ::archive::packFiles \
							$arch \
							[file dirname $base] \
							$files \
							$progress \
							[namespace current]::archive::GetCompressionMethod \
							[namespace current]::archive::getName \
							[namespace current]::archive::GetCount \
							::scidb::misc::mapExtension \
						]
		}
		if {[catch {{*}$cmd} err options]} {
			destroy $progress
			return -options $options $err
		}
		destroy $progress
	}
}


proc dbImport {parent base fileTypes} {
	variable FileSelBoxInUse

	if {$FileSelBoxInUse} { return }

	# The menu rows are disabled for a read-only database; other callers (the
	# assistant, drag and drop) reach here directly and the engine would answer
	# with a bare precondition error.
	if {[catch { ::scidb::db::get readonly? $base } readonly] == 0 && $readonly} {
		::dialog::error \
			-parent $parent \
			-message [format $::dialog::save::mc::CurrentBaseIsReadonly [::util::databaseName $base no]]
		return
	}
	set FileSelBoxInUse 1

	switch $fileTypes {
		db {
			set filetypes [list                                \
				[list $mc::AllScidbBases		{.sci .si4 .si3}] \
				[list $mc::ScidbBases			{.sci}]           \
				[list $mc::ScidBases				{.si4 .si3}]      \
			]
#				[list $mc::Archives				{.ccif .cif}]     \
		}
		pgn {
			set filetypes [list                                               \
				[list $mc::PGNFilesArchives	{.pgn .pgn.gz .zip} {.PGN .ZIP}] \
				[list $mc::PGNFiles				{.pgn .pgn.gz} {.PGN}]           \
				[list $mc::PGNArchives			{.zip} {.ZIP}]                   \
			]
#				[list $mc::BPGNFilesArchives	{.bpgn .bpgn.gz .zip} {.ZIP}]
#				[list $mc::BPGNFiles				{.bpgn .bpgn.gz}]
		}
	}
	set title $::application::database::mc::FileImport($fileTypes)
	if {[string match *... $title]} { set title [string range $title 0 end-3] }
	set result [::dialog::openFile \
		-parent $parent \
		-class pgn \
		-filetypes $filetypes \
		-defaultextension .pgn \
		-needencoding 1 \
		-geometry last \
		-title $title \
		-multiple yes \
	]
	set FileSelBoxInUse 0
	if {[llength $result]} {
		lassign $result files encoding
		::import::import $parent $base $files $title $encoding
		if {$base eq [::scidb::db::get name]} {
			::application::database::refreshBase $base
		}
	}
}


proc dbClose {parent} {
	::application::database::closeBase $parent
}


proc gameNew {parent {variant Normal}} {
	# The game bar lives in the notation pane; reopen it when it was closed.
	if {[info exists ::application::pgn::Vars(gamebar)]
			&& ![winfo exists $::application::pgn::Vars(gamebar)]} {
		::menu::TogglePaneId editor
	}
	if {[::game::new $parent -variant $variant] >= 0} {
		set fen [::scidb::game::query 9 fen]
		::scidb::game::clear $fen
		::application::switchTab board
	}
}


proc bugReport {parent} {
	variable BugTracker
	if {$BugTracker ne ""} { ::web::open $parent $BugTracker }
}


proc support {parent} {
	variable SupportURL
	if {$SupportURL ne ""} { ::web::open $parent $SupportURL }
}


proc featureRequest {parent} {
	variable FeatureRequestTracker
	if {$FeatureRequestTracker ne ""} { ::web::open $parent $FeatureRequestTracker }
}


proc viewFullscreen {{toggle {}}} {
	variable Fullscreen

	if {[llength $toggle]} {
		set Fullscreen [expr {!$Fullscreen}]
	}
	# The WM reports its acknowledged state, which can lag a queued change.
	# Always send the desired state: a rapid on/off must cancel the pending on.
	wm attributes .application -fullscreen $Fullscreen
	event generate .application <<Fullscreen>> -data $Fullscreen
}


proc setFullscreen {flag} {
	variable Fullscreen

	set Fullscreen $flag
	if {[winfo ismapped .application]} {
		viewFullscreen
	} else {
		bind .application <Map> [namespace code SetFullscreenMode]
	}
}


proc fullscreen? {} {
	return [set [namespace current]::Fullscreen]
}




proc CheckFullscreen {app} {
	variable Fullscreen

	if {$app eq ".application"} {
		# A normal decorated client can be as large as the screen. Only the
		# window manager's fullscreen state exempts it from work-area fitting.
		set Fullscreen [wm attributes $app -fullscreen]
	}
}


proc SetFullscreenMode {} {
	bind .application <Map> {#}
	after idle [namespace code viewFullscreen]
}


if {[tk windowingsystem] eq "x11" && [string length [auto_execok xdg-mime]]} {

	proc AssignFileTypes {parent} {
		variable Action_
		variable Assign_
		variable Result_

		set xdgmime [auto_execok xdg-mime]

		foreach filetype {scidb scid3 scid4 chessbase chessbasedos pgn gzpgn} {
			set cmd [list $xdgmime query default application/x-chess-$filetype]
			set dfltApp ""
			catch { set dfltApp [exec {*}$cmd] }
			set default($filetype) 0
			set Assign_($filetype) 0
			if {[string match scidb.* $dfltApp]} { set default($filetype) 1 }
		}

		set Action_ cancel
		set dlg [tk::toplevel $parent.setDefaultApp -class Dialog]

		pack [set top [ttk::frame $dlg.top]] -fill both
		set last -1
		set count 0
		set row 1

		foreach {filetype extensions lbl} {
				scidb {.sci .scv} ScidbBases
				scid4 {.si4} ScidBases
				scid3 {.si3} ScidBases
				chessbase {.cbh .cbf} ChessBaseBases
				pgn {.pgn} PGNFiles
				gzpgn {.pgn.gz} PGNFilesCompressed} {
			set k [lsearch -exact $::dialog::fsbox::FileIcons [lindex $extensions 0]]
			set img [lindex $::dialog::fsbox::FileIcons [expr {$k + 1}]]
			ttk::label $top.${filetype} -text [set mc::$lbl]
			ttk::label $top.${filetype}Icon -image $img
			ttk::label $top.${filetype}Descr -text "($extensions)"
			grid $top.$filetype -row $row -column 1 -sticky w
			grid $top.${filetype}Icon -row $row -column 3 -sticky w
			grid $top.${filetype}Descr -row $row -column 5 -sticky w
			if {$default($filetype)} {
				set Assign_($filetype) 1
				set state disabled
				incr count
			} else {
				set state normal
			}
			ttk::checkbutton $top.${filetype}Assign \
				-text $mc::Assign \
				-variable [namespace current]::Assign_($filetype) \
				-state $state \
				;
			grid $top.${filetype}Assign -row $row -column 7 -sticky w
			grid rowconfigure $top [incr row] -minsize $::theme::pady
			incr row
		}

		grid rowconfigure $top 0 -minsize $::theme::pady
		grid columnconfigure $top {0 2 4 6 8} -minsize $::theme::padx

		if {$count == 6} {
			::widget::dialogButtons $dlg {close}
			$dlg.close configure -command [list set [namespace current]::Action_ close]
		} else {
			::widget::dialogButtons $dlg {ok cancel}
			$dlg.ok configure -command [list set [namespace current]::Action_ ok]
			$dlg.cancel configure -command [list set [namespace current]::Action_ cancel]
		}

		wm withdraw $dlg
		wm protocol $dlg WM_DELETE_WINDOW [list set [namespace current]::Action_ cancel]
		wm transient $dlg [winfo toplevel $parent]
		wm title $dlg [::mc::stripAmpersand $mc::AssignFileTypes]
		wm resizable $dlg false false
		::util::place $dlg -parent $parent -position center
		wm deiconify $dlg
		focus $top
		::ttk::grabWindow $dlg
		tkwait variable [namespace current]::Action_
		::ttk::releaseGrab $dlg

		set mimetypes {}
		if {$Action_ eq "ok"} {
			foreach filetype {scidb scid4 scid3 chessbase pgn gzpgn} {
				if {!$default($filetype) && $Assign_($filetype)} {
					lappend mimetypes application/x-chess-$filetype
					if {$filetype eq "chessbase"} { lappend mimetypes application/x-chess-chessbasedos }
				}
			}
		}

		if {[llength $mimetypes]} {
			::widget::busyCursor on
			set xdgcmd [list $xdgmime default scidb.desktop {*}[join $mimetypes " "]]
			# Unluckely the pipe is swallowing any error, but we have to use pipe 'yes'
			# because xdg-mime may ask if some files should be set writeable.
			catch { ::platform::sys::execWithYes {*}$xdgcmd }
			set update_mime_database [auto_execok update-mime-database]
			if {[string length $update_mime_database]} {
				set xdg_data_home ~/.local/share
				if {[info exists ::env(XDG_DATA_HOME)]} {
					foreach p [split $::env(XDG_DATA_HOME) :] {
						if {[file isdirectory $p/mime]} {
							set xdg_data_home $p
							break
						}
					}
				}
				catch { exec -- $update_mime_database $xdg_data_home/mime }
			}
			set failed {}
			set success {}
			foreach mimetype $mimetypes {
				set cmd [list $xdgmime query default $mimetype]
				set dfltApp ""
				catch { set dfltApp [exec {*}$cmd] }
				if {[string match scidb.* $dfltApp]} {
					lappend success $mimetype
				} else {
					lappend failed $mimetype
				}
			}
			if {[llength $failed]} {
				set failed [join $failed ", "]
				set msg [format $mc::FailedSettingDefaultApp $failed]
				append detail [format $mc::CommandFailed $xdgcmd]
				::dialog::error -parent $parent -message $msg -detail $detail
			}
			if {[llength $success]} {
				set success [join $success ", "]
				::dialog::info -parent $parent -message [format $mc::SuccessSettingDefaultApp $success]
			}
			::widget::busyCursor off
		}

		destroy $dlg
	}
}


proc CreateArchive {parent file} {
	dbCreateArchive $parent [file normalize $file]
}

namespace eval archive {
# namespace eval mc {
#
# set Data(index)				"index data"
# set Data(game)				"game data"
# set Data(namebase)			"namebase data"
# set Data(sorting)			"sorting data"
# set Data(team)				"team data"
# set Data(initialization)	"initialization data"
#
# set Index(annotation)		"annotation index"
# set Index(source)			"source index"
# set Index(player)			"player index"
# set Index(annotator)		"annotator index"
# set Index(team)				"team index"
#
# }

proc getName {file} {
	set ext [string tolower [file extension $file]]
#	switch $ext {
#		.sci - .si3 - .si4 - .cbh - .cbi	{ return $mc::Data(index) }
#		.scg - .sg3 - .sg4 - .cbg - .cbf	{ return $mc::Data(game) }
#		.scn - .sn3 - .sn4					{ return $mc::Data(namebase) }
#		.ssc										{ return $mc::Data(sorting) }
#		.ccif .cif								{ return $mc::Data(archive) }
#		.pgn - .pgn.gz - .zip				{ return $mc::Data(game) }
#		.bpgn - .bpgn.gz						{ return $mc::Data(game) }
#		.cba										{ return $mc::Index(annotation) }
#		.cbs										{ return $mc::Index(source) }
#		.cbp										{ return $mc::Index(player) }
#		.cbc										{ return $mc::Index(annotator) }
#		.cbt										{ return $mc::Index(team) }
#		.cbj										{ return $mc::Data(team) }
#		.ini										{ return $mc::Data(initialization) }
#	}
	return [format [set [namespace parent]::mc::Data] $ext]
}


proc GetCompressionMethod {ext} {
	switch [string tolower $ext] {
		pgn.gz - bpgn.gz - zip	{ set method raw  }
		png - jpg - jpeg - gif	{ set method raw  }
		default						{ set method zlib }
	}

	return $method
}


proc GetCount {file} {
	switch [::util::fileExtension $file] {
		.sci - .si3 - .si4 - .cbh - .cbf - .pgn - .pgn.gz - .bpgn - .bpgn.gz {
			return [::scidb::misc::size $file]
		}
	}
	return 0
}


proc Write {file chan progress} {
	set ext [file extension $file]
	set base [file rootname $file]

	return [::scidb::db::write \
		$base \
		[string range $ext 1 end] \
		$chan \
		[namespace current]::Progress \
		$progress \
	]
}


proc Progress {cmd w {value 0}} {
	switch $cmd {
		start {
			::dialog::progressbar::setMaximum $w $value
			update
		}

		update - finish {
			::dialog::progressbar::tick $w
			update
		}

		ticks {
			return $::dialog::progressbar::ticks
		}

		interrupted? {
			return [::dialog::progressbar::interrupted? $w]
		}
	}
}

} ;# namespace archive
} ;# namespace menu

# vi:set ts=3 sw=3:
