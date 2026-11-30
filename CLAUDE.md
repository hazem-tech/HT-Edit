# HT Edit: notes for Claude

## Building and testing

- This is a macOS app (Xcode 27, macOS 27). A Linux container has no Xcode, but that's no reason not to build or test: **the repo is public, so GitHub's macOS runners (`runs-on: xcode-27`) are free.** Push the branch, and `.github/workflows/ci.yml` builds with warnings as errors and runs the unit and UI tests.
- Read the result with `gh api`:
  - runs for a commit: `repos/hazem-tech/HT-Edit/actions/runs?head_sha=<sha>`
  - a job's log: `repos/hazem-tech/HT-Edit/actions/jobs/<job_id>/logs`
  - search the log for ` error:` and the "----- failures -----" section.
- UI test screenshots are uploaded as the `test-results` artifact.
- Iterate on CI until it's green. Don't hand over unbuilt Swift.
- Don't be wasteful with it: a run is the full build and every test (about 10 min).
  - Batch small changes into one push rather than pushing each tweak.
  - Pushes that only touch Markdown, `docs/` or `scripts/` don't start a run.
  - For a trivial change (removing a control, a string), a green build is enough. Don't babysit the run or explain it at length.

## Conventions

- Swift 6, default actor isolation `MainActor`, `MemberImportVisibility` on: every file imports what it uses (e.g. `import os` for `Log`'s `Logger` calls).
- Targets use synchronized folders: new files in `HT Edit/`, `HT EditTests/` and `HT EditUITests/` are picked up without editing the project.
- Every push to `main` releases the next patch version (`release.yml`). README screenshots are committed onto the PR branch (`screenshots.yml`), never as a separate commit on `main`.
