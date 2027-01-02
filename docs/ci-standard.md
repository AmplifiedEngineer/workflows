# CI standard for AmplifiedEngineer

## Rules

1. A pull request waits only for `pr-gate`: fast Linux checks. `pr-gate` never needs a macOS or Windows job, and `rulesets/drift.sh` reports one that does.
2. Every commit on main gets the full CI. Nothing cancels it.
3. A `v*` tag needs a green `release-gate` on that commit. Nobody can bypass it.
4. A real failure stays red. Only runner, setup and timeout failures are rerun, three attempts in total.
5. `skipped`, `cancelled` and "never ran" count as failure in `release-gate`.
6. Merging or closing a pull request cancels its queued and running jobs.
7. Every repo has the same two gate names, so every repo has the same ruleset files.
8. Every repo calls the shared workflows and actions at `@v1`. No repo keeps a copy.
9. A release publishes the files that CI built and attested on the tagged commit. It does not build again.

## From a pull request to a release

```mermaid
flowchart TD
  PR[Pull request] --> Fast["Fast checks: format, lint, docs, zizmor, secrets, CLA"]
  PR --> Slow["Build and test matrix (advisory)"]
  Fast --> PG{pr-gate}
  Slow -. "red is visible, does not block" .-> PR
  PG -- red --> Fix[Fix and push] --> PR
  PG -- green --> Main[Merge to main]
  Main --> Full["Full CI on this commit: fast checks and every OS"]
  Full --> RG{release-gate}
  RG -- red --> Issue["Open or update the issue: main is red"]
  Issue --> Fix
  RG -- green --> Ready["Commit can be released. Close the issue"]
  Ready --> Rel[Release flow]
```

## What happens when a job fails

```mermaid
flowchart TD
  F[A job did not pass] --> Q1{Did a build, lint or test step fail?}
  Q1 -- yes --> Red["Stays red. No rerun"]
  Q1 -- no --> Q2{Did a newer commit replace this run?}
  Q2 -- yes --> Leave[Leave it]
  Q2 -- no --> Q5{Is the pull request closed?}
  Q5 -- yes --> Leave
  Q5 -- no --> Q3{Fewer than 3 attempts?}
  Q3 -- yes --> Rerun["Rerun the failed jobs (ci/rerun)"] --> F2[Job ends] --> Q4{Passed?}
  Q4 -- yes --> Green[Green]
  Q4 -- no --> F
  Q3 -- no --> Red
  Red --> M{On main?}
  M -- yes --> Issue[Issue: main is red]
  M -- no --> Author[The author fixes it]
```

A failed download is retried inside its step first.

## Release

A version is a candidate when its crate version has no published release. `ci/candidate` says so, and a caller passes the answer to `rust-test.yml` and `rust-build.yml`. A candidate commit on main runs every OS and CPU target and builds the release files once. Any other commit runs Linux x86_64 only and builds nothing.

```mermaid
sequenceDiagram
  participant CI as Full CI on main
  participant R as Release workflow
  participant G as GitHub tag ruleset
  participant P as GitHub release
  participant K as Package repos
  CI->>CI: candidate build, attest, release-gate green on commit X
  CI->>R: ci/await-check sees it, or a person starts the release
  R->>G: create tag vX.Y.Z on commit X
  alt release-gate is missing, running or red
    G-->>R: refused (422), nothing is published
  else release-gate is green
    G-->>R: tag created
    R->>R: release/promote downloads the CI files and verifies every attestation
    R->>P: release/publish makes a draft, uploads the files and SHA256SUMS
    R->>R: attest the files
    R->>P: release/publish publishes the draft
    R->>K: release/packages opens the tap, Nix and marketplace pull requests with auto merge
  end
```

What each step does:

- `release/promote` finds the `ci` run of the tag commit whose `release-gate` passed. It downloads the artifact of every target in the list and fails when one is missing. It checks each file with `gh attestation verify`, against the signer workflow `rust-build.yml`, the ref `refs/heads/main` and the tag commit. It runs `--version` of the Linux x86_64 binary only, because `rust-build.yml` already ran the others on their own runners. When the artifacts have expired it fails with "artifacts expired, release a new version", since GitHub does not rerun old runs.
- `release/publish` in `draft` mode puts the files and `SHA256SUMS` on a draft release. In `publish` mode it publishes that draft. It never touches a release that is already published.
- `release/packages` opens one pull request in a package repo and turns on auto merge. It returns without waiting, and does nothing when nothing changed or a pull request from that branch is still open.

A run that stops before publish leaves a draft. Rerun the failed jobs and it continues. A release of `workflows` itself has no build step, so it tags and then moves `v1`.

## Moving v1

Every repo of the organisation calls the shared parts at `@v1`, so moving `v1` is what ships a change to all of them. `release.yml` in `workflows` does it after each release through `move-major.yml` and `ci/move-major`, using the App token, because the tag ruleset lets only the App move a tag.

- `v1` moves only forward, and only for a `1.x.y` release. A `2.0.0` release or a lower version leaves it alone.
- It moves only when the release tag is on the commit that `release.yml` ran for.
- `v1` is created the first time it is missing.
- To go back after a bad release, run the `release` workflow by hand with the older tag. That sets `allow-back`. Then revert the bad change before the next merge, or the next release moves `v1` forward onto it again.
- A repo outside the organisation pins a full commit SHA instead of `v1`.

## Shared parts

```mermaid
flowchart LR
  subgraph W["AmplifiedEngineer/workflows (tag v1)"]
    WF["Workflows: fast-checks, rust-test, rust-build, node-test, osv-scan, housekeeping, zizmor"]
    A["Actions: changes, candidate, gate, await-check, rerun, main-status, cancel-closed, move-major, rust-check"]
    RL["Release actions: promote, publish, packages"]
    J["Rulesets: main.json, release.json"]
    D["Weekly drift check: rulesets, copies, pins, pr-gate"]
  end
  WF -- "@v1" --> Repos[Every repo]
  A -- "@v1" --> Repos
  RL -- "@v1" --> Repos
  J -- apply.sh --> Rules[Live rulesets]
  D -- "compares with the JSON and the workflow files, opens an issue" --> Rules
  D -- "reads" --> Repos
  Dep["Dependabot"] -. "ignores workflows, v1 moves by itself" .-> Repos
```

| Part | Job |
|---|---|
| `fast-checks.yml` | Format, license headers, secret scan, `cargo deny` and zizmor |
| `rust-test.yml` | Clippy and tests on Linux, or on every OS and CPU for a candidate |
| `rust-build.yml` | One attested release build per target |
| `node-test.yml` | `npm ci` and the caller's checks |
| `osv-scan.yml`, `zizmor.yml` | Known vulnerabilities, workflow audit |
| `housekeeping.yml` | Reruns, the "main is red" issue, cancelling closed pull requests |
| `ci/candidate` | Says whether the version has no published release |
| `ci/changes` | Skips tests for a docs only or version only pull request |

A caller keeps the job names `pr-gate` and `release-gate`. Its `zizmor.yml` policy allows the `AmplifiedEngineer/*` pins by ref and requires a hash pin for every other action. Its `dependabot.yml` ignores `AmplifiedEngineer/workflows*`.

The weekly drift check reads every public repo. Besides the rulesets it reports:

- a pin of `AmplifiedEngineer/workflows` that is not `@v1` or a full SHA,
- a workflow file that uses a local copy of a workflow or action that now lives in `workflows`,
- a `pr-gate` that needs a macOS or Windows job,
- a repo where no workflow calls `fast-checks.yml` (or a local `betterleaks.yml`), so betterleaks and zizmor do not run,
- a repo with a `Cargo.toml` where no workflow calls `osv-scan.yml`.

## What can go wrong

| Failure | Defence |
|---|---|
| No macOS runner | Not required on a PR, not started in the merge queue, `ci/rerun` |
| A merged PR keeps jobs in the runner queue | `pr-closed` cancels them (`ci/cancel-closed`) |
| Release with a red commit | Tag ruleset with no bypass |
| A check passes without running (playbook macOS) | `release-gate` fails on skipped work |
| A renamed job breaks a ruleset | Two fixed gate names |
| Main stays red and nobody notices | Issue on red, closed on green |
| A ruleset is emptied or changed by hand | Weekly drift check |
| Code breaks with no commit (toolchain, runner image) | Nightly full CI on main |
| The rerun workflow gets no runner | Nightly run repeats the CI |
| A flaky test | Stays red, fixed or removed. Never rerun |
| A bad or hostile action | Pinned commits for outside actions, zizmor, limited network |
| A bad release of `workflows` | Canary jobs in `workflows` run before release, and `v1` moves back by a manual run |
| A repo keeps a copy or a loose pin | Weekly drift check |
| A release ships a file CI did not build | `release/promote` verifies the attestation, signer, ref and commit |

## The two gates

`pr-gate` and `release-gate` are jobs at the end of each `ci.yml`, built on one shared action, `ci/gate`. Each lists the jobs it needs and always runs. `pr-gate` accepts a job that was skipped because only docs changed. `release-gate` accepts nothing except `success` on main. Off the default branch the same job is named `release-gate (preview)`, because a tag must never count a result that was not made on main.

The retry workflow runs after each CI run. It reruns runner failures first, and reports main as red only when nothing is left to rerun.

## Limits

- An admin can still delete the ruleset. The drift check reports it within a week. It cannot see bypass actors, which only an admin can read.
- The gates trust the workflow file on main. Anyone who can merge can change it.
- GitHub itself is a single point of failure. When it is down, nothing merges or ships.
