# CI standard for AmplifiedEngineer

## Rules

1. A pull request waits only for `pr-gate`: fast Linux checks, under 2 minutes.
2. Every commit on main gets the full CI. Nothing cancels it.
3. A `v*` tag needs a green `release-gate` on that commit. Nobody can bypass it.
4. A real failure stays red. Only runner, setup and timeout failures are rerun, three attempts in total.
5. `skipped`, `cancelled` and "never ran" count as failure in `release-gate`.
6. Merging or closing a pull request cancels its queued and running jobs.
7. Every repo has the same two gate names, so every repo has the same ruleset files.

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

```mermaid
sequenceDiagram
  participant CI as Full CI on main
  participant R as Release workflow
  participant G as GitHub tag ruleset
  participant P as GitHub release
  participant T as Homebrew tap and Nix
  CI->>CI: release-gate is green on commit X
  CI->>R: ci/await-check sees it, or a person starts the release
  R->>G: create tag vX.Y.Z on commit X
  alt release-gate is missing, running or red
    G-->>R: refused (422), nothing is published
  else release-gate is green
    G-->>R: tag created
    R->>P: draft release, build, attest, upload
    R->>P: check every file, then publish
    R->>P: install it the way a user does
    R->>T: update the packages
  end
```

A run that stops before publish leaves a draft. Rerun the failed jobs and it continues.

## Shared parts

```mermaid
flowchart LR
  subgraph W["AmplifiedEngineer/workflows (versioned)"]
    A["Actions: changes, rust-check, gate, await-check, rerun, main-status, cancel-closed"]
    Z[zizmor workflow]
    J["Rulesets: main.json, release.json"]
    D[Weekly drift check]
  end
  A -- "pinned by commit" --> Repos[Every repo]
  Z -- "pinned by commit" --> Repos
  J -- apply.sh --> Rules[Live rulesets]
  D -- "compares with the JSON, opens an issue" --> Rules
  Dep["Dependabot, 7 day wait"] -- "update pull request" --> Repos
```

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
| A bad or hostile action | Pinned commits, 7 day wait, zizmor, limited network |
| A bad release of `workflows` | Callers pin a commit, the update PR runs the caller's CI |

## The two gates

`pr-gate` and `release-gate` are jobs at the end of each `ci.yml`, built on one shared action, `ci/gate`. Each lists the jobs it needs and always runs. `pr-gate` accepts a job that was skipped because only docs changed. `release-gate` accepts nothing except `success` on main. Off the default branch the same job is named `release-gate (preview)`, because a tag must never count a result that was not made on main.

The retry workflow runs after each CI run. It reruns runner failures first, and reports main as red only when nothing is left to rerun.

## Limits

- An admin can still delete the ruleset. The drift check reports it within a week. It cannot see bypass actors, which only an admin can read.
- The gates trust the workflow file on main. Anyone who can merge can change it.
- GitHub itself is a single point of failure. When it is down, nothing merges or ships.
