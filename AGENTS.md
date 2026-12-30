# MSI Mode Utility

Maintainer notes for coding agents and the maintainer. Contributors start with [CONTRIBUTING.md](https://github.com/vadyaravadim/.github/blob/main/CONTRIBUTING.md); `rigpolice`, named below, is the maintainer's private website repository.

A single self-contained PowerShell script (`msi-mode-utility.ps1`) that lists PCI devices in an
`Out-GridView` picker and switches the selected ones to MSI (Message Signaled Interrupts) by writing the
documented `MSISupported` value. Part of a family of six single-script Windows tuning tools that share this
layout: one `.ps1`, `Run.bat`, `PSScriptAnalyzerSettings.psd1`, and two thin workflows, `ci.yml` and
`release.yml`, that call the family's shared pipeline in `vadyaravadim/latency-toolbox-ci`.

**`Out-GridView` is a hard dependency and the check for it stays up front; Windows Server Core is not
supported (owner decision, 2026-11-11).** On Server Core the cmdlet resolves but cannot open its window
(`Microsoft.PowerShell.GraphicalHost`), so a `Get-Command` check alone passed there and the run died in the
`trap` after the scan. The check therefore also reads
`HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Server\ServerLevels`: the key exists on every Windows
Server and holds `Server-Gui-Shell` = 1 only with the desktop - hyphenated, as Microsoft's "Determining Whether
Server Core Is Running" spells it; the `ServerGuiShell` of an older Microsoft table matches nothing. Failing
before the scan beats a raw error after a scan the user already waited on. `-Status` prints to the console, so
it skips that check and the elevation.

**The `Mode` column, not `MSI`, is what a device runs in.** `MSI` is the registry override, and it shows
the value an INF or a tool wrote. `Mode` comes from the IRQs Windows assigned this boot
(`Win32_PNPAllocatedResource`; negative = message-signaled, WMI reports it unsigned) - do not derive it
from `MSISupported`.

## Invariants

- **A run that changes nothing writes NO undo file.** Devices already at the target are dropped from the
  selection first; a snapshot of an already-tweaked device would make the newest undo file "revert" to the
  tweak.
- **Only present devices are listed** (`Get-PnpDevice -PresentOnly`). `Enum\PCI` keeps the keys of removed
  hardware, and writing those reports success while changing nothing.

- **The undo `.reg` is a per-run snapshot, written next to the script BEFORE any change.** After several
  runs over the same device they must be applied newest-to-oldest - only the oldest holds the original
  state. `-Disable` is not an undo: it writes an explicit `0`, which is not the same as the value being
  absent, and only the `.reg` restores that.
- **A piped run saves the script into the user profile, not `%TEMP%`.** The undo file is written next to
  the script, so it has to sit somewhere that survives automatic temp cleanup. This replaced an earlier
  Desktop-fallback path plus a `-FromIex` switch; do not reintroduce a second location for the undo file -
  one path for every launch mode is the point.
- **`Get-ForwardedSwitchList` is the ONE place mode switches are listed.** Both relaunch paths - the
  `irm | iex` bootstrap rerun and the UAC elevation - build their argument list from it, so neither can
  silently drop `-ShowAll`, `-Disable` or `-Status`. Splat it as `@(...)`: on PS 5.1 a single forwarded switch unrolls
  to a scalar string and breaks `powershell.exe -File` switch binding.
- **The elevated window must stay open on the error paths too.** The `trap` plus `Wait-IfElevatedWindow`
  exist because an unhandled error otherwise closes the window before the message can be read; under
  `irm | iex` the trap rethrows instead of calling `exit`, which would close the user's own console.

## The CI gates

The gates and the release job live in `.github/workflows/pipeline.yml` of `vadyaravadim/latency-toolbox-ci`,
not here: `ci.yml` runs it on every pull request and push to `main`, `release.yml` on a `v*` tag. Change a gate there.

**`main` moves only through a pull request, squashed or rebased, whose `ci` passed.** Its ruleset requires
`ci / psanalyzer`, `ci / ascii`, `ci / pester (5.1)` and `ci / pester (runner)` from GitHub Actions, the code
owner's approval, resolved conversations and a linear history. Any direct push is rejected, the maintainer's
included. The maintainer cannot approve their own pull request and bypasses the ruleset in it: push the branch,
open a pull request, wait for `ci`, then `gh pr merge --squash --admin`. That bypass skips red checks too, so look at
them first. The branch must be up to date with `main` (strict checks) and stays on GitHub after the merge. A commit
made on `main` locally goes to a branch first (`git push origin main:<branch>`), then through a pull request. A
pin bump that renames one of these checks needs the new name in the ruleset before the pull request merges. The
preview leg is not required: it only warns. Neither is `sync`: it stays red until the second repo of a shared
bench change lands, so requiring it would block that change.

- **The ASCII gate - every tracked `.ps1` must be pure ASCII with no BOM.** Both halves are load-bearing: a
  BOM makes `irm | iex` choke on a leading U+FEFF, and non-ASCII in a BOM-less file turns into mojibake when
  Windows PowerShell 5.1 runs it with `-File`. Write `\uXXXX` regex escapes rather than literals; em-dashes
  and typographic quotes are the usual way this reds. Only `.ps1` files are checked - Markdown is free.
- **The lint gate - PSScriptAnalyzer over the whole repo, Error + Warning, any finding fails.** Suppressions
  live in `PSScriptAnalyzerSettings.psd1` with the reason written next to each rule; add a justified
  exclusion there instead of an inline suppression attribute. The file is the family's: lint fails unless it
  is byte-identical to the one in `vadyaravadim/latency-toolbox-ci` at the pinned commit, so change it there
  and copy it into all six repos. Lint also fails unless `ci.yml` and `release.yml` pin `latency-toolbox-ci`
  to the full SHA of the commit the run uses. It also checks syntax and .NET types against Windows
  PowerShell 5.1 (`PSUseCompatibleSyntax`/`PSUseCompatibleTypes`). The type check knows APIs only up to .NET
  Core 3.1, so a newer one such as `[Convert]::ToHexString` passes lint and only the 5.1 test leg catches
  it. `PSUseCompatibleCommands` stays off: it flagged every Pester 5 parameter against the Pester 3.4 built
  into 5.1.
- **The Pester gate runs every tracked `*.Tests.ps1` under Windows PowerShell 5.1 and the runner's `pwsh`,
  and both legs block the release:** 5.1 is what `Run.bat` and the elevated relaunch always run, so test code
  stays 5.1-safe too - no .NET Core-only APIs, and `ConvertFrom-Json` there emits a top-level array as one
  object. A third leg on a pinned PowerShell preview (downloaded, SHA256-checked) only warns: it is
  `continue-on-error`, red without blocking. Nothing bumps that pin - move it by hand in `pipeline.yml`: to
  the final release when it ships, and once `windows-latest` itself ships that version, on to the next
  preview, or drop the leg if there is none. A repo with no test file passes the gate with a notice.
  `tests/msi-mode-utility.Tests.ps1` runs its whole-script tests on a copy in `TestDrive` with every device,
  registry and grid command mocked, only when elevated, after proving the mocks reach a script started with `&`.
- **The `live` leg only warns, and `.github/live.ps1` is what it runs here.** On every pull request and push to `main` the
  pipeline runs that file on the real `windows-2022`, `windows-2025` and `windows-11-arm` images, under Windows PowerShell 5.1
  and the runner's `pwsh`, with the script run by the same PowerShell. The file compares the `-Status` and `-Status -ShowAll`
  tables with what `Get-PnpDevice`, `Win32_PNPAllocatedResource` and the registry say on that machine: every PCI device with an
  `Interrupt Management` key has one row in the `-ShowAll` table, the `-Status` rows and the hidden count add up to it, and each row whose
  name belongs to one device has `MSI` and `Mode` cells that agree with the registry and with the IRQs Windows assigned. It also checks that both runs exit 0 without
  an `ERROR:` line and leave no `MSISupported` change, no undo file and nothing in the folder the pipeline hands over. It never
  proves a registry write, the storage prompt, the undo file's content or the mode after a reboot, and it does not require a
  device to be present: the same image listed the network adapter in one run on 2026-12-30 (run `52779313917`) and found no
  matching device in another (`52786997492`). It is `continue-on-error`, in no ruleset and not in the release's `needs:`.

## Release - the tag is the version

Pushing a `vX.Y.Z` tag to a commit of `main` releases that version (`git tag vX.Y.Z <sha>`, then
`git push origin vX.Y.Z`): the pipeline gates that commit, stamps the version into `.VERSION`, hashes the script,
attests build provenance, publishes to the PowerShell Gallery and, last, creates the GitHub Release. The release
stops before anything is written when a gate fails, the commit is not on `main`, the tag is not `vX.Y.Z`, or the
version is lower than the highest `v*` tag. Nothing ships from a push to `main`.

The release notes are generated by GitHub from the merged pull requests (categories in `.github/release.yml`);
**the release fails when the generated body holds no PR link**. Changes land through pull requests with
user-facing English titles - the title becomes the release-notes line: what changed on the user's machine and
why it matters. A fix says what was broken and what it cost them. The pull request's label
picks the category (`enhancement`, `bug`, `documentation`, `dependencies`; none means Other).

- **The `irm | iex` URL is `releases/latest/download/msi-mode-utility.ps1` - in the README AND in the
  script's bootstrap download, never `raw.githubusercontent.com/.../main`.** That is what keeps the
  sentence above true for the one-liner, and makes the saved copy byte-identical to the attested asset.
- **`ci.yml` and `release.yml` pin `pipeline.yml` of `vadyaravadim/latency-toolbox-ci` to the same full
  commit SHA, with its version tag as a comment.** There the release job `needs:` the lint, ASCII and Pester
  jobs of the same run, on the same commit: the push-triggered `ci` runs on `main` do not block a release,
  and a PSGallery version cannot be re-published. A pipeline change reaches this repo only when the pin
  moves: Dependabot proposes the bump monthly, a hand bump changes both lines together (lint fails while
  they differ), and reverting the whole bump - including a `PSScriptAnalyzerSettings.psd1` copy it brought -
  undoes it.
- **The provenance is signed by `pipeline.yml` of `vadyaravadim/latency-toolbox-ci`, not by this repo.**
  `gh attestation verify` needs
  `--signer-workflow vadyaravadim/latency-toolbox-ci/.github/workflows/pipeline.yml` (SECURITY.md); 1.1.3 to
  1.2.0 were signed by this repo's own `release.yml`, earlier releases carry no provenance. Never rename or
  delete `latency-toolbox-ci`: GitHub does not redirect a renamed reusable workflow, so every caller breaks.
- **`NUGET_API_KEY` is a secret of the `release` environment, which only `v*` tags can use; the repository has no
  secret of that name.** `release.yml` passes it by name and the shared pipeline's release job runs in that
  environment, so no workflow on a branch can read the key. Rotate it with `gh secret set NUGET_API_KEY
  --env release`.
- **Only the maintainer can create a `v*` tag, nobody can move or delete one (tag rulesets), and releases are
  immutable (repo setting).** A broken release is fixed by releasing a new patch version, never by re-tagging.
- **Tag only a commit of `main` whose `ci` is green, and check the number twice.** A tag whose release fails on the
  code burns that version, and a tag with a too high number blocks every lower version after it.
- **A data release - bench logs, not the script - is created with `--latest=false`:** `gh release create
  bench-data-<name> --latest=false --title "Bench data: <name>" --notes "<what it holds>" <file>`. GitHub makes
  every newly published release Latest unless told otherwise, and a Latest release without
  `msi-mode-utility.ps1` breaks `releases/latest/download/msi-mode-utility.ps1` - the README one-liner and the
  script's own bootstrap - until the next script release. Afterwards `gh api
  repos/vadyaravadim/msi-mode-utility/releases/latest --jq .tag_name` must print the newest `v*` tag; if it
  does not, `gh release edit <that tag> --latest` puts it back (allowed on immutable releases).
- **Finish a failed release with "Re-run failed jobs" on that run, not a new run.** The re-run builds the
  same commit with the same pinned pipeline: the Gallery step (`.github/Publish-GalleryScript.ps1` of
  `vadyaravadim/latency-toolbox-ci`) skips a version already there with identical bytes and fails on
  different bytes. A run cancelled during the GitHub Release step can leave a draft - delete it before
  re-running. Release the next version instead only when that run is older than 30 days and can no longer
  be re-run. A failure inside the pipeline itself needs a fixed `latency-toolbox-ci` version, a bump here and
  the tag of the next version: the tagged commit keeps the old pin.

Do NOT bump `.VERSION` in the `.ps1` by hand - it is a placeholder the workflow overwrites, and a
hand-edited value that disagrees with the tag would only mislead whoever reads the committed file.
**The placeholder is `0.0.0` and must stay exactly that**: the banner reads its own `.VERSION` line and
prints `dev build` for `0.0.0`, the stamped tag otherwise. It used to be `1.0.0`, which is also a real tag,
so a clone of `main` was indistinguishable from the v1.0.0 release.

## README claims

**The README claims only what a published measurement shows** (the companion article, `bench/results`).
An effect nobody measured, on frame times, DPC latency, stutter or input lag, is attributed to the guides
that recommend the tweak or marked as not measured, never stated as fact, and the star ask names no
effect. Frame time and ISR/DPC time are not input lag. The method lives in rigpolice's
`bench-methodology.md`, section "Conclusions".

## The series table

**`bench/tools/Get-MsiSeriesTable.ps1` turns every recorded number into a decimal with
`ConvertTo-WrittenDecimal` (`bench/bench-env.ps1`), never with a `[decimal]` cast.** PowerShell 7's
`ConvertFrom-Json` yields doubles, and from .NET 11 (PowerShell 7.7) a double converts to its exact binary
value: a recorded 8.95 became 8.9499..., so an interval exactly on the 0.3 margin read no difference instead
of cannot tell, an average FPS exactly 1% off stock read load differs, and equal ISR+DPC totals stopped tying.
Windows PowerShell 5.1 reads fractional JSON numbers as decimals and never showed it. The analysis functions
take `[decimal]` parameters: their tests pass and compare `d` literals (`0.3d`), because Pester's `-eq`
converts a double operand the same way.

**`Get-ProbeCore` is the one place that decides whether a boot's probe measured its driver's core: only when `cpuPick.devices[].cpu` equals `mainTraceCpu` (a `null` there, no ISR in the main trace, is off the core); an off-core boot is left out of that core's tests and co-location only, as pre-registered, and a missing `cpuPick` fails the run.**

**`bench/results/<series>.tables.md` and `<series>.summary.json` are the output of `Get-MsiSeriesTable.ps1` over the committed series folder, and `bench/results/README.md` quotes its test and frame tables verbatim: after any change to the script or the data, rebuild them with the script under PowerShell 7, never by hand (`bench/tests/bench-results.Tests.ps1` fails otherwise).**

**`bench/tools/series-lib.ps1` (with `bench/tests/series-lib.Tests.ps1`) is the shared statistics and formatting library of the series tables, byte-identical with cpu-parking-disabler and checked by the `sync` job, so a change lands in both repos.**

## The RigPolice pages that mirror this script

Every copy of the verdict (what MSI mode did or did not change in our measurements) is rewritten together
after a retest: the README FAQ, `bench/results/README.md`, the RigPolice article, the toolbox card and the
toolbox FAQ on /system/latency-toolbox/ and the article chart data.

- **The hub card.** `src/lib/latency-toolbox.ts` in the rigpolice repo holds this script's card on
  https://rigpolice.com/system/latency-toolbox/: what it does, what was measured with it, and whether it
  writes an undo file. A release that changes any of those updates the card in the same pass; nothing
  there reads this repo, so the card drifts silently otherwise.
- **The companion article.** `src/content/articles/enable-msi-mode.md` (the "How to enable it"
  section) quotes the `irm | iex` one-liner, describes what a run prints and explains the undo. A
  change to the one-liner URL, the run output or the undo mechanism updates that article in the same
  pass. rigpolice's `src/lib/latency-toolbox.test.ts` reds on a one-liner that is not the release URL;
  the output and the undo text have no gate, so check them against this README by hand.
