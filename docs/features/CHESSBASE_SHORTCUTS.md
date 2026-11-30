# ChessBase shortcut research and Chesswiz mapping

Research date: 2026-10-12. CERTAIN means explicitly documented in official help;
UNSURE means no reliable shortcut verified, so no binding is installed. This is
an optional compatibility subset, not a claim to reproduce every ChessBase UI.

Sources:
- [CB14 board](https://help.chessbase.com/CBase/14/Eng/keyboard_board_window.htm)
- [CB15 board](https://help.chessbase.com/CBase/15/Eng/keyboard_board_window.htm)
- [CB16 board](https://help.chessbase.com/CBase/16/Eng/keyboard_board_window.htm)
- [CB18 board](https://help.chessbase.com/CBase/18/Eng/keyboard_board_window.htm)
- [CB18 database](https://help.chessbase.com/CBase/18/Eng/keyboard_db.htm)
- [CB18 game list](https://help.chessbase.com/CBase/18/Eng/keyboard_games_lists.htm)
- [CB18 new game](https://help.chessbase.com/CBase/18/Eng/saving_games.htm)
- [CB18 variations](https://help.chessbase.com/CBase/18/Eng/variations.htm)
- [CB18 palette](https://help.chessbase.com/CBase/18/Eng/annotation_palette.htm)
- [CB18 commenting](https://help.chessbase.com/CBase/18/Eng/commenting_functions.htm)
- [CB18 symbols in text](https://help.chessbase.com/CBase/18/Eng/keyboard_shortcuts_for_comm.htm)

The core board list agrees in 14, 15, 16 and 18. The CB17 URL could not be
fetched; do not infer independently verified certainty about that version.
The palette pages disagree (Ctrl+Alt+S versus Ctrl+Shift+S): left UNSURE.
Symbol shortcuts in text commentary are font-specific and are not board NAG keys.

Code discovery: graph tools were unavailable (approval policy never). Searched
bind/shortcut/accelerator in tcl/. Existing board bindings use board::bind and
FilterKey; pgn registers its read-only notation with board::needBinding.
menu.tcl binds application actions; options::hookWriter persists option arrays.
There is no general preferences dialog: Setup contains individual option dialogs.

Proc names below are relative to ::application unless prefixed with ::.

| Status | ChessBase key/context | Action | Chesswiz proc/command | Conflict or limitation |
|---|---|---|---|---|
| CERTAIN | Left / Right, board | Previous / next ply | board::Goto -1 / +1 | Already matches |
| CERTAIN | Home / End, board | Beginning / end | board::Goto start / end | Already matches |
| CERTAIN | PageUp / PageDown, board | Scroll notation | pgn::scroll -1 / +1 pages | Overrides ten-ply jump |
| CERTAIN | Ctrl+F, board | Flip | board::Rotate | Database Ctrl+F instead searches |
| CERTAIN | Ctrl+Alt+0, board | Null move | board::InsertNullMove | Adds alias for Ctrl+0 |
| CERTAIN | Ctrl+Y, board | Delete current variation | pgn::RemoveVariation | Overrides possible redo |
| CERTAIN | M, board | Return to parent line | board::Goto up | Plain letters only in read-only board/notation |
| CERTAIN | ], board | Remove continuation | ::scidb::game::strip truncate | Existing Delete command |
| CERTAIN | [, board | Remove preceding moves | ::scidb::game::strip moves | Existing menu command |
| CERTAIN | Ctrl+Alt+Y, board | Remove graphic marks | ::scidb::game::strip marks | Existing strip category |
| CERTAIN | Ctrl+A / Ctrl+Shift+A, board | Comment after / before | pgn::editComment after / before | Overrides annotation palette; preserves input select-all |
| CERTAIN | ! / ?, board | Good / bad move | ::annotation::addNag infix 1 / 2 | No text-entry interception |
| CERTAIN | Ctrl+S, board | Save as another game | board::SaveGame add | Matches classic board list; newer Save behavior can differ |
| CERTAIN | Ctrl+R, board | Replace game | board::SaveGame replace | Already matches |
| CERTAIN | F10 / Ctrl+F10, board | Next / previous game | board::LoadGame(any) next / prev | Existing game navigation controls |
| CERTAIN | Ctrl+Z, board | Undo edits | pgn::undo | Existing virtual Undo |
| CERTAIN | Alt+F2, board | Default engine on/off | analysis::defaultEngine, startEngine, stopEngine | Stops only the default engine; leaves other engines alone |
| CERTAIN | Ctrl+N | New game | ::menu::gameNew .application | Creates a normal game through existing dialog |
| CERTAIN | Ctrl+O | Open database | ::menu::dbOpen .application | Existing file dialog |
| CERTAIN | Ctrl+F, database | Search games | database::OpenAdvancedSearch | Overrides application find-next only in database tab |
| CERTAIN | Ctrl+X, database | New database | ::menu::dbNew .application Normal | Input widgets retain cut |
| CERTAIN | Ctrl+move / Shift+move, board | Variation / overwrite | ::move::releaseSquare | Unmapped: mouse modifier semantics differ; outside keyboard-only scope |
| CERTAIN | T, board | Take back; next move becomes main line, old continuation a variation | ::move::takeBack | Next move entered uses the New Main Line action |
| CERTAIN | Ctrl+G, board | Jump to numbered move | board::JumpToMove | Small dialog; takes Guess the Move's Ctrl+G on the board in this scheme |
| CERTAIN | *, board | Automatic replay | board::ToggleReplay | Existing autoplay; also fixed its delay option name |
| CERTAIN | Ctrl+Shift+Y, board | Remove variations and commentary | board::StripVariationsAndComments | strip variations + strip comments |
| CERTAIN | Space / Ctrl+Space, board | Insert engine move / all engine lines | analysis::InsertBestMove 0 / 1 | Acts on the running default engine, else the first running one |
| CERTAIN | + / -, board with engine | Change engine line count | analysis::ChangeLineCount | Same engine choice as Space; keypad +/- too |
| CERTAIN | Delete, game list | Mark selected games deleted | gamestable::DeleteSelection | ChessBase scheme only; board Delete still truncates |
| CERTAIN | Home/End, arrows, PageUp/Down, game list | List navigation | Tk list widget bindings | Retained; no board override on lists |
| CERTAIN | Ctrl+A, game list | Select every game | Tk list widget bindings | Retained; no board override on lists |
| UNSURE | Unverified, board | Promote variation | pgn::PromoteVariation | Official variations page documents action, not key |
| UNSURE | Unverified | Full screen | ::menu::viewFullscreen toggle | Chesswiz F11 retained, not advertised as ChessBase key |
| UNSURE | Ctrl+Alt+S / Ctrl+Shift+S | Symbol palette | pgn::editAnnotation | Conflicting official pages; not installed |
| UNSURE | Unverified board sequence | +-, -+, !!, ??, !?, ?! | ::annotation::addNag | No verified sequence semantics; use existing palette |

Other database indexes, photos, correspondence/training, Fritz-only controls,
and commentary-font figurines have no equivalent in this compatibility subset.

## Per-key overrides

The schemes are the starting point; single keys are editable in Setup ->
Keyboard Preferences ("Key Bindings"). Each action in tcl/app-key-editor.tcl
(variable Actions) carries the key of BOTH schemes (the Chesswiz key and the
ChessBase key), because an override persists across scheme switches: a key
the other scheme still needs is refused ("Ctrl+F is already used by Flip
board"). Keys bound outside the action table (font size, select-all, the
search field's find-next) are refused too.

- Overrides are stored as ::application::keyEditor::Options(shortcut:keys,
  <action>) and written via ::options::hookWriter; they are re-applied after
  every ApplyShortcutScheme, on the tag the scheme itself uses (.application,
  the board widgets through board::bind/FilterKey, or ChessBaseBoard), so the
  focus rules keep working.
- Moving an action away from its scheme key removes the old scheme binding
  on the same tag, so exactly one key runs the action.
- ChessBase-only actions (board flip, the ! / ? NAG keys, new game) override
  on the ChessBaseBoard tag, which only carries bindings while the ChessBase
  scheme is active; their overrides apply whenever that scheme is active.
- Letter keys are bound in both cases, so Ctrl+Q keeps working with Caps
  Lock on.
- "Reset to scheme" (per row and for all rows) re-installs the scheme keys;
  the search field's find-next and the menu bindings come back as they were.
