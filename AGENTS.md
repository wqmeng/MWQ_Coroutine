# MWQ_Coroutine project rules

[Chinese supplement](AGENTS_CN.md)

These rules apply to code, tests, examples, and documentation throughout this repository. The documentation rules cover this file, the README, implementation plans, and progress reports.

## File names and languages

- Maintain two files in the same directory for each project document. Keep the base name and extension for the English primary document. Insert `_CN` immediately before the extension for the Chinese supplement.
- Write the primary document entirely in English, including headings, tables, link labels, diagrams, and explanatory comments in examples. Use English text for the link to the Chinese supplement.
- Write the supplement in Chinese. Keep identifiers, paths, API names, and commands consistent with the English document.

| English primary | Chinese supplement |
|---|---|
| `AGENTS.md` | `AGENTS_CN.md` |
| `README.md` | `README_CN.md` |
| `docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md` | `docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md` |

## Keeping the pair in sync

- Use the English document as the source of truth. Make changes there first and update the Chinese supplement in the same change.
- Keep requirements, milestones, task status, examples, and verification results consistent. If the versions diverge, reconcile the Chinese text with the English version.
- Before handing off the work, check that both files exist, the primary document is English only, and links in both versions point to the intended files.

## Commit each implementation step before continuing

A step is one independently verifiable change. Split large checklist items into smaller steps. Automatically complete this sequence for every step that changes files in this repository, without waiting for another commit request.

1. Run the checks for the step. Record progress and verification results in both versions of the plan. Leave a task unchecked until it meets all its acceptance criteria.
2. Stage only this step's code, tests, and related documentation. Review the staged diff and file encodings. Preserve unrelated work.
3. Create one bilingual English and Chinese Conventional Commit for the step. Identify the milestone and step, explain why each file changed, and record the checks and results. Keep separate steps in separate commits.
4. Push to the current branch's upstream (currently `origin/main`). Verify that the remote branch contains the commit. Report the step, short commit ID, and verification result so the user can inspect it with `git show <commit>`.

Start the next step only after verification, commit, and push succeed. If any of these fails, preserve the work, resolve the issue, and retry. Report any unresolved blocker. Do not force-push or squash published steps.

## Memory management and low-allocation paths

- Minimize runtime heap allocations on scheduling, wake, timer, and frame paths.
- Prefer ring-buffer queues, pre-allocated slot arrays or fixed-block slab pools (`TCoroBlockPool`), and stack-allocated value records (`TCoroHandle`, `TCoroWaitToken`, `TCoroContext`, `TCoroTimerEntry`, `TCoroInboxEvent`, `TCoroErrorSnapshot`).
- Use typed pointers and read-only pointer accessors (such as `PCoroContext`, `PCoroWaitBranch`, and `TCoroFuture.PeekError`) to avoid copying structs or strings across internal boundaries. Always keep pointer lifetimes explicit and never hold pointers into arrays that may relocate.
- Use small stack scratch arrays for bounded fan-out operations (for example `TCoroEvent.Signal` and `WaitAll`/`WaitAny` cleanup), falling back to the heap only when counts exceed the stack limit.
- Provide `Reserve` entry points where capacities are known at startup so steady-state execution does not reallocate.
- Finalize managed fields inside pooled blocks before returning them to a free-list, and keep block addresses stable across pool growth.

## Delphi comments

- Write and maintain concise, English-only comments in the same change as the code they describe. Explain the intent, ownership, thread affinity, or cancellation behavior where it matters. Follow the [Delphi comment style guide](https://docwiki.embarcadero.com/RADStudio/Florence/en/Delphi_Comments). Use `//` for short notes and `{ ... }` for block comments. Avoid restating obvious code.
- Follow [Delphi XML documentation comments](https://docwiki.embarcadero.com/RADStudio/Florence/en/XML_Documentation_Comments) for public declarations. Place `/// <summary>...</summary>` directly above the declaration. Add `<param name="...">`, `<returns>`, `<exception cref="...">`, and `<remarks>` where relevant. Match parameter names exactly and close all XML tags.

## Source file encoding and line endings

- Save all new, modified, and generated Pascal source files (`.pas`, `.pp`, `.inc`, `.dpr`, `.dpk`, `.lpr`) as **UTF-8 with BOM**. Start each file with exactly one BOM (`EF BB BF`), even if the text is entirely ASCII.
- Use **CRLF** (`\r\n`, `0D 0A`) for every line break in the working tree. Before delivery, verify the BOM and check for lone CR or LF bytes. Git normalizes line endings to LF in the index and restores CRLF on checkout.

## Source strings and Unicode

- Use English for all source text literals, including logs, exceptions, assertions, test messages, and form properties. Never hardcode Chinese text in code or form resources, even through numeric escapes. These rules also apply to comments and strings in code examples in both document languages.
- Use standard Unicode characters and [Unicode emoji sequences recommended for general interchange](https://www.unicode.org/reports/tr51/). Preserve complete sequences, including variation selectors and joiners. Avoid private-use glyphs, platform-specific byte values, and implicit ANSI conversions. Verify that Delphi and FPC preserve any non-ASCII literals.

## UI localization

- Translate all user-facing text, including captions, hints, dialogs, and displayed errors, through [GnuGetText](https://sourceforge.net/p/dxgettext/wiki/ApiReference/) in the UI or host adapter. Keep the shared coroutine core free of UI and translation dependencies.
- Pass a complete English literal to `_()` or `gettext()`. Translate the template before formatting, as in `Format(_('Task %s failed.'), [ATaskName])`. Keep decorative emoji outside `msgid` so the English key stays stable. Leave identifiers and protocol values untranslated.
- In the same change, add or revise the corresponding entries in the supported locales' UTF-8 `.po` files. Match `msgid` to the English source, put each translation in `msgstr`, and preserve format placeholders. Validate the catalogs and verify both translated output and fallback to English.
