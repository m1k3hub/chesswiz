# ======================================================================
# Scidb App Test -- file picker dialog lifecycle and layout regressions
#
# Regression for:
# 1. File picker disappearing when navigating or clicking files:
#    `bind $w <Destroy> +[list set ...Priv($type:$w:result) {}]` in
#    tcl/dialogs/fileselectionbox.tcl had no `%W eq $w` guard and
#    stacked on reuse. Destroying any child widget inside the dialog
#    (notably `$w._Busy` from tk::busy hold/forget during ChangeDir /
#    Glob / SwitchLayout, or path breadcrumb widgets) triggered the
#    toplevel <Destroy> binding, waking vwait and withdrawing the dialog.
# 2. Switching to List Layout after sorting by Size or Modified raised
#    `column "modified" doesn't exist` in ::fsbox::filelist::SortColumn.
# 3. DetailedLayout / ListLayout used `catch { $t item delete 1 end }`
#    instead of `$t item delete all`.
# ======================================================================

package require Tcl 8.5
package require tcltest 2.5

tcltest::testConstraint x11 [expr {[tk windowingsystem] eq "x11"}]

namespace eval ::scidb::test::fp {
	variable tmpDir {}
	variable subDir {}
	variable sampleFile {}
	variable origLayout {}
	variable innerAid {}
}

proc ::scidb::test::fp::setupFixtures {} {
	variable tmpDir
	variable subDir
	variable sampleFile
	variable origLayout
	set tmpDir [file join [pwd] tests tmp-app fp-repro-[pid]]
	set subDir [file join $tmpDir sub]
	file delete -force $tmpDir
	file mkdir $subDir
	set sampleFile [file join $subDir sample.pgn]
	set fh [open $sampleFile w]
	puts $fh {[Event "Test"]}
	puts $fh {[Result "*"]}
	puts $fh {}
	puts $fh {1. e4 e5 *}
	close $fh
	if {[info exists ::fsbox::Options(show:layout)]} {
		set origLayout $::fsbox::Options(show:layout)
	}
}

proc ::scidb::test::fp::cleanupFixtures {} {
	variable tmpDir
	variable origLayout
	variable innerAid
	if {$innerAid ne ""} {
		catch { after cancel $innerAid }
		set innerAid ""
	}
	if {[winfo exists .application.__filedialog]} {
		catch { destroy .application.__filedialog }
	}
	if {$origLayout ne "" && [info exists ::fsbox::Options(show:layout)]} {
		set ::fsbox::Options(show:layout) $origLayout
	}
	if {$tmpDir ne ""} {
		catch { file delete -force $tmpDir }
	}
}

tcltest::test fsbox-open-survives-child-destroy {
	Navigating directories (which creates/destroys $w._Busy and breadcrumb widgets)
	must not close the file dialog prematurely, and selecting a file must succeed.
} -constraints x11 -setup {
	::scidb::test::fp::setupFixtures
} -body {
	set ::scidb::test::fp::stayedOpen 0
	set ::scidb::test::fp::dialogSeen 0
	set ::scidb::test::fp::childDestroyed 0
	set targetDir $::scidb::test::fp::subDir
	set targetFile $::scidb::test::fp::sampleFile

	set aid [after 250 [list apply {{targetDir targetFile} {
		set w .application.__filedialog
		if {![winfo exists $w] || [wm state $w] ne "normal"} { return }
		set ::scidb::test::fp::dialogSeen 1
		set fs $w.fsbox

		# Trigger child widget destruction: both an explicit child frame
		# and ::fsbox::ChangeDir (which runs tk::busy hold/forget -> $w._Busy).
		set probe [tk::frame $w.__child_probe__]
		destroy $probe
		set ::scidb::test::fp::childDestroyed 1
		::fsbox::ChangeDir $fs $targetDir

		set ::scidb::test::fp::innerAid [after 250 [list apply {{w fs targetFile} {
			set ::scidb::test::fp::innerAid ""
			if {[winfo exists $w] && [wm state $w] eq "normal"} {
				set ::scidb::test::fp::stayedOpen 1
				upvar #0 ::fsbox::${fs}::Vars Vars
				$Vars(widget:filename) delete 0 end
				$Vars(widget:filename) insert 0 [file tail $targetFile]
				::fsbox::InvokeOk $Vars(button:ok)
			}
		}} $w $fs $targetFile]]
	}} $targetDir $targetFile]]

	set res [::dialog::openFile \
		-parent .application \
		-directory $::scidb::test::fp::tmpDir \
		-filetypes [list [list "PGN files" {.pgn}]] \
		-title "Regression Test Open" \
	]
	after cancel $aid
	list $::scidb::test::fp::dialogSeen \
		$::scidb::test::fp::childDestroyed \
		$::scidb::test::fp::stayedOpen \
		[expr {[file normalize [lindex $res 0]] eq [file normalize $targetFile]}]
} -cleanup {
	::scidb::test::fp::cleanupFixtures
} -result {1 1 1 1}

tcltest::test fsbox-open-unblocks-on-toplevel-destroy {
	Destroying the dialog toplevel itself must unblock vwait cleanly and return empty.
} -constraints x11 -setup {
	::scidb::test::fp::setupFixtures
} -body {
	set aid [after 250 {
		set w .application.__filedialog
		if {[winfo exists $w]} {
			destroy $w
		}
	}]
	set res [::dialog::openFile \
		-parent .application \
		-directory $::scidb::test::fp::tmpDir \
		-title "Regression Test Destroy" \
	]
	after cancel $aid
	list $res [expr {".application.__filedialog" in $::dialog::fsbox::Priv(dialogs)}]
} -cleanup {
	::scidb::test::fp::cleanupFixtures
} -result {{} 0}

tcltest::test fsbox-open-no-stacking-destroy-bindings {
	Reusing the file dialog across multiple opens must not stack <Destroy> bindings.
} -constraints x11 -setup {
	::scidb::test::fp::setupFixtures
} -body {
	set bind1 ""
	set bind2 ""
	for {set i 1} {$i <= 2} {incr i} {
		set aid [after 200 [list apply {{i} {
			set w .application.__filedialog
			if {[winfo exists $w]} {
				set ::scidb::test::fp::bind_$i [bind $w <Destroy>]
				::fsbox::Cancel $w.fsbox
			}
		}} $i]]
		::dialog::openFile -parent .application -directory $::scidb::test::fp::tmpDir
		after cancel $aid
	}
	expr {$::scidb::test::fp::bind_1 eq $::scidb::test::fp::bind_2}
} -cleanup {
	::scidb::test::fp::cleanupFixtures
} -result 1

tcltest::test fsbox-sort-then-list-layout {
	Sorting by Modified in Details layout and switching to List layout must not error.
} -constraints x11 -setup {
	::scidb::test::fp::setupFixtures
	set ::fsbox::Options(show:layout) details
} -body {
	set ::scidb::test::fp::layoutErr ""
	set aid [after 250 {
		set w .application.__filedialog
		if {[winfo exists $w]} {
			set fs $w.fsbox
			if {[catch {
				::fsbox::filelist::SortColumn $fs modified
				update
				::fsbox::filelist::SwitchLayout $fs
				update
				::fsbox::filelist::SwitchLayout $fs
				update
				::fsbox::filelist::SortColumn $fs name
				update
			} err]} {
				set ::scidb::test::fp::layoutErr $err
			}
			::fsbox::Cancel $fs
		}
	}]
	::dialog::openFile -parent .application -directory $::scidb::test::fp::subDir
	after cancel $aid
	set ::scidb::test::fp::layoutErr
} -cleanup {
	::scidb::test::fp::cleanupFixtures
} -result {}

::tcltest::cleanupTests
return
