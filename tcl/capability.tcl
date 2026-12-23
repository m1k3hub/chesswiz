# ======================================================================
# ::capability -- one capability check for optional modules.
#
# Menu builders and context menus ask ::capability::present <module>
# instead of scattering [info commands]/[info procs] guards through the
# builders (PROPOSAL section 4, R14/R15). Tests and stripped builds can
# force a module absent with ::capability::override.
# ======================================================================

package require Tcl 8.5

namespace eval ::capability {
	variable Modules [dict create]
	variable Overrides [dict create]
}

# Probe scripts run at #0. A module is present when its probe returns a
# true value; an unknown module is present (nothing to guard).
proc ::capability::Define {module probe} {
	variable Modules
	dict set Modules $module $probe
}

proc ::capability::DefineAll {} {
	variable Modules
	set Modules [dict create]
	Define ai          {expr {[llength [info commands ::application::ai::analyze]] > 0 && [::application::ai::Ready $::application::ai::Config(provider)]}}
	Define assistant   {expr {[llength [info commands ::application::assistant::show]] > 0}}
	Define models      {expr {[llength [info commands ::application::ai::models::show]] > 0}}
	Define brief       {expr {[llength [info commands ::ai::brief::ask]] > 0}}
	Define studyplan   {expr {[llength [info commands ::ai::studyplan::run]] > 0}}
	Define training    {expr {[llength [info commands ::ai::cql::training]] > 0}}
	Define quality     {expr {[llength [info commands ::ai::cql::qualityReport]] > 0}}
	Define event       {expr {[llength [info commands ::ai::event::report]] > 0}}
	Define trend       {expr {[llength [info commands ::ai::trend::report]] > 0}}
	Define factcheck   {expr {[llength [info commands ::ai::factcheck::current]] > 0}}
	Define annotate    {expr {[llength [info commands ::ai::annotate::toggle]] > 0}}
	Define chooseengine {expr {[llength [info commands ::ai::engine::chooseDialog]] > 0}}
	Define voice       {expr {[llength [info commands ::application::voice::toggle]] > 0}}
	Define download    {expr {[llength [info commands ::application::download::run]] > 0}}
	Define onboarding  {expr {[llength [info commands ::application::onboarding::open]] > 0}}
	Define gamereview  {expr {[llength [info commands ::gamereview::open]] > 0}}
	Define simplemode  {expr {[llength [info commands ::simplemode::toggle]] > 0}}
	Define checkup     {expr {[llength [info commands ::checkup::open]] > 0}}
	Define migrate     {expr {[llength [info commands ::migrate::open]] > 0}}
	Define share       {expr {[llength [info commands ::share::exportCurrentGame]] > 0}}
	Define playengine  {expr {[llength [info commands ::playengine::open]] > 0}}
	Define online_actions {expr {[llength [info commands ::online::view::RegisterActions]] > 0}}
	Define ics         {expr {[llength [info commands ::ics::open]] > 0}}
	Define lichess     {expr {[llength [info commands ::lichess::open]] > 0}}
	Define lichess_social  {expr {[llength [info commands ::lichess::social::open]] > 0}}
	Define lichess_tv      {expr {[llength [info commands ::lichess::tv::open]] > 0}}
	Define lichess_events  {expr {[llength [info commands ::lichess::events::open]] > 0}}
	Define lichess_puzzles {expr {[llength [info commands ::lichess::puzzles::open]] > 0}}
	Define stream_overlay {expr {[llength [info commands ::stream::open]] > 0}}
	Define enginematch {expr {[llength [info commands ::enginematch::open]] > 0}}
	Define td         {expr {[llength [info commands ::td::ui::Open]] > 0 && [llength [info commands ::td::command::Execute]] > 0}}
	Define guessmove   {expr {[llength [info commands ::guessmove::start]] > 0}}
	Define endtrainer  {expr {[llength [info commands ::endtrainer::open]] > 0}}
	Define reptrainer  {expr {[llength [info commands ::reptrainer::open]] > 0}}
	Define playerdata  {expr {[llength [info commands ::playerdata::updateFide]] > 0}}
	Define filetypes   {expr {[llength [info commands ::menu::AssignFileTypes]] > 0}}
	Define legacyfonts {expr {[llength [info procs ::font::installChessBaseFonts]] > 0}}
	Define board3d     {expr {[llength [info commands ::board3d::openViewer]] > 0}}
	Define webgl3d     {expr {[llength [info commands ::board3d::openWebGLViewer]] > 0}}
	Define embed3d     {expr {[llength [info commands ::board3d::toggleEmbed]] > 0}}
	Define stream      {expr {[llength [info commands ::application::media::OpenStream]] > 0}}
	Define insights    {expr {[llength [info commands ::insights::show]] > 0}}
	Define playercard  {expr {[llength [info commands ::playercard::show]] > 0}}
	Define explorer    {expr {[llength [info commands ::application::explorer::positionChanged]] > 0}}
	Define tablebase   {expr {[llength [info commands ::tablebase::toggle]] > 0}}
	Define print       {expr {[llength [info commands ::print::game]] > 0}}
	Define report      {expr {[llength [info commands ::application::report::show]] > 0}}
	return
}

proc ::capability::Override {module value} {
	variable Overrides
	dict set Overrides $module [expr {$value ? 1 : 0}]
	if {[llength [info commands ::action::InvalidateAskRows]]} {
		::action::InvalidateAskRows
	}
}

proc ::capability::ClearOverrides {} {
	variable Overrides
	set Overrides [dict create]
	if {[llength [info commands ::action::InvalidateAskRows]]} {
		::action::InvalidateAskRows
	}
}

proc ::capability::present {module} {
	variable Modules
	variable Overrides
	if {[dict exists $Overrides $module]} { return [dict get $Overrides $module] }
	if {![dict exists $Modules $module]} { return 1 }
	if {[catch { uplevel #0 [dict get $Modules $module] } answer]} { return 0 }
	return [expr {$answer ? 1 : 0}]
}

::capability::DefineAll

# Action ownership is independent of visible/enabled predicates. This covers
# aliases as well as their menu rows, so an omitted predicate cannot advertise
# an operation whose implementation is missing.
namespace eval ::capability {
	variable ActionModules {
		online_actions {toolbar.online.resign toolbar.online.draw toolbar.online.takeback toolbar.online.abort toolbar.online.claim toolbar.online.flip toolbar.online.live toolbar.online.accept toolbar.online.decline toolbar.online.analyse toolbar.online.close toolbar.online.chat toolbar.online.autoqueen}
		ai {game.explain similar_games c3.games_like annotate_game opponent_brief study_plan database_trend factcheck_annotations training_set check_results menu.analysis.annotate menu.analysis.factcheck menu.training.studyplan menu.training.brief menu.training.training_set menu.training.check_results menu.db.reports.trends c2.explain_move c3.ask_about_game c6.explain_line c11.draft_comment c11.explain_comment c11.translate_comment explain_position menu.analysis.analyze menu.analysis.explain.comment menu.analysis.explain.line menu.analysis.explain.move menu.analysis.explain.position}
		annotate {annotate_game menu.analysis.annotate}
		assistant {menu.tools.assistant menu.view.panes.assistant}
		board3d {view.board3d.open}
		brief {opponent_brief menu.training.brief}
		chooseengine {menu.analysis.review_engine}
		download {download_games search_tournaments}
		onboarding {menu.tools.onboarding}
		gamereview {menu.analysis.game_review}
		simplemode {menu.view.simple_mode}
		checkup {menu.training.checkup}
		migrate {menu.file.migrate menu.tools.update_master}
		share {menu.file.share_card menu.help.copy_diagnostics menu.help.check_updates}
		embed3d {view.board3d.embed}
		endtrainer {menu.training.endgame}
		enginematch {menu.training.engine_match}
		td {menu.training.tournament_director}
		event {event_types menu.db.reports.timecontrol}
		explorer {c9.explorer.source c9.pane.explorer menu.analysis.explorer menu.view.panes.explorer}
		factcheck {factcheck_annotations menu.analysis.factcheck}
		filetypes {menu.tools.file_types}
		guessmove {menu.training.guess}
		ics {menu.training.play_online}
		insights {c5.insights c5.player.insights}
		legacyfonts {install_chessbase_fonts menu.tools.legacy_fonts}
		lichess {menu.training.play_lichess}
		lichess_events {menu.training.lichess_events}
		lichess_puzzles {menu.training.lichess_puzzles}
		lichess_social {menu.training.lichess_social}
		lichess_tv {menu.training.lichess_tv}
		models {menu.tools.choose_model}
		playengine {open_play_engine menu.training.play_engine}
		playercard {c5.player_card menu.tools.player_card}
		playerdata {update_player_data}
		print {print}
		quality {check_results menu.training.check_results}
		report {menu.view.panes.report}
		reptrainer {menu.training.repertoire}
		stream {c7.open_stream c9.media.stream open_stream}
		stream_overlay {menu.training.stream}
		studyplan {study_plan menu.training.studyplan}
		tablebase {c9.tablebase menu.analysis.tablebase.local menu.analysis.tablebase.online menu.analysis.tablebase.show menu.board.tablebase.local menu.board.tablebase.online menu.board.tablebase.show}
		training {training_set menu.training.training_set}
		trend {database_trend menu.db.reports.trends}
		voice {menu.tools.voice}
		webgl3d {view.board3d.webgl}
	}
	# Alias entry points can differ from the menu entry point of the
	# owning module. Guard the functions actually invoked by each alias.
	variable ActionCommands {
		game.explain ::application::ai::explainSelection
		c2.explain_move ::application::ai::explainSelection
		menu.analysis.explain.move ::application::ai::explainSelection
		menu.analysis.explain.line ::application::ai::explainLine
		c6.explain_line ::application::ai::explainLine
		menu.analysis.explain.comment ::application::ai::explainComment
		c11.explain_comment ::application::ai::explainComment
		c11.draft_comment ::comment::DraftComment
		c3.games_like ::ai::similar::report
		annotate_game ::ai::annotate::annotate
		opponent_brief ::ai::brief::build
		database_trend ::ai::trend::narrate
		event_types ::ai::event::profile
		detect_language ::ai::language::detect
		c11.detect_language ::ai::language::detect
		comment_kind ::ai::comment::kind
		c11.classify_comment ::ai::comment::kind
		diagnose_import ::ai::import::diagnose
		novelty_label ::ai::novelty::label
		structure_profile ::ai::cql::profile
		similar_games ::ai::similar::report
		find_similar ::ai::similar::script
		transcribe_media ::ai::transcript::transcribe
		set_position ::ai::setup::position
		engine_evaluate ::ai::engine::evaluate
		engine_check_move ::ai::engine::evaluate
		engine_play ::ai::engine::evaluate
	}
	# An action can remain useful when just one argument choice is absent.
	variable ArgumentModules {open_view {kind {player_card playercard event_report ai}}}
	variable ArgumentCommands {open_view {kind {event_report ::ai::eventreport::report}}}

	# The Ask field asks for every row on every keystroke, so the ownership
	# map is inverted once instead of scanning every module list per row.
	variable ActionModuleById [dict create]
	dict for {module ids} $ActionModules {
		foreach id $ids {
			if {[dict exists $ActionModuleById $id]} {
				dict lappend ActionModuleById $id $module
			} else {
				dict set ActionModuleById $id [list $module]
			}
		}
	}
}

proc ::capability::actionAvailable {id {arguments {}}} {
	variable ActionModuleById
	variable ArgumentModules
	variable ArgumentCommands
	variable ActionCommands
	if {[string match "td.*" $id] && ![present td]} {return 0}
	if {[dict exists $ActionCommands $id]
	 && ![llength [info commands [dict get $ActionCommands $id]]]} {return 0}
	if {[dict exists $ActionModuleById $id]} {
		foreach module [dict get $ActionModuleById $id] {
			if {![present $module]} {return 0}
		}
	}
	if {[dict exists $ArgumentCommands $id]} {
		dict for {param values} [dict get $ArgumentCommands $id] {
			if {![dict exists $arguments $param]} {continue}
			set value [dict get $arguments $param]
			if {[dict exists $values $value] && ![llength [info commands [dict get $values $value]]]} {return 0}
		}
	}
	if {[dict exists $ArgumentModules $id]} {
		dict for {param values} [dict get $ArgumentModules $id] {
			if {![dict exists $arguments $param]} {continue}
			set value [dict get $arguments $param]
			if {[dict exists $values $value] && ![present [dict get $values $value]]} {return 0}
		}
	}
	return 1
}

proc ::capability::availableArgs {id spec} {
	variable ArgumentModules
	if {![dict exists $ArgumentModules $id]} {return $spec}
	set result {}
	set changed 0
	foreach param $spec {
		lassign $param name opts
		if {[dict exists $ArgumentModules $id $name] && [dict exists $opts enum]} {
			set values {}
			foreach value [dict get $opts enum] {
				if {[actionAvailable $id [dict create $name $value]]} {lappend values $value}
			}
			if {$values ne [dict get $opts enum]} {set changed 1}
			dict set opts enum $values
		}
		lappend result [list $name $opts]
	}
	if {!$changed} {return $spec}
	return $result
}
