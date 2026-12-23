# Required reading before writing code: the Jev knowledgebase

Applies to every LLM or coding agent that writes or changes code on this machine or on the LAN
(Claude, Codex, Gemini/agy, opencode, pi, nanoclaude, hermes, and agents on the laptop and VMs).
Read this before your first code edit in a session, and follow it.

## What Jev is
Jev is TypeSafe's System One model. It does not write text: it reads a state and answers typed
questions with probabilities: `choice` (one of named options), `noul` (yes/no probability),
`score` (ordered levels). Use it wherever code needs a semantic judgement that rules get wrong and
an LLM is too slow, costly or wordy for: routing, triage, gating, ranking, extraction checks,
verification, abstain-below-threshold decisions.

## Read before designing or writing an integration
1. Live docs (source of truth): https://docs.typesafe.ai/llms.txt (index; append `.md` to page paths).
   At least: concepts/how-to-build-with-system-one, concepts/state, primitives, confidence, api
   (or sdk/python, sdk/javascript), and the closest cookbook.
2. In the Chesswiz/scidb repo (docs/ai/): JEV_USE_CASES.md, SYSTEM_ONE_FEATURES.md,
   TYPESAFE_COOKBOOK_REVIEW.md, SYSTEM_ONE_RESEARCH.md, TYPESAFE_API_EXPERIMENT.md; the client
   tcl/ai-systemone.tcl and its callers (`grep -n "systemone::" tcl/*.tcl`).
3. Claude Code: the `typesafe:typesafe-ai` skill.
If you cannot reach the live docs, say so and use the local docs; do not invent API details.

## Rules
- Consider Jev for every feature or automation you build: where a decision is semantic, ask whether a
  typed Jev question beats an LLM prompt-and-parse or a brittle rule. Say in your report where you used
  Jev and where you chose not to, and why.
- Cloud only: `https://api.typesafe.ai/v1/systemone`, model `jev-latest`, key `$TYPESAFE_API_KEY`
  (or Vercel gateway `typesafe-ai/jev` with `$AI_GATEWAY_API_KEY`). Never start, probe or test local
  Jev backends (simple-jev, kev, imajev, plumb) or put any model on a GPU.
- Code owns the workflow: exact rules, calculations, lookups and execution stay in code. In chess code
  the engine and tablebases decide chess facts; Jev may only choose among options the engine already
  rates as close, or make non-chess judgements (triage, routing, focus, wording).
- Every Jev call: bounded state, explicit criteria, a confidence threshold, a deterministic fallback
  when Jev abstains, errors or times out, and tests with stubbed answers (no network in tests).
- Minimal request: `{"model":"jev-latest","state":"...","questions":{"id":{"type":"choice",
  "criteria":{"a":"...","b":"..."}}}}` -> `answers.id.choice`, `.confidence`, `.probabilities`.
