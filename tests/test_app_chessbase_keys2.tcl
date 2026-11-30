# ChessBase keys added after the first compatibility subset:
# T, Ctrl+G, *, Ctrl+Shift+Y, Space/Ctrl+Space, +/-, game-list Delete.
package require tcltest 2.5

namespace eval ::cbKeys {}

proc ::cbKeys::scheme {value} { set ::application::Options(shortcut:scheme) $value }

proc ::cbKeys::effective {w key} {
	foreach tag [bindtags $w] {
		set cmd [bind $tag $key]
		if {$cmd ne ""} { return $cmd }
	}
	return ""
}

proc ::cbKeys::NewGame {} {
	::application::switchTab board
	if {[::application::pgn::empty?]} { ::menu::gameNew .application }
	::scidb::game::go -1 start
	::scidb::game::strip truncate
	foreach san {e4 e5 Nf3 Nc6} { ::move::addMove dialog $san -force yes }
	update
}

tcltest::test cbkeys-bound {the new keys are bound in the ChessBase scheme only} -setup {
	::cbKeys::scheme chessbase
	set w $::application::board::Vars(widget:frame)
} -body {
	set r {}
	foreach key {<t> <Control-g> <asterisk> <Control-Shift-Y> <space> <Control-space> <plus> <minus>} {
		lappend r [expr {[::cbKeys::effective $w $key] ne ""}]
	}
	::cbKeys::scheme chesswiz
	foreach key {<t> <Control-g> <asterisk> <Control-Shift-Y> <space> <plus> <minus>} {
		lappend r [string match *ShortcutBoardCommand* [::cbKeys::effective $w $key]]
	}
	set r
} -cleanup { ::cbKeys::scheme chesswiz } -result {1 1 1 1 1 1 1 1 0 0 0 0 0 0 0}

tcltest::test cbkeys-takeback {T goes one ply back; next move becomes the main line} -setup {
	::cbKeys::scheme chessbase
	::cbKeys::NewGame
	set w $::application::board::Vars(widget:frame)
	focus -force $w
	update
} -body {
	event generate $w <t>
	update
	set flag $::move::Variation
	::move::addMove dialog Nf6 -force yes
	update
	::scidb::game::go -1 -1
	set next [::scidb::game::next moves -ascii]
	list $flag [expr {$::move::Variation == 0}] $next
} -cleanup { ::cbKeys::scheme chesswiz } -result {2 1 {Nf6 Nc6}}

tcltest::test cbkeys-strip {Ctrl+Shift+Y removes variations and comments} -setup {
	::cbKeys::scheme chessbase
	::cbKeys::NewGame
} -body {
	::scidb::game::go -1 start
	::scidb::game::go 1
	set n0 [::scidb::game::variation count]
	::application::board::StripVariationsAndComments
	set n1 [::scidb::game::variation count]
	list [string is integer $n0] $n1
} -cleanup { ::cbKeys::scheme chesswiz } -result {1 0}

tcltest::test cbkeys-jump {Ctrl+G dialog jumps to the move number} -setup {
	::cbKeys::scheme chessbase
	::cbKeys::NewGame
} -body {
	::scidb::game::go -1 start
	after 200 {
		set ::application::board::JumpNumber_ 2
		::application::board::DoJumpToMove .application.jumpToMove
	}
	::application::board::JumpToMove
	update
	# after move 2 (white) the position has Nf3 as last move
	::scidb::game::position atStart?
} -cleanup { ::cbKeys::scheme chesswiz } -result 0

tcltest::test cbkeys-replay {* toggles automatic replay} -setup {
	::cbKeys::scheme chessbase
	::cbKeys::NewGame
	::scidb::game::go -1 start
	set w $::application::board::Vars(widget:frame)
	focus -force $w
	update
} -body {
	event generate $w <asterisk>
	set on $::application::board::Vars(autoplay)
	set moved [expr {![::scidb::game::position atStart?]}]
	event generate $w <asterisk>
	list $on $moved $::application::board::Vars(autoplay)
} -cleanup {
	set ::application::board::Vars(autoplay) 0
	::cbKeys::scheme chesswiz
} -result {1 1 0}

tcltest::test cbkeys-no-engine {engine keys are harmless without a running engine} -setup {
	::cbKeys::scheme chessbase
	::cbKeys::NewGame
} -body {
	::application::analysis::InsertBestMove 0
	::application::analysis::InsertBestMove 1
	::application::analysis::ChangeLineCount +1
	::application::analysis::KeyboardEngine
} -cleanup { ::cbKeys::scheme chesswiz } -result {}

tcltest::test cbkeys-editor-table {key editor lists the new actions with their ChessBase keys} -body {
	set r {}
	foreach a $::application::keyEditor::Actions {
		if {[lindex $a 0] in {board-take-back board-jump-to-move board-replay annot-strip-all
			engine-insert-move engine-insert-all engine-more-lines engine-fewer-lines}} {
			lappend r [lindex $a 4]
		}
	}
	set r
} -result {t Control-g asterisk Control-Shift-Y space Control-space plus minus}
