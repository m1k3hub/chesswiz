# ======================================================================
# ::context -- the per-object context menus (PROPOSAL section 3, C1-C12)
#
# ONE builder per object type. Every row is an action registered in
# ::action with a context tag (C1..C12); the menu is generated from that
# registry record (label, accelerator, enabled/visible predicate), so a
# feature added to the registry is reachable by right-click and by the
# assistant at once.
#
# The first row of every posted menu is "What can I do here?" (decision
# 004). It passes a structured record of the clicked object to the
# assistant, through the egress gate in tcl/ai-egress.tcl.
#
# A menu with no object under the pointer is not posted at all (R8).
#
#   ::context::build <C1..C12> <menu> <object-dict>
#   ::context::post  <C1..C12> <menu> <object-dict> ?x y?
#   ::context::rows  <C1..C12> <object-dict>
#   ::context::ask   <C1..C12> <object-dict>
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source context
}

package require Tcl 8.5

namespace eval ::context {
	variable Menus [dict create]
	variable Labels
	variable Keys
	variable Contexts
	variable Flags
	variable Counter 0
	variable LastMenu ""
	variable AssistantSink ""
	variable LastRecord ""
}

namespace eval ::context::mc {
	set WhatCanIDo		"What can I do here?"
	set Withheld		"Not sent: this request would carry private data. Withheld: %s."
	set NothingToPost	"There is nothing to show for this object."

	# English defaults, restored before every language load.
	set ::context::DefaultMC {}
	foreach _name [lsort [info vars]] {
		if {[array exists $_name] || [string index [namespace tail $_name] 0] eq "_"} { continue }
		lappend ::context::DefaultMC [namespace tail $_name] [set $_name]
	}
	unset _name
}

proc ::context::ResetMC {} {
	foreach {name value} $::context::DefaultMC {
		set ::context::mc::$name $value
	}
	# The rows are declared after the defaults above were captured, so
	# restore their English labels from the English text in Labels.
	foreach id [array names ::context::Labels] {
		set ::context::mc::[LabelVar $id] $::context::Labels($id)
	}
	return
}
::mc::addDefaultReset ::context::ResetMC

# ----------------------------------------------------------------------
# Small helpers (Tcl 8.5: no dict get?).
# ----------------------------------------------------------------------
proc ::context::LabelVar {id} {
	return [string map {. _ : _ - _} $id]
}

# Native labels shared with the original object menus. Resolve at read time
# so language switches and later mc updates reach menus and the registry.
namespace eval ::context {
	variable NativeLabels
	array set NativeLabels {
		c1.board_setup ::board::options::mc::BoardSetup
		c1.copy_fen ::setup::board::mc::CopyFen
		c1.edit_annotation ::application::pgn::mc::EditAnnotation
		c1.flip_board ::overview::mc::RotateBoard
		c1.set_start_board ::setup::board::mc::SetStartBoard
		c1.set_start_position ::setup::position::mc::SetStartPosition
		c1.start.chess960 ::mc::VariantName(Chess960)
		c1.start.shuffle ::setup::board::mc::Shuffle
		c1.start.standard ::engine::mc::Variant(standard)
		c1.start_position ::gamebar::mc::StartPosition
		c10.auto_stretch ::table::mc::AutoStretchColumn
		c10.configure ::table::mc::Configure
		c10.fill_column ::table::mc::FillColumn
		c10.sort_asc ::gamestable::mc::SortAscending
		c10.sort_desc ::gamestable::mc::SortDescending
		c10.fit ::table::mc::FitColumns
		c10.hide ::table::mc::Hide
		c10.optimize ::table::mc::OptimizeColumns
		c10.show_column ::table::mc::ShowColumn
		c10.squeeze ::table::mc::SqueezeColumns
		c11.add_language ::comment::mc::AddLanguage
		c11.clear ::mc::Clear
		c11.copy ::mc::Copy
		c11.copy_text ::comment::mc::CopyText
		c11.cut ::mc::Cut
		c11.format ::comment::mc::Formatting
		c11.insert_emoticon ::comment::mc::InsertEmoticon
		c11.insert_symbol ::comment::mc::InsertSymbol
		c11.paste ::mc::Paste
		c11.redo ::mc::Redo
		c11.revert ::widget::mc::Label(revert)
		c11.select_all ::mc::SelectAll
		c11.switch_language ::comment::mc::SwitchLanguage
		c11.undo ::mc::Undo
		c12.clear_history ::game::mc::ClearHistory
		c12.close_tab ::gamebar::mc::CloseGame
		c12.copy_clipboard ::gamebar::mc::CopyThisGameToClipboard
		c12.copy_game ::gamebar::mc::CopyGame
		c12.import_game ::import::mc::ImportPgnGame
		c12.load_number ::gamebar::mc::LoadGameNumber
		c12.merge.game ::mc::Game
		c12.new.chess960 ::mc::VariantName(Chess960)
		c12.new.standard ::engine::mc::Variant(standard)
		c12.new_game ::gamebar::mc::GameNew
		c12.paste ::mc::Paste
		c12.paste.game ::mc::Game
		c12.paste.variation ::gamestable::mc::F_Variation
		c12.reload ::gamebar::mc::ReloadCurrentGame
		c12.save_game ::dialog::save::mc::SaveGame
		c2.add_variation ::move::mc::Action(variation)
		c2.collapse ::application::pgn::mc::CollapseVariations
		c2.comment_after ::comment::mc::CommentAfterMove
		c2.comment_before ::comment::mc::CommentBeforeMove
		c2.copy_comments ::application::pgn::mc::Command(copy:comments)
		c2.exchange_move ::move::mc::Action(exchange)
		c2.expand ::application::pgn::mc::ExpandVariations
		c2.import_game ::import::mc::ImportPgnGame
		c2.import_variation ::import::mc::ImportPgnVariation
		c2.insert_diagram ::application::pgn::mc::InsertDiagram
		c2.insert_diagram_black ::application::pgn::mc::InsertDiagramFromBlack
		c2.load_continuation ::move::mc::Action(load)
		c2.marks_palette ::marks::mc::MarksPalette
		c2.move_info ::application::pgn::mc::EditMoveInformation
		c2.new_main_line ::move::mc::Action(mainline)
		c2.promote_variation ::application::pgn::mc::Command(variation:promote)
		c2.redo ::mc::Redo
		c2.remove_variation ::application::pgn::mc::Command(variation:remove)
		c2.replace_move ::move::mc::Action(replace)
		c2.strip ::application::pgn::mc::Strip
		c2.strip.annotations ::application::pgn::mc::Command(strip:annotations)
		c2.strip.comments ::application::pgn::mc::Command(strip:comments)
		c2.strip.info ::application::pgn::mc::Command(strip:info)
		c2.strip.language ::comment::mc::Language
		c2.strip.marks ::application::pgn::mc::Command(strip:marks)
		c2.strip.moves ::application::pgn::mc::Command(strip:moves)
		c2.strip.truncate ::application::pgn::mc::Command(strip:truncate)
		c2.strip.variations ::application::pgn::mc::Command(strip:variations)
		c2.try_variation ::move::mc::Action(trial)
		c2.undo ::mc::Undo
		c3.browse ::browser::mc::BrowseGame
		c3.copy_game ::gamebar::mc::CopyGame
		c3.delete ::gamestable::mc::DeleteGame
		c3.edit_characteristics ::dialog::save::mc::EditCharacteristics
		c3.flags ::gamestable::mc::Flags
		c3.load ::browser::mc::LoadGame
		c3.merge ::browser::mc::MergeGame
		c3.open_url ::engine::mc::OpenUrl
		c3.overview ::gamestable::mc::F_Overview
		c3.sort.asc ::gamestable::mc::SortAscending
		c3.sort.column ::gamestable::mc::F_Date
		c3.sort.desc ::gamestable::mc::SortDescending
		c3.sort_asc ::gamestable::mc::SortAscending
		c3.sort_desc ::gamestable::mc::SortDescending
		c3.tournament ::gamestable::mc::ShowTournamentTable
		c4.close ::mc::Close
		c4.export.pgn ::application::database::mc::T_PGNFile
		c4.import.pgn ::application::database::mc::T_PGNFile
		c4.maintenance ::menu::mc::Maintenance
		c4.new.pgn ::application::database::mc::T_PGNFile
		c4.new_database ::application::database::mc::FileNew
		c4.open_database ::application::database::mc::FileOpen
		c4.open_recent ::application::database::mc::FileOpenRecent
		c4.properties ::application::database::mc::Properties
		c4.readonly ::database::switcher::mc::ReadOnly
		c4.save_changes ::application::database::mc::FileSaveChanges
		c4.search ::application::database::mc::Search
		c4.symbol.large ::application::database::mc::Large
		c4.symbol.small ::application::database::mc::Small
		c4.symbol_size ::application::database::mc::SymbolSize
		c5.event_table ::gamestable::mc::ShowTournamentTable
		c5.event_url ::engine::mc::OpenUrl
		c5.player_card ::playertable::mc::ShowPlayerCard
		c5.player_url ::engine::mc::OpenUrl
		c5.filtered.open_switcher ::application::database::mc::RepertoireOpenInSwitcher
		c5.filtered.save_working_set ::application::database::mc::SaveWorkingSet
		c5.site_url ::engine::mc::OpenUrl
		c6.add_all ::application::analysis::mc::Add(all)
		c6.add_include ::application::analysis::mc::Add(incl)
		c6.add_line ::application::analysis::mc::Add(line)
		c6.add_merge ::application::analysis::mc::Add(merge)
		c6.add_move ::application::analysis::mc::Add(move)
		c6.add_sequence ::application::analysis::mc::Add(seq)
		c6.best_first ::application::analysis::mc::BestFirstOrder
		c6.close_engine ::application::analysis::mc::CloseEngine
		c6.copy_fen ::setup::board::mc::CopyFen
		c6.insert_comment ::application::analysis::mc::InsertMoveAsComment
		c6.lines_per_variation ::application::analysis::mc::LinesPerVariation
		c6.lock_engine ::application::analysis::mc::LockEngine
		c6.multiple_variations ::application::analysis::mc::MultipleVariations
		c6.opponents_view ::application::analysis::mc::OpponentsView
		c6.setup_engine ::application::analysis::mc::SetupEngine
		c6.setup_eval_edges ::application::analysis::mc::SetupEvalEdges
		c8.automatic ::application::tree::mc::AutomaticSearch
		c8.inside_variations ::application::tree::mc::SearchInsideVariations
		c8.lock_reference ::application::tree::mc::LockReferenceBase
		c8.reference.none ::database::switcher::mc::None
		c8.reference_base ::application::tree::mc::ChooseReferenceBase
		c8.start_search ::application::tree::mc::StartSearch
		c9.amalgamate ::twm::mc::Amalgamate
		c9.analysis.best ::application::analysis::mc::BestFirstOrder
		c9.analysis.lines ::application::analysis::mc::LinesPerVariation
		c9.analysis.multi ::application::analysis::mc::MultipleVariations
		c9.analysis.opponents ::application::analysis::mc::OpponentsView
		c9.analysis.setup ::application::analysis::mc::SetupEngine
		c9.board_setup ::board::options::mc::BoardSetup
		c9.flip_board ::overview::mc::RotateBoard
		c9.fold ::application::twm::mc::FoldTitleBar
		c9.games.columns ::export::mc::Columns
		c9.hide_leaving ::application::twm::mc::HideWhenLeavingTab
		c9.maximise ::menu::mc::MaximisePane
		c9.not.diagrams ::pgn::setup::mc::Setup(Diagrams)
		c9.not.display ::application::pgn::mc::Display
		c9.not.emoticons ::pgn::setup::mc::Emoticons(show)
		c9.not.font_dec ::font::mc::DecreaseFontSize
		c9.not.font_inc ::font::mc::IncreaseFontSize
		c9.not.font_reset ::mc::Reset
		c9.not.language ::application::pgn::mc::LanguageSelection
		c9.not.markers ::pgn::setup::mc::Display(markers)
		c9.not.move_notation ::application::pgn::mc::MoveNotation
		c9.not.numbering ::pgn::setup::mc::Setup(numbering)
		c9.not.spacing ::pgn::setup::mc::ParLayout(use-spacing)
		c9.report.family ::dialog::choosefont::mc::Family
		c9.report.font ::dialog::choosefont::mc::Font
		c9.report.size ::export::mc::Size
		c9.start_position ::gamebar::mc::StartPosition
		c9.stay_on_top ::application::twm::mc::StayOnTop
		c9.tree.automatic ::application::tree::mc::AutomaticSearch
		c9.tree.reference ::application::tree::mc::ChooseReferenceBase

	}
}

proc ::context::L {id} {
	variable SortLabels
	if {[info exists SortLabels($id)] && [info exists $SortLabels($id)]} {
		return [set $SortLabels($id)]
	}
	variable Labels
	set var [LabelVar $id]
	# English is the source language: use the defaults in this file, so
	# switching back to English clears a previous translation.
	if {[info exists ::mc::langID] && $::mc::langID eq "en"} {
		if {[info exists Labels($id)]} { return $Labels($id) }
	}
	variable NativeLabels
	if {[info exists NativeLabels($id)] && [info exists $NativeLabels($id)]} {
		return [set $NativeLabels($id)]
	}
	if {[info exists ::context::mc::$var]} { return [set ::context::mc::$var] }
	if {[info exists Labels($id)]} { return $Labels($id) }
	return $id
}

proc ::context::Key {id} {
	variable Keys
	if {[info exists Keys($id)]} { return $Keys($id) }
	return ""
}


# Register one menu row as a registry action. <contexts> is the list of
# C1..C12 menus the row appears in.
proc ::context::Item {id text contexts {keys {}} {visible {}} {enabled {}}} {
	variable Labels
	variable Keys
	variable Contexts

	set Labels($id) $text
	set Keys($id) $keys
	set Contexts($id) $contexts
	# One translateable variable per row; language files override it.
	set var [LabelVar $id]
	if {![info exists ::context::mc::$var]} {
		namespace eval ::context::mc [list set $var $text]
	}

	# Pane-toggle aliases identify their target in the action id itself.
	set selectionArgs {{object {type object default {} description {Selected item and its action-specific details; uses the current selection when omitted.}}}}
	if {[string match c9.pane.* $id]} { set selectionArgs {} }
	if {![dict exists $::action::Registry $id]} {
		::action::register $id [dict create \
			label $text \
			label-command [list ::context::L $id] \
			object {} \
			args $selectionArgs \
			handler [list ::context::InvokeArgs $id] \
			what $text \
			ai 0 \
			context $contexts \
			doc $text \
		]
	} else {
		set record [::action::get $id]
		dict set record context $contexts
		dict set ::action::Registry $id $record
		if {[llength [info commands ::action::NoteRegistryChange]]} {
			::action::NoteRegistryChange
		}
	}
	if {$visible ne ""} {
		dict set ::context::Predicates $id visible $visible
		incr ::context::PredicateVersion
	}
	if {$enabled ne ""} {
		dict set ::context::Predicates $id enabled $enabled
		incr ::context::PredicateVersion
	}
	return $id
}

# The assistant row is a registry action too (VAL-REG-002): the context id
# and the object travel as action arguments, so the menu command can stay
# exactly [::action::run context.ask <args>].
proc ::context::RegisterCore {} {
	variable CoreRegistered

	if {[info exists CoreRegistered]} { return }
	set CoreRegistered 1
	if {[dict exists $::action::Registry context.ask]} { return }
	::action::register context.ask [dict create \
		label $::context::mc::WhatCanIDo \
		object {} \
		args {{object {type string default {}}} {cid {type string default C1}}} \
		handler ::context::AskArgs \
		what {} \
		ai 0 \
		context {C1 C2 C3 C4 C5 C6 C7 C8 C9 C10 C11 C12} \
		doc "Ask the assistant about this position" \
	]
}

# Operation aliases may accept a supplied filename without any selection.
# Otherwise the original context callback needs the same object as its menu.
proc ::context::NeedsObject {record {arguments {}}} {
	set handler [dict get $record handler]
	if {[lindex $handler 0] eq "::menu::InvokeOperationAlias"} {
		if {[::menu::OperationSupplied [lindex $handler 1] $arguments]} { return 0 }
		set handler [lindex $handler 2]
	}
	return [expr {[lindex $handler 0] eq "::context::InvokeArgs" && [dict get $record args] ne ""}]
}

proc ::context::InvokeArgs {id argsDict} {
	if {[string match c9.pane.* $id]} { return [Invoke $id [dict create paneUid [lindex [split $id .] end]]] }
	set object {}
	if {[dict exists $argsDict object]} {
		set object [dict get $argsDict object]
	} else {
		set object $argsDict
	}
	if {$object eq ""} {
		set selected [CurrentObjectFor $id]
		if {[llength $selected]} { set object [lindex $selected 1] }
	}
	return [Invoke $id $object]
}

proc ::context::AskArgs {argsDict} {
	set cid C1
	if {[dict exists $argsDict cid]} { set cid [dict get $argsDict cid] }
	set object {}
	if {[dict exists $argsDict object]} { set object [dict get $argsDict object] }
	return [Ask $cid $object]
}

namespace eval ::context {
	variable Predicates [dict create]
	variable PredicateVersion 0
	variable MenusVersion 0
	variable CascadeIdSet [dict create]
	variable CascadeIdSetVersion -1
}

proc ::context::InvalidateCascadeIdSet {} {
	variable CascadeIdSet
	variable CascadeIdSetVersion
	set CascadeIdSet [dict create]
	set CascadeIdSetVersion -1
	return
}

proc ::context::Define {cid rows} {
	variable Menus
	variable MenusVersion
	dict set Menus $cid [list list $rows]
	incr MenusVersion
	InvalidateCascadeIdSet
	if {[llength [info commands ::application::ask::ScheduleRefresh]]} {
		::application::ask::ScheduleRefresh
	}
	return
}

proc ::context::DefineObject {cid key rows} {
	variable Menus
	variable MenusVersion
	if {![dict exists $Menus $cid]} {
		dict set Menus $cid [list map [dict create]]
	}
	set entry [dict get $Menus $cid]
	if {[lindex $entry 0] eq "list"} {
		set map [dict create default [lindex $entry 1]]
	} else {
		set map [lindex $entry 1]
	}
	dict set map $key $rows
	dict set Menus $cid [list map $map]
	incr MenusVersion
	InvalidateCascadeIdSet
	if {[llength [info commands ::application::ask::ScheduleRefresh]]} {
		::application::ask::ScheduleRefresh
	}
	return
}

# ----------------------------------------------------------------------
# Rows: the declared menus. A row is one of
#   -                       separator
#   ask                     the assistant row
#   {header <kind>}         a disabled header (database/column/history)
#   {cascade <id> {ids...}} one cascade
#   <id>                    one action row
# ----------------------------------------------------------------------
proc ::context::Declare {} {
	variable Flags {}
	# --- C1: board square / position -------------------------------
	Item c1.set_start_board		"Set Start Board…"			C1
	Item c1.set_start_position	"Set Start Position…"		C1
	Item c1.start_position		"Start Position"			C1
	Item c1.start.standard		"Standard"					C1
	Item c1.start.chess960		"Chess960"					C1
	Item c1.start.symm960		"Symm960"					C1
	Item c1.start.shuffle		"Shuffle"					C1
	Item c1.start.setup			"Set Up Position…"			C1
	Item c1.insert_null			"Insert Null Move"			C1 {Control-0 Ctrl+0} {[GameLoaded] && ![GameOver]}
	Item c1.flip_board			"Flip Board"				C1 {Control-f Ctrl+F}
	Item c1.copy_fen			"Copy FEN"					C1
	Item c1.copy_diagram		"Copy Diagram"				C1
	Item c1.edit_annotation		"Edit Annotation…"			{C1 C2} {Control-a Ctrl+A}
	Item c1.board_setup			"Board Style…"				C1 {} {} {![BoardSetupOpen]}
	Item c1.find_lesson			"Find Video Lesson"			C1
	Define C1 {
		ask -
		c1.set_start_board
		c1.set_start_position
		{cascade c1.start_position {c1.start.standard c1.start.chess960 c1.start.symm960 c1.start.shuffle c1.start.setup}}
		-
		c1.insert_null
		-
		c1.flip_board
		-
		c1.copy_fen
		c1.copy_diagram
		c1.edit_annotation
		-
		c1.find_lesson
		-
		c1.board_setup
	}

	# --- C2: a move in the notation --------------------------------
	Item c2.load_continuation	"Load First Game with this Continuation"	C2 {l L}
	Item c2.replace_move		"Replace Move"				C2 {r R}
	Item c2.add_variation		"Add New Variation"			C2 {v V}
	Item c2.new_main_line		"New Main Line"				C2
	Item c2.try_variation		"Try Variation"				C2 {t T}
	Item c2.exchange_move		"Exchange Move"				C2
	Item c2.promote_variation	"Promote Variation"			C2
	Item c2.remove_variation	"Remove Variation"			C2
	Item c2.comment_after		"Edit Comment After"		C2 {Control-c Ctrl+C}
	Item c2.comment_before		"Edit Comment Before"		C2 {Control-Shift-c Ctrl+Shift+C}
	Item c2.marks_palette		"Marks Palette…"			C2 {Control-m Ctrl+M}
	Item c2.move_info			"Edit Move Information…"	C2
	Item c2.annotate			"Annotate"					C2
	Item c2.annot.prefix		"Prefix symbols"			C2
	Item c2.annot.infix			"Infix symbols"				C2
	Item c2.annot.suffix		"Suffix symbols"			C2
	Item c2.explain_move		"Explain Move"				C2
	Item c2.novelty				"Is This a Novelty?"			C2
	Item c2.insert_diagram		"Insert Diagram"			C2
	Item c2.insert_diagram_black "Insert Diagram from Black" C2
	Item c2.strip				"Strip"						C2
	Item c2.strip.moves			"Moves"						C2
	Item c2.strip.truncate		"Truncate"					C2
	Item c2.strip.variations	"Variations"				C2
	Item c2.strip.annotations	"Annotations"				C2
	Item c2.strip.info			"Move information"			C2
	Item c2.strip.marks			"Marks"						C2
	Item c2.strip.comments		"Comments"					C2
	Item c2.strip.language		"Language"					C2
	Item c2.copy_comments		"Copy Comments…"			C2
	Item c2.import_game		"Import PGN Game…"			C2
	Item c2.import_variation	"Import PGN Variation…"		C2
	Item c2.undo				"Undo …"					C2 {Control-z Ctrl+Z}
	Item c2.redo				"Redo …"					C2 {Control-y Ctrl+Y}
	Item c2.collapse			"Collapse Variations"		C2
	Item c2.expand				"Expand Variations"			C2
	Define C2 {
		ask
		-
		c2.load_continuation
		-
		c2.replace_move
		c2.add_variation
		c2.new_main_line
		c2.try_variation
		c2.exchange_move
		c2.promote_variation
		c2.remove_variation
		-
		c2.comment_after
		c2.comment_before
		c1.edit_annotation
		c2.marks_palette
		c2.move_info
		{cascade c2.annotate {c2.annot.prefix c2.annot.infix c2.annot.suffix}}
		-
		c2.explain_move
		c2.novelty
		-
		c2.insert_diagram
		c2.insert_diagram_black
		-
		{cascade c2.strip {c2.strip.moves c2.strip.truncate c2.strip.variations c2.strip.annotations c2.strip.info c2.strip.marks {cascade c2.strip.comments {c2.strip.language}}}}
		c2.copy_comments
		c2.import_game
		c2.import_variation
		-
		c2.undo
		c2.redo
		c2.collapse
		c2.expand
	}

	# --- C3: a game row in the game list ---------------------------
	Item c3.load				"Load Game"					C3 {space Space}
	Item c3.browse				"Browse Game…"				C3 {w W}
	Item c3.overview			"Overview…"					C3 {o O}
	Item c3.games_like			"Games Like This…"			C3
	Item c3.ask_about_game		"Ask About This Game"		C3
	Item c3.tournament			"Show Tournament Table…"	C3 {t T}
	Item c3.open_url			"Open URL"					C3 {u U}
	Item c3.merge				"Merge Game…"				C3
	Item c3.edit_characteristics "Edit Characteristics…"	C3
	Item c3.delete				"Delete / Undelete Game"	C3
	Item c3.flags				"Flags"						C3
	# The flags are the same set for every database; custom names come
	# from the database and are looked up when the menu is built.
	set flagRows {}
	if {[llength [info commands ::gamestable::column]]} {
		set flagId 0
		foreach flag {w b m e N p T K Q ! ? U * D G S ^ ~ =} {
			if {[info exists ::gamestable::mc::GameFlags($flag)]} {
				set text [set ::gamestable::mc::GameFlags($flag)]
			} else {
				set text $flag
			}
			set id c3.flag.[incr flagId]
			dict set Flags $id $flag
			Item $id $text C3
			lappend flagRows $id
		}
	}
	Item c3.copy_game			"Copy Game"					C3 {Control-c Ctrl+C}
	Item c3.paste_games			"Paste Game(s)"				C3 {Control-v Ctrl+V} {![ClipboardEmpty]} {}
	Item c3.sort_column			"Sort by this Column"		C3
	Item c3.sort_asc			"Sort Ascending"			C3
	Item c3.sort_desc			"Sort Descending"			C3
	Item c3.sort.column			"Date"						C3
	Item c3.sort.asc			"Ascending"					C3
	Item c3.sort.desc			"Descending"				C3
	Define C3 {
		ask
		-
		c3.load
		c3.browse
		c3.overview
		-
		c3.games_like
		c3.ask_about_game
		c3.tournament
		c3.open_url
		-
		c3.merge
		c3.edit_characteristics
		c3.delete
		{cascade c3.flags {}}
		c3.copy_game
		c3.paste_games
		-
		{cascade c3.sort_column {c3.sort.column}}
		{cascade c3.sort_asc {c3.sort.asc}}
		{cascade c3.sort_desc {c3.sort.desc}}
	}
	# The flags submenu is populated from the static flag table above.
	variable Menus
	variable MenusVersion
	if {[llength $flagRows]} {
		set rows [lindex [dict get $Menus C3] 1]
		set at [lsearch -exact $rows {cascade c3.flags {}}]
		if {$at >= 0} {
			set rows [lreplace $rows $at $at [list cascade c3.flags $flagRows]]
			dict set Menus C3 [list list $rows]
			incr MenusVersion
			InvalidateCascadeIdSet
		}
	}

	# --- C4: a database in the switcher ----------------------------
	Item c4.properties			"Properties…"				C4
	Item c4.open_new_tab		"Open in New Tab"			C4
	Item c4.close				"Close"						C4
	Item c4.search				"Search"					C4
	Item c4.search.current		"Current game"				C4
	Item c4.maintenance		"Maintenance"				C4
	Item c4.maintenance.compact "Compact database"			C4
	Item c4.reports			"Reports"					C4
	Item c4.reports.opening	"Opening report"			C4
	Item c4.import				"Import"					C4
	Item c4.import.pgn			"PGN file…"					C4
	Item c4.export				"Export"					C4
	Item c4.export.pgn			"PGN file…"					C4
	Item c4.export.lichess		"Lichess study…"			C4
	Item c4.save_changes		"Save Changes"				C4
	Item c4.readonly			"Read-only"					C4
	Item c4.new_database		"New Database"				C4
	Item c4.new.scid			"Chesswiz database…"		C4
	Item c4.new.pgn			"PGN file…"					C4
	Item c4.open_database		"Open Database…"			C4
	Item c4.open_recent		"Open Recent"				C4
	Item c4.symbol_size		"Symbol Size"				C4
	Item c4.symbol.small		"Small"						C4
	Item c4.symbol.normal		"Normal"					C4
	Item c4.symbol.large		"Large"						C4
	Item c4.help				"Help…"						C4
	Define C4 {
		ask
		-
		{header database}
		c4.properties
		c4.open_new_tab
		c4.close
		-
		{cascade c4.search {c4.search.current}}
		{cascade c4.maintenance {c4.maintenance.compact}}
		{cascade c4.reports {c4.reports.opening}}
		{cascade c4.import {c4.import.pgn}}
		{cascade c4.export {c4.export.pgn c4.export.lichess}}
		c4.save_changes
		c4.readonly
		-
		{cascade c4.new_database {c4.new.scid c4.new.pgn}}
		c4.open_database
		{cascade c4.open_recent {}}
		-
		{cascade c4.symbol_size {c4.symbol.small c4.symbol.normal c4.symbol.large}}
		c4.help
	}
	# A base-less switcher menu (R5): new/open/recent only.
	DefineObject C4 empty {
		ask
		-
		{cascade c4.new_database {c4.new.scid c4.new.pgn}}
		c4.open_database
		{cascade c4.open_recent {}}
	}

	# --- C5: player / event / site --------------------------------
	Item c5.player_card		"Show Player Card"			C5 {} {[::capability::present playercard]}
	Item c5.prep_report		"Prep Report…"				C5
	Item c5.insights			"Insights…"					C5 {} {[::capability::present insights]}
	Item c5.player_stats		"Player Statistics"			C5
	Item c5.structure_profile	"Position Types"				C5
	Item c5.player_url		"Open URL"					C5
	Item c5.event_table		"Show Tournament Table…"	C5
	Item c5.event_url			"Open URL"					C5
	Item c5.site_url			"Open URL"					C5
	Item c5.open_switcher		"Open Games in Switcher"	C5
	Item c5.save_working_set	"Save as Working Set"		C5
	Item c5.player.prep		"Prep Report"				C5
	Item c5.player.insights	"Insights"					C5 {} {[::capability::present insights]}
	DefineObject C5 player {
		ask
		-
		c5.player_card
		-
		c5.prep_report
		c5.insights
		c5.player_stats
		c5.structure_profile
		-
		{cascade c5.player_url {}}
		-
		c5.open_switcher
		c5.save_working_set
	}
	DefineObject C5 event {
		ask
		-
		c5.event_table
		c5.event_url
		-
		c5.open_switcher
		c5.save_working_set
	}
	DefineObject C5 site {
		ask
		-
		c5.site_url
		-
		c5.open_switcher
		c5.save_working_set
	}

	# Preserve the native labels of the two-row filtered group menus.
	Item c5.filtered.open_switcher "Open In Switcher" C5
	Item c5.filtered.save_working_set "Save Working Set..." C5
	# Additional named database rows use the same filtered-view operations.
	foreach kind {annotator position} {
		DefineObject C5 $kind {ask - c5.filtered.open_switcher c5.filtered.save_working_set}
	}

	# --- C6: an engine line in the analysis pane ------------------
	Item c6.add_move			"Add Move"					C6
	Item c6.add_sequence		"Add Sequence"				C6
	Item c6.add_line			"Add Line"					C6
	Item c6.add_all			"Add All"					C6
	Item c6.add_merge			"Add Merge"					C6
	Item c6.add_include		"Add Include"				C6
	Item c6.insert_comment		"Insert Move as Comment"	C6
	Item c6.explain_line		"Explain Line"				C6
	Item c6.pin_repertoire "Pin to Repertoire" C6
	Item c6.copy_line			"Copy Line"					C6
	Item c6.copy_fen			"Copy FEN"					C6
	Item c6.pause_resume		"Pause / Resume"			C6
	Item c6.close_engine		"Close Engine"				C6
	Item c6.lock_engine		"Lock Engine"				C6
	Item c6.opponents_view		"Opponents View"			C6
	Item c6.best_first			"Best-First Order"			C6
	Item c6.multiple_variations "Multiple Variations"		C6
	Item c6.multi.1			"1"							C6
	Item c6.multi.2			"2"							C6
	Item c6.multi.3			"3"							C6
	Item c6.multi.4			"4"							C6
	Item c6.multi.5			"5"							C6
	Item c6.multi.6			"6"							C6
	Item c6.multi.7			"7"							C6
	Item c6.multi.8			"8"							C6
	Item c6.lines_per_variation "Lines per Variation"		C6
	Item c6.lines.1			"1"							C6
	Item c6.lines.2			"2"							C6
	Item c6.lines.3			"3"							C6
	Item c6.lines.4			"4"							C6
	Item c6.setup_engine		"Setup Engine…"				C6
	Item c6.setup_eval_edges	"Setup Eval Edges…"			C6
	Define C6 {
		ask
		-
		c6.add_move
		c6.add_sequence
		c6.add_line
		c6.add_all
		c6.add_merge
		c6.add_include
		c6.insert_comment
		-
		c6.pin_repertoire
		c6.explain_line
		c6.copy_line
		c6.copy_fen
		-
		c6.pause_resume
		c6.close_engine
		c6.lock_engine
		c6.opponents_view
		c6.best_first
		{cascade c6.multiple_variations {c6.multi.1 c6.multi.2 c6.multi.3 c6.multi.4 c6.multi.5 c6.multi.6 c6.multi.7 c6.multi.8}}
		{cascade c6.lines_per_variation {c6.lines.1 c6.lines.2 c6.lines.3 c6.lines.4}}
		c6.setup_engine
		c6.setup_eval_edges
	}

	# --- C7: a media entry ----------------------------------------
	Item c7.play			"Play"						C7
	Item c7.open_report		"Open Report"				C7
	Item c7.transcribe		"Transcribe"					C7
	Item c7.open_stream		"Open Stream…"				C7 {} {[::capability::present stream]}
	Item c7.external			"Open in External Player"	C7
	Item c7.show_in_board	"Show in Board"				C7
	Item c7.sync_options	"Sync Options"				C7
	Item c7.sync.position	"Position follow"			C7
	Item c7.sync.timeline	"Timeline"					C7
	Define C7 {
		ask
		-
		c7.play
		-
		c7.open_report
		c7.transcribe
		c7.open_stream
		c7.external
		-
		c7.show_in_board
		{cascade c7.sync_options {c7.sync.position c7.sync.timeline}}
	}

	# --- C8: a tree row -------------------------------------------
	Item c8.move_actions		"move actions for this continuation"	C8
	Item c8.analyze			"Analyze This Position"		C8 {f4 F4}
	Item c8.start_search		"Start Search"				C8
	Item c8.search_mode		"Search Mode"				C8
	Item c8.search.exact		"Exact"						C8
	Item c8.search.slow		"Slow"						C8
	Item c8.search.fast		"Fast"						C8
	Item c8.automatic			"Automatic Search"			C8
	Item c8.inside_variations "Search Inside Variations"	C8
	Item c8.highlight			"Highlight Novelties"		C8
	Item c8.opening_report		"Opening Report…"			C8
	Item c8.reference_base		"Reference Base"			C8
	Item c8.reference.none		"None"						C8
	Item c8.lock_reference		"Lock Reference Base"		C8
	Item c8.copy_line			"Copy Line"					C8
	Item c8.save_line			"Save Line to Repertoire…"	C8
	Define C8 {
		ask
		-
		c8.move_actions
		c8.analyze
		-
		c8.start_search
		{cascade c8.search_mode {c8.search.exact c8.search.slow c8.search.fast}}
		c8.automatic
		c8.inside_variations
		c8.highlight
		c8.opening_report
		-
		{cascade c8.reference_base {c8.reference.none}}
		c8.lock_reference
		-
		c8.copy_line
		c8.save_line
	}

	# --- C9: a pane header (per-pane table) -----------------------
	Item c9.appearance		"Appearance"				C9
	Item c9.board_setup		"Board Style…"				C9
	Item c9.tablebase		"Show Tablebase"			C9 {} {[::capability::present tablebase]}
	Item c9.flip_board		"Flip Board"				C9
	Item c9.start_position	"Start Position"			C9
	Item c9.not.display		"Display"					C9
	Item c9.not.font			"Font Size"					C9
	Item c9.not.font_inc		"Increase"					C9
	Item c9.not.font_dec		"Decrease"					C9
	Item c9.not.font_reset	"Reset"						C9
	Item c9.not.spacing		"Spacing"					C9
	Item c9.not.numbering		"Numbering"					C9
	Item c9.not.markers		"Markers"					C9
	Item c9.not.diagrams		"Diagrams"					C9
	Item c9.not.emoticons		"Emoticons"					C9
	Item c9.not.configure		"Configure Notation…"		C9
	Item c9.not.move_notation "Move Notation"			C9
	Item c9.not.move_info		"Move Info"					C9
	Item c9.not.language		"Language Selection"		C9
	Item c9.games.columns		"Columns"					C9
	Item c9.games.sort		"Sort"						C9
	Item c9.games.filters		"Filters"					C9
	Item c9.games.presets		"Save Search Presets"		C9
	Item c9.table.filter		"Filter"					C9
	Item c9.tree.search_mode	"Search Mode"				C9
	Item c9.tree.automatic	"Automatic Search"			C9
	Item c9.tree.novelties	"Highlight Novelties"		C9
	Item c9.tree.reference	"Reference Base"			C9
	Item c9.analysis.setup	"Set Up Engine…"			C9
	Item c9.analysis.multi	"Multiple Variations"		C9
	Item c9.analysis.lines	"Lines per Variation"		C9
	Item c9.analysis.opponents "Opponents View"			C9
	Item c9.analysis.best	"Best-First Order"			C9
	Item c9.media.show		"Show in Board"				C9
	Item c9.media.sync		"Sync Options"				C9
	Item c9.media.stream		"Open Stream…"				C9
	Item c9.report.font		"Font"						C9
	Item c9.report.size		"Size"						C9
	Item c9.report.family		"Family"					C9

	Item c9.report.zoom		"Zoom"						C9
	Item c9.assistant.clear	"Clear Conversation"		C9
	Item c9.assistant.model	"Choose Model…"				C9


	Item c9.explorer.source	"Source"					C9 {} {[::capability::present explorer]}
	Item c9.maximise			"Maximise/Restore Pane"		C9
	Item c9.fold				"Fold Title Bar"			C9
	Item c9.amalgamate		"Amalgamate"				C9
	Item c9.float				"Float/Dock"				C9
	Item c9.stay_on_top		"Stay On Top"				C9
	Item c9.hide_leaving		"Hide When Leaving Tab"		C9
	Item c9.layout			"Layout"					C9
	Item c9.docking			"Docking Points"			C9
	Item c9.close				"Close Pane"				C9
	Item c9.pane.board		"Board pane"				C9
	Item c9.pane.notation	"Notation pane"				C9
	Item c9.pane.games		"Game list pane"			C9
	Item c9.pane.people		"Players / Events / Sites / Annotators / Positions panes"	C9
	Item c9.pane.tree		"Tree pane"					C9
	Item c9.pane.analysis	"Analysis pane"				C9
	Item c9.pane.media		"Media pane"				C9
	Item c9.pane.report		"Report / Info pane"		C9
	Item c9.pane.assistant	"Assistant pane"			C9
	Item c9.pane.explorer	"Explorer pane"				C9 {} {[::capability::present explorer]}

	DefineObject C9 board {
		ask
		-
		{cascade c9.appearance {}}
		c9.board_setup
		c9.tablebase
		c9.flip_board
		{cascade c9.start_position {c1.start.standard c1.start.chess960 c1.start.symm960 c1.start.shuffle c1.start.setup}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 editor {
		ask
		-
		{cascade c9.not.display {{cascade c9.not.font {c9.not.font_inc c9.not.font_dec c9.not.font_reset}} c9.not.spacing c9.not.numbering c9.not.markers c9.not.diagrams c9.not.emoticons c9.not.configure}}
		{cascade c9.not.move_notation {}}
		{cascade c9.not.move_info {}}
		{cascade c9.not.language {}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 games {
		ask
		-
		{cascade c9.games.columns {}}
		{cascade c9.games.sort {}}
		{cascade c9.games.filters {}}
		{cascade c9.games.presets {}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 people {
		ask
		-
		{cascade c9.games.columns {}}
		{cascade c9.games.sort {}}
		{cascade c9.table.filter {}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 tree {
		ask
		-
		{cascade c9.tree.search_mode {}}
		c9.tree.automatic
		c9.tree.novelties
		{cascade c9.tree.reference {}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 analysis {
		ask
		-
		c9.analysis.setup
		{cascade c9.analysis.multi {}}
		{cascade c9.analysis.lines {}}
		c9.analysis.opponents
		c9.analysis.best
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 media {
		ask
		-
		c9.media.show
		{cascade c9.media.sync {}}
		c9.media.stream
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 report {
		ask
		-
		{cascade c9.report.font {c9.report.size c9.report.family}}

		c9.report.zoom
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 assistant {
		ask
		-
		c9.assistant.clear
		c9.assistant.model

		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 explorer {
		ask
		-

		{cascade c9.explorer.source {}}
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}
	DefineObject C9 other {
		ask
		-
		c9.maximise
		c9.fold
		c9.amalgamate
		c9.float
		c9.stay_on_top
		c9.hide_leaving
		-
		{cascade c9.layout {}}
		c9.docking
		-
		c9.close
	}

	# --- C10: a table column header -------------------------------
	Item c10.sort_asc			"Sort Ascending"				C10
	Item c10.sort_desc			"Sort Descending"			C10
	Item c10.show_column		"Show Column"				C10
	Item c10.fill_column		"Fill Column"				C10
	Item c10.hide				"Hide"						C10
	Item c10.auto_stretch		"Auto Stretch Column"		C10
	Item c10.optimize			"Optimize Columns"			C10
	Item c10.fit				"Fit Columns"				C10
	Item c10.squeeze			"Squeeze Columns"			C10
	Item c10.configure		"Configure…"				C10
	Define C10 {
		ask
		-
		{header column}
		-
		c10.sort_asc
		c10.sort_desc
		-
		{cascade c10.show_column {}}
		c10.fill_column
		c10.hide
		c10.auto_stretch
		-
		c10.optimize
		c10.fit
		c10.squeeze
		c10.configure
	}

	# --- C11: a comment in the comment editor ---------------------
	Item c11.copy				"Copy"						C11
	Item c11.cut				"Cut"						C11
	Item c11.paste				"Paste"						C11
	Item c11.insert_symbol		"Insert Symbol"				C11
	Item c11.insert_emoticon	"Insert Emoticon"			C11
	Item c11.format			"Format"					C11
	Item c11.copy_text		"Copy Text"					C11
	Item c11.explain_comment	"Explain Comment"			C11
	Item c11.draft_comment		"Draft Comment"				C11
	Item c11.translate_comment "Translate Comment"			C11
	Item c11.classify_comment	"Classify Comment"			C11
	Item c11.detect_language	"Detect Language"			C11
	Item c11.undo				"Undo"						C11
	Item c11.redo				"Redo"						C11
	Item c11.select_all		"Select All"				C11
	Item c11.clear			"Clear"						C11
	Item c11.revert			"Revert"					C11
	Item c11.switch_language	"Switch Language"			C11
	Item c11.add_language		"Add Language"				C11
	Item c11.display_emoticons "Display Emoticons"			C11
	Define C11 {
		ask
		-
		c11.copy
		c11.cut
		c11.paste
		{cascade c11.insert_symbol {}}
		{cascade c11.insert_emoticon {}}
		{cascade c11.format {}}
		{cascade c11.copy_text {}}
		-
		c11.explain_comment
		c11.draft_comment
		{cascade c11.translate_comment {}}
		c11.classify_comment
		c11.detect_language
		-
		c11.undo
		c11.redo
		c11.select_all
		c11.clear
		c11.revert
		-
		{cascade c11.switch_language {}}
		{cascade c11.add_language {}}
		c11.display_emoticons
	}

	# --- C12: the game bar (a game tab) ---------------------------
	Item c12.clear_history	"Clear History"				C12
	Item c12.new_game		"New Game"					C12
	Item c12.new.standard	"Standard"					C12
	Item c12.new.chess960	"Chess960"					C12
	Item c12.load_number	"Load Game Number…"			C12
	Item c12.import_game	"Import PGN Game…"			C12
	Item c12.save_game		"Save Game"					C12
	Item c12.save.replace	"Replace"					C12
	Item c12.save.replace_moves "Replace Moves"			C12
	Item c12.save.new		"Add as New"				C12
	Item c12.save.repertoire "Add to Repertoire"		C12
	Item c12.save.line		"Add Line"					C12
	Item c12.reload			"Reload from Database"		C12
	Item c12.copy_game		"Copy Game"					C12
	Item c12.copy_clipboard "Copy Game to Clipboard"	C12
	Item c12.paste			"Paste"						C12
	Item c12.paste.variation "Variation"				C12
	Item c12.paste.game		"Game"						C12
	Item c12.merge			"Merge"						C12
	Item c12.merge.game		"Game"						C12
	Item c12.export			"Export Game…"				C12
	Item c12.remove_history "Remove from History"		C12
	Item c12.close_tab		"Close Game Tab"			C12
	Define C12 {
		ask
		-
		{header history}
		c12.clear_history
		-
		{cascade c12.new_game {c12.new.standard c12.new.chess960}}
		c12.load_number
		c12.import_game
		-
		{cascade c12.save_game {c12.save.replace c12.save.replace_moves c12.save.new c12.save.repertoire c12.save.line}}
		c12.reload
		-
		c12.copy_game
		c12.copy_clipboard
		{cascade c12.paste {c12.paste.variation c12.paste.game}}
		{cascade c12.merge {c12.merge.game}}
		c12.export
		-
		c12.remove_history
		c12.close_tab
	}
	return
}

# vi:set ts=3 sw=3:

# ----------------------------------------------------------------------
# Selecting the row set: C4 has a base-less form, C5 depends on the
# object kind, C9 on the pane uid.
# ----------------------------------------------------------------------
proc ::context::ObjectKey {cid object} {
	switch -- $cid {
		C4 {
			set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			if {$base eq ""} { return empty }
			return default
		}
		C5 {
			if {[dict exists $object kind]} { return [dict get $object kind] }
			return player
		}
		C9 {
			set uid [expr {[dict exists $object paneUid] ? [dict get $object paneUid] : ""}]
			set name [lindex [split $uid :] 0]
			switch -- $name {
				board { return board }
				editor - notation - pgn { return editor }
				games - dbgames { return games }
				players - events - sites - annotators - positions - player - event - site { return people }
				tree { return tree }
				analysis { return analysis }
				media { return media }
				report - information - info { return report }
				assistant { return assistant }
				explorer - eco { return explorer }
			}
			return other
		}
	}
	return default
}

proc ::context::Rows {cid object} {
	variable Menus
	if {![dict exists $Menus $cid]} { return {} }
	set entry [dict get $Menus $cid]
	switch -- [lindex $entry 0] {
		list { return [lindex $entry 1] }
		map {
			set menu [lindex $entry 1]
			set key [ObjectKey $cid $object]
			if {[dict exists $menu $key]} {
				set rows [dict get $menu $key]
				if {$cid eq "C5" && [dict exists $object sortTable]} {
					set rows [concat $rows [NamedSortRows $object]]
				}
				return $rows
			}
			if {[dict exists $menu default]} { return [dict get $menu default] }
			return {}
		}
	}
	return {}
}

# Return a one-element list containing a cascade's children, or an empty
# list when this pane does not declare that cascade. The wrapper preserves
# the distinction between an empty cascade and an ordinary command.
proc ::context::FindCascade {rows id} {
	foreach row $rows {
		if {[lindex $row 0] ne "cascade"} { continue }
		if {[lindex $row 1] eq $id} { return [list [lindex $row 2]] }
		set found [FindCascade [lindex $row 2] $id]
		if {[llength $found]} { return $found }
	}
	return {}
}

proc ::context::CollectCascadeIds {rows setVar} {
	upvar 1 $setVar idSet
	foreach row $rows {
		if {[lindex $row 0] ne "cascade"} { continue }
		dict set idSet [lindex $row 1] 1
		CollectCascadeIds [lindex $row 2] idSet
	}
}

proc ::context::EnsureCascadeIdSet {} {
	variable Menus
	variable MenusVersion
	variable CascadeIdSet
	variable CascadeIdSetVersion
	if {![info exists Menus]} { return {} }
	if {![info exists MenusVersion]} { set MenusVersion 0 }
	if {![info exists CascadeIdSet] || ![info exists CascadeIdSetVersion] \
	 || $CascadeIdSetVersion != $MenusVersion} {
		set CascadeIdSet [dict create]
		dict for {cid entry} $Menus {
			switch -- [lindex $entry 0] {
				list { CollectCascadeIds [lindex $entry 1] CascadeIdSet }
				map {
					dict for {_ rows} [lindex $entry 1] {
						CollectCascadeIds $rows CascadeIdSet
					}
				}
			}
		}
		set CascadeIdSetVersion $MenusVersion
	}
	return $CascadeIdSet
}

proc ::context::CollectDeclaredIds {rows outVar} {
	upvar 1 $outVar out
	foreach row $rows {
		if {![llength $row] || $row eq "-"} { continue }
		set kind [lindex $row 0]
		if {$kind eq "ask" || $kind eq "header"} { continue }
		if {$kind eq "cascade"} {
			lappend out [lindex $row 1]
			CollectDeclaredIds [lindex $row 2] out
		} else {
			lappend out $row
		}
	}
}

# All declared action/cascade ids for <cid>/<object> without evaluating
# ::menu::state predicates. Used by AskStamp to check live inputs cheaply.
proc ::context::DeclaredIds {cid object} {
	set out {}
	CollectDeclaredIds [Rows $cid $object] out
	return $out
}

# Action ids with a direct non-cascade rule in ObjectRule. Pure cascades only
# depend on whether any child is runnable, which is already covered by their
# children's own predicates in AskStamp/AskLiveInputs.
proc ::context::HasDirectObjectRule {id} {
	if {![string match {c[0-9]*} $id]} { return 0 }
	if {$id in {c2.add_variation c2.replace_move c2.strip c2.comment_before c2.comment_after \
		c3.paste_games c3.sort_column c3.sort_asc c3.sort_desc c3.sort.column c3.sort.asc c3.sort.desc \
		c3.delete c3.flags c3.open_url c4.save_changes c4.import.pgn c5.player_url \
		c9.layout c9.float c9.maximise c9.stay_on_top c9.hide_leaving c9.analysis.best c9.analysis.opponents \
		c11.copy_text c11.add_language c11.switch_language c12.remove_history}} { return 1 }
	if {[string match c2.strip.* $id] || [string match c3.flag.* $id] \
	 || [string match c5.sort.* $id] || ([string match c6.* $id] && $id ni {c6.copy_fen c6.copy_line c6.setup_engine c6.setup_eval_edges})} {
		return 1
	}
	return 0
}

proc ::context::HasObjectRule {id} {
	if {![string match {c[0-9]*} $id]} { return 0 }
	if {[dict exists [EnsureCascadeIdSet] $id]} { return 1 }
	return [HasDirectObjectRule $id]
}

proc ::context::ActionCascade {id object} {
	variable Menus
	if {[dict exists $object call] || [dict exists $object webUrl] || [dict exists $object notationOption]} { return {} }
	if {![info exists Menus]} { return {} }
	if {[llength [info commands EnsureCascadeIdSet]] && ![dict exists [EnsureCascadeIdSet] $id]} { return {} }
	if {![info exists ::action::Registry] || ![dict exists $::action::Registry $id]} { return {} }
	set record [dict get $::action::Registry $id]
	foreach cid [dict get $record context] {
		set found [FindCascade [Rows $cid $object] $id]
		if {[llength $found]} { return [list $cid [lindex $found 0]] }
	}
	return {}
}

proc ::context::RunnableChildren {rows object} {
	set pre [dict create objectResolved 1 \
		gameLoaded [expr {[llength [info commands ::menu::GameLoaded]] ? [::menu::GameLoaded] : 1}] \
		onDb [expr {[llength [info commands ::menu::OnDatabaseTab]] ? [::menu::OnDatabaseTab] : 0}] \
		boardOnly [expr {[llength [info commands ::menu::BoardOnlyLayout]] ? [::menu::BoardOnlyLayout] : 0}]]
	foreach row $rows {
		if {$row eq "-" || [lindex $row 0] in {ask header}} { continue }
		if {[lindex $row 0] eq "cascade"} {
			set id [lindex $row 1]
		} else { set id $row }
		if {[Visible $id $object $pre] && [Enabled $id $object $pre]} { return 1 }
	}
	return 0
}

# ----------------------------------------------------------------------
# Predicates (R1..R16 where the object carries the facts).
# ----------------------------------------------------------------------
proc ::context::GameLoaded {} {
	if {[catch { ::scidb::game::current } pos]} { return 0 }
	return [expr {$pos >= 0}]
}

proc ::context::GameOver {} {
	if {[catch { ::scidb::game::query over } over]} { return 0 }
	return $over
}

proc ::context::BoardSetupOpen {} {
	if {[llength [info commands ::board::options::isOpen]]} {
		return [::board::options::isOpen]
	}
	return 0
}

proc ::context::ClipboardEmpty {} {
	return [::game::clipboard::hidden?]
}

proc ::context::Visible {id object {pre {}}} {
	set st [::menu::state $id $object {} 1 $pre]
	set visible [dict get $st visible]
	# R6/R7: the engine group belongs to a running line engine.
	if {$id in {c6.pause_resume c6.close_engine c6.lock_engine c6.opponents_view
			c6.best_first c6.multiple_variations c6.lines_per_variation}} {
		set running [::menu::EngineRunning]
		if {[dict exists $object engine]} {
			set engine [dict get $object engine]
			set running [expr {[string is integer -strict $engine]
				? ($engine >= 0 ? 1 : 0)
				: ($engine ne "" && $engine ne "-1" ? 1 : 0)}]
		}
		if {!$running} { set visible 0 }
	}
	# R10: strip and comment-before need a move; truncate needs mid-game.
	if {$id in {c2.comment_before c2.strip.moves c2.strip.truncate}} {
		set ply 0
		if {[dict exists $object ply]} {
			set ply [dict get $object ply]
		} else {
			catch { set ply [::scidb::game::ply] }
		}
		if {$ply <= 0} { set visible 0 }
	}
	if {$id eq "c2.strip.truncate" && $visible} {
		set over 0
		if {[dict exists $object over]} {
			set over [dict get $object over]
		} else {
			catch { set over [::scidb::game::query over] }
		}
		if {$over} { set visible 0 }
	}
	# R12: dock-only rows only while docked.
	if {$id in {c9.fold c9.amalgamate c9.docking}} {
		set uid [expr {[dict exists $object paneUid] ? [dict get $object paneUid] : ""}]
		set twm [expr {[dict exists $object twm] ? [dict get $object twm] : ""}]
		if {[::menu::PaneFloating $uid $twm]} { set visible 0 }
	}
	# R13: the report font/print group needs the HTML report surface.
	if {$id in {c9.report.font c9.report.size c9.report.family c9.report.zoom}} {
		if {[::menu::NoHtmlReport]} { set visible 0 }
	}
	return $visible
}

proc ::context::Enabled {id object {pre {}}} {
	set st [::menu::state $id $object {} 0 $pre]
	set enabled [dict get $st enabled]
	switch -- $id {
		c3.paste_games {
			set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			set variant [expr {[dict exists $object variant] ? [dict get $object variant] : ""}]
			if {$base eq ""} { catch { set base [::scidb::db::get name] } }
			if {$variant eq ""} { catch { set variant [::scidb::db::get variant?] } }
			set enabled [expr {$enabled && [::game::clipboard::reason $base $variant] eq "" ? 1 : 0}]
		}
		c4.save_changes {
			if {[dict exists $object modified]} {
				set enabled [expr {$enabled && [dict get $object modified] ? 1 : 0}]
			}
		}
	}
	return $enabled
}

proc ::context::WhyDisabled {id object} {
	switch -- $id {
		c3.paste_games {
			set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			set variant [expr {[dict exists $object variant] ? [dict get $object variant] : ""}]
			if {$base eq ""} { catch { set base [::scidb::db::get name] } }
			if {$variant eq ""} { catch { set variant [::scidb::db::get variant?] } }
			return [::game::clipboard::reason $base $variant]
		}
	}
	return ""
}

# ----------------------------------------------------------------------
# The action ids the menu for <cid> would post for <object>, in row order.
# Walks the same declared rows and visibility predicates as BuildRows, so
# the Ask list can scope C9 rows to the current pane's own menu. Cascade
# ids are included (a posted cascade is a row), separators, headers and
# the assistant row are not.
# ----------------------------------------------------------------------
proc ::context::MenuIds {cid object} {
	set pre [dict create objectResolved 1 \
		gameLoaded [expr {[llength [info commands ::menu::GameLoaded]] ? [::menu::GameLoaded] : 1}] \
		onDb [expr {[llength [info commands ::menu::OnDatabaseTab]] ? [::menu::OnDatabaseTab] : 0}] \
		boardOnly [expr {[llength [info commands ::menu::BoardOnlyLayout]] ? [::menu::BoardOnlyLayout] : 0}]]
	set ids {}
	foreach row [Rows $cid $object] {
		lappend ids {*}[MenuRowIds $cid $row $object $pre]
	}
	return $ids
}

proc ::context::MenuRowIds {cid row object {pre {}}} {
	if {![llength $row] || $row eq "-"} { return {} }
	set kind [lindex $row 0]
	if {$kind eq "ask" || $kind eq "header"} { return {} }
	if {$kind eq "cascade"} {
		set id [lindex $row 1]
		if {![Visible $id $object $pre]} { return {} }
		set ids [list $id]
		foreach sub [lindex $row 2] {
			lappend ids {*}[MenuRowIds $cid $sub $object $pre]
		}
		return $ids
	}
	if {![Visible $row $object $pre]} { return {} }
	return [list $row]
}

# ----------------------------------------------------------------------
# Build one context menu. <menu> must be a fresh Tk menu. Returns 1 when
# at least one row was added, 0 when the menu must not be posted (R8).
# ----------------------------------------------------------------------
proc ::context::Build {cid menu {object {}}} {
	# Non-table named surfaces can retain their typed reference. Native
	# database tables are always resolved from their live selection below.
	if {$cid eq "C5"} {
		# A generic named popup can be called directly by a table client.
		# Include the same table-only suffix as its native caller, so its
		# completed menu and the current table's Ask rows remain identical.
		if {[dict exists $object kind] && [dict exists $object base]
		 && [dict get $object kind] in {player event}} {
			set current [CurrentObject C5]
			if {[dict exists $current sortTable]
			 && [dict get $current kind] eq [dict get $object kind]
			 && [dict get $current base] eq [dict get $object base]} {
				dict set object sortTable [dict get $current sortTable]
			}
		}
		variable NamedSelection
		set NamedSelection $object
		# An empty pointer reference must not borrow a different selected
		# row while menu::state resolves implicit action arguments.
		if {![HasObject C5 $object]} { return 0 }
	}
	# Native callers use Build directly as well as Post. Refuse their hit
	# misses here too; C4 deliberately retains R5's base-less New/Open menu.
	if {$cid ne "C4" && ![HasObject $cid $object]} { return 0 }
	set rows [Rows $cid $object]
	if {![llength $rows]} { return 0 }
	BuildRows $cid $menu $rows $object
	set runnable [HasRunnableRow $menu]
	if {$runnable && $cid in {C6 C8}} {
		# Build is also used for inspection. Touch the native display only
		# when this menu is actually posted, once per posting.
		bind $menu <Map> [list ::context::PostedObject $cid $menu $object]
		bind $menu <<MenuUnpost>> [list ::context::UnpostedObject $cid $object]
	}
	return $runnable
}

proc ::context::PostedObject {cid menu object} {
	if {$cid eq "C6" && [dict exists $object tree]} {
		set tree [dict get $object tree]
		if {![winfo exists $tree]} { return }
		upvar #0 ::application::analysis::${tree}::Vars vars
		if {![info exists vars(number)]} { return }
		set engine [::engine::id $vars(number)]
		if {$engine < 0} { return }
		if {[dict exists $object lineId]} {
			set line [dict get $object lineId]
			if {[string is integer -strict $line] && $line >= 0
			 && ![::scidb::engine::empty? $engine $line]
			 && ![::scidb::game::query expansion?] && [::scidb::engine::bound? $engine]} {
				$tree activate [set vars(current:item) [expr {$line + 1}]]
				::scidb::engine::snapshot $engine
			}
		}
		set vars(keep:active) 1
		set vars(state:suspended) 1
	} elseif {$cid eq "C8" && [dict exists $object table] && [dict exists $object row]} {
		set table [dict get $object table]
		if {![winfo exists $table]} { return }
		set row [dict get $object row]
		if {$row >= 0} {
			::table::activate $table $row true
			after idle [list ::table::activate $table $row true]
		}
	}
}

proc ::context::UnpostedObject {cid object} {
	if {$cid eq "C6" && [dict exists $object tree]} {
		set tree [dict get $object tree]
		if {[winfo exists $tree] && [info exists ::application::analysis::${tree}::Vars(state:suspended)]
		 && [set ::application::analysis::${tree}::Vars(state:suspended)]} {
			::application::analysis::RevertDisplay $tree
		}
	} elseif {$cid eq "C8" && [dict exists $object table] && [winfo exists [dict get $object table]]} {
		after idle [list ::table::doSelection [dict get $object table]]
	}
}

# R8: Ask and disabled explanatory rows do not make a useful popup.
# Inspect the built menu so dynamic cascades and their availability count
# exactly as they will when posted.
proc ::context::HasRunnableRow {menu} {
	set last [$menu index end]
	if {$last eq "none"} { return 0 }
	for {set i 0} {$i <= $last} {incr i} {
		set type [$menu type $i]
		if {$type in {separator tearoff}} { continue }
		if {[$menu entrycget $i -state] eq "disabled"} { continue }
		if {$type eq "cascade"} {
			if {[HasRunnableRow [$menu entrycget $i -menu]]} { return 1 }
		} else {
			set cmd [$menu entrycget $i -command]
			if {$cmd ne "" && [lrange $cmd 0 1] ne {::action::run context.ask}} { return 1 }
		}
	}
	return 0
}

# Add <rows> to <menu>; a cascade may hold another cascade (C2 Strip,
# C9 Display). Returns the number of rows added.
proc ::context::BuildRows {cid menu rows object} {
	variable Counter

	set shown 0
	set separator 0

	foreach row $rows {
		if {$row eq "-"} {
			if {$shown} { set separator 1 }
			continue
		}
		if {$row eq "ask"} {
			if {$separator} { $menu add separator; set separator 0 }
			$menu add command \
				-label " $mc::WhatCanIDo" \
				-command [list ::action::run context.ask [dict create cid $cid object $object]]
			incr shown
			continue
		}
		set kind [lindex $row 0]
		if {$kind eq "header"} {
			if {$separator} { $menu add separator; set separator 0 }
			$menu add cascade -label " [Header [lindex $row 1] $object]" -state disabled
			incr shown
			continue
		}
		if {$kind eq "cascade"} {
			set id [lindex $row 1]
			set subs [lindex $row 2]
			if {![Visible $id $object]} { continue }
			if {$separator} { $menu add separator; set separator 0 }
			set sub $menu.__ctx[incr Counter]
			menu $sub -tearoff false
			CascadePrefix $id $sub $object
			BuildRows $cid $sub $subs $object
			set any [HasRunnableRow $sub]
			$menu add cascade -label " [L $id]" -menu $sub -state [expr {$any ? "normal" : "disabled"}]
			incr shown
			continue
		}
		# an action row
		if {![Visible $row $object]} { continue }
		if {$separator} { $menu add separator; set separator 0 }
		AddRow $menu $row $object
		incr shown
	}

	return $shown
}

# Some cascades carry a dynamic first line. A read-only database explains
# itself at the top of Maintenance instead of a cascade that only refuses to
# open (REPORT.md G23); the fixture compares cascades by label, so the hint
# stays inside the menu.
# The comment editor builds its symbol, emoticon and language rows itself.
# Re-point each row at the cascade's action (VAL-REG-002); the row's
# ::comment call travels in the object and Command allows only those procs.
proc ::context::RouteCommentRows {id menu object} {
	set n [$menu index end]
	if {$n eq "none"} { return }
	for {set i 0} {$i <= $n} {incr i} {
		switch -- [$menu type $i] {
			cascade { RouteCommentRows $id [$menu entrycget $i -menu] $object }
			command {
				set cmd [$menu entrycget $i -command]
				if {[lrange $cmd 0 1] eq {::namespace inscope} && [lindex $cmd 2] eq "::comment"} {
					set call [lindex $cmd 3]
				} elseif {[string match ::comment::* [lindex $cmd 0]]} {
					set call [list [namespace tail [lindex $cmd 0]] {*}[lrange $cmd 1 end]]
				} else {
					continue
				}
				$menu entryconfigure $i \
					-command [list ::action::run $id [dict create object [dict replace $object call $call]]]
			}
		}
	}
}

proc ::context::RouteWebRows {id menu object} {
	set last [$menu index end]
	if {$last eq "none"} { return }
	for {set i 0} {$i <= $last} {incr i} {
		if {[$menu type $i] eq "cascade"} {
			RouteWebRows $id [$menu entrycget $i -menu] $object
		} elseif {[$menu type $i] eq "command"} {
			set call [$menu entrycget $i -command]
			if {[lindex $call 0] ne "::web::open"} { continue }
			$menu entryconfigure $i -command [list ::action::run $id [dict create object [dict merge $object [dict create webUrl [lindex $call 2]]]]]
		}
	}
}

# Rebuild the native link list to validate a selected URL against its actual
# enabled row, rather than accepting a syntactically valid but disabled link.
proc ::context::WebMenuHasUrl {menu url} {
	set last [$menu index end]
	if {$last eq "none"} { return 0 }
	for {set i 0} {$i <= $last} {incr i} {
		if {[$menu type $i] eq "separator" || [$menu entrycget $i -state] eq "disabled"} { continue }
		if {[$menu type $i] eq "cascade"} {
			if {[WebMenuHasUrl [$menu entrycget $i -menu] $url]} { return 1 }
		} elseif {[$menu type $i] eq "command"} {
			set call [$menu entrycget $i -command]
			if {[lindex $call 0] eq "::web::open" && [lindex $call 2] eq $url} { return 1 }
		}
	}
	return 0
}

proc ::context::WebChoiceAvailable {object} {
	variable Counter
	set menu .contextWebChoice[incr Counter]
	menu $menu -tearoff 0
	set available 0
	catch {
		if {[dict get $object kind] eq "player"} {
			set info [expr {[dict exists $object info] ? [dict get $object info] : [list [dict get $object name]]}]
			::playercard::buildWebMenu .application $menu $info
			set available [WebMenuHasUrl $menu [dict get $object webUrl]]
		}
	}
	destroy $menu
	return $available
}

proc ::context::CascadePrefix {id menu object} {
	switch -- $id {
		c9.not.move_notation {
			foreach style $::notation::moveStyles {
				$menu add radiobutton -label $::notation::mc::MoveForm($style) \
					-variable ::pgn::editor::Options(style:move) -value $style \
					-command [list ::action::run $id [dict create object [dict merge $object [dict create notationOption style:move notationValue $style]]]]
				::theme::configureRadioEntry $menu
			}
			return 1
		}
		c9.not.move_info - c9.not.language {
			if {$id eq "c9.not.move_info"} {
				set choices {eval clk emt ccsnt video cclk cemt}
			} else {
				set choices [list xx {*}$::application::pgn::Vars(lang:set)]
			}
			foreach choice $choices {
				if {$id eq "c9.not.move_info"} {
					set variable ::pgn::setup::ShowMoveInfo($choice)
					set label $::application::pgn::mc::MoveInfo($choice)
					set option moveinfo:$choice
				} else {
					set variable ::application::pgn::Vars(lang:active:$choice)
					if {![info exists $variable]} {set $variable 0}
					set label [expr {$choice eq "xx" ? $::languagebox::mc::AllLanguages : [::encoding::languageName $choice]}]
					set option language:$choice
				}
				$menu add checkbutton -label $label -variable $variable \
					-command [list ::action::run $id [dict create object [dict merge $object [dict create notationOption $option notationValue [expr {![set $variable]}]]]]]
				::theme::configureCheckEntry $menu
			}
			return 1
		}
		c5.player_url {
			set info [expr {[dict exists $object info] ? [dict get $object info] : [list [dict get $object name]]}]
			::playercard::buildWebMenu .application $menu $info
			RouteWebRows $id $menu $object
			return 1
		}
		c11.format - c11.copy_text - c11.translate_comment {
			switch $id {
				c11.format {
					foreach format {Bold Italic Underline} {
						$menu add command -label [set ::comment::mc::$format] \
							-command [list ::comment::ChangeFormat [string tolower $format] yes]
					}
				}
				c11.copy_text {
					foreach lang [list xx {*}$::comment::Vars(langSet)] {
						if {$lang eq $::comment::Vars(lang)} continue
						$menu add command -label [::comment::LanguageName $lang] \
							-command [list ::comment::CopyText $::comment::Vars(lang) $lang]
					}
				}
				c11.translate_comment {
					foreach lang {en de fr es it pt nl ru pl cs uk tr el ar he zh ja ko} {
						$menu add command -label [::ai::language::Name $lang] \
							-command [list ::comment::TranslateComment [expr {[dict exists $object widget] && [winfo exists [dict get $object widget]] ? [winfo toplevel [dict get $object widget]] : ".application"}] $lang]
					}
				}
			}
			RouteCommentRows $id $menu $object
			return [expr {[$menu index end] ne "none"}]
		}
		c9.layout {
			set gamebar $::application::pgn::Vars(gamebar)
			if {![winfo exists $gamebar] || ![::gamebar::size $gamebar]} { return 0 }
			foreach {option label} {
				separateColumn SeparateHeader
				selectedAtBottom ShowActiveAtBottom
				separateLines ShowPlayersOnSeparateLines
			} {
				set variable ::gamebar::Options($option)
				set selected [dict merge $object [dict create layoutOption $option layoutValue [expr {![set $variable]}]]]
				set state normal
				if {$option eq "selectedAtBottom" && $::gamebar::Options(separateColumn)} { set state disabled }
				$menu add checkbutton -label [set ::gamebar::mc::$label] -variable $variable -state $state \
					-command [list ::action::run $id [dict create object $selected]]
				::theme::configureCheckEntry $menu
			}
			return 1
		}
		c10.show_column {
			set table [dict get $object table]
			if {![info exists ::table::IdMap($table)]} { return 0 }
			::table::MakeShowColumnMenu $table $menu
			set last [$menu index end]
			if {$last ne "none"} {
				for {set i 0} {$i <= $last} {incr i} {
					set call [lindex [$menu entrycget $i -command] 3]
					set column [lindex $call 2]
					set variable [$menu entrycget $i -variable]
					set selected [dict replace $object targetColumn $column showColumn [expr {![set $variable]}]]
					$menu entryconfigure $i -command [list ::action::run $id [dict create object $selected]]
				}
			}
			return [expr {[$menu index end] ne "none"}]
		}
		c11.insert_symbol - c11.insert_emoticon {
			set builder [expr {$id eq "c11.insert_symbol" ? "::comment::MakeSymbolMenu" : "::comment::MakeEmoticonMenu"}]
			$builder [dict get $object widget] $menu
			RouteCommentRows $id $menu $object
			return [expr {[$menu index end] ne "none"}]
		}
		c11.add_language {
			::comment::MakeLanguageMenu $menu
			RouteCommentRows $id $menu $object
			return [expr {[$menu index end] ne "none"}]
		}
		c11.switch_language {
			foreach lang [list xx {*}$::comment::Vars(langSet)] {
				set label [expr {$lang eq "xx" ? $::languagebox::mc::AllLanguages : [::encoding::languageName $lang]}]
				$menu add command -label $label -state [expr {$lang eq $::comment::Vars(lang) ? "disabled" : "normal"}] \
					-command [list ::action::run $id [dict create object [dict replace $object call [list SwitchLanguage $lang]]]]
			}
			return 1
		}
	}
	if {$id ne "c4.maintenance"} { return 0 }

	set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
	if {$base eq ""} { return 0 }
	if {[catch { ::scidb::db::get readonly? $base } readonly]} { return 0 }
	if {!$readonly} { return 0 }

	set ext ""
	catch {
		set switcher $::application::database::Vars(switcher)
		set ext [$switcher extension $base]
	}
	if {$ext in {pgn pgn.gz zip}} {
		set hint $::application::database::mc::MaintenanceReadOnlyPgn
	} else {
		set hint $::application::database::mc::MaintenanceReadOnly
	}
	$menu add cascade -label " $hint" -state disabled
	return 1
}

proc ::context::AddRow {menu id object} {
	set keys [Key $id]
	set accel ""
	if {[llength $keys] >= 2} { set accel [lindex $keys 1] }

	set label [L $id]
	# C3: the rows inside Sort by this Column / Sort Ascending / Sort
	# Descending name the clicked column ("Date"), not "Ascending".
	if {$id in {c3.sort.column c3.sort.asc c3.sort.desc} && [dict exists $object column]} {
		set var ::gamestable::mc::F_[string toupper [dict get $object column] 0 0]
		if {[info exists $var]} { set label [set $var] }
	}
	# C3: several selected rows read "Copy Games" (VAL-CTX-005).
	if {$id eq "c3.copy_game" && [dict exists $object count]
			&& [dict get $object count] > 1} {
		set label [expr {[info exists ::game::clipboard::mc::CopyGames] \
			? $::game::clipboard::mc::CopyGames : "Copy Games"}]
	}

	set state [expr {[Enabled $id $object] ? "normal" : "disabled"}]
	if {$state eq "disabled"} {
		set why [WhyDisabled $id $object]
		if {$why ne ""} { append label " ($why)" }
	}
	set opts [list -label " $label" -state $state \
		-command [list ::action::run $id [dict create object $object defer idle]]]
	if {$accel ne ""} { lappend opts -accelerator $accel }
	eval [list $menu add command] $opts
	return
}

proc ::context::Header {kind object} {
	switch -- $kind {
		database {
			set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			if {$base eq ""} { return "" }
			if {[llength [info commands ::util::databaseName]]} {
				if {![catch { ::util::databaseName $base } name]} { return $name }
			}
			return $base
		}
		column {
			if {[dict exists $object header]} { return [dict get $object header] }
			if {[dict exists $object column]} { return [dict get $object column] }
			return ""
		}
		history {
			if {[dict exists $object history]} {
				set h [dict get $object history]
				if {[llength $h]} { return [join $h {, }] }
			}
			return "Games"
		}
	}
	return $kind
}

# ----------------------------------------------------------------------
# The current object per context. The Ask list has no pointer, so it uses
# the object the matching context menu would be posted with right now.
# Empty means there is no such object (the menu would not post).
# ----------------------------------------------------------------------
proc ::context::GameInTab {} {
	set gb ""
	catch { set gb $::application::pgn::Vars(gamebar) }
	if {$gb eq ""} { return 0 }
	if {[catch { ::gamebar::size $gb } n]} { return 0 }
	return [expr {$n > 0 ? 1 : 0}]
}

proc ::context::CurrentObject {cid} {
	switch -- $cid {
		C1 {
			set fen ""
			catch { set fen [::scidb::game::query fen] }
			if {$fen eq ""} { return {} }
			return [dict create fen $fen widget $::application::board::Vars(widget:frame)]
		}
		C2 {
			if {![GameInTab]} { return {} }
			if {[catch { set pos [::scidb::game::current] }]} { return {} }
			if {$pos < 0} { return {} }
			set base ""
			set variant ""
			set index ""
			catch { lassign [::scidb::game::link? $pos] base variant index }
			if {$index eq ""} { return {} }
			set ply 0
			catch { set ply [::scidb::game::ply] }
			set over 0
			catch { set over [::scidb::game::position atEnd?] }
			set mainline 1
			catch { set mainline [::scidb::game::position isMainline?] }
			return [dict create base $base variant $variant index $index \
				ply $ply san [::scidb::game::query move [::scidb::game::position key]] position $pos over $over mainline $mainline]
		}
		C3 {
			# The list owns its selection, independently of the loaded game.
			if {[catch {
				set manager $::application::database::Vars(games).twm
				set path [set ::application::database::games::${manager}::Priv(table)]
				set row [::gamestable::selection $path]
				if {$row < 0} { return {} }
				set index [::scrolledtable::rowToIndex $path $row]
				set base [::scrolledtable::base $path]
				set variant [::scrolledtable::variant $path]
				set viewcmd [set ::gamestable::${path}::Vars(viewcmd)]
				set view [{*}$viewcmd $base $variant]
				set count [llength [::game::clipboard::selection $path $base $variant $view]]
			}]} { return {} }
			return [dict create path $path parent [winfo toplevel $path] base $base variant $variant \
				view $view index $index count $count column -1 sortable [::menu::Sortable]]
		}
		C4 {
			set base ""
			catch { set base [::scidb::db::get name] }
			return [dict create base $base]
		}
		C5 {
			# The database table owns its selection; a popup is only a
			# snapshot for commands invoked from that popup.
			if {$::application::database::Vars(current:tab) in {player event site}} {
				return [CurrentNamedObject $::application::database::Vars(current:tab)]
			}
			variable NamedSelection
			if {![info exists NamedSelection] || ![HasObject C5 $NamedSelection]} { return {} }
			if {[dict exists $NamedSelection sortTable]} {
				return [CurrentNamedObject [dict get $NamedSelection kind]]
			}
			if {[dict exists $NamedSelection parent] && ![winfo exists [dict get $NamedSelection parent]]} { return {} }
			if {[dict exists $NamedSelection base] && [dict get $NamedSelection base] ne ""
			 && [catch {::scidb::db::get variant? [dict get $NamedSelection base]}]} { return {} }
			return $NamedSelection
		}
		C6 {
			set pane [CurrentObject C9]
			if {![dict exists $pane paneUid] || ![regexp {^analysis:(\d+)$} [dict get $pane paneUid] -> number]} { return {} }
			if {[info exists ::application::MapTerminalToAnalysis($number)]} { set number $::application::MapTerminalToAnalysis($number) }
			if {![::engine::active? $number] || ![info exists ::application::analysis::NumberToTree($number)]} { return {} }
			set tree $::application::analysis::NumberToTree($number)
			# Use the line physically highlighted by the analysis widget.
			set item [set ::application::analysis::${tree}::Vars(current:item)]
			if {$item eq "" || $item == 0} { return {} }
			set row [$tree item order $item -visible]
			if {![info exists ::application::analysis::${tree}::Vars(pv:$row)]} { return {} }
			set pv [set ::application::analysis::${tree}::Vars(pv:$row)]
			if {$pv eq ""} { return {} }
			return [dict create tree $tree number $number engine [::engine::id $number] lineId $row pv $pv]
		}
		C7 {
			set tree ""
			catch { set tree $::application::media::Priv(tree) }
			if {$tree eq "" || ![winfo exists $tree]} { return {} }
			set row ""
			catch { set row [$tree selection] }
			if {$row eq ""} { return {} }
			set vals {}
			catch { set vals [$tree item $row -values] }
			set type ""
			set title ""
			set path ""
			set index ""
			catch { lassign $vals type title path index }
			set base ""
			catch { set base [::scidb::db::get name] }
			return [dict create base $base mediaId $index path $path \
				title $title type $type]
		}
		C8 {
			if {![GameInTab]} { return {} }
			set fen ""
			catch { set fen [::scidb::game::query fen] }
			if {$fen eq ""} { return {} }
			set table $::application::tree::Vars(table)
			if {![winfo exists $table]} { return {} }
			set row [::table::selection $table]
			if {$row < 0} { return {} }
			set move [::scidb::tree::move $row]
			return [dict create fen $fen move $move table $table row $row]
		}
		C9 {
			set twm ""
			catch { set twm [::application::twm] }
			if {$twm eq ""} { return {} }
			set leaves {}
			catch { set leaves [$twm leaves] }
			if {![llength $leaves]} { return {} }
			set uid [lindex $leaves 0]
			set f [::application::ask::ContextFocus]
			foreach u $leaves {
				set p ""
				catch { set p [$twm leaf $u] }
				if {$p ne "" && ($f eq $p || [string match "$p.*" $f])} {
					set uid $u
					break
				}
			}
			set frame ""
			catch { set frame [$twm leaf $uid] }
			return [dict create paneUid $uid twm $twm frame $frame]
		}
		C10 {
			# Retain the physically visited header across entering Ask.
			if {[info exists ::table::CurrentColumn]} {
				lassign $::table::CurrentColumn table column
				if {[winfo exists $table.t] && [winfo ismapped $table.t]
				 && ![catch {$table.t column cget $column -visible} visible] && $visible} {
					return [dict create table $table column $column]
				}
			}
			# Before any header is visited, retain the table's default
			# first-column target on the database tab.
			if {[::application::activeTab] ne "database"} {return {}}
			if {[catch {
				set manager $::application::database::Vars(games).twm
				set scrolled [set ::application::database::games::${manager}::Priv(table)]
				set table [::scrolledtable::table $scrolled]
				set column [lindex [$table.t column list -visible] 0]
			}] || $column eq ""} {return {}}
			return [dict create table $table column $column]
		}
		C11 {
			set dlg ""
			catch { set dlg $::comment::Vars(dialog) }
			if {$dlg eq "" || ![winfo exists $dlg] || ![winfo ismapped $dlg]} {
				return {}
			}
			set w $::comment::Vars(widget:text:$::comment::Vars(lang)).text
			set f [::application::ask::ContextFocus]
			if {[string match "$dlg*" $f] && [winfo class $f] eq "Text"} { set w $f }
			set index ""
			catch { set index [::scidb::game::current] }
			return [dict create widget $w index $index]
		}
		C12 {
			if {![GameInTab]} { return {} }
			if {[catch {::scidb::game::current} slot] || $slot < 0} { return {} }
			return [dict create parent $::application::pgn::Vars(gamebar) id $slot gameSlot $slot]
		}
	}
	return {}
}

# Resolve the selected row afresh, including selection changes made without
# opening a menu. Never fall back to the last popup after selection is cleared.
proc ::context::CurrentNamedObject {kind} {
	if {[catch {
		set manager $::application::database::Vars($kind).twm
		set frame [set ::application::database::${kind}::${manager}::Vars(frame:$kind)]
		set table $frame
		if {$kind eq "player"} { append table .table }
		set row [::scrolledtable::selection $table]
		if {$row < 0} { return {} }
		set base [::scrolledtable::base $table]
		set variant [::scrolledtable::variant $table]
		set view [::application::database::${kind}::View $manager $base $variant]
		set index [::scrolledtable::rowToIndex $table $row]
		set object [dict create kind $kind base $base variant $variant parent $frame view $view]
		if {$kind in {player event}} { dict set object sortTable $table }
		switch $kind {
			player {
				set info [::scidb::db::get playerInfo $index $view $base $variant -info]
				set playerIndex [::scidb::db::get playerIndex $index $view $base $variant]
				dict set object name [lindex $info 0]
				dict set object index $playerIndex
				dict set object playerIndex $playerIndex
				dict set object playerCard $playerIndex
				dict set object info $info
			}
			event {
				dict set object name [lindex [::scidb::db::get eventInfo $index $view $base $variant] 0]
				dict set object index $index
			}
			site { dict set object name [::sitetable::GetSite $frame $base $variant $view $index] }
		}
	}]} { return {} }
	return $object
}

# {cid object} for a context-only action, or empty. C1/C2 actions (the
# edit-annotation row) are listed while either object exists.
proc ::context::CurrentObjectFor {id} {
	if {[catch { set rec [::action::get $id] }]} { return {} }
	set contexts [dict get $rec context]
	if {![llength $contexts] || [dict get $rec dropdown] ne ""} { return {} }
	foreach cid $contexts {
		set object [CurrentObject $cid]
		if {[dict size $object] && [HasObject $cid $object]} {
			if {$cid eq "C5" && $id ni [MenuIds $cid $object]} { continue }
			return [list $cid $object]
		}
	}
	return {}
}

proc ::context::ObjectStart {object} {
	if {[dict exists $object ply]} {
		return [expr {[dict get $object ply] == 0 ? 1 : 0}]
	}
	if {[dict exists $object index]} {
		return [expr {[dict get $object index] == 0 ? 1 : 0}]
	}
	if {[catch { ::scidb::game::position atStart? } start]} { return 0 }
	return [expr {$start ? 1 : 0}]
}

proc ::context::ObjectEnd {object} {
	if {[dict exists $object over]} {
		return [expr {[dict get $object over] ? 1 : 0}]
	}
	# Context objects built before the move query carry no `over`; a
	# non-start position is mid-game unless it says otherwise.
	return 0
}

# R10: strip/truncate/comment rows follow the move object. Returns
# {visible enabled} or empty when the id has no object rule.
proc ::context::ObjectRule {id object {visibilityOnly 0}} {
	# Every object rule below names a context row (c1..c12). Menu rows and
	# assistant tools carry no object rule, and the Ask field asks for every
	# row on every keystroke, so skip them before the rule chain.
	if {![string match {c[0-9]*} $id]} { return {} }

	# R2 also guards explicit-object dispatch, not just menu construction.
	if {($id in {c2.add_variation c2.replace_move c2.strip}
	 || [string match c2.strip.* $id]) && [::menu::TrialMode]} { return {0 0} }

	if {$id eq "c5.player_url" && [dict exists $object webUrl]} {
		return [list 1 [WebChoiceAvailable $object]]
	}
	# Copy Text is enabled by the comment text itself, not by the language
	# list: an empty editor has nothing to copy into another language slot.
	# Only a live editor can say it is empty; an object naming a widget which
	# no longer exists (a stale menu object, a synthetic walk object) is not
	# evidence of an empty comment and keeps the ordinary cascade rules.
	if {$id eq "c11.copy_text" && [dict exists $object widget]} {
		set w [dict get $object widget]
		if {[winfo exists $w]} {
			set available 0
			catch {set available [expr {![::widget::textIsEmpty? $w]}]}
			if {!$available} { return {1 0} }
		}
	}
	# The native language menu disables a language the comment already has.
	# A posted row carries that one call, so judge the call, not the cascade:
	# another language's runnable row must not admit "NewLanguage fi" when fi
	# is already in the comment.
	if {$id eq "c11.add_language" && [dict exists $object call]} {
		set call [dict get $object call]
		set available [expr {[llength $call] == 2 && [lindex $call 0] eq "NewLanguage"
			&& [info exists ::comment::Vars(langSet)]
			&& [lindex $call 1] ni $::comment::Vars(langSet)}]
		return [list 1 $available]
	}
	if {$id eq "c11.switch_language" && [dict exists $object call]} {
		set call [dict get $object call]
		set available [expr {[llength $call] == 2 && [lindex $call 0] eq "SwitchLanguage"
			&& [lindex $call 1] in [list xx {*}$::comment::Vars(langSet)]
			&& [lindex $call 1] ne $::comment::Vars(lang)}]
		return [list 1 $available]
	}
	if {$id eq "c9.layout" && [dict exists $object layoutOption]} {
		set option [dict get $object layoutOption]
		set available [expr {$option in {separateColumn selectedAtBottom separateLines}
			&& [dict exists $object layoutValue] && [string is boolean -strict [dict get $object layoutValue]]
			&& [info exists ::application::pgn::Vars(gamebar)]
			&& [winfo exists $::application::pgn::Vars(gamebar)]
			&& [::gamebar::size $::application::pgn::Vars(gamebar)] > 0
			&& ($option ne "selectedAtBottom" || !$::gamebar::Options(separateColumn))}]
		return [list 1 $available]
	}

	if {[string match c5.sort.* $id]} {
		set allowed 0
		if {[dict exists $object sortTable] && [dict exists $object kind]} {
			lassign [split $id .] c5 sort kind column direction
			if {$kind eq [dict get $object kind]} {
				catch {set allowed [expr {$column in [::scrolledtable::visibleColumns [dict get $object sortTable]]}]}
			}
		}
		return [list $allowed $allowed]
	}
	if {$id eq "c3.paste_games"} {
		set base [expr {[dict exists $object base] ? [dict get $object base] : [::menu::CurrentBase]}]
		set variant [expr {[dict exists $object variant] ? [dict get $object variant] : [::scidb::db::get variant?]}]
		return [list 1 [expr {[::game::clipboard::reason $base $variant] eq ""}]]
	}
	if {$id eq "c4.save_changes" && [::menu::TrialMode]} { return {0 0} }
	if {$id in {c10.sort_asc c10.sort_desc}} {
		set ok [expr {[SortOwner $object] ne ""}]
		return [list $ok $ok]
	}
	if {$id in {c3.sort_column c3.sort_asc c3.sort_desc c3.sort.column c3.sort.asc c3.sort.desc}} {
		set sortable [expr {[dict exists $object sortable] ? [dict get $object sortable] : [::menu::Sortable]}]
		return [list $sortable $sortable]
	}
	set cascade [ActionCascade $id $object]
	if {[llength $cascade]} {
		# Cascades remain visible even with no runnable child. BuildRows
		# computes enabled state from the real submenu immediately after
		# this visibility query; do not build a second throwaway submenu.
		if {$visibilityOnly} {return {1 1}}
		set available [RunnableChildren [lindex $cascade 1] $object]
		if {!$available} {
			# Check prefix-only cascades directly without creating/destroying
			# temporary native Tk menu widgets on every Ask keystroke.
			switch -- $id {
				c4.maintenance { set available 0 }
				c9.layout {
					set gb $::application::pgn::Vars(gamebar)
					set available [expr {[winfo exists $gb] && [::gamebar::size $gb] > 0 ? 1 : 0}]
				}
				c9.not.move_notation { set available [expr {[llength $::notation::moveStyles] > 0 ? 1 : 0}] }
				c9.not.move_info - c9.not.language - c11.format - c11.translate_comment { set available 1 }
				c5.player_url - c11.copy_text - c10.show_column - c11.insert_symbol - c11.insert_emoticon - c11.add_language - c11.switch_language {
					variable Counter
					set m .contextAvailability[incr Counter]
					menu $m -tearoff 0
					catch {CascadePrefix $id $m $object; set available [HasRunnableRow $m]}
					destroy $m
				}
			}
		}
		return [list 1 $available]
	}
	if {$id eq "c3.delete" || [string match c3.flag.* $id] || $id eq "c3.flags" || $id eq "c4.import.pgn"} {
		set base [expr {[dict exists $object base] ? [dict get $object base] : [::menu::CurrentBase]}]
		set writable 0
		if {$base ne "" && ![catch {::scidb::db::get readonly? $base} ro]} { set writable [expr {!$ro}] }
		return [list 1 $writable]
	}
	if {$id eq "c3.open_url"} {
		return [list [::web::isWebLink [GameSite $object]] 1]
	}
	if {$id eq "c9.float"} {
		set canFloat 0
		if {[dict exists $object twm] && [dict exists $object paneUid]} {
			set twm [dict get $object twm]
			set uid [dict get $object paneUid]
			catch {set canFloat [expr {[::menu::PaneFloating $uid $twm] || [$twm isundockable $uid]}]}
		}
		return [list 1 $canFloat]
	}
	if {$id eq "c9.maximise"} {
		set canZoom 0
		if {[dict exists $object twm] && [dict exists $object frame]} {
			set twm [dict get $object twm]
			set frame [dict get $object frame]
			catch {set canZoom [expr {[$twm get $frame zoomable 0] && ![$twm isfloat [$twm toplevel $frame]]}]}
		}
		return [list 1 $canZoom]
	}
	if {$id in {c9.stay_on_top c9.hide_leaving}} {
		set floating 0
		if {[dict exists $object twm] && [dict exists $object paneUid]} {
			set floating [::menu::PaneFloating [dict get $object paneUid] [dict get $object twm]]
		}
		return [list 1 $floating]
	}
	if {[string match c6.* $id] && $id ni {c6.copy_fen c6.copy_line c6.setup_engine c6.setup_eval_edges}
		|| $id in {c9.analysis.best c9.analysis.opponents}} {
		set running [ObjectEngineRunning $object]
		return [list 1 $running]
	}
	if {$id eq "c12.remove_history"} {
		set index -1
		if {[dict exists $object gameSlot]} { set index [::game::historyIndex [dict get $object gameSlot]] }
		return [list 1 [expr {$index >= 0}]]
	}
	switch -- $id {
		c2.strip.moves {
			set start [ObjectStart $object]
			set mainline 1
			if {[dict exists $object mainline]} {
				set mainline [dict get $object mainline]
			} else {
				if {[catch { ::scidb::game::position isMainline? } main]} {
					set main 1
				}
				set mainline [expr {$main ? 1 : 0}]
			}
			set ok [expr {$mainline && !$start ? 1 : 0}]
			return [list $ok $ok]
		}
		c2.strip.truncate {
			set start [ObjectStart $object]
			set end [ObjectEnd $object]
			set ok [expr {!$start && !$end ? 1 : 0}]
			return [list $ok $ok]
		}
		c2.comment_before {
			set ok [expr {![ObjectStart $object] ? 1 : 0}]
			return [list $ok $ok]
		}
		c2.comment_after {
			return [list 1 1]
		}
	}
	return {}
}

# ----------------------------------------------------------------------
# Post: no object under the pointer -> nothing is posted (R8).
# ----------------------------------------------------------------------
proc ::context::HasObject {cid object} {
	if {![dict size $object]} { return 0 }
	# Native hit tests often supply the full record with empty identity
	# values on a miss. A key's presence alone is not an object; zero is
	# still a valid row, line, media or game ID.
	switch -- $cid {
		C1 { set keys {fen square} }
		C2 { set keys {index ply san} }
		C3 {
			return [expr {[dict exists $object index]
				&& [dict get $object index] ni {"" none outside}}]
		}
		C4 { set keys {base} }
		C5 { set keys {name} }
		C6 { set keys {lineId pv} }
		C7 { set keys {mediaId path} }
		C8 {
			# A native tree hit also carries the current FEN and table on a
			# miss. They cannot turn its explicit no-row result into a hit.
			if {[dict exists $object row]
			 && (![string is integer -strict [dict get $object row]]
				 || [dict get $object row] < 0)} { return 0 }
			set keys {fen table}
		}
		C9 { set keys {paneUid} }
		C10 { set keys {column} }
		C11 { set keys {widget index} }
		C12 {
			foreach key {gameSlot id} {
				if {[dict exists $object $key]
				 && [dict get $object $key] ni {"" -1}} { return 1 }
			}
			return 0
		}
		default { return 1 }
	}
	foreach key $keys {
		if {[dict exists $object $key] && [dict get $object $key] ne ""} { return 1 }
	}
	return 0
}

proc ::context::Post {cid menu object {x ""} {y ""}} {
	variable LastMenu

	if {![HasObject $cid $object]} { return 0 }
	if {![Build $cid $menu $object]} { return 0 }
	set LastMenu $menu
	bind $menu <<MenuUnpost>> +[list after idle [list catch [list destroy $menu]]]
	if {$x eq "" || $y eq ""} {
		set x [expr {[winfo pointerx $menu] - 4}]
		set y [expr {[winfo pointery $menu] - 4}]
	}
	catch { tk_popup $menu $x $y }
	return 1
}

# ----------------------------------------------------------------------
# "What can I do here?" -- the structured record handed to the assistant.
# Exactly the fields of VAL-CTX-002, no more.
# ----------------------------------------------------------------------
proc ::context::Record {cid object} {
	set record [dict create]
	switch -- $cid {
		C1 {
			dict set record square [expr {[dict exists $object square] ? [dict get $object square] : ""}]
			dict set record fen [expr {[dict exists $object fen] ? [dict get $object fen] : ""}]
		}
		C2 {
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			dict set record variant [expr {[dict exists $object variant] ? [dict get $object variant] : "Normal"}]
			dict set record index [expr {[dict exists $object index] ? [dict get $object index] : ""}]
			dict set record ply [expr {[dict exists $object ply] ? [dict get $object ply] : ""}]
			dict set record san [expr {[dict exists $object san] ? [dict get $object san] : ""}]
		}
		C3 {
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			dict set record variant [expr {[dict exists $object variant] ? [dict get $object variant] : "Normal"}]
			dict set record index [expr {[dict exists $object index] ? [dict get $object index] : ""}]
		}
		C4 {
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
		}
		C5 {
			dict set record kind [expr {[dict exists $object kind] ? [dict get $object kind] : ""}]
			dict set record name [expr {[dict exists $object name] ? [dict get $object name] : ""}]
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
		}
		C6 {
			dict set record engine [expr {[dict exists $object engine] ? [dict get $object engine] : ""}]
			dict set record lineId [expr {[dict exists $object lineId] ? [dict get $object lineId] : ""}]
			dict set record pv [expr {[dict exists $object pv] ? [dict get $object pv] : ""}]
		}
		C7 {
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			dict set record mediaId [expr {[dict exists $object mediaId] ? [dict get $object mediaId] : ""}]
			dict set record path [expr {[dict exists $object path] ? [dict get $object path] : ""}]
		}
		C8 {
			dict set record fen [expr {[dict exists $object fen] ? [dict get $object fen] : ""}]
			dict set record move [expr {[dict exists $object move] ? [dict get $object move] : ""}]
		}
		C9 {
			dict set record paneUid [expr {[dict exists $object paneUid] ? [dict get $object paneUid] : ""}]
		}
		C10 {
			dict set record table [expr {[dict exists $object table] ? [dict get $object table] : ""}]
			dict set record column [expr {[dict exists $object column] ? [dict get $object column] : ""}]
		}
		C11 {
			dict set record base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			dict set record index [expr {[dict exists $object index] ? [dict get $object index] : ""}]
			dict set record ply [expr {[dict exists $object ply] ? [dict get $object ply] : ""}]
		}
		C12 {
			dict set record gameSlot [expr {[dict exists $object gameSlot] ? [dict get $object gameSlot] : ""}]
		}
	}
	return $record
}

proc ::context::RecordText {cid record} {
	set text "$cid"
	foreach key [dict keys $record] {
		append text " $key=[dict get $record $key]"
	}
	return $text
}

proc ::context::Ask {cid object} {
	variable LastRecord

	set record [Record $cid $object]
	set LastRecord $record
	if {[catch {
		::ai::egress::ContextDecide $record [list ::context::AskDecision $cid $record]
	} err]} {
		# The gate itself failed: do not send anything.
		Withhold $cid $record "unknown"
	}
	return
}

proc ::context::AskDecision {cid record decision} {
	if {[dict exists $decision label] && [dict get $decision label] eq "hold"} {
		Withhold $cid $record [RecordText $cid $record]
		return
	}
	Deliver $cid $record
	return
}

proc ::context::Withhold {cid record fields} {
	variable LastWithheld
	set LastWithheld [dict create cid $cid record $record fields $fields]
	set message [format $mc::Withheld $fields]
	catch { ::ui::message $message }
	if {[llength [info commands ::dialog::info]]} {
		if {[catch { ::dialog::info -message $message }]} {
			catch { tk_messageBox -type ok -message $message }
		}
	} else {
		catch { tk_messageBox -type ok -message $message }
	}
	return
}

proc ::context::Deliver {cid record} {
	variable AssistantSink

	if {$AssistantSink ne ""} {
		return [uplevel #0 [list {*}$AssistantSink $record]]
	}
	if {[::capability::present assistant]} {
		return [::application::assistant::askContext $record]
	}
	return
}

# ----------------------------------------------------------------------
# Invoke a context action from the menu or the registry.
# ----------------------------------------------------------------------
# These fields identify the selected item; parent/view/variant have defaults.
# Shared by dispatch and capability lookup so availability never promises a
# callback whose identifying input is absent.
# Show an assistant tool's answer, started from a context-menu row, in the
# Report pane under the row's label.
# The sortable table (namespace and path) behind a C10 column header, or "".
proc ::context::SortOwner {object} {
	if {![dict exists $object table] || ![dict exists $object column]} { return "" }
	if {[dict exists $object sortable] && ![dict get $object sortable]} { return "" }
	set table [dict get $object table]
	if {![string match *.table.top.table $table]} { return "" }
	set path [string range $table 0 end-[string length .table.top.table]]
	foreach ns {gamestable playertable eventtable sitetable} {
		if {[namespace exists ::${ns}::$path] && [llength [info commands ::${ns}::SortColumn]]} {
			return [list $ns $path]
		}
	}
	return ""
}

proc ::context::ShowToolResult {id result} {
	if {[string match "error:*" $result]} { error [string trim [string range $result 6 end]] }
	set title [L $id]
	set body [string map {& &amp; < &lt; > &gt;} $result]
	set html "<html><body><h2>[string map {& &amp; < &lt; > &gt;} $title]</h2><pre style='white-space: pre-wrap'>$body</pre></body></html>"
	::application::report::showHtmlData .application $title $html
	return $result
}

proc ::context::RequiredFields {id} {
	switch -glob -- $id {
		c12.copy_game - c12.copy_clipboard - c12.export { return {id} }
		c12.close_tab - c12.remove_history - c12.save.* - c12.merge.game { return {gameSlot} }
		c1.set_start_board - c1.set_start_position - c1.flip_board { return {widget} }
		c3.load - c3.browse - c3.overview - c3.tournament - c3.merge { return {path index} }
		c3.games_like - c3.ask_about_game - c3.copy_game { return {path base variant index} }
		c3.sort* { return {path column} }
		c3.delete - c3.flag.* - c3.edit_characteristics { return {base index} }
		c4.readonly - c4.properties - c4.open_new_tab - c4.close - c4.save_changes - c4.maintenance.compact - c4.export.* { return {base} }
		c5.sort.* { return {kind sortTable} }
		c5.site_url - c5.player_card - c5.prep_report - c5.player_stats - c5.structure_profile { return {name} }
		c7.transcribe { return {path} }
		c5.event_url - c5.event_table - c5.player.prep - c5.insights - c5.player.insights { return {base variant index} }
		c5.open_switcher - c5.save_working_set - c5.filtered.open_switcher - c5.filtered.save_working_set { return {base variant kind name} }
		c6.copy_fen { return {} }
		c6.copy_line - c6.explain_line { return {pv} }
		c6.lock_engine - c6.opponents_view - c6.best_first - c6.lines.* - c6.setup_engine { return {tree number} }
		c6.* { return {tree} }
		c7.play - c7.open_report { return {mediaId path} }
		c7.external { return {path} }
		c8.move_actions - c8.analyze { return {table row} }
		c10.* { return {table column} }
		c11.insert_symbol - c11.insert_emoticon - c11.add_language - c11.switch_language { return {call} }
		c11.copy - c11.cut - c11.paste - c11.select_all - c11.revert - c11.draft_comment - c11.classify_comment { return {widget} }
		c9.maximise - c9.fold - c9.amalgamate - c9.float - c9.stay_on_top - c9.hide_leaving - c9.close { return {paneUid twm frame} }
		c9.docking { return {twm} }
	}
	return {}
}

proc ::context::MissingFields {id object} {
	if {[llength [ActionCascade $id $object]]} { return {} }
	set missing {}
	foreach key [RequiredFields $id] {
		if {![dict exists $object $key] || [dict get $object $key] eq ""} { lappend missing $key }
	}
	return $missing
}

proc ::context::Invoke {id {object {}}} {
	if {[catch {dict size $object} size] || !$size} {
		return "error: precondition: select an item before running $id"
	}
	if {[catch { Command $id $object } result options]} {
		set errorcode [lrange [dict get $options -errorcode] 0 2]
		if {$errorcode in {{TCL LOOKUP DICT} {CHESSWIZ PRECONDITION CONTEXT}}} {
			return "error: precondition: selected item is missing details needed by $id: $result"
		}
		::debuglog::log context "$id: [dict get $options -errorinfo]"
		if {[llength [info commands ::log::error]]} {
			catch { ::log::error context "$id: $result" }
		}
		if {$result eq ""} {set result "the selected item could not perform $id; select a suitable item and try again"}
		return "error: $result"
	}
	if {$result eq ""} { return "completed $id" }
	return $result
}

proc ::context::Command {id object} {
	set missing [MissingFields $id $object]
	if {[llength $missing]} {
		return -code error -errorcode {CHESSWIZ PRECONDITION CONTEXT} "select an item with [join $missing {, }] before running $id"
	}
	if {$id eq "c9.float" && ![lindex [ObjectRule $id $object] 1]} {
		return -code error -errorcode {CHESSWIZ PRECONDITION CONTEXT} "focus or select a pane that supports floating before running $id"
	}
	if {($id eq "c9.stay_on_top" || $id eq "c9.hide_leaving") && ![lindex [ObjectRule $id $object] 1]} { error "action is unavailable for this pane" }
	if {([string match c6.* $id] && $id ni {c6.copy_fen c6.copy_line c6.setup_engine c6.setup_eval_edges}
		|| $id in {c9.analysis.best c9.analysis.opponents}) && ![ObjectEngineRunning $object]} { error "no running engine for this pane" }
	if {![dict exists $object parent]} { dict set object parent .application }
	if {![dict exists $object view]} { dict set object view 0 }
	if {![dict exists $object variant]} {
		set variant Normal
		if {[dict exists $object base]} { catch { set variant [::scidb::db::get variant? [dict get $object base]] } }
		dict set object variant $variant
	}
	if {[string match c9.analysis.* $id] && ![dict exists $object tree]} {
		if {[dict exists $object paneUid] && [regexp {^analysis:(\d+)$} [dict get $object paneUid] -> number]} {
			if {[info exists ::application::MapTerminalToAnalysis($number)]} { set number $::application::MapTerminalToAnalysis($number) }
			dict set object number $number
			dict set object tree $::application::analysis::NumberToTree($number)
		}
	}
	if {[string match c9.tree.* $id] && ![dict exists $object table]} {
		dict set object table $::application::tree::Vars(table)
	}
	if {$id eq "c10.show_column" && [dict exists $object targetColumn]} {
		set table [dict get $object table]
		if {![info exists ::table::IdMap($table)]} { return "error: unknown table '$table'" }
		set column [dict get $object targetColumn]
		set optId $::table::IdMap($table)
		set ::table::${optId}::Options(-visible:$column) [expr {[dict get $object showColumn] ? 1 : 0}]
		::table::ShowColumn $table $column
		return "completed $id"
	}
	if {[dict exists $object notationOption] && $id in {c9.not.move_notation c9.not.move_info c9.not.language}} {
		set option [dict get $object notationOption]
		set value [dict get $object notationValue]
		if {$id eq "c9.not.move_notation" && $option eq "style:move" && $value in $::notation::moveStyles} {
			set ::pgn::editor::Options(style:move) $value
			::application::pgn::Refresh style:move
		} elseif {$id eq "c9.not.move_info" && [string match moveinfo:* $option] && [string range $option 9 end] in {eval clk emt ccsnt video cclk cemt} && [string is boolean -strict $value]} {
			set type [string range $option 9 end]
			set ::pgn::setup::ShowMoveInfo($type) $value
			::application::pgn::Refresh moveinfo:$type
		} elseif {$id eq "c9.not.language" && [string match language:* $option] && [string range $option 9 end] in [list xx {*}$::application::pgn::Vars(lang:set)] && [string is boolean -strict $value]} {
			set ::application::pgn::Vars(lang:active:[string range $option 9 end]) $value
			::application::pgn::SetLanguages $::application::pgn::Vars(position)
		} else { error "invalid notation choice" }
		return "completed $id"
	}
	if {$id eq "c5.player_url" && [dict exists $object webUrl]} {
		set url [dict get $object webUrl]
		if {![::web::isWebLink $url]} { error "invalid player URL" }
		::web::open .application $url
		return "completed $id"
	}
	if {$id eq "c9.layout" && [dict exists $object layoutOption]} {
		set option [dict get $object layoutOption]
		set callbacks [dict create separateColumn ShowSeparateColumn selectedAtBottom ShowAtBottom separateLines ShowAtSeparateLines]
		if {![dict exists $callbacks $option]} { error "unknown gamebar layout option" }
		set value [dict get $object layoutValue]
		if {![string is boolean -strict $value]} { error "layout value must be a boolean" }
		if {$option eq "selectedAtBottom" && $::gamebar::Options(separateColumn)} { error "separate header is active" }
		set ::gamebar::Options($option) $value
		::gamebar::[dict get $callbacks $option] $::application::pgn::Vars(gamebar)
		return "completed $id"
	}
	set cascade [ActionCascade $id $object]
	if {[llength $cascade]} {
		set m [PopupMenu paneCascade]
		CascadePrefix $id $m $object
		BuildRows [lindex $cascade 0] $m [lindex $cascade 1] $object
		return [PostChoices $m]
	}
	switch -glob -- $id {
		c5.sort_ascending - c5.sort_descending {
			# Available table cascades are handled by ActionCascade above.
			# An incomplete explicit reference must fail clearly as well.
			error "select a named table before choosing a sort column"
		}
		c5.sort.* {
			if {![lindex [ObjectRule $id $object] 1]} { error "selected table does not expose this sort column" }
			lassign [split $id .] c5 sort kind column direction
			set table [dict get $object sortTable]
			set path $table
			if {$kind eq "player"} { set path [winfo parent $table] }
			::${kind}table::SortColumn $path $column $direction
			return "completed $id"
		}
		c9.pane.board { ::menu::TogglePaneId board }
		c9.pane.notation { ::menu::TogglePaneId editor }
		c9.pane.games { ::menu::TogglePaneId games }
		c9.pane.people { ::menu::TogglePaneId players }
		c9.pane.tree { ::menu::TogglePaneId tree }
		c9.pane.analysis { ::menu::TogglePaneId analysis }
		c9.pane.media { ::menu::TogglePaneId media }
		c9.pane.report { ::menu::TogglePaneId report }
		c9.pane.assistant { ::menu::TogglePaneId assistant }
		c9.pane.explorer { ::menu::TogglePaneId explorer }
		c1.set_start_board {
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ""}]
			if {$w eq ""} { error "select a board first" }
			::application::board::SetStartBoard $w
		}
		c1.set_start_position {
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ""}]
			if {$w eq ""} { error "select a board first" }
			::application::board::SetStartPosition $w
		}
		c1.start.standard { ::application::pgn::Shuffle Normal }
		c1.start.chess960 { ::application::pgn::Shuffle Chess960 }
		c1.start.symm960 { ::application::pgn::Shuffle Symm960 }
		c1.start.shuffle { ::application::pgn::Shuffle Shuffle }
		c1.start.setup { ::setup::board::open [dict get $object parent] }
		c1.insert_null { ::move::addMove dialog -- }
		c1.flip_board {
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ""}]
			if {$w eq ""} { error "select a board first" }
			::application::board::Rotate $w
		}
		c1.copy_fen { clipboard clear; clipboard append [::scidb::pos::fen] }
		c1.copy_diagram { ::context::CopyDiagram $object }
		c1.edit_annotation { ::application::pgn::editAnnotation }
		c1.board_setup {
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ".application"}]
			::board::options::openConfigDialog $w ::application::board::Redraw
		}
		c2.load_continuation { ::context::MoveAction load $object }
		c2.replace_move { ::context::MoveAction replace $object }
		c2.add_variation { ::application::pgn::InsertMoves [dict get $object parent] }
		c2.new_main_line { ::context::MoveAction mainline $object }
		c2.try_variation { ::application::pgn::flipTrialMode }
		c2.exchange_move { ::context::MoveAction exchange $object }
		c2.promote_variation { ::application::pgn::PromoteVariation }
		c2.remove_variation { ::application::pgn::RemoveVariation }
		c2.comment_after { ::application::pgn::editComment after }
		c2.comment_before { ::application::pgn::editComment before }
		c2.marks_palette { ::application::pgn::openMarksPalette }
		c2.move_info { ::application::pgn::EditInfo .application }
		c2.annot.prefix - c2.annot.infix - c2.annot.suffix {
			return [SelectNag $id $object]
		}
		c2.explain_move {
			set parent [expr {[dict exists $object parent] && [winfo exists [dict get $object parent]] ? [dict get $object parent] : ".application"}]
			::application::pgn::ExplainMove $parent [::scidb::game::current]
		}
		c2.insert_diagram { ::annotation::addNag suffix 155 }
		c2.insert_diagram_black { ::annotation::addNag suffix 156 }
		c2.strip.moves { ::scidb::game::strip moves }
		c2.strip.truncate { ::scidb::game::strip truncate }
		c2.strip.variations { ::scidb::game::strip variations }
		c2.strip.annotations { ::scidb::game::strip annotations }
		c2.strip.info { ::scidb::game::strip info }
		c2.strip.marks { ::scidb::game::strip marks }
		c2.strip.language {
			if {![dict exists $object language]} {
				set m [PopupMenu stripLanguage]
				foreach lang $::application::pgn::Vars(lang:set) {
					$m add command -label [::encoding::languageName $lang] -command [list ::action::run $id [dict create object [dict replace $object language $lang]]]
				}
				return [PostChoices $m]
			}
			set lang [dict get $object language]
			if {$lang ni $::application::pgn::Vars(lang:set)} { error "language is not present in this game" }
			::scidb::game::strip comments [expr {$lang eq "xx" ? "" : $lang}]
			return "removed comments in $lang"
		}
		c2.strip.comments { ::scidb::game::strip comments }
		c2.copy_comments { ::application::pgn::CopyComments .application }
		c2.import_game { ::application::pgn::PasteClipboardGame }
		c2.import_variation { ::application::pgn::PasteClipboardVariation }
		c2.undo { ::application::pgn::Undo undo }
		c2.redo { ::application::pgn::Undo redo }
		c2.collapse { ::scidb::game::variation fold on }
		c2.expand { ::scidb::game::variation fold off }
		c3.load {
			::gamestable::LoadGame [dict get $object path] [dict get $object index]
		}
		c3.browse {
			::gamestable::Open(browse) [dict get $object path] [dict get $object index]
		}
		c3.overview {
			::gamestable::Open(overview) [dict get $object path] [dict get $object index]
		}
		c3.games_like { return [::gamestable::SimilarGames [dict get $object path] [dict get $object base] [dict get $object variant] [dict get $object index]] }
		c3.ask_about_game {
			::gamestable::AskAboutGame [dict get $object path] [dict get $object base] \
				[dict get $object variant] [dict get $object index]
		}
		c3.tournament {
			::gamestable::Open(tourntable) [dict get $object path] [dict get $object index]
		}
		c3.open_url {
			set site [GameSite $object]
			if {![::web::isWebLink $site]} { return -code error -errorcode {CHESSWIZ PRECONDITION CONTEXT} "the selected game has no web address" }
			::web::open [dict get $object parent] $site
		}
		c3.merge {
			gamebar::mergeGame [dict get $object path] [list [dict get $object base] \
				[dict get $object variant] [dict get $object view] [dict get $object index]]
		}
		c3.delete {
			return [::gamestable::deleteGame [dict get $object base] [dict get $object variant] [dict get $object index] [dict get $object view]]
		}
		c3.flag.* {
			return [GameFlag $object $id]
		}
		c3.copy_game {
			set numbers [::game::clipboard::selection [dict get $object path] [dict get $object base] \
				[dict get $object variant] [dict get $object view]]
			return [::game::clipboard::copy [dict get $object base] [dict get $object variant] $numbers]
		}
		c3.paste_games {
			set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
			set variant [expr {[dict exists $object variant] ? [dict get $object variant] : ""}]
			return [::game::clipboard::paste $base $variant]
		}
		c3.sort_column - c3.sort_asc - c3.sort_desc - c3.sort.column - c3.sort.asc - c3.sort.desc {
			set dir [expr {$id in {c3.sort_desc c3.sort.desc} ? "descending" : "ascending"}]
			::gamestable::SortColumn [dict get $object path] [dict get $object column] $dir
		}
		c3.edit_characteristics {
			set info [::scidb::db::get gameInfo [dict get $object index] [dict get $object view] [dict get $object base] [dict get $object variant]]
			::dialog::save::open [dict get $object parent] [dict get $object base] [dict get $object variant] {} [::gamestable::column $info number]
		}
		c4.readonly {
			set base [dict get $object base]
			::scidb::db::set readonly $base [expr {![::scidb::db::get readonly? $base]}]
		}
		c4.search.current { ::application::database::searchCurrent [dict get $object parent] }
		c4.reports.opening { ::application::database::ShowOpeningReport [dict get $object parent] }
		c5.site_url {
			set url [dict get $object name]
			if {![::web::isWebLink $url]} { error "the selected site has no web address" }
			::web::open [dict get $object parent] $url
			return "opened site web address"
		}
		c5.event_url {
			set url [::eventtable::GetSite [dict get $object base] [dict get $object variant] \
				[dict get $object view] [dict get $object index]]
			if {![::web::isWebLink $url]} { return -code error -errorcode {CHESSWIZ PRECONDITION CONTEXT} "the selected event has no web address" }
			return [::web::open [dict get $object parent] $url]
		}
		c5.event_table { ::crosstable::open [dict get $object parent] [dict get $object base] [dict get $object variant] [dict get $object index] [dict get $object view] event }
		c9.not.spacing - c9.not.numbering - c9.not.markers - c9.not.diagrams - c9.not.emoticons {
			set key [dict get {c9.not.spacing spacing:paragraph c9.not.numbering show:varnumbers c9.not.markers show:markers c9.not.diagrams show:diagram c9.not.emoticons show:emoticon} $id]
			set ::pgn::editor::Options($key) [expr {!$::pgn::editor::Options($key)}]
			::application::pgn::Refresh $key
		}
		c12.copy_clipboard { ::gamebar::CopyThisGameToClipboard [dict get $object parent] [dict get $object id] }
		c4.properties { $::application::database::Vars(switcher) show [dict get $object base] }
		c4.open_new_tab {
			set base [dict get $object base]
			set variant [::scidb::db::get variant? $base]
			set view [::scidb::view::new $base $variant unused unused unused unused master slave]
			set code [catch {
				::scidb::view::search $base $variant $view reset none
				::application::database::OpenFilteredViewInSwitcher [dict get $object parent] $base $variant $view tab [::util::databaseName $base]
			} result options]
			::scidb::view::close $base $variant $view
			return -options $options $result
		}
		c4.close { ::application::database::closeBase [dict get $object parent] [dict get $object base] }
		c4.save_changes {
			set base [dict get $object base]
			if {[file extension $base] eq ".pgn"} {
				::application::database::SaveChanges [dict get $object parent] $base
			} else { ::progress::start [dict get $object parent] [list ::scidb::db::save $base] {} {} }
		}
		c4.maintenance.compact { ::application::database::Compact [dict get $object parent] [dict get $object base] }
		c4.export.pgn { ::export::open [dict get $object parent] -base [dict get $object base] -variant [dict get $object variant] -view [dict get $object view] -extension pgn -name [::util::databaseName [dict get $object base]] }
		c4.export.lichess {
			::application::lichess::study::open [dict get $object parent] \
				-base [dict get $object base] -variant [dict get $object variant] \
				-view [dict get $object view] -kind database
		}
		c4.import.pgn { return [::action::run menu.file.import.pgn] }
		c4.symbol.small - c4.symbol.normal - c4.symbol.large {
			set ::database::switcher::Options(iconsize) [dict get {c4.symbol.small 24 c4.symbol.normal 32 c4.symbol.large 48} $id]
		}
		c4.new.scid {
			set parent [expr {[dict exists $object parent] ? [dict get $object parent] : ".application"}]
			set file [expr {[dict exists $object file] ? [dict get $object file] : ""}]
			if {$file eq ""} {
				return [::menu::dbNew $parent Normal]
			}
			set encoding [expr {[dict exists $object encoding] ? [dict get $object encoding] : "utf-8"}]
			::application::database::newBase $parent Normal $file $encoding
		}
		c4.new.pgn {
			set parent [expr {[dict exists $object parent] ? [dict get $object parent] : ".application"}]
			set file [expr {[dict exists $object file] ? [dict get $object file] : ""}]
			if {$file eq ""} {
				set filetypes [list [list $::menu::mc::PGNFilesArchives {.pgn .pgn.gz}]]
				set result [::dialog::saveFile \
					-parent $parent \
					-class database \
					-filetypes $filetypes \
					-geometry last \
					-defaultextension .pgn \
					-defaultencoding utf-8 \
					-needencoding 1 \
					-title [set ::menu::mc::NewFile]]
				if {[llength $result]} {
					lassign $result file encoding
					return [::application::database::newBase $parent Undetermined $file $encoding]
				}
				return
			}
			set encoding [expr {[dict exists $object encoding] ? [dict get $object encoding] : "utf-8"}]
			::application::database::newBase $parent Undetermined $file $encoding
		}
		c4.open_database { return [::action::run menu.file.open] }
		c4.help {
			set parent [expr {[dict exists $object parent] ? [dict get $object parent] : ".application"}]
			return [::help::open $parent Database-Switcher]
		}
		c5.player_card { return [::action::run open_view [list kind player_card name [dict get $object name]]] }
		c5.player.prep {
			::application::database::player::OpenPrepReport [dict get $object parent] [dict get $object base] [dict get $object variant] [dict get $object index]
			return "opened player preparation report"
		}
		c5.prep_report { return [::action::run open_view [list kind prep_report name [dict get $object name]]] }
		c5.player_stats {
			return [ShowToolResult c5.player_stats [::action::run player_stats [dict create name [dict get $object name]]]]
		}
		c5.structure_profile {
			return [ShowToolResult c5.structure_profile [::action::run structure_profile [dict create player [dict get $object name]]]]
		}
		c7.transcribe {
			return [ShowToolResult c7.transcribe [::action::run transcribe_media [dict create path [dict get $object path]]]]
		}
		c1.find_lesson {
			return [ShowToolResult c1.find_lesson [::action::run find_lesson [dict create play 1]]]
		}
		c2.novelty {
			set key ""
			catch { set key $::application::pgn::Vars(current:[::scidb::game::current]) }
			if {$key eq ""} { error "No current move is available." }
			set san [::scidb::game::query move $key]
			set fen [::scidb::game::query movefen $key]
			if {$san eq ""} { error "No current move is available." }
			return [ShowToolResult c2.novelty [::action::run novelty_label [dict create fen $fen san $san]]]
		}
		c5.insights - c5.player.insights { ::insights::show [dict get $object parent] [dict get $object base] [dict get $object variant] [dict get $object index] }
		c5.open_switcher - c5.save_working_set - c5.filtered.open_switcher - c5.filtered.save_working_set {
			set base [dict get $object base]
			set variant [dict get $object variant]
			set kind [dict get $object kind]
			set name [dict get $object name]
			switch $kind {
				player { set query [list playername white $name]; set other [list playername black $name]; set query [list OR $query $other] }
				event { set query [list eventname $name] }
				site { set query [list sitename $name] }
				annotator - position { set query [list $kind [dict get $object rowId]] }
				default { error "unsupported named object kind: $kind" }
			}
			set view [::scidb::view::new $base $variant unused unused unused unused master slave]
			set code [catch {
				::scidb::view::search $base $variant $view null none $query
				if {$id in {c5.open_switcher c5.filtered.open_switcher}} {
					::application::database::OpenFilteredViewInSwitcher [dict get $object parent] $base $variant $view $kind $name
				} else {
					::application::database::SaveFilteredViewAsWorkingSet [dict get $object parent] $base $variant $view $kind $name
				}
			} result options]
			::scidb::view::close $base $variant $view
			return -options $options $result
		}
		c6.add_move - c6.add_sequence - c6.add_line - c6.add_all - c6.add_merge - c6.add_include {
			set what [dict get {c6.add_move var c6.add_sequence seq c6.add_line line c6.add_all all c6.add_merge merge c6.add_include incl} $id]
			return [::application::analysis::InsertMoves [dict get $object tree] $what [EngineLine $object]]
		}
		c6.pin_repertoire { return [::application::analysis::PinToRepertoire [dict get $object tree] [EngineLine $object]] }
		c6.insert_comment { return [::application::analysis::InsertComment [dict get $object tree] [EngineLine $object]] }
		c6.explain_line {
			if {![dict exists $object pv] || [string trim [dict get $object pv]] eq ""} { error "select an engine line first" }
			if {[dict exists $object pv] && [string trim [dict get $object pv]] ne ""} {
				return [::application::ai::explainLine [dict get $object parent] \
					[dict get $object pv] [::scidb::pos::fen]]
			}
		}
		c6.copy_line { clipboard clear; clipboard append [dict get $object pv] }
		c6.copy_fen { clipboard clear; clipboard append [::scidb::pos::fen] }
		c6.lock_engine - c6.opponents_view - c6.best_first {
			set tree [dict get $object tree]
			set number [dict get $object number]
			switch $id {
				c6.lock_engine { set var ::application::analysis::${tree}::Vars(engine:locked); set cmd [list ::application::analysis::EngineLock $tree] }
				c6.opponents_view { set var ::application::analysis::${tree}::Vars(engine:opponent); set cmd [list ::application::analysis::restartAnalysis $number] }
				c6.best_first { set var ::application::analysis::${number}::Options(engine:bestFirst); set cmd [list ::application::analysis::SetOrdering $tree] }
			}
			set $var [expr {![set $var]}]
			return [{*}$cmd]
		}
		c6.multi.1 - c6.multi.2 - c6.multi.3 - c6.multi.4 - c6.multi.5 - c6.multi.6 - c6.multi.7 - c6.multi.8 {
			return [::application::analysis::SetMultiPV [dict get $object tree] [lindex [split $id .] end]]
		}
		c6.lines.1 - c6.lines.2 - c6.lines.3 - c6.lines.4 {
			set ::application::analysis::[dict get $object number]::Options(engine:nlines) [lindex [split $id .] end]
			return [::application::analysis::SetLinesPerPV [dict get $object tree]]
		}
		c6.close_engine { ::application::analysis::CloseEngine [dict get $object tree] }
		c6.pause_resume { ::application::analysis::Pause [dict get $object tree] }
		c6.setup_engine { ::application::analysis::Setup [dict get $object tree] [dict get $object number] }
		c6.setup_eval_edges { ::application::analysis::SetupEvalEdges [dict get $object tree] }
		c7.play - c7.open_report {
			set row ""
			if {[dict exists $object row]} {
				set row [dict get $object row]
			} else {
				# The live popup supplies a media index/path rather than a row.
				foreach entry [::mediainset::Entries] {
					lassign $entry candidate type title path index
					if {$index eq [dict get $object mediaId] && $path eq [dict get $object path]} { set row $candidate; break }
				}
			}
			if {$row eq ""} { error "media entry is no longer available" }
			::mediainset::Choose $row
		}
		c7.external {
			set path [dict get $object path]
			if {$path eq ""} { error "no media path selected" }
			::application::media::LaunchExternal $path
			return "external media player requested"
		}
		c7.open_stream { ::application::media::OpenStream [dict get $object parent] }
		c7.show_in_board - c9.media.show {
			set ::mediainset::Options(enabled) [expr {!$::mediainset::Options(enabled)}]
			::mediainset::toggle
		}
		c7.sync.position - c7.sync.timeline {
			lassign [::mediasync::config] transport follow
			if {$id eq "c7.sync.position"} { set follow [expr {!$follow}] } else { set transport [expr {!$transport}] }
			::mediasync::set-config $transport $follow
			::media::sync::set-config $transport $follow
		}
		c8.start_search { ::application::tree::startSearch }
		c8.search.exact - c8.search.slow - c8.search.fast {
			set ::application::tree::Options(search:mode) [lindex [split $id .] end]
		}
		c8.automatic - c9.tree.automatic - c8.inside_variations - c8.highlight - c9.tree.novelties - c8.lock_reference {
			set key [dict get {c8.automatic search:automatic c9.tree.automatic search:automatic c8.inside_variations search:variations c8.highlight novelty:highlight c9.tree.novelties novelty:highlight c8.lock_reference base:lock} $id]
			set ::application::tree::Options($key) [expr {!$::application::tree::Options($key)}]
			if {$key eq "search:variations"} { ::application::tree::InvalidateSearch [dict get $object table] }
			if {$key eq "novelty:highlight"} { ::application::tree::ToggleNoveltyHighlighting [dict get $object table] }
		}
		c8.opening_report { ::application::tree::openingreport::show [dict get $object parent] }
		c8.reference.none { ::scidb::tree::set $::scidb::clipbaseName }
		c8.move_actions {
			set m .contextMoveActions
			catch {destroy $m}
			menu $m -tearoff 0
			::move::addActionsToMenu $m [list ::application::tree::DoAction [dict get $object table] [dict get $object row] [dict get $object move]] {append load}
			tk_popup $m {*}[winfo pointerxy .application]
		}
		c8.analyze { ::application::analysis::AnalyzePosition [dict get $object table] [dict get $object row] }
		c8.copy_line { clipboard clear; clipboard append [TreeLine $object] }
		c8.save_line { SaveTreeLine $object }
		c10.sort_asc - c10.sort_desc {
			lassign [SortOwner $object] ns path
			if {$ns eq ""} { error "this column cannot be sorted" }
			::${ns}::SortColumn $path [dict get $object column] [expr {$id eq "c10.sort_desc" ? "descending" : "ascending"}]
		}
		c10.fill_column {
			set tree [dict get $object table].t
			$tree column configure tail -visible [expr {![$tree column cget tail -visible]}]
		}
		c10.hide { ::table::hideColumn [dict get $object table] [dict get $object column] }
		c10.auto_stretch {
			set table [dict get $object table]
			if {![info exists ::table::IdMap($table)]} { return }
			set column [dict get $object column]
			set var ::table::$::table::IdMap($table)::Options(-stretch:$column)
			set $var [expr {![set $var]}]
			::table::ToggleStretchable $table $column
		}
		c10.optimize - c10.fit - c10.squeeze {
			set op [dict get {c10.optimize optimize c10.fit fit c10.squeeze squeeze} $id]
			::table::FitColumns [dict get $object table] $op
		}
		c10.configure { ::table::OpenConfigureDialog [dict get $object table] [dict get $object column] [Header column $object] }
		c11.draft_comment {
			::comment::DraftComment [winfo toplevel [dict get $object widget]]
			return "comment draft requested for review"
		}
		c11.copy { ::comment::TextCopy [dict get $object widget] }
		c11.cut { ::comment::TextCut [dict get $object widget] }
		c11.paste { ::comment::TextPaste [dict get $object widget] }
		c9.flip_board { ::application::board::Rotate $::application::board::Vars(widget:frame) }
		c9.analysis.setup { return [Command c6.setup_engine $object] }
		c9.analysis.best { return [Command c6.best_first $object] }
		c9.analysis.opponents { return [Command c6.opponents_view $object] }
		c9.media.stream { return [Command c7.open_stream $object] }
		c9.assistant.clear { ::application::assistant::clear }
		c9.maximise { ::application::TogglePaneZoom [dict get $object frame] [dict get $object twm] }
		c9.fold { [dict get $object twm] togglebar [dict get $object frame] }
		c9.amalgamate {
			set twm [dict get $object twm]
			set frame [dict get $object frame]
			$twm [expr {[$twm get! $frame amalgamate 0] ? "separate" : "amalgamate"}] $frame
		}
		c9.float {
			set twm [dict get $object twm]
			set frame [dict get $object frame]
			if {[::menu::PaneFloating [dict get $object paneUid] $twm]} { ::twm::Dock $twm [$twm toplevel $frame] } else { ::twm::Undock $twm $frame }
		}
		c9.stay_on_top - c9.hide_leaving {
			set twm [dict get $object twm]
			set frame [$twm toplevel [dict get $object frame]]
			set key [expr {$id eq "c9.stay_on_top" ? "stayontop" : "hide"}]
			set value [expr {![$twm get! $frame $key 0]}]
			if {$key eq "stayontop"} { $twm stayontop $frame $value } else { $twm set! $frame hide $value }
		}
		c9.close { [dict get $object twm] close [dict get $object frame] }
		c9.docking {
			set twm [dict get $object twm]
			set key $::application::Vars($twm:id):docking:showall
			set ::application::twm::Options($key) [expr {!$::application::twm::Options($key)}]
			::application::twm::ShowAllDockingPoints $twm
		}
		c9.board_setup { return [::action::run menu.board.setup] }
		c9.tablebase { return [::action::run menu.analysis.tablebase.show] }
		c9.not.configure { return [::application::pgn::ConfigureEditor] }
		c9.assistant.model { return [::action::run menu.tools.choose_model] }
		c9.not.font_inc {
			return [::context::PaneFont $object +1]
		}
		c9.not.font_dec {
			return [::context::PaneFont $object -1]
		}
		c9.not.font_reset {
			return [::context::PaneFont $object reset]
		}
		c11.undo { ::comment::EditUndo }
		c11.redo { ::comment::EditRedo }
		c11.revert { ::comment::Revert [winfo toplevel [dict get $object widget]] }
		c11.display_emoticons {
			set ::comment::Options(showEmoticons) [expr {!$::comment::Options(showEmoticons)}]
			::comment::DisplayEmoticons
		}
		c11.format - c11.copy_text - c11.translate_comment - c11.insert_symbol - c11.insert_emoticon - c11.add_language - c11.switch_language {
			set call [dict get $object call]
			set allowed {
				c11.insert_symbol {InsertFigurine InsertNag InsertText}
				c11.insert_emoticon {InsertEmoticon}
				c11.add_language {NewLanguage}
				c11.switch_language {SwitchLanguage}
				c11.format {ChangeFormat}
				c11.copy_text {CopyText}
				c11.translate_comment {TranslateComment}
			}
			if {[lindex $call 0] ni [dict get $allowed $id]} { error "$id: unexpected row [lindex $call 0]" }
			return [namespace inscope ::comment [list {*}$call]]
		}
		c11.select_all { [dict get $object widget] tag add sel 1.0 end }
		c11.clear { ::comment::Clear }
		c11.classify_comment { ::comment::ClassifyComment [winfo toplevel [dict get $object widget]] }
		c11.detect_language {
			set parent [expr {[dict exists $object parent] ? [dict get $object parent] : ".application"}]
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ""}]
			if {$w ne "" && [winfo exists $w]} { set parent [winfo toplevel $w] }
			::comment::DetectLanguage $parent
		}
		c11.explain_comment {
			set parent [expr {[dict exists $object parent] ? [dict get $object parent] : ".application"}]
			set w [expr {[dict exists $object widget] ? [dict get $object widget] : ""}]
			if {$w ne "" && [winfo exists $w]} { set parent [winfo toplevel $w] }
			::comment::ExplainComment $parent
		}
		c12.load_number { ::gamebar::LoadGameNumber [dict get $object parent] }
		c12.import_game { ::application::pgn::importGame }
		c12.reload { ::gamebar::ReloadCurrentGame [dict get $object parent] }
		c12.copy_game { ::gamebar::CopyThisGameToClipbase [dict get $object parent] [dict get $object id] }
		c12.export { ::gamebar::exportGame [dict get $object parent] [dict get $object id] }
		c12.close_tab {
			set pos [dict get $object gameSlot]
			if {[::gamebar::CheckIfModified [dict get $object parent] $pos]} { return "declined: game tab was not closed" }
			::application::pgn::release $pos
			::game::release $pos
		}
		c12.clear_history { ::game::clearHistory }
		c12.remove_history {
			set index [::game::historyIndex [dict get $object gameSlot]]
			if {$index < 0} { error "game has no history entry" }
			::game::removeHistoryEntry $index
		}
		c12.new.standard { ::menu::gameNew [dict get $object parent] }
		c12.new.chess960 { ::application::pgn::Shuffle Chess960 }
		c12.save.line - c12.save.repertoire {
			::scidb::game::switch [dict get $object gameSlot]
			set m [PopupMenu repertoire]
			set builder [expr {$id eq "c12.save.line" ? "addRepertoireLineDestinationsForSaveToMenu" : "addRepertoireDestinationsForSaveToMenu"}]
			::application::database::$builder [dict get $object parent] $m 0 [dict get $object variant]
			return [PostChoices $m]
		}
		c9.report.size - c9.report.zoom - c9.report.family {
			return [::application::report::FontMenu $id]
		}
		c12.save.replace {
			::scidb::game::switch [dict get $object gameSlot]
			::application::pgn::saveGame replace
		}
		c12.save.replace_moves {
			::scidb::game::switch [dict get $object gameSlot]
			::application::pgn::saveGame moves
		}
		c12.save.new {
			::scidb::game::switch [dict get $object gameSlot]
			::application::pgn::saveGame add
		}
		c12.paste.variation { ::application::pgn::PasteClipboardVariation }
		c12.paste.game { ::application::pgn::PasteClipboardGame }
		c12.merge.game { ::gamebar::mergeGame [dict get $object parent] [dict get $object gameSlot] }
		default { error "no dispatch for $id" }
	}
	return "completed $id"
}

# Use the pane's live engine identity, never a stale popup ID or another pane.
proc ::context::ObjectEngineRunning {object} {
	# A caller may name the analysis pane by its tree alone; its engine is
	# the pane's own, never the current one.
	if {[dict exists $object number]} {
		set number [dict get $object number]
	} elseif {[dict exists $object tree]
		&& [info exists ::application::analysis::[dict get $object tree]::Vars(number)]} {
		set number [set ::application::analysis::[dict get $object tree]::Vars(number)]
	} elseif {[dict exists $object paneUid] && [regexp {^analysis:(\d+)$} [dict get $object paneUid] -> number]} {
		if {[info exists ::application::MapTerminalToAnalysis($number)]} { set number $::application::MapTerminalToAnalysis($number) }
	} else {
		return 0
	}
	return [::engine::active? $number]
}

proc ::context::GameSite {object} {
	if {[catch {::gamestable::GetSite [dict get $object path] [dict get $object base] \
		[dict get $object variant] [dict get $object view] [dict get $object index]} site]} { return "" }
	return $site
}

# Toggle one game flag on the game under the menu (C3).
proc ::context::GameFlag {object id} {
	variable Flags
	if {![dict exists $Flags $id]} { return }
	set flag [dict get $Flags $id]
	set base [expr {[dict exists $object base] ? [dict get $object base] : ""}]
	set variant [expr {[dict exists $object variant] ? [dict get $object variant] : "Normal"}]
	set index [expr {[dict exists $object index] ? [dict get $object index] : -1}]
	set view [expr {[dict exists $object view] ? [dict get $object view] : 0}]
	if {$base eq "" || $index < 0} { return }
	set info [::scidb::db::get gameInfo $index $view $base $variant]
	set current [::gamestable::column $info flags]
	set on [expr {[string first $flag $current] >= 0}]
	::scidb::db::set flag $index $view $base $variant $flag [expr {$on ? 0 : 1}]
	if {[dict exists $object path] && [llength [info commands ::gamestable::Refresh]]} {
		catch { ::gamestable::Refresh [dict get $object path] }
	}
	return
}

# Read the branch on a temporary game. Per-key SAN queries navigate internally
# and can change the halfmove clock when returning to a variation, so they
# must not run on the user's board. Release the duplicate even after an error.
# Save the board line plus the tree row's next move through the existing
# repertoire save dialog, without changing the user's board position.
proc ::context::SaveTreeLine {object} {
	set parent [dict get $object parent]
	set bases [::application::database::repertoireBases 0 [dict get $object variant]]
	if {![llength $bases]} { return [::application::database::showNoRepertoireBases $parent] }
	set moves [list [dict get $object move]]
	if {[llength $bases] == 1} {
		return [::application::analysis::SaveBestLine $parent [lindex $bases 0] $moves {}]
	}
	set m $parent.treeRepertoireMenu
	if {[winfo exists $m]} { destroy $m }
	menu $m -tearoff false
	foreach base $bases {
		$m add command -label [::util::databaseName $base] \
			-command [list ::application::analysis::SaveBestLine $parent $base $moves {}]
	}
	tk_popup $m {*}[winfo pointerxy $parent]
}

proc ::context::TreeLine {object} {
	set key [::scidb::game::position key]
	set slot 32
	while {[::scidb::game::query $slot open?]} { incr slot }
	set rc [catch {
		::scidb::game::duplicate $slot [::scidb::game::current] modified
		set line {}
		while {1} {
			set parts [split $key .]
			set ply [lindex $parts end]
			if {![string is integer -strict $ply] || $ply == 0} { break }
			set san [::scidb::game::query $slot move $key]
			if {$san ne ""} { set line [linsert $line 0 $san] }
			# A variation key embeds its first ply and variation number.
			# At its first move, continue in the parent one ply earlier.
			if {[llength $parts] > 2 && $ply == [lindex $parts end-2]} {
				set parts [lreplace $parts end-2 end-1]
			}
			lset parts end [expr {$ply - 1}]
			set key [join $parts .]
		}
	} err opts]
	catch { ::scidb::game::release $slot }
	if {$rc} { return -options $opts $err }
	if {[dict exists $object move] && [dict get $object move] ne ""} { lappend line [dict get $object move] }
	return [join $line " "]
}

proc ::context::EngineLine {object} {
	set row [dict get $object lineId]
	if {[string is integer -strict $row]} { return $row }
	return [[dict get $object tree] item order $row -visible]
}

proc ::context::MoveAction {action object} {
	set san [expr {[dict exists $object san] ? [dict get $object san] : ([dict exists $object move] ? [dict get $object move] : "")}]
	if {$san ne ""} {
		return [::move::doAction $action $san]
	}
	if {$action eq "mainline"} {
		while {![::scidb::game::position isMainline?]} {
			::application::pgn::PromoteVariation
		}
	}
	return
}

proc ::context::CopyDiagram {object} {
	set fen [expr {[dict exists $object fen] ? [dict get $object fen] : ""}]
	if {$fen eq ""} { return }
	if {[llength [info commands ::ai::diagram::html]]} {
		set html [::ai::diagram::html $fen]
		clipboard clear
		clipboard append $html
	}
	return
}


# ----------------------------------------------------------------------
# Per-pane font size (C9). A pane has its own font context, so changing
# it never changes the app-wide base size. The pane's widgets are bound
# to private clones of the fonts they already use, and only those clones
# are resized: the notation text (widget -font and the tag fonts) of this
# pane changes, every other pane keeps its font.
# ----------------------------------------------------------------------
proc ::context::PaneFontContext {uid} {
	return "pane:$uid"
}

proc ::context::PaneFontBaseSize {} {
	set base 11
	if {![catch { set size [::font::currentFontSize text] }]} {
		set base [expr {abs($size)}]
	} else {
		catch { set base [expr {abs($::font::Options(text:size))}] }
	}
	if {$base < 1} { set base 11 }
	return $base
}

# Every descendant that has a font of its own (Text, Entry, list-like
# widgets), including nested panes.
proc ::context::PaneFontWidgets {w} {
	set out {}
	foreach child [winfo children $w] {
		lappend out {*}[PaneFontWidgets $child]
		if {![catch { $child cget -font }]} { lappend out $child }
	}
	return $out
}

# Private clone of <font> for one pane widget or text tag. The clone keeps
# the family/style of the font the widget really uses and remembers its
# original size, so every later pane size is applied to that base.
proc ::context::PaneFontClone {key font} {
	variable PaneFontBase
	variable PaneFontOf
	variable PaneFontSerial

	if {[info exists PaneFontOf($key)]} {
		set name $PaneFontOf($key)
		if {![catch { font configure $name }]} { return $name }
	}
	if {[catch { array set a [font actual $font] }]} { return "" }
	if {![info exists a(-family)]} { return "" }

	incr PaneFontSerial
	set name "::context::paneFont$PaneFontSerial"
	catch { font delete $name }
	set size 10
	if {[info exists a(-size)]} { set size [expr {abs($a(-size))}] }
	set weight normal
	set slant roman
	set underline 0
	set overstrike 0
	foreach attr {-weight -slant -underline -overstrike} {
		set var [string range $attr 1 end]
		if {[info exists a($attr)]} { set $var $a($attr) }
	}
	if {[catch {
		font create $name -family $a(-family) -size $size \
			-weight $weight -slant $slant \
			-underline $underline -overstrike $overstrike
	}]} { return "" }

	set PaneFontBase($name) $size
	set PaneFontOf($key) $name
	return $name
}

proc ::context::PaneFontBind {frame uid} {
	foreach w [PaneFontWidgets $frame] {
		set font ""
		if {![catch { set font [$w cget -font] }] && $font ne ""} {
			set clone [PaneFontClone "$uid|w|$w" $font]
			if {$clone ne ""} { catch { $w configure -font $clone } }
		}
		if {[winfo class $w] ne "Text"} { continue }
		foreach tag [$w tag names] {
			set tagfont ""
			if {[catch { set tagfont [$w tag cget $tag -font] }]} { continue }
			if {$tagfont eq ""} { continue }
			set clone [PaneFontClone "$uid|t|$w|$tag" $tagfont]
			if {$clone ne ""} { catch { $w tag configure $tag -font $clone } }
		}
	}
	return
}

# Apply one absolute pane size to all fonts already bound to the pane.
proc ::context::PaneFontApplySize {uid size} {
	variable PaneFontBase
	variable PaneFontOf

	set delta [expr {$size - [PaneFontBaseSize]}]
	foreach key [array names PaneFontOf "$uid|*"] {
		set name $PaneFontOf($key)
		if {![info exists PaneFontBase($name)]} { continue }
		catch { font configure $name -size [expr {$PaneFontBase($name) + $delta}] }
	}
	return
}

# Called after a pane has been built: re-apply a size stored in the
# options file (the saved layout), without changing the global size.
proc ::context::PaneFontApply {frame uid} {
	set ctx [PaneFontContext $uid]
	if {![info exists ::font::Options($ctx:size)]} { return }
	if {$frame eq "" || ![winfo exists $frame]} { return }
	PaneFontBind $frame $uid
	PaneFontApplySize $uid $::font::Options($ctx:size)
	return
}

proc ::context::PaneFont {object delta} {
	set uid [expr {[dict exists $object paneUid] ? [dict get $object paneUid] : "board"}]
	set ctx [PaneFontContext $uid]
	set base [PaneFontBaseSize]
	# A pane starts at the global base, so its first change is relative to
	# what the user sees; the global size is never touched.
	if {![info exists ::font::Options($ctx:size)]} {
		set ::font::Options($ctx:size) $base
	}
	set current $::font::Options($ctx:size)
	if {$delta eq "reset"} {
		set value $base
	} elseif {[llength [info commands ::html::incrFontSize]]} {
		set value [::html::incrFontSize $current $delta]
	} elseif {$delta < 0} {
		set value [expr {max(1, $current + $delta)}]
	} else {
		set value [expr {$current + $delta}]
	}
	set ::font::Options($ctx:size) $value

	set frame [expr {[dict exists $object frame] ? [dict get $object frame] : ""}]
	if {$frame ne "" && [winfo exists $frame]} {
		PaneFontBind $frame $uid
		PaneFontApplySize $uid $value
		catch { event generate $frame <<FontSizeChanged>> -data $delta }
	}
	return $value
}

# The pane font size a test (or a caller) can read back.
proc ::context::PaneFontSize {uid} {
	set ctx [PaneFontContext $uid]
	if {[info exists ::font::Options($ctx:size)]} { return $::font::Options($ctx:size) }
	return [PaneFontBaseSize]
}

# Table-only additions to C5. Cards and other named-object surfaces keep
# their ordinary rows; a native table also offers its visible sort columns.
proc ::context::RegisterNamedSorts {} {
	variable SortLabels
	foreach {id variable text} {
		c5.sort_ascending ::gamestable::mc::SortAscending {Sort (ascending)}
		c5.sort_descending ::gamestable::mc::SortDescending {Sort (descending)}
	} {
		Item $id $text C5
		set SortLabels($id) $variable
	}
	foreach {kind columns} {
		player {lastName {Last Name} firstName {First Name} federationId {Federation ID} type Type sex Sex rating1 {Rating: Elo} rating2 {Rating: DWZ} ratingType {Rating Type} federation Federation title Title playerInfo {Info Flag} frequency Frequency}
		event {event Event eventType Type eventDate Date eventMode Mode timeMode {Time Mode} eventCountry {Event Country} site Site frequency Frequency}
	} {
		foreach {column label} $columns {
			foreach direction {ascending descending} {
				set id c5.sort.$kind.$column.$direction
				Item $id $label C5
				set SortLabels($id) [NamedSortLabelVar $kind $column]
				dict set ::action::Registry $id operator 1
				dict set ::action::Registry $id doc "Sort the $kind table by $label ($direction)."
			}
		}
	}
	foreach id {c5.sort_ascending c5.sort_descending} { dict set ::action::Registry $id operator 1 }
	if {[llength [info commands ::action::NoteRegistryChange]]} {
		::action::NoteRegistryChange
	}
}

# Use the same table heading variable as the native sort submenu, even
# before a table has been posted or its column has been made visible.
proc ::context::NamedSortLabelVar {kind column} {
	set suffix [string toupper $column 0 0]
	foreach ns [list ${kind}table gamestable playertable] {
		foreach prefix {T F} {
			set variable ::${ns}::mc::${prefix}_$suffix
			if {[info exists $variable]} { return $variable }
		}
	}
	# These headings are derived when the first player table is built.
	if {$kind eq "player" && $column eq "federationId"} {
		return ::playertable::mc::F_FederationId
	}
	if {$kind eq "player" && $column in {rating1 rating2}} {
		return ::playertable::mc::T_$suffix
	}
	error "missing native sort heading: $kind $column"
}

proc ::context::NamedSortRows {object} {
	if {![dict exists $object sortTable] || [dict get $object kind] ni {player event}} { return {} }
	set kind [dict get $object kind]
	set visible [::scrolledtable::visibleColumns [dict get $object sortTable]]
	set rows [list -]
	foreach direction {ascending descending} {
		set children {}
		foreach column $visible {
			set id c5.sort.$kind.$column.$direction
			if {![dict exists $::action::Registry $id]} { error "unregistered named-table sort column: $id" }
			lappend children $id
		}
		lappend rows [list cascade c5.sort_$direction $children]
	}
	return $rows
}

proc ::context::AppendNamedSorts {menu kind table} {
	# The generic builder may already have found this live table.
	for {set i 0} {$i <= [$menu index end]} {incr i} {
		if {[$menu type $i] ne "cascade"} {continue}
		set sub [$menu entrycget $i -menu]
		if {[$sub index end] ne "none"
		 && [string match c5.sort.* [lindex [$sub entrycget 0 -command] 1]]} {return}
	}
	# Keep the native clicked reference; sorting itself targets the table.
	set args [lindex [$menu entrycget 0 -command] 2]
	set object [dict get $args object]
	dict set object sortTable $table
	BuildRows C5 $menu [NamedSortRows $object] $object
}

::context::RegisterCore
::context::Declare
::context::RegisterNamedSorts

# Owned transient menus are shared by direct and registry entry paths.
proc ::context::PopupMenu {name} {
	set m .contextChoices_$name
	catch {destroy $m}
	menu $m -tearoff 0
	return $m
}

# Keep the frozen three Annotate entries; each opens its native symbol
# choices. Choice callbacks still dispatch through that same registry id.
proc ::context::NagChoices {type} {
	set choices {0}
	if {[::scidb::pos::stm] eq "w"} {
		upvar #0 ::annotation::isWhiteNag isStmNag
	} else {
		upvar #0 ::annotation::isBlackNag isStmNag
	}
	foreach range $::annotation::sections($type) {
		lassign $range descr from to
		for {set nag $from} {$nag <= $to} {incr nag} {
			if {((14 <= $nag && $nag <= 21) || !$isStmNag($nag))
			 && [::font::mapNagToUtfSymbol $nag] ne $nag} { lappend choices $nag }
		}
	}
	return $choices
}

proc ::context::SelectNag {id object} {
	set type [lindex [split $id .] end]
	set choices [NagChoices $type]
	if {[dict exists $object nag]} {
		set nag [dict get $object nag]
		if {$nag ni $choices} { error "invalid $type annotation" }
		::annotation::addNag $type $nag
		return "completed $id"
	}
	set m [PopupMenu nag]
	$m add command -label "($::application::pgn::mc::None)" \
		-command [list ::action::run $id [dict create object [dict replace $object nag 0]]]
	foreach range $::annotation::sections($type) {
		lassign $range descr from to
		set sub $m
		if {[llength $::annotation::sections($type)] > 1} {
			set sub [menu $m.s$from -tearoff 0]
			$m add cascade -label [set ::annotation::mc::$descr] -menu $sub
		}
		set nags {}
		foreach nag $choices {
			if {$nag < $from || $nag > $to} { continue }
			$sub add command -label [::font::mapNagToUtfSymbol $nag] \
				-command [list ::action::run $id [dict create object [dict replace $object nag $nag]]]
			lappend nags $nag
		}
		set columnbreak 1
		foreach nag $nags {
			$sub add command -columnbreak $columnbreak -label [string toupper $::annotation::mc::Nag($nag) 0 0] \
				-command [list ::action::run $id [dict create object [dict replace $object nag $nag]]]
			set columnbreak 0
		}
	}
	return [PostChoices $m]
}
proc ::context::PostChoices {m} {
	if {[$m index end] eq "none"} { error "no choices are available" }
	tk_popup $m {*}[winfo pointerxy .application]
	return "opened choices"
}
