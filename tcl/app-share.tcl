# ======================================================================
# ::share -- 1-Click Shareable Interactive HTML Game Card, In-App
# GitHub Release Update Checker, and Sanitized Diagnostic Summary.
#
# 1. Interactive HTML Game Card:
#    Exports any game on the board (and its Visual Game Review accuracy,
#    eval graph, badges & coach verdicts when reviewed) as a single
#    self-contained offline HTML file with a playable board, arrow-key
#    navigation, clickable eval graph, and Chesswiz footer.
# 2. In-App Update Checker:
#    Checks GitHub Releases asynchronously with semver + prerelease
#    comparison (1.0.0-beta.3 < 1.0.0-beta.4 < 1.0.0) and links straight
#    to https://chesswizapp.com/download.html.
# 3. Sanitized Diagnostics:
#    Collects safe environment info (OS, Tcl/Tk, version, theme, engine)
#    while redacting home paths and any API-key patterns.
#
# Public API:
#   ::share::renderGameCard $header $plies ?reviewResults? ?reviewSummary?
#   ::share::exportGameCard $filepath $header $plies ?reviewResults? ?reviewSummary?
#   ::share::exportCurrentGame $parent ?reviewResults? ?reviewSummary?
#   ::share::compareVersions $v1 $v2
#   ::share::parseReleaseJson $json
#   ::share::checkUpdates $parent ?-getCmd CMD?
#   ::share::sanitizeDiagnostics $text
#   ::share::diagnosticSummary
#   ::share::copyDiagnostics $parent
# ======================================================================

if {[llength [info commands ::util::source]]} {
	::util::source app-share
}

package require Tcl 8.5

namespace eval share {

namespace eval mc {
	set ShareTitle		"Export Interactive Game Card (HTML)"
	set UpdateTitle		"Check for Updates"
	set Checking		"Checking GitHub for the latest Chesswiz release\u2026"
	set UpToDate		"You are up to date (Chesswiz %s)."
	set UpdateAvail		"A newer Chesswiz release is available: %s (you have %s)."
	set DownloadBtn		"Open Download Page"
	set CopyDiagBtn		"Copy Diagnostic Info"
	set CloseBtn		"Close"
	set NoMoves			"Load or play a game with at least one move before exporting a Game Card."
}

variable CurrentVersion [expr {[info exists ::scidb::releaseVersion] && $::scidb::releaseVersion ne "" ? $::scidb::releaseVersion : "1.0.0-beta.9"}]
variable ReleasesUrl    "https://api.github.com/repos/m1k3hub/chesswiz/releases?per_page=5"
variable DownloadUrl    "https://chesswizapp.com/download.html"
variable PublishApiUrl  "https://chesswizapp.com/api/cards"

array set Priv {
	updateDlg {}
}

} ;# namespace share


# ----------------------------------------------------------------------
# Pure helpers: HTML/JSON escaping, semver comparison, sanitization.
# ----------------------------------------------------------------------

proc ::share::HtmlEscape {s} {
	return [string map {& &amp; < &lt; > &gt; \" &quot; ' &#39;} $s]
}


proc ::share::JsonEscape {s} {
	set s [string map [list \
		"\\" "\\\\" \
		"\"" "\\\"" \
		"\b" "\\b" \
		"\f" "\\f" \
		"\n" "\\n" \
		"\r" "\\r" \
		"\t" "\\t" \
		"</" "<\\/" \
		"<!--" "\\u003c!--" \
		"\u2028" "\\u2028" \
		"\u2029" "\\u2029" \
	] $s]
	if {[regexp {[\x00-\x1f]} $s]} {
		set out ""
		set len [string length $s]
		for {set i 0} {$i < $len} {incr i} {
			set ch [string index $s $i]
			scan $ch %c code
			if {$code < 32} {
				append out [format {\u%04x} $code]
			} else {
				append out $ch
			}
		}
		set s $out
	}
	return "\"$s\""
}


# Parse version like "v1.0.0-beta.3" -> {major minor patch isPre preNum}.
proc ::share::ParseVersion {v} {
	set s [string trimleft [string trim $v] "vV"]
	set maj 0; set min 0; set pat 0; set isPre 0; set preNum 0
	if {[regexp {^(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:[-.]?(?:beta|rc|alpha)[-.]?(\d+))?} $s -> a b c d]} {
		if {$a ne ""} { set maj [scan $a %d] }
		if {$b ne ""} { set min [scan $b %d] }
		if {$c ne ""} { set pat [scan $c %d] }
		if {[regexp -nocase {(alpha|beta|rc)} $s -> tag]} {
			set isPre 1
			set rank [expr {[string tolower $tag] eq "alpha" ? 1 : ([string tolower $tag] eq "beta" ? 2 : 3)}]
			set num  [expr {$d ne "" ? [scan $d %d] : 0}]
			set preNum [expr {$rank * 1000 + $num}]
		}
	}
	return [list $maj $min $pat $isPre $preNum]
}


# Returns -1 if v1 < v2, 0 if equal, +1 if v1 > v2.
# Release (isPre=0) > pre-release (isPre=1) of the same major.minor.patch.
proc ::share::compareVersions {v1 v2} {
	lassign [ParseVersion $v1] a1 b1 c1 p1 n1
	lassign [ParseVersion $v2] a2 b2 c2 p2 n2
	foreach {x y} [list $a1 $a2 $b1 $b2 $c1 $c2] {
		if {$x != $y} { return [expr {$x < $y ? -1 : 1}] }
	}
	if {$p1 != $p2} { return [expr {$p1 ? -1 : 1}] }
	if {$n1 != $n2} { return [expr {$n1 < $n2 ? -1 : 1}] }
	return 0
}


# Extract {tag name url} of the newest non-draft release from GitHub API JSON.
proc ::share::parseReleaseJson {json} {
	set tag ""; set name ""; set url ""
	# Handles either a single release object or a JSON array of releases
	if {[regexp {"tag_name"\s*:\s*"([^"]+)"} $json -> t]} { set tag $t }
	if {[regexp {"name"\s*:\s*"([^"]+)"} $json -> n]} { set name $n }
	if {[regexp {"html_url"\s*:\s*"([^"]+)"} $json -> u]} { set url $u }
	if {$tag eq ""} { return {} }
	if {$name eq ""} { set name $tag }
	if {$url eq ""} { set url $::share::DownloadUrl }
	return [dict create tag $tag name $name url $url]
}


# Redact personal paths and API key patterns from diagnostic text.
proc ::share::sanitizeDiagnostics {text} {
	set out $text
	if {[info exists ::env(HOME)] && $::env(HOME) ne ""} {
		set out [string map [list $::env(HOME) "~"] $out]
	}
	if {[info exists ::env(USERPROFILE)] && $::env(USERPROFILE) ne ""} {
		set out [string map [list $::env(USERPROFILE) "~"] $out]
	}
	regsub -all {(sk-[A-Za-z0-9_-]{8,}|ghp_[A-Za-z0-9]{10,}|lip_[A-Za-z0-9]{8,}|AIza[A-Za-z0-9_-]{12,})} $out {[REDACTED]} out
	return $out
}


proc ::share::diagnosticSummary {} {
	variable CurrentVersion
	set os "$::tcl_platform(os) $::tcl_platform(osVersion) ($::tcl_platform(machine))"
	set ws [expr {[llength [info commands tk]] ? [tk windowingsystem] : "headless"}]
	set theme [expr {[llength [info commands ::theme::currentTheme]] ? [::theme::currentTheme] : "unknown"}]
	set simple [expr {[llength [info commands ::simplemode::enabled?]] ? [::simplemode::enabled?] : 0}]
	set stockfish "not found"
	if {[llength [info commands ::ai::engine::bundled]]} {
		set b [::ai::engine::bundled]
		if {$b ne ""} { set stockfish "bundled ([file tail $b])" }
	}
	set lines [list \
		"Chesswiz Version: $CurrentVersion" \
		"OS / Platform:    $os / $ws" \
		"Tcl / Tk:         [info patchlevel] / [expr {[info exists ::tk_patchLevel] ? $::tk_patchLevel : {none}}]" \
		"UI Theme:         $theme (Simple Mode: $simple)" \
		"Review Engine:    $stockfish" \
	]
	return [sanitizeDiagnostics [join $lines "\n"]]
}


proc ::share::copyDiagnostics {parent} {
	set txt [diagnosticSummary]
	if {[llength [info commands clipboard]]} {
		catch {
			clipboard clear
			clipboard append -- $txt
		}
	}
	if {[llength [info commands ::dialog::info]] && ![::dialog::nonInteractive]} {
		::dialog::info -parent $parent -message "Diagnostic info copied to clipboard:\n\n$txt"
	}
	return $txt
}


# ----------------------------------------------------------------------
# Interactive Single-File HTML Game Card Generator.
# ----------------------------------------------------------------------

proc ::share::renderGameCard {header plies {reviewResults {}} {reviewSummary {}} {coachMeta {}}} {
	set white [expr {[dict exists $header white] && [dict get $header white] ne "" ? [dict get $header white] : "White"}]
	set black [expr {[dict exists $header black] && [dict get $header black] ne "" ? [dict get $header black] : "Black"}]
	set res   [expr {[dict exists $header result] && [dict get $header result] ne "" ? [dict get $header result] : "*"}]
	set event [expr {[dict exists $header event] ? [dict get $header event] : ""}]
	set date  [expr {[dict exists $header date] ? [dict get $header date] : ""}]
	set eco   [expr {[dict exists $header eco] ? [dict get $header eco] : ""}]

	set coachHeadline [expr {[dict exists $coachMeta headline] ? [string trim [dict get $coachMeta headline]] : ""}]
	set coachSummary  [expr {[dict exists $coachMeta summary]  ? [string trim [dict get $coachMeta summary]]  : ""}]
	set coachPersona  [expr {[dict exists $coachMeta persona] && [string trim [dict get $coachMeta persona]] ne "" ? [string trim [dict get $coachMeta persona]] : "Chesswiz Coach"}]
	set coachNotes    [expr {[dict exists $coachMeta notes] ? [dict get $coachMeta notes] : {}}]

	set startFen "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
	if {[llength $plies]} {
		set startFen [lindex [lindex $plies 0] 2]
	}

	# Build JS moves array: [{san, fen, b, c, e, cp, v, best, note}]
	set jsMoves {}
	set revByPly [dict create]
	foreach r $reviewResults {
		dict set revByPly [dict get $r ply] $r
	}

	set keyPills {}
	set n [llength $plies]
	for {set i 0} {$i < $n} {incr i} {
		lassign [lindex $plies $i] _ san fenBefore
		set fenAfter ""
		if {$i + 1 < $n} {
			set fenAfter [lindex [lindex $plies [expr {$i + 1}]] 2]
		} elseif {[llength [info commands ::gamereview::sanFactsInFen]]} {
			lassign [::gamereview::sanFactsInFen $san $fenBefore] _ fenAfter
		}
		if {$fenAfter eq ""} { set fenAfter $fenBefore }

		set badge ""; set col "#64748b"; set evStr ""; set cp 0; set verdict ""; set bestSan ""
		if {[dict exists $revByPly $i]} {
			set r [dict get $revByPly $i]
			set cls [dict get $r classification]
			set badge [::gamereview::badgeSymbol $cls]
			set col   [::gamereview::badgeColor $cls]
			set evStr [dict get $r evalAfterStr]
			set cp    [dict get $r whiteCpAfter]
			set verdict [dict get $r verdict]
			set bestSan [dict get $r bestSan]
		}
		set note ""
		if {[dict exists $coachNotes $i]} {
			set note [string trim [dict get $coachNotes $i]]
		}
		if {$note ne ""} {
			set mnum "[expr {($i / 2) + 1}][expr {$i % 2 == 0 ? {.} : {...}}]"
			set bStr [expr {$badge in {! ?! ? !? ??} ? " $badge" : ""}]
			lappend keyPills "<button class=\"kpill\" onclick=\"go($i)\">[HtmlEscape "${mnum}${san}${bStr}"]</button>"
		}
		set cpInt [expr {[string is double -strict $cp] ? int($cp) : 0}]
		lappend jsMoves "\{san:[JsonEscape $san],fen:[JsonEscape $fenAfter],b:[JsonEscape $badge],c:[JsonEscape $col],e:[JsonEscape $evStr],cp:$cpInt,v:[JsonEscape $verdict],best:[JsonEscape $bestSan],note:[JsonEscape $note]\}"
	}
	set movesJson "\[[join $jsMoves ,]\]"

	set accHtml ""
	if {[dict size $reviewSummary]} {
		set wa [format "%.1f%%" [dict get $reviewSummary whiteAccuracy]]
		set ba [format "%.1f%%" [dict get $reviewSummary blackAccuracy]]
		set accHtml "<div class=\"acc\"><span class=\"acc-box\">White Accuracy: <strong>$wa</strong></span><span class=\"acc-box\">Black Accuracy: <strong>$ba</strong></span></div>"
	}

	set coachHtml ""
	if {$coachHeadline ne "" || $coachSummary ne ""} {
		set hPart [expr {$coachHeadline ne "" ? "<div class=\"coach-head\">[HtmlEscape $coachHeadline]</div>" : ""}]
		set sPart [expr {$coachSummary ne "" ? "<div class=\"coach-sum\">[HtmlEscape $coachSummary]</div>" : ""}]
		set coachHtml "<div class=\"coach-banner\"><span class=\"coach-tag\">[HtmlEscape $coachPersona]</span>$hPart$sPart</div>"
	}
	set pillsHtml ""
	if {[llength $keyPills]} {
		set pillsHtml "<div class=\"kpills\"><span class=\"kpill-lbl\">Key Moments:</span>[join $keyPills " "]</div>"
	}

	set metaParts {}
	if {$event ne ""} { lappend metaParts [HtmlEscape $event] }
	if {$date ne "" && $date ne "????.??.??"} { lappend metaParts [HtmlEscape $date] }
	if {$eco ne ""} { lappend metaParts "ECO [HtmlEscape $eco]" }
	set metaLine [join $metaParts " &middot; "]
	set titleHtml "[HtmlEscape $white] vs [HtmlEscape $black] ([HtmlEscape $res])"
	set startFenJs [JsonEscape $startFen]
	set hasEval [expr {[llength $reviewResults] > 0 ? "true" : "false"}]

	return [subst -nocommands {<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$titleHtml — Chesswiz Game Card</title>
<style>
  * { box-sizing: border-box; }
  body { font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 24px 12px; }
  .card { max-width: 920px; margin: 0 auto; background: #1e293b; border: 1px solid #334155; border-radius: 14px; padding: 22px 24px; box-shadow: 0 12px 32px rgba(0,0,0,.35); }
  h1 { margin: 0 0 4px; font-size: 21px; color: #f8fafc; }
  .meta { font-size: 13px; color: #94a3b8; margin-bottom: 14px; }
  .acc { display: flex; gap: 10px; flex-wrap: wrap; margin-bottom: 14px; }
  .acc-box { background: #0f172a; border: 1px solid #334155; border-radius: 8px; padding: 6px 12px; font-size: 13px; }
  .acc-box strong { color: #38bdf8; font-size: 15px; }
  .coach-banner { background: linear-gradient(125deg, #132c22, #0f172a); border: 1px solid #2f7d5c; border-radius: 10px; padding: 12px 14px; margin-bottom: 14px; }
  .coach-tag { display: inline-block; font-size: 11px; font-weight: 700; text-transform: uppercase; letter-spacing: .05em; color: #6ee7b7; background: rgba(16,185,129,.16); border: 1px solid rgba(52,211,153,.35); border-radius: 999px; padding: 2px 9px; margin-bottom: 6px; }
  .coach-head { font-size: 16px; font-weight: 700; color: #f8fafc; margin-bottom: 4px; }
  .coach-sum { font-size: 13.5px; color: #cbd5e1; line-height: 1.5; }
  .kpills { display: flex; gap: 6px; flex-wrap: wrap; align-items: center; margin-bottom: 12px; }
  .kpill-lbl { font-size: 12px; color: #94a3b8; font-weight: 600; margin-right: 4px; }
  .kpill { background: #0f172a; color: #e2e8f0; border: 1px solid #2f7d5c; border-radius: 999px; padding: 4px 10px; font-size: 12px; font-weight: 600; }
  .kpill:hover { background: #1f5b43; }
  .note-box { background: #132c22; border-left: 3px solid #34d399; border-radius: 6px; padding: 9px 11px; margin-bottom: 8px; font-size: 13.5px; color: #ecfdf5; line-height: 1.48; display: none; }
  .mv.has-note { border-bottom: 2px dotted #34d399; }
  .layout { display: grid; grid-template-columns: minmax(280px, 384px) 1fr; gap: 20px; align-items: start; }
  @media (max-width: 720px) { .layout { grid-template-columns: 1fr; } }
  .board { width: 100%; aspect-ratio: 1; display: grid; grid-template-columns: repeat(8, 1fr); border: 2px solid #475569; border-radius: 6px; overflow: hidden; user-select: none; }
  .sq { display: flex; align-items: center; justify-content: center; font-size: clamp(22px, 4.2vw, 36px); line-height: 1; }
  .sq.l { background: #f0d9b5; color: #111; }
  .sq.d { background: #b58863; color: #111; }
  .controls { display: flex; gap: 6px; margin-top: 10px; }
  button { background: #334155; color: #f8fafc; border: 1px solid #475569; border-radius: 6px; padding: 7px 12px; cursor: pointer; font-weight: 600; }
  button:hover { background: #475569; }
  #graph { width: 100%; height: 92px; background: #0f172a; border: 1px solid #334155; border-radius: 8px; margin-bottom: 10px; cursor: pointer; display: block; }
  .verdict { background: #0f172a; border: 1px solid #334155; border-radius: 8px; padding: 10px 12px; font-size: 14px; min-height: 44px; margin-bottom: 10px; }
  .moves { background: #0f172a; border: 1px solid #334155; border-radius: 8px; padding: 10px; max-height: 240px; overflow-y: auto; line-height: 1.9; font-size: 14px; }
  .mv { display: inline-block; padding: 1px 6px; border-radius: 5px; cursor: pointer; margin-right: 2px; }
  .mv:hover { background: #334155; }
  .mv.cur { background: #2563eb; color: #fff; font-weight: 700; }
  .mnum { color: #64748b; margin-right: 2px; font-size: 12px; }
  .badge { font-size: 11px; font-weight: 700; padding: 0 4px; border-radius: 4px; color: #fff; margin-left: 2px; }
  .foot { margin-top: 18px; padding-top: 10px; border-top: 1px solid #334155; font-size: 12px; color: #94a3b8; display: flex; justify-content: space-between; }
  .foot a { color: #38bdf8; text-decoration: none; }
</style>
</head>
<body>
<div class="card">
  <h1>$titleHtml</h1>
  <div class="meta">$metaLine</div>
  $coachHtml
  $accHtml
  $pillsHtml
  <div class="layout">
    <div>
      <div id="board" class="board" aria-label="Chessboard"></div>
      <div class="controls">
        <button onclick="go(-1)">&#9198;</button>
        <button onclick="step(-1)">&#9664;</button>
        <button onclick="step(1)">&#9654;</button>
        <button onclick="go(MOVES.length-1)">&#9197;</button>
        <button onclick="flip()" style="margin-left:auto">Flip</button>
      </div>
    </div>
    <div>
      <svg id="graph" viewBox="0 0 440 92" preserveAspectRatio="none"></svg>
      <div id="note" class="note-box"></div>
      <div id="verdict" class="verdict">Use &#9664;/&#9654; or click any move to step through the game.</div>
      <div id="moves" class="moves"></div>
    </div>
  </div>
  <div class="foot"><span>Analyzed with <strong>Chesswiz</strong> (free &amp; open source)</span><a href="https://chesswizapp.com">chesswizapp.com</a></div>
</div>
<script>
const START_FEN = $startFenJs;
const MOVES = $movesJson;
const HAS_EVAL = $hasEval;
const P = {K:'\u2654',Q:'\u2655',R:'\u2656',B:'\u2657',N:'\u2658',P:'\u2659',k:'\u265a',q:'\u265b',r:'\u265c',b:'\u265d',n:'\u265e',p:'\u265f'};
let cur = -1, flipped = false;

function fenToGrid(fen) {
  const rows = fen.split(' ')[0].split('/');
  return rows.map(r => {
    const out = [];
    for (const ch of r) {
      if (ch >= '1' && ch <= '8') { for (let i=0;i<+ch;i++) out.push(''); }
      else out.push(ch);
    }
    return out;
  });
}
function renderBoard() {
  const fen = cur < 0 ? START_FEN : MOVES[cur].fen;
  const g = fenToGrid(fen);
  const el = document.getElementById('board');
  el.innerHTML = '';
  for (let r = 0; r < 8; r++) {
    for (let c = 0; c < 8; c++) {
      const rr = flipped ? 7 - r : r, cc = flipped ? 7 - c : c;
      const d = document.createElement('div');
      d.className = 'sq ' + ((rr + cc) % 2 === 0 ? 'l' : 'd');
      d.textContent = P[g[rr][cc]] || '';
      el.appendChild(d);
    }
  }
}
function renderGraph() {
  const svg = document.getElementById('graph');
  if (!HAS_EVAL || !MOVES.length) { svg.style.display = 'none'; return; }
  const W = 440, H = 92, mid = H / 2, pad = 8;
  const xOf = i => pad + (W - 2*pad) * (i / Math.max(1, MOVES.length - 1));
  const yOf = cp => 6 + (H - 12) * (0.5 - Math.max(-600, Math.min(600, cp)) / 1200);
  let pts = MOVES.map((m,i) => xOf(i).toFixed(1)+','+yOf(m.cp).toFixed(1)).join(' ');
  let html = '<line x1="0" y1="'+mid+'" x2="'+W+'" y2="'+mid+'" stroke="#475569" stroke-width="1"/>';
  html += '<polyline fill="none" stroke="#38bdf8" stroke-width="2" points="'+pts+'"/>';
  if (cur >= 0) {
    const sx = xOf(cur).toFixed(1);
    html += '<line x1="'+sx+'" y1="0" x2="'+sx+'" y2="'+H+'" stroke="#facc15" stroke-width="2"/>';
  }
  svg.innerHTML = html;
}
function renderMoves() {
  const el = document.getElementById('moves');
  el.textContent = '';
  MOVES.forEach((m, i) => {
    if (i % 2 === 0) {
      const num = document.createElement('span');
      num.className = 'mnum';
      num.textContent = (Math.floor(i/2)+1) + '.';
      el.appendChild(num);
    }
    const sp = document.createElement('span');
    sp.className = 'mv' + (i === cur ? ' cur' : '') + (m.note ? ' has-note' : '');
    sp.addEventListener('click', () => go(i));
    sp.appendChild(document.createTextNode(String(m.san || '')));
    if (m.b && ['!','?!','?','!?','??'].includes(m.b)) {
      const bs = document.createElement('span');
      bs.className = 'badge';
      if (typeof m.c === 'string' && /^#[0-9a-fA-F]{3,8}$/.test(m.c)) {
        bs.style.background = m.c;
      }
      bs.textContent = m.b;
      sp.appendChild(bs);
    }
    el.appendChild(sp);
    el.appendChild(document.createTextNode(' '));
  });
  const nb = document.getElementById('note');
  if (cur >= 0 && MOVES[cur].note) { nb.style.display = 'block'; nb.textContent = MOVES[cur].note; }
  else { nb.style.display = 'none'; nb.textContent = ''; }
  const v = document.getElementById('verdict');
  if (cur < 0) v.textContent = 'Start position — use arrows or click a move to replay.';
  else v.textContent = MOVES[cur].v || ((Math.floor(cur/2)+1) + (cur%2===0?'. ':'... ') + MOVES[cur].san + (MOVES[cur].e ? ' ('+MOVES[cur].e+')' : ''));
}
function go(i) { cur = Math.max(-1, Math.min(MOVES.length - 1, i)); renderBoard(); renderMoves(); renderGraph(); }
function step(d) { go(cur + d); }
function flip() { flipped = !flipped; renderBoard(); }
document.getElementById('graph').addEventListener('click', e => {
  if (!MOVES.length) return;
  const r = e.currentTarget.getBoundingClientRect();
  const f = Math.max(0, Math.min(1, (e.clientX - r.left) / r.width));
  go(Math.round(f * (MOVES.length - 1)));
});
document.addEventListener('keydown', e => {
  if (e.key === 'ArrowRight') step(1);
  else if (e.key === 'ArrowLeft') step(-1);
});
go(-1);
</script>
</body>
</html>}]
}


proc ::share::exportGameCard {filepath header plies {reviewResults {}} {reviewSummary {}} {coachMeta {}}} {
	set html [renderGameCard $header $plies $reviewResults $reviewSummary $coachMeta]
	file mkdir [file dirname [file normalize $filepath]]
	set fh [::open $filepath w]
	fconfigure $fh -encoding utf-8
	puts $fh $html
	::close $fh
	return $filepath
}


proc ::share::CurrentGameHeader {} {
	set h [dict create white "White" black "Black" result "*" event "" date "" eco ""]
	if {[llength [info commands ::scidb::game::tags]]} {
		if {![catch { ::scidb::game::tags [::scidb::game::current] } tags]} {
			foreach t $tags {
				lassign $t k v
				switch -- $k {
					White  { if {$v ne ""} { dict set h white $v } }
					Black  { if {$v ne ""} { dict set h black $v } }
					Result { if {$v ne ""} { dict set h result $v } }
					Event  { dict set h event $v }
					Date   { dict set h date $v }
					ECO    { dict set h eco $v }
				}
			}
		}
	}
	return $h
}


proc ::share::exportCurrentGame {parent {reviewResults {}} {reviewSummary {}}} {
	variable mc
	if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
		if {[llength [info commands ::dialog::info]] && ![::dialog::nonInteractive]} {
			::dialog::info -parent $parent -message $mc::NoMoves
		}
		return ""
	}
	set header [CurrentGameHeader]
	set safeW [regsub -all {[^A-Za-z0-9_-]} [dict get $header white] "_"]
	set safeB [regsub -all {[^A-Za-z0-9_-]} [dict get $header black] "_"]
	set defName "chesswiz-${safeW}-vs-${safeB}.html"
	set path [tk_getSaveFile -parent $parent -title $mc::ShareTitle \
		-initialfile $defName -defaultextension .html \
		-filetypes {{{HTML Game Card} {.html .htm}} {{All Files} {*}}}]
	if {$path eq ""} { return "" }
	return [exportGameCard $path $header $plies $reviewResults $reviewSummary]
}


# ----------------------------------------------------------------------
# Hosted 1-Click Shareable Game Cards (POST https://chesswizapp.com/api/cards).
# Privacy-first: ONLY uploads this single game's moves/evals on explicit click.
# ----------------------------------------------------------------------

proc ::share::buildCardPayload {header plies {reviewResults {}} {reviewSummary {}} {coachMeta {}}} {
	array set revByPly {}
	foreach r $reviewResults {
		if {[dict exists $r ply]} { set revByPly([dict get $r ply]) $r }
	}
	set white  [expr {[dict exists $header white]  ? [dict get $header white]  : "White"}]
	set black  [expr {[dict exists $header black]  ? [dict get $header black]  : "Black"}]
	set result [expr {[dict exists $header result] ? [dict get $header result] : "*"}]
	set event  [expr {[dict exists $header event]  ? [dict get $header event]  : ""}]
	set date   [expr {[dict exists $header date]   ? [dict get $header date]   : ""}]
	set eco    [expr {[dict exists $header eco]    ? [dict get $header eco]    : ""}]

	set coachHeadline [expr {[dict exists $coachMeta headline] ? [string trim [dict get $coachMeta headline]] : ""}]
	set coachSummary  [expr {[dict exists $coachMeta summary]  ? [string trim [dict get $coachMeta summary]]  : ""}]
	set coachPersona  [expr {[dict exists $coachMeta persona]  ? [string trim [dict get $coachMeta persona]]  : ""}]
	set coachNotes    [expr {[dict exists $coachMeta notes]    ? [dict get $coachMeta notes] : {}}]

	set moveObjs {}
	set plyIdx 0
	foreach p $plies {
		lassign $p key san fenBefore
		set fenAfter $fenBefore
		if {$fenBefore ne "" && $san ne "" && [llength [info commands ::gamereview::sanFactsInFen]]} {
			if {![catch { ::gamereview::sanFactsInFen $san $fenBefore } res]} {
				set fenAfter [lindex $res 1]
			}
		}
		set cls ""
		set ev ""
		set cp 0
		set best ""
		set verdict ""
		if {[info exists revByPly($plyIdx)]} {
			set r $revByPly($plyIdx)
			if {[dict exists $r classification]} { set cls [dict get $r classification] }
			if {[dict exists $r evalAfterStr]}   { set ev [dict get $r evalAfterStr] }
			if {[dict exists $r whiteCpAfter]}   { set cp [dict get $r whiteCpAfter] }
			if {[dict exists $r bestSan]}        { set best [dict get $r bestSan] }
			if {[dict exists $r verdict]}        { set verdict [dict get $r verdict] }
		}
		set note ""
		if {[dict exists $coachNotes $plyIdx]} {
			set note [string trim [dict get $coachNotes $plyIdx]]
		}
		set notePart [expr {$note ne "" ? [format {,"note":%s} [JsonEscape $note]] : ""}]
		lappend moveObjs [format {{"san":%s,"fen":%s,"cls":%s,"ev":%s,"cp":%d,"best":%s,"verdict":%s%s}} \
			[JsonEscape $san] [JsonEscape $fenAfter] [JsonEscape $cls] \
			[JsonEscape $ev] [expr {int($cp)}] [JsonEscape $best] [JsonEscape $verdict] $notePart]
		incr plyIdx
	}

	set sumJson "null"
	if {[dict exists $reviewSummary whiteAccuracy] && [dict exists $reviewSummary blackAccuracy]} {
		set wa [format "%.1f" [dict get $reviewSummary whiteAccuracy]]
		set ba [format "%.1f" [dict get $reviewSummary blackAccuracy]]
		set sumJson [format {{"whiteAccuracy":%s,"blackAccuracy":%s}} $wa $ba]
	}
	set coachJson "null"
	if {$coachHeadline ne "" || $coachSummary ne ""} {
		if {$coachPersona eq ""} { set coachPersona "Chesswiz Coach" }
		set coachJson [format {{"headline":%s,"summary":%s,"persona":%s}} \
			[JsonEscape $coachHeadline] [JsonEscape $coachSummary] [JsonEscape $coachPersona]]
	}
	set hasEval [expr {[array size revByPly] > 0 ? "true" : "false"}]

	return [format {{"header":{"white":%s,"black":%s,"result":%s,"event":%s,"date":%s,"eco":%s},"summary":%s,"coach":%s,"hasEval":%s,"moves":[%s]}} \
		[JsonEscape $white] [JsonEscape $black] [JsonEscape $result] \
		[JsonEscape $event] [JsonEscape $date] [JsonEscape $eco] \
		$sumJson $coachJson $hasEval [join $moveObjs ","]]
}


proc ::share::parsePublishReply {body} {
	set ok 0
	set id ""
	set url ""
	set err ""
	if {[regexp {"ok"\s*:\s*true} $body]} { set ok 1 }
	regexp {"id"\s*:\s*"([^"]+)"} $body -> id
	regexp {"url"\s*:\s*"([^"]+)"} $body -> url
	regexp {"error"\s*:\s*"([^"]+)"} $body -> err
	return [dict create ok $ok id $id url $url error $err]
}


proc ::share::PostJson {url jsonBody done} {
	if {[catch { package require http 2.7 } err]} {
		after 0 [list {*}$done [dict create ok 0 error $err code 0 data ""]]
		return
	}
	if {[regexp {^https://([^/:]+)} $url _ host]} {
		if {![llength [info commands ::application::download::Tls]] || ![::application::download::Tls $host]} {
			after 0 [list {*}$done [dict create ok 0 error "HTTPS/TLS unavailable" code 0 data ""]]
			return
		}
	}
	set payload [encoding convertto utf-8 $jsonBody]
	set headers [list User-Agent "Chesswiz/$::share::CurrentVersion" Accept "application/json"]
	if {[catch {
		::http::geturl $url \
			-method POST \
			-type "application/json; charset=utf-8" \
			-headers $headers \
			-query $payload \
			-timeout 20000 \
			-command [list ::share::OnPostDone $done]
	} err]} {
		after 0 [list {*}$done [dict create ok 0 error $err code 0 data ""]]
	}
}


proc ::share::OnPostDone {done token} {
	set status [::http::status $token]
	set code   [::http::ncode $token]
	set data   [::http::data $token]
	set err    [::http::error $token]
	::http::cleanup $token
	if {$status eq "ok" && $code >= 200 && $code < 300} {
		set res [dict create ok 1 code $code data $data error ""]
	} else {
		if {$err eq ""} { set err "HTTP $code ($status)" }
		set res [dict create ok 0 code $code data $data error $err]
	}
	catch { {*}$done $res }
}


proc ::share::publishGameCard {parent header plies {reviewResults {}} {reviewSummary {}} args} {
	variable PublishApiUrl
	variable Priv

	array set opts [list -postCmd "" -confirm 1 -doneCmd "" -coachMeta {}]
	array set opts $args

	if {![llength $plies]} {
		return [dict create ok 0 error "No moves to publish."]
	}
	if {$opts(-confirm) && ![::dialog::nonInteractive]} {
		set ans [tk_messageBox -parent $parent -type yesno -icon question \
			-title "Publish Shareable Game Card" \
			-message "Publish this game to chesswizapp.com/c/\u2026?" \
			-detail "Only this single game's moves, headers, evaluation data, and coach notes are uploaded (kept for 180 days). No other games or private files ever leave your computer."]
		if {$ans ne "yes"} {
			return [dict create ok 0 cancelled 1]
		}
	}

	set json [buildCardPayload $header $plies $reviewResults $reviewSummary $opts(-coachMeta)]
	set cb [list ::share::OnPublishReply $parent $opts(-doneCmd)]
	if {$opts(-postCmd) ne ""} {
		after 0 [list {*}$opts(-postCmd) $PublishApiUrl $json $cb]
	} else {
		PostJson $PublishApiUrl $json $cb
	}
	return [dict create ok 1 pending 1]
}


proc ::share::OnPublishReply {parent doneCmd result} {
	variable Priv
	set parsed [dict create ok 0 url "" id "" error ""]
	if {[dict exists $result data] && [dict get $result data] ne ""} {
		set parsed [parsePublishReply [dict get $result data]]
	}
	if {[dict get $result ok] && [dict get $parsed ok] && [regexp {^https://[^\s]+$} [dict get $parsed url]]} {
		set url [dict get $parsed url]
		set Priv(lastPublishedUrl) $url
		catch {
			clipboard clear
			clipboard append -- $url
		}
		if {$doneCmd ne ""} { catch { {*}$doneCmd $parsed } }
		if {![::dialog::nonInteractive] && [winfo exists $parent]} {
			ShowPublishedLinkDialog $parent $url
		}
	} else {
		set err [dict get $parsed error]
		if {$err eq "" && [dict exists $result error]} { set err [dict get $result error] }
		if {$err eq ""} { set err "Could not publish Game Card." }
		dict set parsed ok 0
		dict set parsed error $err
		if {$doneCmd ne ""} { catch { {*}$doneCmd $parsed } }
		if {![::dialog::nonInteractive] && [winfo exists $parent]} {
			catch { ::dialog::error -parent $parent -message "Could not publish Game Card: $err" }
		}
	}
}


proc ::share::ShowPublishedLinkDialog {parent url} {
	set top [winfo toplevel $parent]
	set dlg [expr {$top eq "." ? ".__published_card__" : "${top}.__published_card__"}]
	if {[winfo exists $dlg]} { destroy $dlg }
	toplevel $dlg -class Scidb
	wm title $dlg "Game Card Published"
	wm transient $dlg [winfo toplevel $parent]
	wm protocol $dlg WM_DELETE_WINDOW [list destroy $dlg]
	bind $dlg <Escape> [list destroy $dlg]

	set root [ttk::frame $dlg.root -padding {16 14}]
	pack $root -fill both -expand yes
	ttk::label $root.title -text "Shareable link copied to clipboard!" -font {TkDefaultFont 11 bold}
	ttk::label $root.sub -text "Paste this link into Discord, Reddit, WhatsApp, or email — anyone can replay the game and eval graph in their browser." -wraplength 440 -justify left
	set ent [ttk::entry $root.url -width 48]
	$ent insert 0 $url
	$ent configure -state readonly
	pack $root.title -anchor w
	pack $root.sub -anchor w -pady {4 8}
	pack $ent -fill x -pady {0 12}

	set foot [ttk::frame $root.foot]
	ttk::button $foot.open -text "Open in Browser" -command [list ::share::OpenUrl $url]
	ttk::button $foot.copy -text "Copy Again" -command [list apply {{u} {clipboard clear; clipboard append -- $u}} $url]
	ttk::button $foot.cls  -text "Close" -command [list destroy $dlg]
	pack $foot.open $foot.copy -side left -padx {0 6}
	pack $foot.cls -side right
	pack $foot -fill x

	update idletasks
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
}


proc ::share::OpenUrl {url} {
	if {![regexp {^https://[^\s]+$} $url]} { return }
	if {[llength [info commands ::web::open]]} {
		catch { ::web::open .application $url }
	}
}


proc ::share::publishCurrentGame {parent {reviewResults {}} {reviewSummary {}} args} {
	variable mc
	if {[catch { set plies [::scidb::game::query mainline] }] || ![llength $plies]} {
		if {[llength [info commands ::dialog::info]] && ![::dialog::nonInteractive]} {
			::dialog::info -parent $parent -message $mc::NoMoves
		}
		return [dict create ok 0 error $mc::NoMoves]
	}
	return [publishGameCard $parent [CurrentGameHeader] $plies $reviewResults $reviewSummary {*}$args]
}


# ----------------------------------------------------------------------
# In-App GitHub Release Update Checker Dialog.
# ----------------------------------------------------------------------

proc ::share::checkUpdates {parent args} {
	variable CurrentVersion
	variable ReleasesUrl
	variable Priv
	variable mc

	package require Tk 8.5

	array set opts [list -getCmd ""]
	array set opts $args

	set top [winfo toplevel $parent]
	set dlg [expr {$top eq "." ? ".__updates__" : "${top}.__updates__"}]
	if {[winfo exists $dlg]} {
		wm deiconify $dlg
		raise $dlg
		return $dlg
	}
	set Priv(updateDlg) $dlg

	toplevel $dlg -class Scidb
	wm title $dlg $mc::UpdateTitle
	wm transient $dlg [winfo toplevel $parent]
	wm withdraw $dlg
	wm protocol $dlg WM_DELETE_WINDOW [list destroy $dlg]
	bind $dlg <Escape> [list destroy $dlg]

	set root [ttk::frame $dlg.root -padding {16 14}]
	pack $root -fill both -expand yes

	ttk::label $root.title -text "Chesswiz $CurrentVersion" -font {TkDefaultFont 12 bold}
	ttk::label $root.status -text $mc::Checking -wraplength 440 -justify left
	pack $root.title -anchor w
	pack $root.status -anchor w -pady {6 12}

	set diagBox [ttk::labelframe $root.diag -text " System Diagnostics (Sanitized) " -padding {10 6}]
	ttk::label $diagBox.txt -text [diagnosticSummary] -justify left -font TkFixedFont
	pack $diagBox.txt -anchor w
	pack $diagBox -fill x -pady {0 12}

	set foot [ttk::frame $root.foot]
	ttk::button $foot.dl   -text $mc::DownloadBtn -state disabled -command [namespace code OpenDownloadPage]
	ttk::button $foot.copy -text $mc::CopyDiagBtn -command [list ::share::copyDiagnostics $dlg]
	ttk::button $foot.cls  -text $mc::CloseBtn -command [list destroy $dlg]
	pack $foot.dl $foot.copy -side left -padx {0 6}
	pack $foot.cls -side right
	pack $foot -fill x

	set Priv(statusLbl) $root.status
	set Priv(dlBtn)     $foot.dl
	set Priv(dlUrl)     $::share::DownloadUrl

	update idletasks
	if {[llength [info commands ::util::place]]} {
		::util::place $dlg -parent $parent -position center
	}
	wm deiconify $dlg

	set cb [namespace code [list OnReleaseReply $dlg]]
	if {$opts(-getCmd) ne ""} {
		after 0 [list {*}$opts(-getCmd) $ReleasesUrl $cb]
	} elseif {[llength [info commands ::application::download::Get]]} {
		::application::download::Get $ReleasesUrl $cb
	} else {
		OnReleaseReply $dlg [dict create ok 0 error "network downloader unavailable"]
	}
	return $dlg
}


proc ::share::OnReleaseReply {dlg result} {
	variable CurrentVersion
	variable Priv
	variable mc

	if {![winfo exists $dlg]} { return }
	if {![dict exists $result ok] || ![dict get $result ok]} {
		set err [expr {[dict exists $result error] ? [dict get $result error] : "offline"}]
		$Priv(statusLbl) configure -text "Could not check for updates ($err). You can always check chesswizapp.com/download.html."
		$Priv(dlBtn) configure -state normal
		return
	}
	set info [parseReleaseJson [dict get $result data]]
	if {![dict size $info]} {
		$Priv(statusLbl) configure -text [format $mc::UpToDate $CurrentVersion]
		return
	}
	set latest [dict get $info tag]
	set relUrl [dict get $info url]
	set Priv(dlUrl) [expr {[regexp {^https://[^\s]+$} $relUrl] ? $relUrl : $::share::DownloadUrl}]
	if {[compareVersions $CurrentVersion $latest] < 0} {
		$Priv(statusLbl) configure -text [format $mc::UpdateAvail $latest $CurrentVersion]
		$Priv(dlBtn) configure -state normal
	} else {
		$Priv(statusLbl) configure -text [format $mc::UpToDate $CurrentVersion]
	}
}


proc ::share::OpenDownloadPage {} {
	variable Priv
	set url $Priv(dlUrl)
	if {![regexp {^https://[^\s]+$} $url]} { return }
	if {[llength [info commands ::web::open]]} {
		catch { ::web::open .application $url }
	}
}

# vi:set ts=3 sw=3:
