# Chesswiz long-form film narration

Voice: Kokoro `am_michael`, speed 1.0, English (US). Speak the prose only; headings, timing notes and scene cues are production instructions.

Calibration: one 145-word sample paragraph rendered as 1,153,392 samples at 24,000 Hz (48.058 seconds), measuring **181.03 words per minute**. The local model and voice bank are the same as the existing narration rig. The sample is the opening passage of chapter 1, through “your next game.”

Word counts exclude scene cues and production notes. Contractions count as one word; hyphenated words count by spoken parts. Estimates use the measured sample rate, including its natural sentence pauses; they are estimates rather than finished chapter audio timings.

| Chapter | Target | Spoken words | Estimated speech | Difference |
|---|---:|---:|---:|---:|
| 1. Who it's for | 1:30 | 270 | 1:29 (89.49 s) | -0.6% |
| 2. Just ask | 2:30 | 451 | 2:29 (149.48 s) | -0.3% |
| 3. Learn from your own games | 2:30 | 455 | 2:31 (150.80 s) | +0.5% |
| 4. Prepare like a professional | 2:30 | 457 | 2:31 (151.47 s) | +1.0% |
| 5. Analyse with the strongest engines | 2:00 | 325 | 1:48 (107.72 s) | -10.2% |
| 6. Experts feel at home | 1:30 | 271 | 1:30 (89.82 s) | -0.2% |
| 7. Everywhere you play | 1:00 | 180 | 1:00 (59.66 s) | -0.6% |
| 8. Get it | 0:30 | 92 | 0:30 (30.49 s) | +1.6% |
| **Total** | **14:00** | **2501** | **13:49 (828.92 s)** | **-1.3%** |

Rerun calibration with `tests/tmp-app/promo/film/vo/measure_rate.py`; rebuild this file with `tests/tmp-app/promo/film/vo/build_vo.py`. The sample audio, transcription, measurement and spoken chapter text files are in `tests/tmp-app/promo/film/vo/`.

Every recording cue uses public TWIC games or generated demonstration games. Open a game before recording collection or assistant views.

---

## 1. Who it's for — 1:30

[SCENE: Original FLUX illustrations: club beginner at the first player sentence, tournament veteran at the second, professional at the third.]

Every great player started somewhere. Maybe you've just learned how the pieces move, and you're still wondering why a promising position slipped away. Maybe you've played tournaments for years, and you want to arrive at the board with a clearer plan. Or maybe chess is your profession, and a small discovery can make the difference in your next game.

[SCENE: Slow editorial details of the three players' study boards. These are fictional illustrations, not software demonstrations.]

Think about the last game that stayed with you. The move you wished you had seen. The opening you meant to prepare. The ending you knew you could have played better. Getting stronger begins with those questions. Chesswiz gives you a place to follow them, from the first moment of curiosity to the next move on the board. Ask what happened, look at the position, and take something useful into your next game.

[SCENE: Return to each player exactly as the narration names beginner, tournament player and professional; then bring the three together.]

For the beginner, that might mean understanding one mistake. For the tournament player, it might mean finding a plan against tomorrow's opponent. For the professional, it might mean testing an idea until it stands up to serious analysis. You choose the depth. You choose the question. The same workspace meets you where you are, and gives you room to grow.

[SCENE: Quiet study montage: the beginner after a club game, the veteran preparing, the professional comparing ideas.]

You might have ten minutes after a game, or an afternoon set aside for study. Either way, start with something that matters to you and build from there.

[SCENE: Three-player ensemble; finish with the spoken and on-screen promise 'play better tomorrow than today'.]

Because the point is the game you play next. A clearer decision. A better habit. One more position that makes sense. Chesswiz brings the power of a grandmaster's toolkit within reach, with the ease of a conversation. Each of them wants the same thing: to play better tomorrow than today.

## 2. Just ask — 2:30

[SCENE: Open a TWIC game with its moves visible; place the assistant beside the board.]

You should be able to spend your attention on chess. On the position in front of you, and the question you actually want answered. You shouldn't have to pause that thought while you work out where to begin. With Chesswiz, you can begin in your own words.

You don't learn Chesswiz. You talk to it.

[SCENE: Use honestconversation-neutral-02 as one conversation: the exact neutral loss question, both mistakes, then “What should I have played instead?” and the verified alternatives. Keep each prompt with its own answer.]

Start with a game. Ask, why did I lose this game? The answer identifies two specific, costly mistakes. Here, one queen move changed a balanced position into a losing one. An earlier queen capture also made the position worse. It suggests better moves for both moments, while making clear that this quick pass doesn't explain the full tactical story.

And the first answer can become the next question. What should I have played instead? The answer gives a safer knight move and a continuation. It returns to the earlier mistake with a better pawn capture. Compare those ideas with the game. You have moves to investigate, and a conversation to continue.

[SCENE: Ask “What does this player usually choose?” Show the answer using public TWIC games and the relevant opening positions.]

Now turn the conversation toward a player. What do they usually choose? The answer names their most common opening. You can move from a name to the positions that matter, and from those positions to a practical question about your own preparation. The games give the answer something concrete to rest on. You can look at the examples, follow the moves, and decide what you want to explore next.

[SCENE: Show “Which pawn can recapture on d4 in this game? Explain c3, d4 and cxd4 step by step.” with its actual answer and position after 10...cxd4. Then show the central-pawn exchange once, followed by the previously unseen bishop exchange. Frame out earlier answers; never scroll back.]

Or begin with an opening. Ask which pawn can take back. The answer walks through the pawn moves and the recapture, step by step. It explains which pawn can recapture, and why the other central pawn cannot. A list of moves becomes more useful when you understand what each pawn can do.

You can ask a small question, or keep going deeper. That freedom matters whether you're seeing a position for the first time or returning to an idea you've studied for years. The conversation follows your curiosity, while the board keeps the chess in view.

Try asking the question the way you would ask another player sitting beside you. You don't need to phrase it perfectly. Start with what puzzled you, then follow the answer with the detail you care about. The next exchange can help you connect a move to a threat, a plan to a piece, or a result to the decision that changed it.

That makes room for the questions you might otherwise leave unanswered, and the discoveries that come from following them.

[SCENE: Hold only the previously unseen “Which White piece just developed, and which square did it move to?” exchange and the opening board. The answer identifies 9.Bc2 and distinguishes the later pawn move 10.d4.]

One question gets you started. One clear answer gives you a next step. And when the next question comes, you already know how to ask it. Open the game. Look at the board. Say what you want to understand.

## 3. Learn from your own games — 2:30

[SCENE: Import a collection of generated demonstration games; open one immediately with moves visible.]

The most useful lesson may already be hiding in a game you've played. You know what you were thinking. You remember the pressure, the choice you hesitated over, and the moment the game changed. Now you can turn that experience into something you can use.

Bring your games into Chesswiz, and return to the positions that deserve a closer look. A win can hide a mistake. A loss can hide a good idea. Looking again helps you separate the result from the decisions that produced it.

[SCENE: In a generated game, show a mistake, its explanation, and a better continuation on the board.]

Begin with the moment your position became difficult. Chesswiz helps you find the mistake and understand why it mattered. Perhaps you moved too quickly and missed a threat. Perhaps your pieces were aiming at different plans. Perhaps an exchange left you with an ending that was harder than you expected.

The lesson becomes clearer when you can see another way. Step through the suggested move. Look at the opponent's reply. Ask what changed. You are building a connection between the explanation and the position, so the idea has a chance to come back to you during a real game.

[SCENE: Compare several generated games with the same endgame problem; highlight the recurring positions.]

Then look beyond a single game. One mistake can be an accident. The same difficulty appearing again and again is a place to focus. Perhaps your opening goes well, but you lose your way when the position opens up. Perhaps you reach good endings and let the advantage disappear.

You keep losing the same endgame. Here's how to fix it.

That is a useful starting point because it gives your study a purpose. Put the similar positions side by side. Find the decision they share. Work through the better plan, and watch how the pieces support it. The pattern is easier to remember when it comes from your own experience.

[SCENE: Replay a generated endgame from its critical position, showing the improved plan one move at a time.]

You don't have to solve everything in one sitting. Choose one lesson worth taking away. Maybe it is keeping your king active. Maybe it is checking an opponent's threat before making your own. Maybe it is recognizing when to exchange into an ending you understand.

Come back after your next game, and ask the same question again. Did you see the idea sooner? Did you choose a better plan? Progress becomes easier to notice when you know what you are working on.

Before you leave a position, try explaining the lesson in your own words. What will you look for next time? Which warning sign will remind you to pause? A simple idea you can recall is worth carrying with you when the clock is running and the decision is yours.

[SCENE: Hold the original mistake beside the improved continuation in the generated demonstration game.]

Your games become more than a record of results. They become a guide to what deserves your attention next. The next lesson starts with the moves you already made.

## 4. Prepare like a professional — 2:30

[SCENE: Show a public TWIC player's games and an opponent report, with the board already populated.]

Preparation should leave you with a clearer plan for the board. You want to know what your opponent is likely to play, where the game might go, and which positions you would be happy to reach. Chesswiz helps you turn those questions into focused preparation.

What used to take an evening takes a coffee.

Start with your opponent. Their games tell a story about the positions they choose. An opponent report brings those choices together, so you can see where to begin. Look at the openings they return to. Follow the familiar routes. Then ask where those routes meet the chess you want to play.

[SCENE: Follow a recurring opening from the TWIC report onto the board, then inspect representative games.]

Numbers can point you toward a position. The games help you understand it. See how your opponent handles the pieces. Notice the plans that appear more than once. Look at the moments when the position becomes uncomfortable, and ask what made the difference. Your preparation becomes more useful as the picture becomes more specific.

You don't need to predict every move. You need a few positions you understand, and a reason to choose them. That is something you can carry into a game, even when the exact moves change.

Perhaps you prefer an active position with chances to attack. Perhaps you feel confident in a quieter game where a patient plan matters. Use what you learn about your opponent to make that choice with more care.

[SCENE: Open a generated demonstration repertoire; follow one branch, then an alternative, with both shown on the board.]

Build openings that feel like yours. Your repertoire is the set of choices you want to return to, with answers to the replies you expect. Follow a branch and ask why the moves belong together. Compare an alternative. Choose the plans you understand and the positions you enjoy playing.

There is a difference between remembering a move and knowing what you want from it. The second gives you something to work with when your opponent surprises you. You can return to the plan, look at what has changed, and make a decision with a purpose.

[SCENE: Compare a familiar TWIC continuation with a fresh candidate idea; show analysis of the candidate and its replies.]

Then make room for a fresh idea. Find a position where you want to try something different, and test the move that interests you. Look at the strongest replies. Ask which idea survives, and which one needs more work. A surprise is worth more when you understand the position it creates.

Connect that idea to the rest of your preparation. Where can it arise? What will you do if your opponent takes another path? The goal is to leave your study with choices you can explain, and plans you can carry to the board.

When the game begins, that work gives you a starting point. You can spend your attention on the position, with a plan already in mind.

[SCENE: Return to the opponent report and the prepared opening position; hold the plan on the board.]

Know what you expect. Know what you want. Arrive ready to play.

## 5. Analyse with the strongest engines — 2:00

[SCENE: Show a critical position from a TWIC game, then start engine analysis beside the board.]

Confidence comes from understanding why a move works. When a position is sharp, or a promising idea needs a serious test, you want analysis strong enough to challenge your first impression. Chesswiz puts the strongest engines beside the board, so you can examine the choice that matters.

World-class analysis, explained so it makes sense.

[SCENE: Show the evaluation changing after a move; follow the engine's suggested continuation on the board.]

Watch what happens when you try a move. The evaluation gives you a guide to which side has the better chances. But the number is only the beginning. Follow the suggested continuation and look for the reason behind it. Here the knight attacks the rook. After the rook moves away, the queen can take the pawn on d6.

Now compare another move. Does it answer the same problem? Does it give your opponent a stronger reply? Let the analysis help you ask a better question, then use the board to work through the answer.

A move that looks quiet can change everything if it stops the opponent's plan. A move that looks forceful can fail if it leaves a threat behind. Seeing the continuation helps you test that first impression. Slow down at the point where the moves surprise you. That is often the place where the analysis has something useful to teach.

[SCENE: Ask the assistant to explain the engine's recommendation; show a correct answer linked to the position.]

This is where strength and clarity belong together. A powerful answer becomes useful when you understand what it means for the pieces. Ask why the recommended move is better. Ask what the opponent is threatening. Follow the explanation through the position, one decision at a time.

You can go deeper when the detail matters. Test the reply you are worried about. Return to the original position and try another plan. The point is to discover what holds up, and to understand enough of the reason to use it yourself.

[SCENE: Hold the standard two dimensional TWIC board beside the engine analysis and explanation. Use this view for later chapters too; omit app 3D footage unless every piece type has been visually checked and is clearly recognisable.]

Whether you are checking one mistake or testing an opening idea, the result you want is the same: a clearer decision when you next sit down to play.

## 6. Experts feel at home — 1:30

[SCENE: Hands at a keyboard; open a generated demonstration game collection and move through a game using familiar shortcuts.]

Years of study should keep their value. The games you've gathered, the habits you've built, and the movements your hands already know are part of how you work. When you sit down to analyse, you want that experience to help you move quickly.

Chesswiz welcomes the way you already play and study. Open your existing databases as they are. You can return to the games that matter and carry on from the positions you know, without rebuilding your collection before you begin.

[SCENE: Using only a generated collection, show familiar keyboard shortcuts advancing moves, returning to a position, and opening analysis.]

And the shortcuts you already know are there when you need them. Move through a game. Return to an earlier position. Bring up the tools you use every day. Familiar actions keep the work flowing, so your attention stays with the chess.

There is nothing to relearn before you can start doing useful work. You can use the methods that suit you, and bring the conversation in wherever an explanation or a question would help.

Some sessions begin with a position you have studied many times. Others begin with something entirely new. In both, you can move at your own pace, keeping the working habits that help you think and adding another way to explore.

[SCENE: Ask about the current generated position, then return to keyboard navigation and analysis.]

That could be a quick question during a long analysis session. It could be a new way to look across a collection of games. Or it could be the explanation that helps you see a familiar position differently.

You decide how to work. The tools are ready for the depth you want, and the familiar controls let you get there with confidence. Your experience comes with you. Your next idea has room to grow.

## 7. Everywhere you play — 1:00

[SCENE: Show Chesswiz running on Windows with a TWIC game loaded and its moves visible.]

Your chess should fit the computer you use. The place where you study, prepare, or revisit a game should feel like a place you can settle into. Chesswiz brings the same purpose to Windows, macOS, and Linux: helping you understand more and play better.

On Windows, open a game and begin with the position that interests you. Ask your question, follow the answer, and keep the board in view.

[SCENE: Show Chesswiz running on macOS with a TWIC game loaded; demonstrate navigation and analysis.]

On macOS, bring that same curiosity to your study. Explore the moves, look at the plans, and make time for the idea you want to understand.

[SCENE: Show Chesswiz running on Linux with a TWIC game loaded; demonstrate the assistant beside the board.]

On Linux, the invitation is the same. Start where you are, choose the depth you need, and turn a question into your next useful lesson.

The computer is where the session happens. The purpose is what you take back to the board: a stronger understanding of a game, a clearer opening plan, or an idea worth testing next time.

Three platforms, with chess at the center. Whether your next session lasts ten minutes or a whole evening, you have a place to make it count.

## 8. Get it — 0:30

[SCENE: Briefly revisit the beginner, tournament veteran, and professional; show their populated boards and the questions they explored.]

One game can leave you with a hundred questions. One clear answer can change how you play the next. From your first lesson to your deepest preparation, there is always another idea to understand, another position to explore, another reason to sit down at the board.

Bring the question that matters to you. Discover the next step, and take it into your next game.

[SCENE: Knight artwork resolves into the Chesswiz logo. End card: logo, tagline, Coming soon; hold through the final words.]

The power of a grandmaster's toolkit. The ease of a conversation. For every player who wants to play better tomorrow than today.

Chesswiz is the answer.

Coming soon
