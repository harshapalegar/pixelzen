# Rules for builders (phases 0 and 1)

Read `docs/zen/CROSS-PLATFORM-PLAN.md` and `CLAUDE.md` first. Claude is the integrator: it reviews, merges, pushes and runs CI.

1. Work only in your own checkout. Start with `git merge --ff-only zen/desktop` (a local branch). Commit there in small
   commits. **Never push, open a PR, switch branches, or touch another checkout** (the main one included).
2. Touch only the files your task names. If you need a change elsewhere, say so in your report.
3. **The Mac must not change.** `bun test ./src/typescript/mac-surface.test.ts` holds the Mac's prompts and tools word for
   word. Never update `tests/shared/mac-engine-surface.json`. Existing tests aren't edited to make them pass.
4. Rust is in `~/.cargo/bin` (not on PATH; stable 1.100, targets `x86_64-pc-windows-msvc`, `aarch64-pc-windows-msvc`,
   `x86_64-unknown-linux-gnu`). There's no linker for Windows or Linux here: `cargo check`/`clippy --target …` is as far as
   this Mac goes. What needs a real system goes in a `.github/workflows/spike-<name>.yml` for Claude to run.
5. Disk is tight (25 GB free, shared by seven builders). Delete `target/`, `.build/`, `node_modules/` you made and any
   downloaded models before you finish. Never run `./build.sh`, `./release.sh` or `./test.sh`. Don't install anything
   globally.
6. Never open, quit or drive apps on this Mac, take screenshots of it, play sound or use its microphone: someone is using it.
7. No secrets, no real names or e-mail addresses in code, fixtures or workflows.
8. Code style: look at the files around yours. Comments say why, in plain words. Commit messages are plain sentences and end
   with your own co-author line if your tool adds one.
9. **Evidence, not hopes.** Keep "ran and saw" apart from "compiles" and "read in the docs". A spike that shows something
   can't be done is a success. Never write a result you didn't get.
10. Workflows: `permissions: contents: read`, `timeout-minutes` at most 30, `concurrency` with `cancel-in-progress`, only
    on `workflow_dispatch` and on pushes to `zen/desktop**` that touch your paths. Upload what the run produced (JSON results,
    pictures, logs) with `actions/upload-artifact@v4`, `if: always()`. A check that fails must fail the job, unless it's
    recorded as a finding in the results JSON on purpose.

End with a short report: what you built, commits, the exact commands you ran with their results, what is still unproven, and
anything that argues against the plan.
