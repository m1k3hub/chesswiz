# Run with tkchesswiz. A separate process owns all database cursors and writes.
# GUI requests are UTF-8 Tcl dictionaries on stdin, never executable scripts.
wm withdraw .
fconfigure stdout -encoding utf-8 -buffering line
set gui [expr {$argv eq "--pipe"}]

proc notify {kind value} {
	if {$::gui} {
		puts "$kind [binary encode base64 -maxlen 0 [encoding convertto utf-8 $value]]"
	} else {
		puts [list $kind $value]
	}
}

set stopped 0
proc cancelled {} {
	if {!$::gui} { return 0 }
	if {[gets stdin line] >= 0 || [eof stdin]} { set ::stopped 1 }
	return $::stopped
}

proc progress {what args} {
	if {$what eq "interrupted?"} { return [cancelled] }
	return 0
}

proc stage {message} {
	if {[cancelled]} { error "Cancelled" }
	notify stage $message
}

proc renamePlayers {db variant corrections} {
	set operations {}
	set index 0
	foreach link [::scidb::db::playerLinks $db $variant] {
		set name [lindex $link 0]
		if {[dict exists $corrections $name]} {
			lappend operations $index $name [dict get $corrections $name]
		}
		incr index
	}
	if {![llength $operations]} { return 0 }
	set result [::scidb::db::renamePlayers $db $variant $operations]
	if {[llength [dict get $result skipped]]} {
		error "Player correction skipped. Check for conflicting names."
	}
	return [dict get $result renamed]
}

proc buildCopy {src dst variant options {prior 0}} {
	dict with options {}
	set index [lsearch -exact [::scidb::db::get types sci] $type]
	if {$index < 0} { error "Unknown database type $type" }
	stage "Converting games to native format"
	if {!$prior} {
		::scidb::db::setcreationversion $version
		::scidb::db::new $dst $variant $index
		::scidb::db::attach $dst $dst
	}
	set count [::scidb::db::count games $src $variant]
	set copied [::scidb::db::copy $src $dst {} progress {} progress {}]
	if {[lindex $copied 0] != $count} { error "Incomplete copy. Expected $count games, copied [lindex $copied 0]." }
	incr count $prior
	::scidb::db::save $dst progress {}
	set result [dict create games $count duplicates 0 renamed 0 tags 0 moveInfo 0]
	# Match before stripping annotations or changing names. Never use
	# fuzzy matches to decide which records to remove.
	if {$dedup} {
		stage "Finding exact duplicates in $variant"
		foreach group [::scidb::db::findDuplicates $dst $variant -normalize 0] {
			foreach i [lrange $group 1 end] {
				::scidb::db::markDeleted $dst $variant $i
				dict incr result duplicates
			}
		}
	}
	if {[dict exists $linked $variant]} { set names [dict get $linked $variant] }
	if {[dict size $names]} {
		stage "Applying player corrections"
		dict incr result renamed [renamePlayers $dst $variant $names]
	}
	foreach key {moveInfo tags} {
		set fields [dict get $options $key]
		if {![llength $fields]} { continue }
		stage "Removing selected fields in $variant"
		dict incr result $key [::scidb::view::strip $key $dst $variant 0 $fields progress {}]
	}
	::scidb::db::save $dst progress {}
	::scidb::db::close $dst
	# Compact a disk cursor, never the transient cursor used by attach.
	::scidb::db::load $dst progress {} -readonly 0
	set deleted [lindex [::scidb::db::get stats $dst] 0]
	if {$compact && $deleted} {
		stage "Compacting the copy"
		::scidb::db::compact $dst progress {}
		incr count -$deleted
	}
	::scidb::db::close $dst
	stage "Reopening and verifying the saved database"
	::scidb::db::load $dst progress {} -readonly 1
	if {[::scidb::db::count total $dst] != $count} { error "Verification failed. Unexpected game count." }
	dict set result saved $count
	dict set result openings [llength [::scidb::db::ecoStats $dst $variant]]
	::scidb::db::close $dst
	return $result
}

# Reuse is optional. Only trust a previous copy when the saved input prefix,
# conversion settings and all native files match. Never open it for writing.
proc digest {path {bytes -1}} {
	if {$bytes < 0} {
		set line [exec sha256sum < $path]
	} else {
		set line [exec head -c $bytes < $path | sha256sum]
	}
	if {![regexp {^([a-f0-9]{64}) } $line -> hash]} { error "No checksum" }
	return $hash
}

proc fingerprint {folder} {
	set hashes {}
	foreach ext {sci scg scn} {
		lappend hashes [digest [file join $folder collection.$ext]]
	}
	return $hashes
}

proc resumeCopy {src tmp options key previous hash} {
	if {[dict get $previous key] ne $key} { return {} }
	set offset [dict get $previous size]
	if {![string is wideinteger -strict $offset] || $offset < 1 || [file size $src] < $offset} { return {} }
	if {[file size $src] != $offset} { set hash [digest $src $offset] }
	if {$hash ne [dict get $previous digest]} { return {} }
	set result [dict get $previous result]
	set folder [file dirname [lindex [dict get $result databases] 0]]
	set prior [dict get $result games]
	if {[dict get $result saved] <= 0} { return {} }
	set dst [file join $tmp collection.sci]
	set tail [file join $tmp added.pgn]
	set added 0
	try {
		if {[file size $src] > $offset} {
			# Destructive transformations discard information required to
			# compare new records with old ones. Rebuild those profiles.
			foreach k {names linked moveInfo tags} {
				if {[llength [dict get $options $k]]} { return {} }
			}
			if {![dict get $options compact]} { return {} }
			set f [open $src rb]
			try {
				seek $f [expr {max(0,$offset-128)}]
				set boundary [read $f [expr {min(128,$offset)}]]
				if {![regexp {(1-0|0-1|1/2-1/2|\*)[ \t]*\r?\n\s*\n\s*$} $boundary]} { return {} }
				set chunk [read $f 65536]
				if {![regexp {^\s*\[Event[ \t]+"} $chunk]} { return {} }
				set out [open $tail wb]
				try {
					while {$chunk ne ""} {
						if {[cancelled]} { error "Cancelled" }
						if {[dict get $options encoding] eq "auto" && ![string is ascii $chunk]} { return {} }
						puts -nonewline $out $chunk
						set chunk [read $f 65536]
					}
				} finally { close $out }
			} finally { close $f }
			stage "Reading appended games"
			openSource $tail [dict get $options encoding]
			set added [::scidb::db::count total $tail]
			if {!$added || $added != [::scidb::db::count games $tail Normal]} { return {} }
		}
		set expected [dict get $options expected]
		if {$expected >= 0 && $prior + $added != $expected} { return {} }
		foreach ext {sci scg scn} {
			set file [file join $folder collection.$ext]
			if {[file type $file] ne "file"} { return {} }
			file copy $file $tmp
		}
		if {[fingerprint $tmp] ne [dict get $previous hashes]} { return {} }
		stage "Verifying the previous collection"
		::scidb::db::load $dst progress {} -readonly [expr {!$added}]
		if {[::scidb::db::count total $dst] != [dict get $result saved]} { return {} }
		if {$added} {
			set part [buildCopy $tail $dst Normal $options [dict get $result saved]]
			dict incr result games $added
			dict incr result duplicates [dict get $part duplicates]
			dict set result saved [dict get $part saved]
			dict set result openings Normal [dict get $part openings]
		}
		dict set result reused $prior
		dict set result added $added
		return $result
	} finally {
		catch {::scidb::db::close $dst}
		catch {::scidb::db::close $tail}
		if {[file exists $tail]} { file delete $tail }
	}
}

proc writeCheckpoint {path state} {
	file mkdir [file dirname $path]
	set f [file tempfile tmp "$path.XXXXXX"]
	try {
		fconfigure $f -encoding utf-8
		puts $f $state
		close $f
		file rename -force $tmp $path
	} finally {
		catch {close $f}
		catch {file delete $tmp}
	}
}

proc openSource {src enc} {
	stage "Reading the saved database"
	if {[string tolower [file extension $src]] in {.pgn .gz .zip}} {
		set read [::scidb::db::open $src progress {} progress {} -encoding $enc]
		if {[lindex $read 0] < 0 || [lsearch -not -exact [lindex $read 3] 0] >= 0} {
			error "Some games could not be read. Check the PGN before continuing."
		}
	} else {
		::scidb::db::load $src progress {} -readonly 1 -encoding $enc
	}
	if {[::scidb::db::get encodingState $src] eq "failed"} {
		error "Cannot decode the source text. Choose the correct source encoding."
	}
}

proc fullCopy {src out tmp options} {
	openSource $src [dict get $options encoding]
	set expected [dict get $options expected]
	if {$expected >= 0 && [::scidb::db::count total $src] != $expected} {
		error "The saved game count changed. Refresh and try again."
	}
	set scan [dict get $options scan]
	if {$scan ne ""} {
		stage "Checking for duplicates"
		set groups [::scidb::db::findDuplicates $src $scan]
		::scidb::db::close $src
		return $groups
	}
	set dst {}
	try {
		# Native storage has a separate file set per chess variant. PGN
		# exposes every supported cursor, including empty ones.
		set variants {}
		foreach v [::scidb::db::get variants $src] {
			if {[::scidb::db::count games $src $v]} { lappend variants $v }
		}
		if {![llength $variants]} { error "No games to copy." }
		set result [dict create games 0 saved 0 duplicates 0 renamed 0 tags 0 moveInfo 0]
		foreach v $variants {
			set name collection.sci
			if {[llength $variants] > 1} { set name collection-$v.sci }
			set dst [file join $tmp $name]
			set part [buildCopy $src $dst $v $options]
			foreach key {games saved duplicates renamed tags moveInfo} {
				dict incr result $key [dict get $part $key]
			}
			dict set result openings $v [dict get $part openings]
			dict lappend result databases [file join $out $name]
		}
		if {[dict get $result games] != [::scidb::db::count total $src]} {
			error "Incomplete copy. Check the source variants."
		}
		return $result
	} finally {
		catch {::scidb::db::close $dst}
		catch {::scidb::db::close $src}
	}
}

proc maintain {source output args} {
	set options [dict create encoding auto version 96 type Unspecific tags {} moveInfo {} \
		names {} linked {} compact 1 dedup 0 scan {} expected -1 eco {} checkpoint {}]
	foreach {key value} $args {
		if {![dict exists $options $key] || ($key eq "checkpoint" && !$::gui)} { error "Unknown option $key" }
		dict set options $key $value
	}
	set src [file normalize $source]
	if {![file isfile $src]} { error "Save the source database first." }
	if {[dict get $options scan] eq ""} {
		if {[string trim $output] eq ""} { error "Choose a new output folder." }
		set eco [file join [file dirname [info nameofexecutable]] data eco.bin]
		if {[dict get $options eco] ne ""} { set eco [dict get $options eco] }
		if {[file readable $eco]} { ::scidb::app::load eco $eco }
	}
	if {[dict get $options scan] ne ""} { return [fullCopy $src {} {} $options] }
	set out [file normalize $output]
	if {[file exists $out]} { error "Choose a new output folder. This one already exists." }
	set tmp [file join [file dirname $out] .chesswiz-[pid]-[clock microseconds]]
	if {[file exists $tmp]} { error "Working folder already exists." }
	file mkdir $tmp
	try {
		set result {}
		set checkpoint [dict get $options checkpoint]
		if {[string tolower [file extension $src]] ne ".pgn" || [auto_execok sha256sum] eq ""} { set checkpoint "" }
		if {$checkpoint ne ""} {
			set key [list $src [file dirname $out] [dict remove $options expected checkpoint] [file mtime [info nameofexecutable]] [file mtime [info script]]]
			if {[file isfile $eco]} { lappend key [file mtime $eco] }
			set size [file size $src]
			if {[catch {set hash [digest $src]}]} { set checkpoint "" }
		}
		if {$checkpoint ne "" && [file isfile $checkpoint]} {
			stage "Checking for changes"
			if {[catch {
				set f [open $checkpoint r]
				try {
					fconfigure $f -encoding utf-8
					set previous [read $f]
				} finally { close $f }
				set result [resumeCopy $src $tmp $options $key $previous $hash]
			}] || $result eq ""} {
				stage "Rebuilding the collection"
				file delete -force $tmp
				file mkdir $tmp
				set result {}
			} else {
				dict set result databases [list [file join $out collection.sci]]
			}
		}
		if {$result eq ""} { set result [fullCopy $src $out $tmp $options] }
		set state {}
		if {$checkpoint ne "" && [dict keys [dict get $result openings]] eq "Normal"} {
			if {[file size $src] != $size || [digest $src] ne $hash} { error "Source changed during maintenance." }
			catch { set state [dict create key $key size $size digest $hash hashes [fingerprint $tmp] result $result] }
		}
		stage "Finishing"
		if {[file exists $out]} { error "Output folder already exists." }
		file rename $tmp $out
		if {$state ne ""} { catch {writeCheckpoint $checkpoint $state} }
		return $result
	} finally {
		if {[file exists $tmp]} { file delete -force $tmp }
	}
}

if {[catch {
	::scidb::db::subscribe dbInfo progress
	if {$gui} {
		fconfigure stdin -encoding utf-8
		set argv [encoding convertfrom utf-8 [binary decode base64 [gets stdin]]]
		fconfigure stdin -blocking 0
	}
	if {[llength $argv] < 2 || [llength $argv] % 2} {
		error "Usage: tkchesswiz chesswiz-maintain.tcl SOURCE NEW_FOLDER ?option value ...?"
	}
	notify done [maintain {*}$argv]
} message opts]} {
	if {$::stopped} {
		set message "Cancelled"
	} elseif {$message in {{} 0}} {
		set message "Cannot process this database. Check its format and companion files."
	}
	# A closed report also closes the reply pipe.
	catch {notify error $message}
	exit 1
}
exit 0
