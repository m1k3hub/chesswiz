# Calabar and Chesswiz must agree on the positions offered in the lobby.
package require tcltest 2.5
source [file join [file dirname [info script]] app_wait.tcl]
::scidb::test::wait::ready

tcltest::test calabar-spotlight {Replay every featured line in the native game editor} -setup {
    set root [file dirname [file dirname [file normalize [info script]]]]
    set input [open [file join $root opening-report src features play spotlight.json] r]
    fconfigure $input -encoding utf-8
    try {
        set positions [::json::json2dict [read $input]]
    } finally {
        close $input
    }
    set gb $::application::pgn::Vars(gamebar)
    ::menu::gameNew .application
    update
    set id [::gamebar::selected $gb]
    set slot [::scidb::game::current]
} -body {
    if {![llength $positions]} { error "Missing spotlight positions" }
    foreach entry $positions {
        ::scidb::game::import $slot "[dict get $entry line] *" {} {} -encoding utf-8 -variation 0
        ::scidb::game::go end
        update
        set fen [::scidb::pos::fen]
        if {$fen ne [dict get $entry fen]} {
            error "[dict get $entry name] produced $fen"
        }
    }
    expr {[::gamebar::selected $gb] eq $id}
} -cleanup {
    ::gamebar::remove $gb $id
    update
} -result 1

::tcltest::cleanupTests
