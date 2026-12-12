# ======================================================================
# Author : $Author$
# Version: $Revision: 609 $
# Date   : $Date: 2013-01-02 12:35:19 -0500 (Wed, 02 Jan 2013) $
# Url    : $URL$
# ======================================================================

# ======================================================================
# Copyright: (C) 2012-2013 Gregor Cramer
# Modified for Chesswiz, 2026; see docs/UPSTREAM.md
# ======================================================================

# ======================================================================
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
# ======================================================================

namespace eval archive {
namespace eval mc {

set CorruptedArchive			"Archive '%s' is corrupted."
set NotAnArchive				"'%s' is not an archive."
set CorruptedHeader			"Archive header in '%s' is corrupted."
set CannotCreateFile			"Failed to create file '%s'."
set FailedToExtractFile		"Failed to extract file '%s'."
set UnknownCompression		"Unknown compression method '%s'."
set ChecksumError				"Checksum error while extracting '%s'."
set ChecksumErrorDetail		"The extracted file '%s' will be corrupted."
set FileNotReadable			"File '%s' is not readable."
set UsingRawInstead			"Using compression method 'raw' instead."
set CannotOpenArchive		"Cannot open archive '%s'."
set CouldNotCreateArchive	"Could not create archive '%s'."

set PackFile					"Pack %s"
set UnpackFile					"Unpack %s"

}

namespace import ::tcl::mathfunc::min


# The user has to overwrite these procedures.
proc setModTime {file time} {}
proc tick {progress n} {}
proc setMaxTick {progress n} {}
proc setInformation {progress msg} {}
proc logError {msg detail} {}


proc SafeEntryPath {destDir fileName} {
	if {$fileName eq "" || [string index $fileName 0] eq "|"} {
		return ""
	}
	if {[file pathtype $fileName] ne "relative"} {
		return ""
	}
	foreach part [file split $fileName] {
		if {$part eq ".." || $part eq "" || [string first "\x00" $part] >= 0} {
			return ""
		}
	}
	set normDest [file normalize $destDir]
	set normTarget [file normalize [file join $normDest $fileName]]
	set prefix $normDest
	if {[string index $prefix end] ne "/"} {
		append prefix "/"
	}
	if {$normTarget eq $normDest || ![string equal -length [string length $prefix] $prefix $normTarget]} {
		return ""
	}
	return $normTarget
}


proc SafeArchivePath {arch} {
	if {$arch eq "" || [string index $arch 0] eq "|"} {
		return 0
	}
	return 1
}


proc inspect {arch {destDir ""}} {
	if {![SafeArchivePath $arch] || [catch {set fd [open $arch "rb"]} err]} {
		logError [format $mc::CannotOpenArchive $arch] ""
		return {}
	}
	fconfigure $fd -translation lf -encoding binary
	set fileSize [file size $arch]
	set entries {}
	set header {}
	if {[gets $fd line] < 0} {
		logError [format $mc::NotAnArchive $arch] ""
		close $fd
		return {}
	}

	if {$line ne "iveArch"} {
		logError [format $mc::NotAnArchive $arch] ""
		close $fd
		return {}
	}

	if {[string length $destDir] == 0} {
		set destDir [file dirname $arch]
	}

	set gotHead 0
	while {[gets $fd line] >= 0} {
		if {$line eq "<-- H E A D -->"} {
			set gotHead 1
			break
		}
		if {[regexp {<([A-Za-z]+)>[ 	]*(.*)} $line _ attr value]} {
			lappend header [list $attr [string trim $value]]
		}
	}

	foreach attr {Format Type} {
		if {[lsearch -exact -index 0 $header $attr] == -1} {
			logError [format $mc::CorruptedHeader $arch] ""
			close $fd
			return {}
		}
	}

	while {$gotHead && [tell $fd] < $fileSize} {
		if {$line ne "<-- H E A D -->"} {
			logError [format $mc::CorruptedArchive $arch] ""
			close $fd
			return {}
		}
		set attrs {}
		set entry [dict create]
		set gotData 0
		while {[gets $fd line] >= 0} {
			if {$line eq "<-- D A T A -->"} {
				set gotData 1
				break
			}
			lassign {MissingAttribute MissingValue} attr value
			regexp {<([A-Za-z]+)>[ 	]*(.*)} $line _ attr value
			set value [string trim $value]
			if {$attr in {FileName URI FileSize Size Compression Checksum Modified}} {
				dict set entry $attr $value
			}
			if {$attr eq "FileName"} {
				set safePath [SafeEntryPath $destDir $value]
				if {$safePath eq ""} {
					logError [format $mc::CorruptedHeader $arch] ""
					close $fd
					return {}
				}
				set value $safePath
			}
			lappend attrs [list $attr $value]
		}
		if {!$gotData} {
			logError [format $mc::CorruptedArchive $arch] ""
			close $fd
			return {}
		}
		foreach attr {FileName Size} {
			if {![dict exists $entry $attr]} {
				logError [format $mc::CorruptedHeader $arch] ""
				close $fd
				return {}
			}
		}
		set entrySize [dict get $entry Size]
		if {![string is integer -strict $entrySize] || $entrySize < 0} {
			logError [format $mc::CorruptedHeader $arch] ""
			close $fd
			return {}
		}
		lappend entries $attrs
		seek $fd $entrySize current
		if {[gets $fd line] < 0 || [gets $fd line] < 0} {
			break
		}
	}

	close $fd
	return [list $header $entries]
}


proc packFiles {arch baseDir sources progress procCompression
						procGetName {procCount {}} {mapExtension {}}} {
	set TotalSize 0
	set Count 0
	array set formats {}
	set Type single
	set fileAttrs {}
	array set filenames {}
	set fileCount 0
	set pathList {}
	set basedir {}

	foreach f $sources {
		set path [file join $baseDir $f]
		if {[string match http:* $f]} {
			lappend pathList $f
		} elseif {![file readable $path]} {
			logError [format $mc::FileNotReadable $path] ""
		} elseif {[file isdirectory $path]} {
			lappend pathList {*}[GlobDir $path $f]
		} else {
			lappend pathList $f
		}
	}

	foreach f $pathList {
		if {![string match http:* $f]} {
			set path [file join $baseDir $f]
			if {![file readable $path]} {
				logError [format $mc::FileNotReadable $path] ""
			} else {
				file stat $path info
				set FileSize $info(size)
				set Modified $info(mtime)
				set Size $FileSize

				if {[llength $procCount] && $Count >= 0} {
					set count [$procCount $path]
					if {[llength $count] > 0} {
						incr Count $count
					} else {
						set Count -1
					}
				}

				incr TotalSize $FileSize
				set ext [string range [::util::fileExtension $f] 1 end]
				set Compression [$procCompression $ext]
				switch $Compression {
					raw - zlib {}
					default {
						logError \
							[format $mc::UnknownCompression $Compression] \
							[format $mc::UsingRawInstead] \
							;
						set Compression raw
					}
				}
				if {[llength $mapExtension]} { set ext [$mapExtension $ext] }
				set formats($ext) 1
			}
		}

		set rootname [file rootname  $f]
		if {[info exists filenames($rootname)]} { set Type multi }
		set filenames($rootname) 1
		set attrs [list FileName $f]
		lappend attrs PathName $path

		if {![string match http:* $f]} {
			foreach attr {FileSize Compression Modified} {
				lappend attrs $attr [string trim [set $attr]]
			}
		}

		lappend fileAttrs $attrs
	}

	if {![SafeArchivePath $arch] || [catch {set fd [open $arch wb]} err]} {
		logError [format $mc::CannotCreateFile $arch] ""
		return -1
	}
	fconfigure $fd -translation lf -encoding binary
	setMaxTick $progress [expr {$TotalSize + 1}]

	puts $fd "iveArch"
	puts $fd "<TotalSize> $TotalSize"
	if {$Count >= 0} { puts $fd "<Count> $Count" }
	puts $fd "<Format> [join [array names formats] ","]"
	puts -nonewline $fd "<Type> $Type"

	foreach attrs $fileAttrs {
		puts $fd ""
		puts $fd "<-- H E A D -->"

		foreach {attr value} $attrs {
			set $attr [string trim $value]
			if {$attr ne "PathName"} { puts $fd "<$attr> $value" }
		}

		setInformation $progress [format $mc::PackFile [$procGetName $FileName]]

		if {![string match http:* $FileName]} {
			puts -nonewline $fd "<Size> "
			set sizeOffs [tell $fd]
			puts $fd "           " ;# placeholder for Size

			puts -nonewline $fd "<Checksum> "
			set checksumOffs [tell $fd]
			puts $fd "           " ;# placeholder for Checksum
		}

		puts $fd "<-- D A T A -->"

		if {![string match http:* $FileName]} {
			if {[catch {set f [open $PathName rb]} err]} {
				logError [format $mc::FileNotReadable $PathName] ""
				logError [format $mc::CouldNotCreateArchive $arch] ""
				close $fd
				file delete $arch
				return -1
			}
			switch $Compression {
				zlib {
					fconfigure $f -buffering none
					lassign [::zlib::deflate $f $fd [namespace current]::tick $progress] size crc
				}
				raw {
					fconfigure $f -buffering full -buffersize 65536
					set size 0
					set buf ""
					set crc 0
					while {$size < $FileSize} {
						set data [read $f 65536]
						if {$data eq ""} { break }
						incr size [string length $data]
						set crc [::zlib::crc $data $crc]
						puts -nonewline $fd $data
						tick $progress [string length $data]
					}
				}
			}
			close $f
			seek $fd $sizeOffs start
			puts -nonewline $fd $size
			seek $fd $checksumOffs start
			puts -nonewline $fd $crc
			seek $fd 0 end
			incr fileCount
		}
	}

	close $fd
	return $fileCount
}


proc packStreams {arch baseDir sources formats compression
						modified count procWrite procGetName progress} {
	set TotalSize 0
	set Count $count
	set Type single
	set fileAttrs {}
	set fileCount 0

	if {![SafeArchivePath $arch] || [catch {set fd [open $arch wb]} err]} {
		logError [format $mc::CannotCreateFile $arch] ""
		return -1
	}
	fconfigure $fd -translation lf -encoding binary

	puts $fd "iveArch"
	puts -nonewline $fd "<TotalSize> "
	set offs(TotalSize) [tell $fd]
	puts $fd "           " ;# placeholder
	puts $fd "<Count> $Count"
	puts $fd "<Format> [join $formats ","]"
	puts -nonewline $fd "<Type> single"

	set TotalSize 0

	foreach FileName $sources {
		if {![string match http:* $FileName]} {
			set PathName [file join $baseDir $FileName]
			setInformation $progress [format $mc::PackFile [$procGetName $FileName]]

			puts $fd ""
			puts $fd "<-- H E A D -->"

			puts $fd "<FileName> $FileName"
			puts -nonewline $fd "<FileSize> "
			set offs($FileName,FileSize) [tell $fd]
			puts $fd "           " ;# placeholder
			puts $fd "<Compression> $compression"
			puts $fd "<Modified> $modified"

			foreach attr {Size Checksum} {
				puts -nonewline $fd "<$attr> "
				set offs($FileName,$attr) [tell $fd]
				puts $fd "           " ;# placeholder
			}

			puts $fd "<-- D A T A -->"

			lassign [$procWrite $PathName $fd $progress] FileSize Size Checksum
			incr TotalSize $FileSize
			incr fileCount

			foreach attr {FileSize Size Checksum} {
				seek $fd $offs($FileName,$attr) start
				puts -nonewline $fd [set $attr]
			}

			seek $fd 0 end
		}
	}

	seek $fd $offs(TotalSize) start
	puts -nonewline $fd $TotalSize
	close $fd

	return $fileCount
}


proc unpack {arch procGetName progress {destDir ""}} {
	if {![SafeArchivePath $arch] || [catch {set fd [open $arch "rb"]} err]} {
		logError [format $mc::CannotOpenArchive $arch] ""
		return 0
	}
	fconfigure $fd -translation lf -encoding binary
	set fileSize [file size $arch]
	set entries {}
	set hdr [dict create TotalSize 0]
	if {[gets $fd line] < 0} {
		logError [format $mc::NotAnArchive $arch] ""
		close $fd
		return 0
	}

	if {$line ne "iveArch"} {
		logError [format $mc::NotAnArchive $arch] ""
		close $fd
		return 0
	}

	set gotHead 0
	while {[gets $fd line] >= 0} {
		if {$line eq "<-- H E A D -->"} {
			set gotHead 1
			break
		}
		if {[regexp {<([A-Za-z]+)>[ 	]*(.*)} $line _ attr value]} {
			if {$attr in {TotalSize Count Format Type}} {
				dict set hdr $attr [string trim $value]
			}
		}
	}

	set totalSize [dict get $hdr TotalSize]
	if {![string is integer -strict $totalSize] || $totalSize < 0} {
		set totalSize 0
	}
	setMaxTick $progress [expr {$totalSize + 1}]

	if {[string length $destDir] == 0} {
		set destDir [file dirname $arch]
	}

	set rc 1

	while {$gotHead && [tell $fd] < $fileSize} {
		if {$line ne "<-- H E A D -->"} {
			logError [format $mc::CorruptedArchive $arch] ""
			close $fd
			return 0
		}
		set attrs {}
		set entry [dict create Compression raw]
		set gotData 0
		while {[gets $fd line] >= 0} {
			if {$line eq "<-- D A T A -->"} {
				set gotData 1
				break
			}
			if {[regexp {<([A-Za-z]+)>[ 	]*(.*)} $line _ attr value]} {
				if {$attr in {FileName URI FileSize Size Compression Checksum Modified}} {
					dict set entry $attr [string trim $value]
				}
			}
		}
		if {!$gotData} {
			logError [format $mc::CorruptedArchive $arch] ""
			close $fd
			return 0
		}
		foreach attr {FileName Size} {
			if {![dict exists $entry $attr]} {
				logError [format $mc::CorruptedHeader $arch] ""
				close $fd
				return 0
			}
		}
		set FileName [dict get $entry FileName]
		set Size [dict get $entry Size]
		set Compression [dict get $entry Compression]
		if {![string is integer -strict $Size] || $Size < 0} {
			logError [format $mc::CorruptedHeader $arch] ""
			close $fd
			return 0
		}
		set destFilename [SafeEntryPath $destDir $FileName]
		if {$destFilename eq ""} {
			logError [format $mc::CorruptedHeader $arch] ""
			close $fd
			return 0
		}
		setInformation $progress [format $mc::UnpackFile [$procGetName $FileName]]
		lappend entries $attrs
		if {[dict exists $entry URI] && [string match http:* [dict get $entry URI]]} {
			# TODO
		} else {
			set dir [file dirname $destFilename]
			if {![file exists $dir] && [catch { file mkdir $dir } err]} {
				logError [format $mc::CannotCreateFile $destFilename] ""
				set rc 0
				seek $fd $Size current
				tick $progress $Size
			} elseif {[catch {set f [open $destFilename wb]} err]} {
				logError [format $mc::CannotCreateFile $destFilename] ""
				set rc 0
				seek $fd $Size current 
				tick $progress $Size
			} else {
				set ok 1
				switch -- $Compression {
					zlib {
						fconfigure $f -buffering none
						lassign [::zlib::inflate $fd $f $Size [namespace current]::tick $progress] size crc
					}
					raw {
						fconfigure $f -buffering full -buffersize 65536
						set remaining $Size
						set crc 0
						while {$remaining > 0} {
							set data [read $fd [min $remaining 65536]]
							if {$data eq ""} {
								logError [format $mc::CorruptedArchive $arch] ""
								set rc 0
								set ok 0
								break
							}
							set remaining [expr {$remaining - [string length $data]}]
							tick $progress [string length $data]
							set crc [::zlib::crc $data $crc]
							puts -nonewline $f $data
						}
					}
					default {
						logError \
							[format $mc::FailedToExtractFile $FileName] \
							[format $mc::UnknownCompression $Compression] \
							;
						set rc 0
						set ok 0
						seek $fd $Size current 
						tick $progress $Size
					}
				}
				close $f
				if {$ok} {
					if {[dict exists $entry Modified]} {
						setModTime $destFilename [dict get $entry Modified]
					}
					if {[dict exists $entry Checksum]} {
						if {$crc != [dict get $entry Checksum]} {
							logError \
								[format $mc::ChecksumError $FileName] \
								[format $mc::ChecksumErrorDetail $destFilename] \
								;
							set rc 0
						}
					}
				} else {
					file delete $destFilename
				}
			}
		}
		if {[gets $fd line] < 0 || [gets $fd line] < 0} {
			break
		}
	}

	close $fd
	return $rc
}


proc GlobDir {dir subdir} {
	set result {}

	foreach f [glob -directory $dir *] {
		if {[file isdirectory $f]} {
			lappend result {*}[GlobDir $f [file join $subdir [file tail $f]]]
		} else {
			lappend result [file join $subdir [file tail $f]]
		}
	}

	return $result
}

} ;# namespace archive

# vi:set ts=3 sw=3:
