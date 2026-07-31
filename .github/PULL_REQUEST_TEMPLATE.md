<!--
Thanks for contributing. Keep this short — the checklist below is the part that matters.
-->

## What this changes

<!-- One or two sentences. Link the issue if there is one. -->

## How it was verified

<!--
Measured, not assumed. If it is a size or performance claim, paste the numbers and what you diffed them against
(du -sk, a serial-vs-parallel run, etc).
-->

## Checklist

- [ ] `make test` passes
- [ ] `make verify` passes (signature + size budget)
- [ ] UI changes were verified with `make run-open`, not just `make run`
      <!-- make run inherits the terminal's Full Disk Access and therefore hides permission bugs -->
- [ ] Any change to deletion, elevation, or path vetting has a test that fails without it
- [ ] No third-party dependency added
- [ ] Regenerated screenshots (if any) were reviewed for private filenames
