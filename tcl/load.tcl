# ======================================================================
# Author : $Author$
# Version: $Revision: 1289 $
# Date   : $Date: 2017-07-12 15:11:19 -0400 (Wed, 12 Jul 2017) $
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
# Copyright: (C) 2010-2013 Gregor Cramer
# Modified for Chesswiz, 2026; see docs/UPSTREAM.md
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

::util::source load-management

namespace eval load {
namespace eval mc {

set SevereError				"Severe error during load of ECO file"
set FileIsCorrupt 			"File %s is corrupt:"
set ProgramAborting			"Program is aborting."
set EngineSetupFailed		"Loading engine configuration failed"

set Loading						"Loading %s"
set StartupFinished			"Startup finished"
set SystemEncoding			"System encoding is '%s'"
set Startup						"Startup"

set ReadingFile(options)	"Reading options file"
set ReadingFile(engines)	"Reading engines file"

set ECOFile						"ECO file"
set EngineFile					"engine file"
set SpellcheckFile			"spell-check file"
set LocalizationFile			"localization file"
set RatingList					"%s rating list"
set WikipediaLinks			"Wikipedia links"
set ChessgamesComLinks		"chessgames.com links"
set Cities						"cities"
set PieceSet					"piece set"
set Theme						"theme"
set Icons						"icons"

}

variable currentFile {}
variable photoFile {}

variable LastMsg	""
variable Log		{}
variable CacheWritable 1
variable CacheHit 0
variable ReadyCallbacks {}

proc BgStatus {action key {msg ""}} {
	if {$action eq "set"} {
		if {[llength [info commands ::application::bgstatus::show]]} {
			catch { ::application::bgstatus::show $key $msg }
		}
	} else {
		if {[llength [info commands ::application::bgstatus::clear]]} {
			catch { ::application::bgstatus::clear $key }
		}
	}
}

proc whenDataReady {cmd} {
	variable ReadyCallbacks
	if {[info exists ::load::DataLoaded] && $::load::DataLoaded} {
		after idle $cmd
		return
	}
	if {$cmd ni $ReadyCallbacks} {
		lappend ReadyCallbacks $cmd
	}
}

proc NotifyDataReady {} {
	variable ReadyCallbacks
	set cbs $ReadyCallbacks
	set ReadyCallbacks {}
	foreach cb $cbs {
		after idle $cb
	}
}


proc source {path args} {
	variable LastMsg
	variable Log
	variable currentFile

	array set opts { -message "" -encoding "" -throw 0 }
	array set opts $args
	set msg $opts(-message)

	if {[string length $msg]} {
		if {$msg ne $LastMsg} {
			if {![llength [info commands winfo]] || [winfo exists .splash]} {
				::splash::print "${msg}..."
			}
			set LastMsg $msg
		}
	}

	set currentFile $path
	set enc {}
	if {[string length $opts(-encoding)]} { set enc [list -encoding $opts(-encoding)] }

	if {$opts(-throw)} {
		uplevel ::source {*}$enc [list $path]
	} elseif {[catch {uplevel ::source {*}$enc [list $path]} err]} {
		lappend Log error [format $mc::FileIsCorrupt $path] error $err
	} elseif {[string length $msg]} {
		lappend Log info "$msg: $path"
	}

	update idletasks
}


proc load {msg type path} {
	variable LastMsg
	variable Log

	if {$msg ne $LastMsg} {
		if {![llength [info commands winfo]] || [winfo exists .splash]} {
			::splash::print "${msg}..."
		} elseif {[info coroutine] eq "::load::DataLoader" || ([winfo exists .application] && [winfo ismapped .application])} {
			BgStatus set load-data "${msg}..."
		}
		set LastMsg $msg
	}

	set currentFile $path

	if {[catch {::scidb::app::load $type $path} err]} {
		set ::load::CacheWritable 0
		set msg [format $mc::FileIsCorrupt $path]
		if {$type eq "eco"} {
			append str $mc::SevereError .\n $msg \n\n $mc::ProgramAborting
			set detail ""
			if {$type eq "eco"} {
				append detail "This error may occur due to a defect executable, caused by a broken linker."
				append detail "\n\n"
				append detail "Please change to your installation directory of Chesswiz and invoke"
				append detail "\n   > make check-build\n"
				append detail "for further details."
			}
			dialog::error -message $str -detail $detail
			exit 1
		} else {
			lappend Log error $msg error $err
		}
		puts "$msg -- $err"
	} else {
		lappend Log info "$msg: $path"
	}

	# Background startup loads one dictionary per event-loop turn. A caller
	# that needs the data synchronously drains this coroutine in ensureData.
	if {[info coroutine] eq "::load::DataLoader"} {
		yield
	} else {
		update idletasks
	}
}


proc writeLog {} {
	variable Log
	if {[info exists ::load::DataLoaded] && !$::load::DataLoaded} {
		after 100 [namespace code writeLog]
		return
	}

	::log::info [format $mc::SystemEncoding [encoding system]]
	foreach {type msg} $Log { log::$type $msg }
	array unset Log
	::log::info $mc::StartupFinished
	::log::close
}


proc write {} {
	set chan [open [file join $scidb::dir::config load.tcl] w]
	fconfigure $chan -encoding utf-8

	foreach name [info vars ::load::mc::*] {
		if {[array exists $name]} {
			foreach attr [array names $name] {
				puts $chan "set ${name}($attr) \"[set ${name}($attr)]\""
			}
		} else {
			puts $chan "set $name \"[set $name]\""
		}
	}

	close $chan
}

# The dictionaries were rebuilt (first start, or a rating/link file changed) and
# the cache for the next start is missing. Writing it costs seconds on a slow
# disk, and only the next start needs it, so it is not part of the startup path:
# wait until the main window is up and drawn, then write it.
proc writeCacheWhenUp {start {tries 50}} {
	# Without Tk (plain tclsh) or after five seconds (headless runs) there is no
	# window to wait for, and the write must not be lost.
	if {[llength [info commands winfo]] && $tries > 0
			&& (![winfo exists .application] || ![winfo ismapped .application])} {
		after 100 [list ::load::writeCacheWhenUp $start [expr {$tries - 1}]]
	} else {
		after idle [list ::load::writeCacheNow $start]
	}
}

proc writeCacheNow {start} {
	set written 0
	set begin [clock milliseconds]
	BgStatus set cache-write "Saving player & rating cache for faster startup..."
	try {
		catch {
			file mkdir [file dirname $::load::CachePath]
			set written [::scidb::app::load cache-write $::load::CachePath $::load::CacheSources]
		}
	} finally {
		BgStatus clear cache-write
	}
	::debuglog::log startup "player cache write success=$written [expr {[clock milliseconds]-$begin}]ms deferred=[expr {$begin-$start}]ms"
}

} ;# namespace load


if {[file readable [file join $scidb::dir::config load.tcl]]} {
	catch { source -encoding utf-8 [file join $scidb::dir::config load.tcl] }
}


# log will be closed in end.tcl
::log::open "Startup" 0
#set t [clock microseconds]

# ECO is also needed by native empty-game initialization. Load it on the
# first native game/database call, rather than postponing it past that use.
proc ::load::ensureEco {args} {
	variable EcoLoaded
	variable EcoGuards
	if {$EcoLoaded} { return }
	set EcoLoaded 1
	foreach cmd $EcoGuards {
		trace remove execution $cmd enter ::load::ensureEco
	}
	catch { trace remove execution ::scidb::db::get enter ::load::ensureEcoForDbGet }
	if {[llength [info commands winfo]] && ![winfo exists .splash]
			&& [winfo exists .application] && [winfo ismapped .application]} {
		::load::BgStatus set load-eco "Loading opening classification (ECO)..."
	}
	try {
		uplevel #0 {
# --- Load ECO file ----------------------------------------------------
load::load	[format $load::mc::Loading $load::mc::ECOFile] \
				eco \
				[file join $scidb::dir::data eco.bin] \
				;

		}
	} finally {
		::load::BgStatus clear load-eco
	}
}

# Metadata-only ::scidb::db::get queries (e.g. `types sci` during startup
# script evaluation) do not touch the ECO table; avoid pulling the ~600 ms
# ECO load onto the pre-window startup path.
proc ::load::ensureEcoForDbGet {command op} {
	set sub [lindex $command 1]
	if {$sub in {types clipbase scratchbase open? type name codec encoding created? readonly? memoryOnly? variants writable?}} {
		return
	}
	::load::ensureEco
}
set ::load::EcoLoaded 0
set ::load::EcoGuards {}
foreach pattern {::scidb::game::* ::scidb::db::* ::scidb::app::lookup
	::scidb::misc::lookup ::scidb::ai::eco} {
	foreach cmd [info commands $pattern] {
		if {$cmd in {::scidb::db::subscribe ::scidb::db::unsubscribe
				::scidb::game::subscribe ::scidb::game::unsubscribe}} {
			continue
		}
		if {$cmd eq "::scidb::db::get"} {
			trace add execution $cmd enter ::load::ensureEcoForDbGet
		} else {
			lappend ::load::EcoGuards $cmd
			trace add execution $cmd enter ::load::ensureEco
		}
	}
}

# Native dictionary consumers can request the data before the first Map (for
# example when restoring a database). Otherwise leave the work off the path to
# the first visible window. Remove guards before loading to allow nested calls.
proc ::load::ensureData {args} {
	variable DataLoaded
	variable DataGuards
	if {$DataLoaded || [info coroutine] eq "::load::DataLoader"} { return }
	if {[llength [info commands ::load::DataLoader]]} {
		while {[llength [info commands ::load::DataLoader]]} { ::load::DataLoader }
		return
	}
	set DataLoaded 1
	foreach cmd $DataGuards {
		trace remove execution $cmd enter ::load::ensureData
	}
	trace remove execution ::scidb::app::load enter ::load::ensureDataForLoad
	::load::ensureEco
	LoadData
	::load::NotifyDataReady
}

proc ::load::ensureDataForLoad {command op} {
	# Rating updates must follow startup initialization: a later cache restore
	# would replace them. ECO alone is needed before the first window maps.
	if {[lindex $command 1] ne {eco}} {
		::load::ensureData
	}
}

proc ::load::dataWhenUp {} {
	if {![winfo exists .application] || ![winfo ismapped .application]} {
		after 100 ::load::dataWhenUp
	} else {
		after idle ::load::startBackgroundData
	}
}

# Keep dictionary consumers guarded until the last file has been loaded.
# No nested update loop: startup returns to Tk between independent files.
proc ::load::startBackgroundData {} {
	if {$::load::DataLoaded || [llength [info commands ::load::DataLoader]]} { return }
	# The first chunk parses a whole rating shard in native code. Run it from
	# a timer, never from the caller's turn: Startup2 is a timer which fires
	# while the first window is still settling, and parsing there keeps the
	# window from repainting (or answering the startup responsiveness probe)
	# for the length of the shard. The coroutine yields after every file.
	after 40 ::load::runBackgroundData
}

proc ::load::runBackgroundData {} {
	if {$::load::DataLoaded || [llength [info commands ::load::DataLoader]]} { return }
	coroutine ::load::DataLoader ::load::backgroundData
	after 15 ::load::resumeBackgroundData
}

proc ::load::resumeBackgroundData {} {
	if {![llength [info commands ::load::DataLoader]]} { return }
	::load::DataLoader
	if {[llength [info commands ::load::DataLoader]]} {
		after 15 ::load::resumeBackgroundData
	}
}

proc ::load::backgroundData {} {
	try {
		::load::ensureEco
		LoadData
	} finally {
		::load::BgStatus clear load-data
		::load::BgStatus clear load-eco
	}
	set ::load::DataLoaded 1
	foreach cmd $::load::DataGuards {
		trace remove execution $cmd enter ::load::ensureData
	}
	trace remove execution ::scidb::app::load enter ::load::ensureDataForLoad
	::load::NotifyDataReady
}

# The shipped spellcheck dictionary is stored in equal shards. The startup
# coroutine yields after every file, so no single event-loop turn parses more
# than one shard; the native parser appends each shard to the same list.
set ::load::SpellcheckShards {
	ratings_utf8-1.ssp.zip
	ratings_utf8-2.ssp.zip
	ratings_utf8-3.ssp.zip
	ratings_utf8-4.ssp.zip
}


# An install made before the shards existed only has the monolithic file, and
# install-data does not remove files it no longer ships. Keep that layout
# working instead of failing to start.
proc ::load::SpellcheckFiles {} {
	set dir $::scidb::dir::data
	foreach name $::load::SpellcheckShards {
		if {![file readable [file join $dir $name]]} {
			return {ratings_utf8.ssp.zip ratings-additional.ssp}
		}
	}
	return [concat $::load::SpellcheckShards {ratings-additional.ssp}]
}


proc ::load::LoadData {} {
	# These startup scripts historically execute in the global namespace.
	uplevel #0 {
set ::load::CacheHit 0
set ::load::CacheWritable 1
if {![::process::testOption fast-load]} {
	# Include both FIDE paths so creating/removing the user's downloaded list
	# invalidates a cache made with the shipped list. Preserve load order and
	# distinguish elo-only by its actual source list.
	set ::load::CachePath [file join $::scidb::dir::user cache players.bin]
	set ::load::CacheSources {}
	set ::load::FideList [file join $::scidb::dir::user ratings fide-players.txt]
	if {![file readable $::load::FideList]} {
		set ::load::FideList [file join $::scidb::dir::data players_list.zip]
	}
	foreach name [::load::SpellcheckFiles] {
		lappend ::load::CacheSources [file join $::scidb::dir::data $name]
	}
	foreach name {engines.txt} {
		lappend ::load::CacheSources [file join $::scidb::dir::data $name]
	}
	lappend ::load::CacheSources $::load::FideList
	lappend ::load::CacheSources [file join $::scidb::dir::user ratings fide-players.txt]
	if {![::process::testOption elo-only]} {
		foreach name {ips-ratings.txt dwz-ratings.txt ecf-ratings.txt iccf-ratings.txt} {
			lappend ::load::CacheSources [file join $::scidb::dir::data $name]
		}
		# A list the user fetched from its federation replaces the shipped one
		# (player-data.tcl), so both paths are watched: installing a list, or
		# removing one, invalidates a cache that was made without it.
		foreach name {dwz-ratings.txt ecf-ratings.txt iccf-ratings.txt} {
			lappend ::load::CacheSources [file join $::scidb::dir::user ratings $name]
		}
	}
	foreach name {wikipedia-de.txt wikipedia-en.txt chessgames.com.zip cities.txt} {
		lappend ::load::CacheSources [file join $::scidb::dir::data $name]
	}
	if {[info coroutine] eq "::load::DataLoader"} {
		::load::BgStatus set load-data "Loading player & rating index..."
		yield
	}
	set cacheStart [clock milliseconds]
	catch { set ::load::CacheHit [::scidb::app::load cache-read $::load::CachePath $::load::CacheSources] }
	::debuglog::log startup "player cache read hit=$::load::CacheHit [expr {[clock milliseconds]-$cacheStart}]ms"
	unset cacheStart
}

if {![::process::testOption fast-load] && !$::load::CacheHit} {

# --- Load spellcheck files --------------------------------------------
foreach file [::load::SpellcheckFiles] {
	load::load	[format $load::mc::Loading $load::mc::SpellcheckFile] \
					ssp \
					[file join $scidb::dir::data $file] \
					;
}

# --- Load engines -----------------------------------------------------
load::load	[format $load::mc::Loading $load::mc::EngineFile] \
				comp \
				[file join $scidb::dir::data engines.txt] \
				;

# --- Load FIDE players ------------------------------------------------
# FIDE's current list, when the user fetched it (player-data.tcl), replaces
# the shipped one of 2012
set fideList $::load::FideList
load::load	[format $load::mc::Loading [format $load::mc::RatingList FIDE]] \
				fide \
				$fideList \
				;
unset fideList

if {![::process::testOption elo-only]} {

# --- Load rating lists ------------------------------------------------
# A national list the user fetched from its federation (player-data.tcl)
# replaces the shipped one; the file says whose list it is, so all of them
# are read the same way.
foreach rating {IPS DWZ ECF ICCF} {
	set type [string tolower $rating]
	set file [file join $scidb::dir::data $type-ratings.txt]
	set installed [file join $::scidb::dir::user ratings $type-ratings.txt]
	if {$type ne "ips" && [file readable $installed]} {
		set file $installed
		set type installed
	}
	load::load	[format $load::mc::Loading [format $load::mc::RatingList $rating]] \
					$type \
					$file \
					;
}

} ;# if elo-only

# --- Load Wikipedia links ---------------------------------------------
foreach lang {de en} {
	load::load	[format $load::mc::Loading $load::mc::WikipediaLinks] \
					wiki \
					[file join $scidb::dir::data wikipedia-${lang}.txt] \
					;
}

# --- Load chessgames.com links ----------------------------------------
load::load	[format $load::mc::Loading $load::mc::ChessgamesComLinks] \
				cgdc \
				[file join $scidb::dir::data chessgames.com.zip] \
				;

# --- Load cities ------------------------------------------------------
load::load	[format $load::mc::Loading $load::mc::Cities] \
				site \
				[file join $scidb::dir::data cities.txt] \
				;

} ;# if fast-load

set cacheStart [clock milliseconds]
::scidb::app::load done
::debuglog::log startup "player/site loadDone [expr {[clock milliseconds]-$cacheStart}]ms"
if {![::process::testOption fast-load] && !$::load::CacheHit && $::load::CacheWritable} {
	set cacheStart [clock milliseconds]
	# Deferred: the window must not wait for the cache write (see writeCacheWhenUp).
	after 0 [list ::load::writeCacheWhenUp $cacheStart]
	unset cacheStart
}

	}
}

set ::load::DataLoaded 0
set ::load::DataGuards {}
if {[llength [info commands winfo]]} {
	trace add execution ::scidb::app::load enter ::load::ensureDataForLoad
	foreach pattern {::scidb::player::* ::scidb::engine::info ::scidb::engine::list
		::scidb::app::lookup ::scidb::db::open ::scidb::db::import
		::scidb::game::import ::scidb::game::load ::scidb::misc::lookup
		::scidb::db::match ::scidb::db::playerInfo ::scidb::db::playerSpellings
		::scidb::db::spellingCandidates} {
		foreach cmd [info commands $pattern] {
			lappend ::load::DataGuards $cmd
			trace add execution $cmd enter ::load::ensureData
		}
	}
	after 100 ::load::dataWhenUp
} else {
	::load::ensureData
}

# --- Load localization file -------------------------------------------
set _langDir [file join [file dirname [file normalize [info script]]] lang]
if {![file readable [file join $_langDir localization.tcl]]} {
	set _langDir [file join $::scidb::dir::share lang]
}
set ::scidb::dir::lang $_langDir
unset _langDir
set file [file join $::scidb::dir::lang localization.tcl]
if {[file readable $file]} {
	load::source $file -message [format $load::mc::Loading $load::mc::LocalizationFile] -encoding utf-8
}

# --- Load piece sets --------------------------------------------------
set _piecesDir [file join [file dirname [file normalize [info script]]] pieces]
if {![file isdirectory $_piecesDir]} {
	set _piecesDir [file join $::scidb::dir::share pieces]
}
# sorted: merida_staunton.tcl builds on merida.tcl
foreach file [lsort [glob -directory $_piecesDir -nocomplain *.tcl]] {
	load::source $file -message [format $load::mc::Loading $load::mc::PieceSet]
}
unset _piecesDir

set msg [format $load::mc::Loading $load::mc::Theme]

# --- Load themes ------------------------------------------------------
### Upgrade #######################################
set update 0
if {	[file exists [file join $::scidb::dir::user themes StonyGlass.dat]]
	|| [file exists [file join $::scidb::dir::user themes Mayan-1.dat]]} {
	file delete [file join $::scidb::dir::user themes BlueMono.dat]
	file delete [file join $::scidb::dir::user themes Blue.dat]
	file delete [file join $::scidb::dir::user themes Glassy&Red.dat]
	file delete [file join $::scidb::dir::user themes Marble.dat]
	file delete [file join $::scidb::dir::user themes Marmor.dat]
	file delete [file join $::scidb::dir::user themes Mayan-1.dat]
	file delete [file join $::scidb::dir::user themes Mayan-2.dat]
	file delete [file join $::scidb::dir::user themes Phoenix.dat]
	file delete [file join $::scidb::dir::user themes StonyGlass.dat]
	file delete [file join $::scidb::dir::user themes Wood.dat]
	file delete [file join $::scidb::dir::user themes square Blue.dat]
	file delete [file join $::scidb::dir::user themes square BlueMono.dat]
	file delete [file join $::scidb::dir::user themes square Marble-Classic.dat]
	file delete [file join $::scidb::dir::user themes square Marble-Red.dat]
	file delete [file join $::scidb::dir::user themes square Wood-Green.dat]
	file delete [file join $::scidb::dir::user themes piece MayanRed.dat]
	file delete [file join $::scidb::dir::user themes piece Yellow.dat]
	set update 1
}
if {[file exists [file join $::scidb::dir::user themes square Brown-Wood.dat]]} {
	file delete [file join $::scidb::dir::user themes square Brown-Wood.dat]
	set update 1
}
if {[file exists [file join $::scidb::dir::user themes BlueTheme.dat]]} {
	file delete [file join $::scidb::dir::user themes BlueTheme.dat]
	file delete [file join $::scidb::dir::user themes square BlueTheme.dat]
	set update 1
}
if {[file exists [file join $::scidb::dir::user themes Virtual.dat]]} {
	file delete [file join $::scidb::dir::user themes Virtual.dat]
	file delete [file join $::scidb::dir::user themes VirtualColored.dat]
}
if {	![file exists [file join $::scidb::dir::user themes Primus.dat]]
	|| ![file exists [file join $::scidb::dir::user themes Country-Style.dat]]
	|| ![file exists [file join $::scidb::dir::user themes Blackjack.dat]]
	|| ![file exists [file join $::scidb::dir::user themes VirtualBlue.dat]]
	|| ![file exists [file join $::scidb::dir::user themes Burnt.dat]]
	|| ![file exists [file join $::scidb::dir::user themes Creepy.dat]]
	|| ![file exists [file join $::scidb::dir::user themes NordicFrost.dat]]} {
	set update 1
}
if {[::process::testOption first-time]} {
	set update 1
}
if {[::process::testOption update-themes]} {
	set update 1
}
if {$update} { ::scidb::themes::update }
if {[file exists [file join $::scidb::dir::user themes square Wood-Green.dat]]} {
	file delete [file join $::scidb::dir::user themes square Wood-Green.dat]
}
if {[file exists [file join $::scidb::dir::user themes square Brown-Wood.dat]]} {
	file delete [file join $::scidb::dir::user themes square Brown-Wood.dat]
}
unset update
###################################################

foreach subdir {piece square {}} {
	foreach file [glob -directory [file join $::scidb::dir::user themes {*}$subdir] -nocomplain *.dat] {
		load::source $file -message $msg
	}
}

set file [file join $::scidb::dir::share textures preferences.dat]
if {[file readable $file]} { load::source $file }

###################################################

set msg [format $load::mc::Loading "Ttk $load::mc::Theme"]
set ttkThemeDirs [list [file join $::scidb::dir::share themes ttk]]
set localTtkThemeDir [file join [file dirname [file dirname [file normalize [info script]]]] tcl themes ttk]
if {![file isdirectory $localTtkThemeDir]} {
	set localTtkThemeDir [file join [file dirname $::scidb::dir::exec] tcl themes ttk]
}
if {[file isdirectory $localTtkThemeDir] && $localTtkThemeDir ni $ttkThemeDirs} {
	lappend ttkThemeDirs $localTtkThemeDir
}
foreach dir $ttkThemeDirs {
	foreach file [glob -directory $dir -nocomplain *.tcl] {
		set themeName [file rootname [file tail $file]]
		if {$themeName ni [ttk::style theme names]} {
			load::source $file -message $msg
		}
	}
}
unset -nocomplain dir ttkThemeDirs localTtkThemeDir themeName

# --- Load done --------------------------------------------------------
unset file subdir msg
#puts "[expr {[clock microseconds] - $t}] micro-secs"
#unset t

# Load time with empty cache: 6.76 s
# Load time with full cache:  2.68 s

# Load time of ECO file with empty cache: 0.51 s
# Load time of ECO file with full cache:  0.36 s

# vi:set ts=3 sw=3:
