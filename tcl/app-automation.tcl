# Saved Chesswiz routines. Configuration and worker requests are data, never Tcl scripts.
::util::source app-automation

namespace eval ::automation {
	variable win .application.automation
	variable routines {}
	variable history {}
	variable queue {}
	variable active {}
	variable channel ""
	variable token ""
	variable timer ""
	variable initialized 0
	variable status "Ready"
	variable selected ""
	variable form
	variable tasks {
		package {Review, training and movie}
		analysis {Analyse games}
		training {Personalized training}
		movie {Create replay movies}
		maintenance {Clean database copy}
		prepare {Prepare for an opponent}
		review {Review my record}
		repertoire {Check my repertoire}
		train {Create a puzzle set}
		study_opening {Study an opening}
		play_match {Play an engine}
		engine_match {Run an engine match}
		import_and_clean {Import PGN or TWIC and check}
		publish_games {Export games}
		drill_repertoire {Drill my repertoire}
		td_round {Pair a Swiss round}
		workspace_preset {Apply workspace preset}
	}
	variable triggers {
		manual {Run manually} daily Daily weekly Weekly save {After saving a game} import {After importing a PGN}
	}
	variable days {Monday Tuesday Wednesday Thursday Friday Saturday Sunday}
	variable fields {
		prepare {name colour} review {games} repertoire {colour} train {games pattern}
		study_opening {opening after} play_match {engine color time_control elo}
		engine_match {engine1 engine2 match_games time_control opening}
		import_and_clean {path} publish_games {filename format name}
		drill_repertoire {repertoire colour} td_round {event path} workspace_preset {preset}
	}
	variable labels {
		name Player colour Side pattern Pattern opening Opening after {Continue with}
		engine Engine engine1 {First engine} engine2 {Second engine} color {Your side}
		time_control {Time control} elo Rating match_games Games path {File or twic}
		filename {Export file} format Format repertoire Repertoire event Event preset Workspace
		games {Game limit} player {Player contains} depth {Engine depth}
		source {Source file} output {Output folder} time {Local time} day Weekday
	}
	variable choices {
		colour {{} white black} color {white black} format {pgn html pdf}
		preset {analysis study database media 3d td minimal}
	}
}

namespace eval ::automation {
proc defaults {} {
	return [dict create title "" task analysis trigger manual enabled 1 day Monday time 18:00 \
		source "" output [file join $::scidb::dir::user automation] games 1 player "" depth 12 voice 0 \
		name "" colour "" pattern "" opening "" after "" engine "" engine1 "" engine2 "" \
		color white time_control 10+2 elo 1600 match_games 4 path "" filename "" format pgn \
		repertoire "" event "" preset analysis last "" options {}]
}

proc allowed {task} {
	variable fields
	if {[dict exists $fields $task]} { return manual }
	set result {manual daily weekly import}
	if {$task ne "maintenance"} { lappend result save }
	return $result
}

proc validate {job} {
	variable tasks
	variable fields
	variable days
	set task [dict get $job task]
	set trigger [dict get $job trigger]
	if {![dict exists $tasks $task] || $trigger ni [allowed $task]} { error "Invalid task or trigger." }
	if {[dict get $job enabled] ni {0 1} || [dict get $job voice] ni {0 1}} { error "Invalid options." }
	if {[dict exists $fields $task]} {
		set params [parameters $job]
		::application::assistant::workflow::BuildSteps $task $params me
		return
	}
	if {$task eq "maintenance"} {
		dict for {key value} [dict get $job options] {
			if {$key ni {encoding type version compact dedup tags moveInfo linked}} { error "Unknown maintenance option." }
		}
	}
	if {$trigger in {daily weekly}} {
		if {![regexp {^([01][0-9]|2[0-3]):[0-5][0-9]$} [dict get $job time]] ||
			[dict get $job day] ni $days} { error "Use a local time such as 18:00 and a valid weekday." }
	}
	if {[dict get $job output] eq ""} { error "Choose a folder for results." }
	set source [dict get $job source]
	if {$trigger in {daily weekly} || ($task eq "maintenance" && $trigger ne "import") || $source ne ""} {
		if {![file isfile $source]} { error "Choose a saved source file." }
	}
	if {$task eq "maintenance"} { return }
	if {$source ne "" && [string tolower [file extension $source]] ne ".pgn"} { error "Choose a UTF-8 PGN file." }
	foreach {field min max} {depth 4 24 games 1 100} {
		if {$task eq "movie" && $field eq "depth"} continue
		set n [dict get $job $field]
		if {![string is integer -strict $n] || $n < $min || $n > $max} {
			error "Choose $field between $min and $max."
		}
	}
}

proc parameters {job} {
	variable fields
	set params {}
	foreach k [dict get $fields [dict get $job task]] {
		dict set params $k [dict get $job $k]
	}
	return $params
}

proc saveState {} {
	variable routines
	variable history
	set path [file join $::scidb::dir::user automation.dat]
	set f [file tempfile tmp "$path.XXXXXX"]
	try {
		fconfigure $f -encoding utf-8
		puts $f [dict create routines $routines history $history]
		close $f
		file rename -force $tmp $path
	} finally {
		catch {close $f}
		catch {file delete $tmp}
	}
}

proc start {} {
	variable initialized
	variable routines
	variable history
	variable tasks
	variable status
	if {$initialized} { return }
	set initialized 1
	set path [file join $::scidb::dir::user automation.dat]
	if {![file exists $path]} { return }
	if {[catch {
		set f [open $path r]
		try {
			fconfigure $f -encoding utf-8
			set state [read $f]
		} finally { close $f }
		set loaded {}
		dict for {id item} [dict get $state routines] {
			set item [dict merge [defaults] $item]
			if {![regexp {^[0-9]+$} $id] || ![dict exists $tasks [dict get $item task]]
					|| [dict get $item trigger] ni [allowed [dict get $item task]]
					|| [dict get $item enabled] ni {0 1}} { error "Invalid routine." }
			dict set loaded $id $item
		}
		set recent [lrange [dict get $state history] 0 29]
		foreach item $recent {
			if {[llength $item] != 5} { error "Invalid run history." }
		}
		set history $recent
		set routines $loaded
		arm
	} msg]} { set status "Cannot load saved routines. $msg" }
}

# Only watch native commands when a routine uses the corresponding event.
proc arm {} {
	variable timer
	variable routines
	if {$timer ne ""} { after cancel $timer; set timer "" }
	set enabled {}
	dict for {id job} $routines {
		if {[dict get $job enabled]} { lappend enabled [dict get $job trigger] }
	}
	foreach {event cmd} {save ::scidb::game::save import ::scidb::db::import} {
		set handler [list ::automation::eventDone $event]
		trace remove execution $cmd leave $handler
		if {$event in $enabled} { trace add execution $cmd leave $handler }
	}
	if {"daily" in $enabled || "weekly" in $enabled} { set timer [after idle ::automation::tick] }
}

proc tick {} {
	variable timer
	variable routines
	variable days
	variable status
	set timer [after 30000 ::automation::tick]
	set now [clock seconds]
	lassign [clock format $now -format {%Y-%m-%d %H:%M %u}] today time day
	dict for {id job} $routines {
		set kind [dict get $job trigger]
		if {![dict get $job enabled] || $kind ni {daily weekly} || [dict get $job last] eq $today} continue
		if {$kind eq "weekly" && [dict get $job day] ne [lindex $days $day-1]} continue
		if {[string compare $time [dict get $job time]] < 0} continue
		# Claim today's slot before dispatch, including across a same-day restart.
		dict set routines $id last $today
		if {[catch {saveState} msg]} {
			dict set routines $id $job
			set status "Schedule paused. $msg"
			continue
		}
		submit $job
	}
}

proc eventDone {kind cmd code result op} {
	variable routines
	variable status
	if {$code != 0} { return }
	# Errors in a routine must never change the outcome of a successful native operation.
	if {[catch {
		if {$kind eq "save"} {
			if {$result ne "1"} { return }
		} else {
			set path [lindex $cmd 2]
			if {[string tolower [file extension $path]] ne ".pgn" || [lindex $result 0] <= 0} { return }
		}
		dict for {id job} $routines {
			if {![dict get $job enabled] || [dict get $job trigger] ne $kind} continue
			if {$kind eq "import"} { dict set job source $path }
			submit $job
		}
	} msg] == 1} { set status "Could not start routine. $msg" }
}

proc snapshot {} {
	set pos [::scidb::game::current]
	if {[catch {::scidb::game::toPGN modified -position $pos} pgn]} {
		set pgn [::scidb::game::toPGN original -position $pos]
	}
	return $pgn
}

proc submit {job} {
	variable queue
	variable fields
	set task [dict get $job task]
	if {[catch {
		validate $job
		dict set job snapshot ""
		if {![dict exists $fields $task] && [dict get $job source] eq ""} {
			if {$task eq "maintenance" || [dict get $job trigger] eq "import"} {
				error "This routine needs a PGN import."
			}
			dict set job snapshot [snapshot]
		}
	} msg]} {
		record $job Failed $msg ""
		return
	}
	lappend queue $job
	refresh
	if {$::automation::active eq "" && [llength $queue] == 1} { after idle ::automation::next }
}

proc next {} {
	variable queue
	variable active
	variable fields
	variable token
	variable status
	if {$active ne "" || ![llength $queue]} { return }
	set active [lindex $queue 0]
	set queue [lrange $queue 1 end]
	set task [dict get $active task]
	set status "Starting [dict get $active title]…"
	refresh
	if {[catch {
		if {[dict exists $fields $task]} {
			if {$::application::assistant::Priv(busy)} { error "Wait for the Assistant to finish first." }
			set reply [::application::assistant::workflow::run $task [parameters $active] 1]
			if {[string match "\x00later:*" $reply]} {
				set token $reply
				refresh
			} else { workflowResult $reply }
		} else {
			launch $active
		}
	} msg]} { finish Failed $msg }
}

proc resolved {id reply} {
	variable token
	if {$token eq "" || $token ne $id} { return 0 }
	workflowResult $reply
	return 1
}

proc workflowResult {reply} {
	if {[string match "Workflow * complete *" $reply]} {
		finish Done $reply
	} elseif {[string match "*cancelled*" $reply]} {
		finish Cancelled $reply
	} else { finish Paused $reply }
}

proc scriptPath {name} {
	set script [file join [file dirname [info nameofexecutable]] .. scripts $name]
	if {![file isfile $script]} { set script [file join $::scidb::dir::share scripts $name] }
	if {![file isfile $script]} { error "Missing $name" }
	return $script
}

proc encode {value} {
	return [binary encode base64 -maxlen 0 [encoding convertto utf-8 $value]]
}

proc launch {job} {
	variable channel
	variable active
	set task [dict get $job task]
	set src [dict get $job source]
	set dir [file normalize [dict get $job output]]
	file mkdir $dir
	set target [file join $dir [format "%s-%s-%s" $task [clock format [clock seconds] -format %Y%m%d-%H%M%S] [clock microseconds]]]
	dict set active target $target
	if {$src ne "" && ![file isfile $src]} { error "Cannot find $src" }
	if {$task eq "maintenance"} {
		set cmd [list [info nameofexecutable] -encoding utf-8 [scriptPath chesswiz-maintain.tcl] --pipe]
		set options [dict merge {dedup 1 compact 1} [dict get $job options]]
		set args [list $src $target {*}$options eco [file join $::scidb::dir::data eco.bin]]
		set key [format %08x [zlib crc32 [encoding convertto utf-8 [list $src $dir $options]]]]
		lappend args checkpoint [file join $::scidb::dir::user maintenance-cache $key.dat]
		if {[::scidb::db::get open? $src]} {
			if {[::scidb::db::get unsaved? $src]} { error "Save the database first." }
			lappend args expected [::scidb::db::count total $src]
		}
		set request [encode $args]
	} else {
		set engine {}
		if {$task ne "movie"} {
			set engine [lindex [::ai::engine::Resolve] 0]
			if {![llength $engine]} { error "Configure a UCI engine for reviews first." }
		}
		set cmd [list python3 -B [scriptPath chesswiz-study.py] [file join $::scidb::dir::user evaluations-v1.sqlite]]
		set args [list $task $src [dict get $job snapshot] $target]
		foreach k {player depth games voice} { lappend args [dict get $job $k] }
		lappend args {*}$engine
		set request [join [lmap field $args {encode $field}] " "]
	}
	set channel [open [list | {*}$cmd 2>@stderr] r+]
	fconfigure $channel -blocking 0 -buffering line -encoding utf-8
	puts $channel $request
	fileevent $channel readable [namespace code receive]
	refresh
}

proc receive {} {
	variable channel
	variable active
	variable status
	if {[catch {
		if {[gets $channel line] < 0} {
			if {[eof $channel]} { error "Worker stopped without a result." }
			return
		}
		if {![regexp {^(done|stage|error) (.*)$} $line -> kind payload]} { return }
		set msg [encoding convertfrom utf-8 [binary decode base64 $payload]]
		switch $kind {
			stage { set status $msg }
			done {
				if {[dict get $active task] eq "maintenance"} {
					set mode ""
					if {[dict exists $msg reused]} {
						set mode [format "\nReused %d source games. Read %d new games." [dict get $msg reused] [dict get $msg added]]
					}
					set msg [format "Verified %d games. Marked %d duplicates.\nPlayer corrections  %d    Tags  %d    Move fields  %d" \
						[dict get $msg saved] [dict get $msg duplicates] [dict get $msg renamed] [dict get $msg tags] [dict get $msg moveInfo]]
					append msg $mode
				}
				finish Done $msg [dict get $active target]
			}
			error {
				if {$msg eq "Cancelled"} { finish Cancelled $msg } else { finish Failed $msg }
			}
		}
	} msg] == 1} { finish Failed $msg }
}

proc stop {} {
	variable channel
	variable token
	variable status
	if {$channel ne ""} {
		set status "Cancelling…"
		catch {puts $channel cancel}
	} elseif {$token ne ""} {
		::application::assistant::workflow::cancel
	}
}

proc finish {outcome message {path ""}} {
	variable active
	variable channel
	variable token
	if {$channel ne ""} {
		fileevent $channel readable {}
		catch {close $channel}
		set channel ""
	}
	set token ""
	set job $active
	set active {}
	record $job $outcome $message $path
	if {[llength $::automation::queue]} { after idle ::automation::next }
}

proc record {job outcome message path} {
	variable history
	variable status
	set title [dict get $job title]
	set status "$outcome    •    [lindex [split $message \n] 0]"
	set item [list [clock format [clock seconds] -format {%b %d  %H:%M}] $title $outcome $message $path]
	set history [lrange [linsert $history 0 $item] 0 29]
	if {[catch {saveState} msg]} { append status "    Cannot save history. $msg" }
	refresh
}
}

namespace eval ::automation {
proc fromMaintenance {source folder options} {
	variable form
	variable win
	variable tasks
	show
	edit
	set form(task) maintenance
	set form(title) "Maintain [file tail $source]"
	set form(source) $source
	set form(output) $folder
	set form(options) $options
	$win.task set [dict get $tasks maintenance]
	layout
}

proc choose {key} {
	variable form
	variable win
	switch $key {
		output { set value [tk_chooseDirectory -parent $win] }
		filename { set value [tk_getSaveFile -parent $win] }
		default { set value [tk_getOpenFile -parent $win] }
	}
	if {$value ne ""} { set form($key) $value }
}

proc edit {{id ""}} {
	variable selected
	variable form
	variable routines
	variable tasks
	variable win
	set selected $id
	array set form [defaults]
	if {$id ne ""} {
		array set form [dict get $routines $id]
	} else {
		$win.saved selection set {}
	}
	$win.task set [dict get $tasks $form(task)]
	layout
}

proc changed {key} {
	variable win
	variable form
	variable tasks
	variable triggers
	if {$key eq "task"} {
		set form(task) [lindex [dict keys $tasks] [$win.task current]]
		if {$form(trigger) ni [allowed $form(task)]} { set form(trigger) manual }
	} else {
		set form(trigger) [lindex [allowed $form(task)] [$win.trigger current]]
	}
	layout
}

proc layout {} {
	variable form
	variable triggers
	variable fields
	variable labels
	variable choices
	variable days
	variable win
	set w $win.options
	destroy {*}[winfo children $w]
	set task $form(task)
	set kind $form(trigger)
	$win.trigger configure -values [lmap k [allowed $task] {dict get $triggers $k}]
	$win.trigger set [dict get $triggers $kind]
	set keys {}
	if {[dict exists $fields $task]} {
		set keys [dict get $fields $task]
		set hint "Uses the current workspace. Run manually and review any confirmation prompts."
		if {$task in {review repertoire}} { append hint " Set your name in the Assistant first." }
		if {$task eq "td_round"} { dict set labels path "Tournament file" }
		if {$task eq "import_and_clean"} { dict set labels path "PGN file or twic" }
	} else {
		switch $kind {
			manual {
				lappend keys source
				set hint "Leave the file blank to use the board, or select a UTF-8 PGN."
			}
			daily - weekly {
				if {$kind eq "weekly"} { lappend keys day }
				lappend keys time source
				set hint "Runs once on each due day while Chesswiz is open, including later starts that day."
			}
			save { set hint "Uses a snapshot of the game you just saved." }
			import { set hint "Reads each successfully imported PGN from disk." }
		}
		if {$task eq "maintenance"} {
			if {$kind eq "manual"} { set hint "Select a saved database or PGN." }
			if {$form(options) eq ""} {
				append hint " Creates a compacted copy without exact duplicates. Use Automate maintenance to customize."
			} else {
				set options $form(options)
				append hint " [dict get $options type] v[dict get $options version] · [dict get $options encoding]"
				foreach {key label} {dedup {mark duplicates} compact compact linked {saved player corrections}} {
					if {[dict exists $options $key] && [dict get $options $key] ne "0"} { append hint " · $label" }
				}
				foreach key {tags moveInfo} {
					if {[dict exists $options $key] && [llength [dict get $options $key]]} {
						append hint " · strip [join [dict get $options $key] {, }]"
					}
				}
			}
		} else {
			lappend keys player games
			if {$task ne "movie"} { lappend keys depth }
			if {$task in {package movie}} { lappend keys voice }
			append hint " Leave the player blank for both sides."
		}
		lappend keys output
		if {$kind ne "manual"} { lappend keys enabled }
	}
	dict set choices day $days
	set row 0
	foreach k $keys {
		set var ::automation::form($k)
		if {$k in {voice enabled}} {
			set label [expr {$k eq "voice" ? "Narrate moves in English" : "Enable automatic runs"}]
			ttk::checkbutton $w.$k -text $label -variable $var
			grid $w.$k -row $row -column 1 -sticky w -pady 4
		} else {
			ttk::label $w.l$k -text [dict get $labels $k]
			grid $w.l$k -row $row -column 0 -sticky w -padx {0 16}
			if {[dict exists $choices $k]} {
				ttk::combobox $w.$k -textvariable $var -values [dict get $choices $k] -state readonly
			} elseif {$k in {depth games match_games}} {
				ttk::spinbox $w.$k -textvariable $var -from [expr {$k eq "depth" ? 4 : 1}] \
					-to [expr {$k eq "depth" ? 24 : 100}]
			} else {
				ttk::entry $w.$k -textvariable $var
			}
			grid $w.$k -row $row -column 1 -sticky ew -pady 4
			if {$k in {source output path filename}} {
				ttk::button $w.b$k -text "…" -width 3 -command [namespace code [list choose $k]]
				grid $w.b$k -row $row -column 2 -padx {5 0}
			}
		}
		incr row
	}
	$win.hint configure -text $hint
	$win.remove configure -state [expr {$::automation::selected eq "" ? "disabled" : "normal"}]
	$win.run configure -state [expr {$kind eq "import" ? "disabled" : "normal"}]
}

proc collect {} {
	variable form
	variable tasks
	set job [array get form]
	foreach key {title output source player} { dict set job $key [string trim $form($key)] }
	if {[dict get $job title] eq ""} { dict set job title [dict get $tasks $form(task)] }
	if {$form(trigger) in {save import}} { dict set job source "" }
	if {$form(trigger) eq "manual"} { dict set job enabled 1 }
	foreach key {source output} {
		if {[dict get $job $key] ne ""} { dict set job $key [file normalize [dict get $job $key]] }
	}
	validate $job
	return $job
}

proc applyForm {action} {
	variable routines
	variable selected
	variable status
	variable win
	variable fields
	variable queue
	variable active
	if {$action eq "run"} {
		if {[catch {
			set job [collect]
			if {[dict exists $fields [dict get $job task]] && ($active ne "" || [llength $queue])} {
				error "Wait for pending jobs to finish before running a workspace workflow."
			}
			submit $job
		} msg]} { set status $msg }
		return
	}
	set old $routines
	if {[catch {
		if {$action eq "remove"} {
			dict unset routines $selected
			set id ""
		} else {
			set job [collect]
			set id $selected
			if {$id eq ""} { set id [clock microseconds] }
			if {[dict exists $routines $id]} {
				dict set job last [dict get $routines $id last]
			}
			dict set routines $id $job
		}
		saveState
	} msg]} {
		set routines $old
		set status $msg
		return
	}
	arm
	set selected $id
	refresh
	edit $id
	set status [expr {$id eq "" ? "Routine removed. Results are kept." : "Routine saved."}]
}

proc refresh {} {
	variable win
	variable routines
	variable triggers
	variable history
	variable active
	variable selected
	variable channel
	variable token
	variable queue
	if {![winfo exists $win]} { return }
	set saved $win.saved
	foreach id [$saved children {}] {
		if {![dict exists $routines $id]} { $saved delete $id }
	}
	dict for {id job} $routines {
		set kind [dict get $job trigger]
		set when [dict get $triggers $kind]
		if {$kind eq "weekly"} { set when [dict get $job day] }
		if {$kind in {daily weekly}} { append when "  [dict get $job time]" }
		if {![dict get $job enabled]} { set when Paused }
		if {![$saved exists $id]} { $saved insert {} end -id $id }
		$saved item $id -values [list [dict get $job title] $when]
	}
	if {$selected ne ""} { $saved selection set $selected }
	set tree $win.history
	$tree delete [$tree children {}]
	set n 0
	foreach item $history {
		$tree insert {} end -id $n -values [lrange $item 0 2]
		incr n
	}
	if {$n} { $tree selection set 0 }
	details
	set running "Idle"
	if {$active ne ""} { set running "Running    •    [dict get $active title]" }
	$win.running configure -text "$running     /     [llength $queue] queued"
	$win.stop configure -state [expr {$channel eq "" && $token eq "" ? "disabled" : "normal"}]
	$win.clear configure -state [expr {[llength $queue] ? "normal" : "disabled"}]
}

proc details {} {
	variable win
	variable history
	set i [$win.history selection]
	set message ""
	set dir ""
	if {$i ne ""} { lassign [lindex $history $i] date title state message dir }
	$win.detail configure -state normal
	$win.detail delete 1.0 end
	$win.detail insert end $message
	$win.detail configure -state disabled
	foreach {key file} {open {} study study.html play replay-01.mp4} {
		set ready [expr {$dir ne "" && [file exists [file join $dir $file]]}]
		$win.$key configure -state [expr {$ready ? "normal" : "disabled"}] \
			-command [namespace code [list openResult [file join $dir $file]]]
	}
}

proc openResult {path} {
	variable status
	if {[catch {::platform::sys::openURL $path} msg]} { set status $msg }
}

proc pick {} {
	variable selected
	variable win
	set id [$win.saved selection]
	if {$id ne "" && $id ne $selected} { edit $id }
}

proc show {} {
	variable win
	variable tasks
	variable selected
	variable routines
	start
	set w $win
	if {[winfo exists $w]} { wm deiconify $w; raise $w; return $w }
	toplevel $w -class Scidb
	wm title $w "Chesswiz    •    Automation Center"
	wm transient $w .application
	ttk::label $w.heading -text "Saved routines" -font TkHeadingFont
	ttk::button $w.new -text "New routine" -command ::automation::edit
	grid $w.heading -row 0 -column 0 -columnspan 2 -sticky w -padx 18 -pady 12
	grid $w.new -row 0 -column 2 -sticky e -padx 18
	foreach {key row columns} {
		saved 1 {Routine 233 Trigger 204}
		history 3 {When 118 Routine 212 Status 107}
	} {
		set tree $w.$key
		ttk::treeview $tree -show headings -selectmode browse -height 5 \
			-yscrollcommand [list $w.s$key set] -columns [dict keys $columns]
		dict for {col width} $columns {
			$tree heading $col -text $col -anchor w
			$tree column $col -width $width -anchor w
		}
		ttk::scrollbar $w.s$key -command [list $tree yview]
		grid $tree -row $row -column 0 -columnspan 3 -sticky nsew -padx {18 32}
		grid $w.s$key -row $row -column 2 -sticky nse -padx {0 16}
		grid rowconfigure $w $row -weight 1
	}
	bind $w.saved <<TreeviewSelect>> ::automation::pick
	bind $w.history <<TreeviewSelect>> ::automation::details
	ttk::label $w.recent -text "Recent runs" -font TkHeadingFont
	grid $w.recent -row 2 -column 0 -columnspan 3 -sticky w -padx 18 -pady {14 6}
	text $w.detail -height 3 -width 42 -wrap word -font TkDefaultFont -relief flat
	grid $w.detail -row 4 -column 0 -columnspan 3 -sticky ew -padx 18 -pady 6
	foreach {key label col} {open {Results folder} 0 study {Open study} 1 play {Play movie} 2} {
		ttk::button $w.$key -text $label
		grid $w.$key -row 5 -column $col -sticky ew -padx 16 -pady 8
		grid columnconfigure $w $col -weight 1
	}
	ttk::separator $w.sep -orient vertical
	grid $w.sep -row 0 -column 3 -rowspan 6 -sticky ns -pady 14
	ttk::label $w.editor -text "Routine settings" -font TkHeadingFont
	grid $w.editor -row 0 -column 4 -columnspan 3 -sticky w -padx 18
	ttk::frame $w.top
	grid $w.top -row 1 -column 4 -columnspan 3 -sticky new -padx 18
	grid columnconfigure $w.top 1 -weight 1
	foreach {key label row} {title Name 0 task Task 1 trigger Trigger 2} {
		ttk::label $w.top.l$key -text $label -width 12
		grid $w.top.l$key -row $row -column 0 -sticky w
		if {$key eq "title"} {
			ttk::entry $w.title -textvariable ::automation::form(title) -width 34
		} else {
			ttk::combobox $w.$key -state readonly -width 34
			bind $w.$key <<ComboboxSelected>> [namespace code [list changed $key]]
		}
		grid $w.$key -in $w.top -row $row -column 1 -sticky ew -pady 4
	}
	$w.task configure -values [dict values $tasks]
	ttk::frame $w.options
	grid columnconfigure $w.options 1 -weight 1
	grid $w.options -in $w.top -row 3 -column 0 -columnspan 2 -sticky ew -pady {6 0}
	grid $w.top -rowspan 3
	ttk::label $w.hint -wraplength 410 -justify left
	grid $w.hint -row 4 -column 4 -columnspan 3 -sticky w -padx 18 -pady 5
	foreach {key label col} {remove Remove 4 save {Save routine} 5 run {Run now} 6} {
		ttk::button $w.$key -text $label -command [namespace code [list applyForm $key]]
		grid $w.$key -row 5 -column $col -sticky ew -padx 16 -pady 8
		grid columnconfigure $w $col -weight 1
	}
	ttk::separator $w.line
	grid $w.line -row 6 -column 0 -columnspan 7 -sticky ew -pady 9
	ttk::label $w.running -font TkHeadingFont -width 50
	ttk::label $w.status -textvariable ::automation::status -width 70 -wraplength 560
	grid $w.running -row 7 -column 0 -columnspan 4 -sticky w -padx 18
	grid $w.status -row 8 -column 0 -columnspan 5 -sticky w -padx 18 -pady {4 14}
	ttk::button $w.stop -text "Cancel run" -command ::automation::stop
	ttk::button $w.clear -text "Clear queue" -command {set ::automation::queue {}; ::automation::refresh}
	ttk::button $w.close -text Close -command [list destroy $w]
	grid $w.stop -row 7 -column 4 -sticky e -padx 8
	grid $w.clear -row 7 -column 5 -sticky ew -padx 8
	grid $w.close -row 7 -column 6 -sticky ew -padx 16
	bind $w <Escape> [list destroy $w]
	if {$selected eq ""} { set selected [lindex [dict keys $routines] 0] }
	refresh
	edit $selected
	return $w
}
}
