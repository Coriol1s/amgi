# Features

What Amgi does today. For how it is put together, see [ARCHITECTURE.md](ARCHITECTURE.md).

## Studying

- **FSRS scheduling** — the official Rust FSRS engine, not a reimplementation. Ratings, intervals, and review history are computed by the same code as Anki Desktop.
- **Review session** — Again/Hard/Good/Easy with the next interval printed on every button, session progress, rating toast with auto-advance, native typed-answer field, tap-to-play audio, and undo.
- **Keyboard control** — rate, reveal, and undo from a hardware keyboard, with the typed-answer field staying up across the reveal.
- **Dual card rendering** — the Rust template engine renders cards exactly like desktop clients. Simple cards are auto-detected and drawn by a native SwiftUI renderer; complex cards fall back to a sandboxed WebKit host. A per-card chip shows which path is active, and the render mode can be pinned per template.
- **MathJax and audio** — formula rendering and card audio playback in both renderers.
- **Today view** — an aggregate "due now" screen across every deck, with an up-next queue ordered by workload.

## Plan (Vitals)
- **Plan tab** — replaces the Study tab and opens first. Exam countdown with a pace check against a syllabus target date, today's goal rings (videos, QBanks, cards), Up Next with Mark watched / Log QBank, cards due with Begin Session, and the syllabus by subject.
- **Syllabus** — built automatically from `Marrow_ED8::Subject::System::NN_Chapter` tags (system order from `NN System` deck names), plus subjects pasted as chapter lists. Each chapter has video and QBank ticks, an optional QBank score, and seen/due counts for its cards.
- **Synced** — settings, syllabus and progress live in the collection config (`vitals.plan.*`), so they sync with the collection.
- **Shortcuts** — Mark Video Watched (with Ask First, for an automation when Marrow closes), Log QBank, Days Until Exam.
- **Planner** — Today / Week / Upcoming. Syllabus items and your own tasks (priority, repeat, reminder), quick add with trailing dates ("tomorrow", "friday", "in 3 days"), undone tasks roll forward as overdue, Move via swipe or long-press (drag between days on iPad), Auto-plan next 5 chapters, and a Sunday weekly review. Tasks sync in `vitals.plan.tasks`.
- **Add QBank questions** — screenshots of Marrow answer screens (picked, or every screenshot since the last import) are read on the device: question, image, options, the green correct answer, your red pick, explanation (joined across overlapping screenshots), hashtags, MCQ ID and reference. Each becomes a Basic card (recall, or MCQ for "except"-type questions; optional reverse card for image questions; optional on-device summary on iOS 26) tagged `QBank_extra` and with its chapter, in `Vitals QBank extras::Subject::System`. The chapter is suggested from existing cards, with "might already be in your notes" and duplicate warnings.
- **Weak areas** — per chapter: fail rate over 30 days, probably-forgotten cards (FSRS), cards failed 3+ times and QBank score; weakest first or by subject, with a Study button that builds a filtered deck of the weak cards.
- **Reminders** — a morning plan, an evening nudge when today's goals aren't met, and per-task reminders, all local notifications.
- **Auto-sync** — syncs on opening (if 10 minutes have passed) and on leaving the app, when a sync server is signed in.
- **Widgets** — Exam Countdown (small, lock screen); Up Next (medium) whose Watched / QBank buttons tick the chapter right in the widget and move on to the next one (the app saves the tick next time it opens); Today's Goals (lock screen ring or line, or small) with videos, QBanks and tasks done today.

## Decks

- **Hierarchical deck tree** — recursive expand/collapse with new/learning/review count badges on every node, as a list or a grid.
- **Deck detail** — per-deck counts, retention, average cards/day, mature card count, and subdeck breakdown.
- **Per-deck study options** — FSRS weights editor with optimizer and simulator, preset CRUD, Easy Days, bury rules, review timer, auto-advance.
- **Custom study and filtered decks** — extend today's new-card and review limits per deck; create a filtered deck from any search (Library → More → New Filtered Deck, or a deck's menu → Create Filtered Deck) with a tap-through tag and deck tree that writes the search for you (include or exclude any branch), an optional second filter, card limit, order and reschedule/preview options; edit a filtered deck's filter (Filter Options); and rebuild or empty a filtered deck to return its cards to their home decks.
- **Import** — `.apkg` and `.colpkg` import, including from the iOS share sheet, with progress shown while it runs.

## Notes

- **Browser** — search the whole collection with Anki search syntax, deck filter chips (a top-level deck includes its subdecks), tag chips, sorting, and lazy-loaded results.
- **Editor** — rich field editing with accurate field names pulled from the Rust notetype RPC; multi-select for batch operations.
- **Tags** — batch tagging from a selection, plus collection-wide tag management.
- **Duplicates** — find notes that share a first field, which is the question Anki's `dupe:` operator does not answer.
- **Image occlusion** — create and edit occlusion notes with rectangle, ellipse, polygon, and text masks, with reviewer parity with upstream Anki.
- **Card templates** — a full template editor with front/back/styling source editing, live preview, validation, and notetype field management.

## Reader

- **EPUB reader** — read books chapter by chapter with native paging, vertical writing mode, and Latin/CJK auto-detection.
- **Offline dictionary lookup** — tap any word for a Yomitan-compatible lookup, with chained popups, search history, and per-dictionary collapsed memory.
- **Text-to-speech** — a speak button with language-aware voice selection.
- **Bundled Korean fonts** — Nanum Myeongjo, Nanum Gothic.
- **Progress sync** — reading position travels with the collection across devices.

## Sync and accounts

- **Any compatible sync server** — AnkiWeb or self-hosted: login, incremental sync, full upload/download, media sync, and bidirectional review sync.
- **Safe sync merge** — when local and server collections diverge, merge them (keeping cards from both sides) instead of being forced to overwrite one. Destructive choices require explicit confirmation.
- **Multi-profile accounts** — isolated collections per profile, a fast picker in the Library toolbar, and per-profile sync credentials and review history.
- **Offline-first** — everything works offline; sync when you have a connection.

## Statistics

The Stats tab has four sections: **Overview** (days left, syllabus %, streak, projected finish date, a 12-week heatmap of videos, QBanks and card reviews together, readiness by subject from videos, QBank score and card retention, and planned-vs-done tasks per week), **Syllabus** (chapters finished over time against the line that meets your target, progress by subject and by revision round), **QBank** (weekly score and question counts, chapters under 60% with a button to study their weak cards, and chapters where QBank score and card results disagree) and **Cards**, the flashcard dashboard below.

- **Dashboard** — all-time and windowed summaries (reviewed, time, young, mature, new, relearn), future-due forecast with backlog toggle, stacked review history, and card count breakdown.
- **Review heatmap** — full-year contribution-style heatmap that auto-scrolls to today, with a streak counter.
- **Streak card** — current streak against the same point last month, at the top of the dashboard.
- **VoiceOver** — every chart is readable as an audio summary, not an unlabelled image.
- **Scoping** — every graph can be scoped to the whole collection or one deck, over Today / 7 days / 1 month / 3 months / 1 year / all time.

## Beyond the phone

- **Home-screen widgets** — small, medium, and large families driven by a precomputed forecast timeline, configurable per deck through AppIntents, with no background refresh required.
- **Vitals widgets** — Today's Tasks (tick tasks off from the Home Screen), Today Timeline (the calendar's day in subject colours), Subject Rings (Fitness-style video, QBank and flashcard rings for a chosen subject, styled in Settings › Subject Rings Widget), Plan Progress, Today's Goals, Up Next and Exam Countdown — each in small, medium and large.
- **Apple Watch app** — deck list, card review with audio playback, stats, and sync, with the Anki engine running on-device.
- **Shortcuts and Siri** — study a deck, sync the collection, or ask how many cards are due, from Shortcuts, Spotlight, or by voice.

## Maintenance and appearance

- **Guided first run** — a four-step welcome tour before the sync choice, skippable at any point.
- **Multi-theme system** — Vivid and Muted palettes with Light/Dark/Follow-System, shared with the widgets through an App Group. Every bundled palette meets WCAG AA contrast, and a test keeps it that way.
- **Database tools** — check database, find empty cards, media check, and backup management.

## Under the hood

- **Swift 6.2 strict concurrency** — language mode v6, fully actor-isolated, `Sendable` throughout.
- **Rust owns the data** — Swift never touches SQLite. Every read and write goes through the engine's RPC seam.
