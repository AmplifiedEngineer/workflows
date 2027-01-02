# workflows
Reusable GitHub Actions and workflows for versioning and releasing repositories

## What this repo offers

A JavaScript action, `ci/release-action`, with three modes: `verify`, `prepare` and `release`.

A composite action, `ci/rust-check`, that runs clippy and the tests for a Rust workspace. A caller runs it from a job matrix over the OS, so every Rust repo lints and tests the same way. Pin it by commit SHA like the workflows below.

```yaml
- uses: AmplifiedEngineer/workflows/ci/rust-check@<sha> # vX.Y.Z
  with:
    save-cache: ${{ github.ref == 'refs/heads/main' }}
```

The CI standard for every repo is in [docs/ci-standard.md](docs/ci-standard.md), with charts of each flow.

Rulesets in `rulesets/`, the same for every repo:

- `main.json` protects the default branch and requires `pr-gate`.
- `release.json` protects `v*` tags and requires `release-gate`. GitHub refuses the tag until that check passed on the commit. Nobody can bypass it.

Apply one with `rulesets/apply.sh <owner/repo> rulesets/<file>.json`. The script creates the ruleset or updates it by name. It keeps the repo's own bypass actors, unless the file sets `bypass_actors`. A rule only one repo needs goes in a second ruleset in that repo. Organization rulesets need a paid plan, so each repo gets its own copy. `rulesets/drift.sh <owner>` compares every public repo with these files. It also reports a pin of this repo that is not `@v1` or a full SHA, a workflow that uses a local copy of a shared workflow or action, a `pr-gate` that needs a macOS or Windows job, a repo where no workflow calls `fast-checks.yml`, and a repo with a `Cargo.toml` where no workflow calls `osv-scan.yml`. The `ruleset-drift` workflow runs it each week and keeps one open issue while something differs.

A composite action, `ci/gate`, that fails unless every job it needs succeeded. Add two gate jobs at the end of `ci.yml`:

```yaml
  pr-gate:
    name: pr-gate
    if: always()
    needs: [changes, fmt, deny, docs, zizmor] # the fast jobs
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions: {}
    steps:
      - uses: AmplifiedEngineer/workflows/ci/gate@<sha> # vX.Y.Z
        with:
          needs: ${{ toJSON(needs) }}
          allow-skipped: "true"

  release-gate:
    name: ${{ github.ref == 'refs/heads/main' && 'release-gate' || 'release-gate (preview)' }}
    if: always()
    needs: [changes, fmt, deny, docs, zizmor, test] # every job
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions: {}
    steps:
      - uses: AmplifiedEngineer/workflows/ci/gate@<sha> # vX.Y.Z
        with:
          needs: ${{ toJSON(needs) }}
          allow-skipped: ${{ github.ref != 'refs/heads/main' }}
```

Keep `if: always()`. Without it a failed job skips the gate, and GitHub counts a skipped check as passed.

Shared jobs are reusable workflows. A caller lists each one in its `pr-gate` and `release-gate` jobs:

| Workflow | What it runs |
|---|---|
| `fast-checks.yml` | `cargo fmt`, `cargo deny`, license headers, secret scan and `zizmor`. Set `rust: false` in a repo with no crate. |
| `osv-scan.yml` | Known vulnerabilities in the locked dependencies. |
| `rust-test.yml` | Clippy and tests on Linux. With `candidate: true`, every OS and CPU. |
| `rust-build.yml` | One release build per target, attested and uploaded. |
| `node-test.yml` | `npm ci` and the caller's checks. |
| `housekeeping.yml` | Reruns, the "main is red" issue and cancelling the runs of a closed pull request. |

From `v1.0.0` on, the repos of this organisation call these at `@v1`. Callers outside it pin a commit SHA, as the examples below do. After a `1.x.y` release, `release.yml` moves `v1` to it with `ci/move-major`. To go back after a bad release, run the `release` workflow by hand with the older tag, then revert the bad change before the next merge, or that release moves `v1` forward onto it again. If a later run cancels the queued rollback, start it again.

`ci/candidate` says whether the crate version has no published release. A caller passes its output to `rust-test.yml`, which then runs every OS and CPU, and to `rust-build.yml`, which builds only when it is `true` on a push to main.

A repo released by a hand pushed tag does not build twice. The build of the candidate commit on main is the one that ships:

1. The tag ruleset refuses the tag until `release-gate` passed on the commit.
2. `release/promote` finds the `ci` run of the tagged commit whose `release-gate` passed, downloads the build of every target and verifies each attestation. A target that is missing, a wrong signer or an expired artifact fails the job.
3. `release/publish` in `draft` mode puts the files and `SHA256SUMS` on a draft release. The caller attests the files, and `release/publish` in `publish` mode publishes the draft. It never touches a release that is already published.
4. `release/packages` opens one pull request in a package repo (tap, Nix or marketplace) with auto-merge and does not wait for it.

The steps are in [docs/ci-standard.md](docs/ci-standard.md).

A composite action, `ci/changes`, that says whether a pull request needs a build. A caller runs it in a `changes` job and gates its build and test jobs on `needs.changes.outputs.run == 'true'`. It reports false for a docs-only pull request. It also reports false when the only other change is the version of your own crates in `Cargo.toml` and `Cargo.lock`, as in a release pull request. A skipped job still satisfies a required check, so these pull requests skip the build and merge. A path filter on the workflow itself leaves the required check pending, so do not use one for a required check. Other events always report true, and so does any failed check.

Two composite actions that run after CI. `ci/rerun` reruns the failed jobs of a run when no runner picked up a job, a setup step broke or a job timed out. It allows three attempts in total. A run where a build, lint or test step failed is never repeated and stays red. `ci/main-status` keeps one open issue while CI is red on the default branch and closes it when CI is green. Copy this caller to `.github/workflows/ci-retry.yml` and list your CI workflows:

```yaml
name: ci-retry

on:
  workflow_run: # zizmor: ignore[dangerous-triggers] checks out nothing and runs no code from the run it follows
    workflows: [ci]
    types: [completed]

permissions: {}

concurrency:
  group: ci-retry-${{ github.event.workflow_run.id }}
  cancel-in-progress: false

jobs:
  after-ci:
    name: after ci
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      actions: write # reruns the failed jobs
      issues: write # keeps the "main is red" issue
    steps:
      - id: rerun
        uses: AmplifiedEngineer/workflows/ci/rerun@<sha> # vX.Y.Z
      - uses: AmplifiedEngineer/workflows/ci/main-status@<sha> # vX.Y.Z
        with:
          reran: ${{ steps.rerun.outputs.reran }}
```

A composite action, `ci/cancel-closed`, that cancels the queued and running jobs of a pull request once it is merged or closed. GitHub leaves them in the queue otherwise, where they hold macOS runners. It never touches a run on main, a run of another open pull request, or a run that the closing started. A pull request from a fork is skipped, because its token cannot cancel runs. Copy this caller to `.github/workflows/pr-closed.yml`:

```yaml
name: pr-closed

on:
  pull_request:
    types: [closed]

permissions: {}

concurrency:
  group: pr-closed-${{ github.event.pull_request.number }}
  cancel-in-progress: false

jobs:
  cancel-runs:
    name: cancel runs
    # The token of a pull request from a fork cannot cancel runs.
    if: github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      actions: write # cancels the runs
    steps:
      - uses: AmplifiedEngineer/workflows/ci/cancel-closed@<sha> # vX.Y.Z
```

Do not check out the repo in this workflow. It holds a write token, and the run it follows can come from a pull request.

A composite action, `ci/await-check`, that waits until `release-gate` passed on a commit. A repo that releases on its own after a merge calls it before the release job, because GitHub refuses the tag until then. A person who starts a release by hand does not need it.

```yaml
  await-gate:
    name: await release-gate
    if: github.event_name == 'push'
    runs-on: ubuntu-latest
    timeout-minutes: 65
    permissions: {}
    concurrency:
      group: await-gate-${{ github.sha }}
      cancel-in-progress: false
    steps:
      - uses: AmplifiedEngineer/workflows/ci/await-check@<sha> # vX.Y.Z

  release:
    needs: await-gate
    if: ${{ !failure() && !cancelled() }} # still runs when await-gate is skipped
```

A reusable workflow, `zizmor.yml`, that scans the GitHub Actions files of a repo with zizmor at the `auditor` level. Any finding fails the job. Fix the cause of a finding. When there is no safe fix, ignore it on its own line with `# zizmor: ignore[<rule>] <reason>`. Call it from a job in `ci.yml` and list that job in both gates:

```yaml
  zizmor:
    name: zizmor
    permissions:
      contents: read
    uses: AmplifiedEngineer/workflows/.github/workflows/zizmor.yml@<sha> # vX.Y.Z
```

Two reusable workflows that call the release action. Pick one type for your repo and copy one caller file.

- `release-continuous.yml`: every merged pull request is released. The pull request title sets the version bump.
- `release-manual.yml`: a maintainer dispatches `prepare`, which opens or updates a release pull request. Merging that pull request releases.

Both workflows run on GitHub-hosted runners, or on a self-hosted runner version 2.336.0 or newer. They refer to the action with the `$/` self-repository reference, so the action always matches the workflow commit you pin.

Repos of this organisation call the shared workflows and actions at `@v1`. Any other caller pins the workflow to a full commit SHA, never to a branch or another tag. Put the release version in a trailing comment so Dependabot can update both. Replace `<sha>` and `vX.Y.Z` below with a real commit and its release.

## Version rules

The version comes from the first line of the pull request title (continuous type) or from the first lines of the commits since the latest tag (manual type, mode `auto`).

| Title | Current `0.y.z` | Current `1.y.z` and up |
|-------|-----------------|------------------------|
| `type!: x` or `type(scope)!: x` (breaking) | minor | major |
| `feat: x` or `feat(scope): x` | minor | minor |
| anything else | patch | patch |

Types are lowercase and the match is case sensitive, so `Feat: x` is a patch. An explicit `major` bump from `prepare` gives the next major at any version, for example `0.3.0` to `1.0.0`. A tag must look like `vX.Y.Z` with no leading zeros and no suffix. Other tags are ignored.

Any change to these rules ships as a minor release with notes.

## The continuous type

Copy this file to `.github/workflows/release.yml` in your repo. Replace `main` if your default branch has another name.

```yaml
name: release

on:
  pull_request:
    types: [opened, synchronize, reopened, edited]
  push:
    branches: [main]

permissions: {}

jobs:
  release:
    name: release
    permissions:
      contents: write
    uses: AmplifiedEngineer/workflows/.github/workflows/release-continuous.yml@<sha> # vX.Y.Z
```

A tag ruleset that blocks tag creation also blocks the default workflow token. Add the GitHub App as a bypass actor on that ruleset, and pass its secrets so the release job creates the tag with an App token:

```yaml
    secrets:
      app-client-id: ${{ secrets.BOT_APP_CLIENT_ID }}
      app-private-key: ${{ secrets.BOT_APP_PRIVATE_KEY }}
```

Without the secrets the job falls back to the workflow token.

This is for a repo with no manifest. Releases are tags only, and the latest tag holds the version. The first release is `v0.0.1` or `v0.1.0`, depending on the title.

For a repo with manifests, add `files`. It lists JSON files with a top-level `version`, one path per line.

```yaml
name: release

on:
  pull_request:
    types: [opened, synchronize, reopened, edited]
  push:
    branches: [main]

permissions: {}

jobs:
  release:
    name: release
    permissions:
      contents: write
    uses: AmplifiedEngineer/workflows/.github/workflows/release-continuous.yml@<sha> # vX.Y.Z
    with:
      files: |
        package.json
        .claude-plugin/plugin.json
```

To release only when some files change, add `paths`. It lists repo-relative path prefixes, one per line, such as `skills/`. A file matches when its path starts with a prefix, and a rename counts for both its old and new path. A prefix must not start with `/` or contain `..`. Empty means every change is release-worthy. On a pull request, `verify` reads the changed files and, when none match, passes with a notice and needs no version. GitHub lists at most 3000 files for a pull request, so a longer list fails rather than guess. On a push, `release` reads the pushed commit and, when no file matches, creates no tag and no release (it still repairs a missing release for the latest tag). GitHub lists at most 300 files for a commit, so a commit with 300 files is treated as a match.

```yaml
    with:
      files: |
        package.json
      paths: |
        skills/
        package.json
```

Rules for the caller:

- The job must be named `release`. The required check name is built from it.
- The `pull_request` types must include `edited`, so a title edit runs the check again.
- Keep `permissions: {}` at the top and `contents: write` on the job. The called `release` job needs it to create the tag and the release.

Then add the required check `release / verify` to your branch ruleset.

How it works:

- On a pull request to the default branch, `verify` works out the expected version from the title. With `files`, every file must already hold that version. Without `files`, the check only confirms the title gives a version.
- On a push to the default branch, `release` creates the tag `vX.Y.Z` and a release with generated notes.
- With `files`, the first release uses the version the files hold, as long as they all agree.
- A pull request that targets another branch is not checked.

Outputs of the called workflow: `version`, `tag` and `released`.

## The manual type

Copy this file to `.github/workflows/release.yml` in your repo.

```yaml
name: release

on:
  workflow_dispatch:
    inputs:
      bump:
        description: Version bump
        type: choice
        options: [auto, patch, minor, major]
        default: auto
      dry-run:
        description: Report what would change without writing
        type: boolean
        default: false
  push:
    branches: [main]

permissions: {}

jobs:
  release:
    name: release
    permissions:
      contents: write
    uses: AmplifiedEngineer/workflows/.github/workflows/release-manual.yml@<sha> # vX.Y.Z
    with:
      files: |
        package.json
      bump: ${{ inputs.bump || 'auto' }}
      dry-run: ${{ inputs.dry-run == true }}
    secrets:
      app-client-id: ${{ secrets.RELEASE_APP_CLIENT_ID }}
      app-private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

Inside one organisation you can write `secrets: inherit` instead of naming the two secrets.

The caller passes these inputs: `files` (required, at least one file), `bump` (`auto`, `patch`, `minor` or `major`, default `auto`) and `dry-run` (default `false`). Use `files` to name the manifests the release pull request updates. It also accepts the optional `paths` input described in the continuous type, which gates only the `release` job on a push. `prepare` ignores it.

Set it up once:

1. Create a GitHub App with repository permissions Contents (read and write) and Pull requests (read and write). Install it on the repo.
2. Store the App client ID and private key as secrets. Put them in an environment limited to the default branch.
3. If a branch rule covers `release/*`, let the App push to it.
4. The repo needs one release tag first. Merge to the default branch to release the manifest version, then dispatch.

How it works:

- Dispatch from the default branch. `prepare` works out the next version from the commits since the latest tag, rewrites the `version` in each file and opens or updates a pull request titled `chore(release): vX.Y.Z`. A dry run only reports.
- Merging that pull request is a push to the default branch, so `release` tags it and creates the release.
- The release pull request uses the fixed branch `release/next`. The App force-updates it on every dispatch, so commits pushed there by hand are lost.
- If the default branch moves while the release pull request is open, dispatch `prepare` again. Do not use "update branch".
- The manual type has no `verify` job. Its required checks are your repo's own.
- Every file must hold the same version. A file above the latest tag fails with a message to let the release job finish first.

Outputs of the called workflow: `version`, `tag` and `released`.

## Action modes

The workflows call the action for you. These are its inputs and outputs, in case you call it from your own workflow.

| Input | Default | Meaning |
|-------|---------|---------|
| `mode` | none, required | `verify`, `prepare` or `release` |
| `token` | `github.token` | Token for the GitHub API calls |
| `files` | empty | JSON files with a top-level `version`, one path per line |
| `paths` | empty | Path prefixes that make a change release-worthy, one per line. Empty means every change. Used by `verify` and `release`, ignored by `prepare` |
| `bump` | `auto` | `auto`, `patch`, `minor` or `major` (used by `prepare`) |
| `dry-run` | `false` | `true` or `false` only. Any other value fails |

| Mode | Runs on | What it does | Outputs |
|------|---------|--------------|---------|
| `verify` | `pull_request` | Checks the pull request title against the latest tag and the files | `version`, `tag` |
| `prepare` | `workflow_dispatch` | Opens or updates the release pull request on `release/next`. Needs files and an existing tag | `version`, `tag`, `pull-request` |
| `release` | `push` to the default branch | Creates the tag and the release | `version`, `tag`, `released` |

`version` has no leading `v`. `tag` has one. `released` is `true` when this run created the tag or the release. `pull-request` is the pull request URL, and empty on a dry run.

## Notes

- A tag ruleset must let the token create `v*` tags.
- Tags and releases made with `GITHUB_TOKEN` start no other workflows. To build or publish, chain a job on the `tag` and `released` outputs of the called workflow, for example `needs: release` and `if: needs.release.outputs.released == 'true'`.
- A tag-only continuous repo needs squash merges, so `verify` and `release` read the same title.
- A continuous repo with `files` needs the required-check setting "Require branches to be up to date before merging". Without it, two pull requests can claim one version.
- Queued runs can skip a version. GitHub keeps one pending run per concurrency group. In the continuous type with `files`, a dropped run leaves its manifest version without a tag, and the next run tags its own version. In the manual type, a dropped run tags the next run's commit, and a maintainer can move the tag by hand.
- `release` first repairs a missing release. If the latest tag has no release and sits on the pushed commit or one of its ancestors, the run creates that release. This includes a tag pushed by hand.
- The organisation Actions policy must allow `AmplifiedEngineer/workflows` and the actions it uses.
- The `$/` reference needs GitHub-hosted runners, or a runner version 2.336.0 or newer.
- A pull request from a fork gets a read-only token. Check that the caller still starts on your fork pull requests.

## Keep the pin current

Add this to `.github/dependabot.yml`. Dependabot updates the SHA and the version comment together. The cooldown makes it wait 7 days after a release before it proposes the update.

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
    cooldown:
      default-days: 7
```

## How this repo checks and releases itself

- The `check` job in `.github/workflows/check.yml` runs on every pull request and push to main. It runs `node --test`, actionlint and zizmor.
- `.github/workflows/release.yml` is this repo's own caller of `release-continuous.yml`, with no `files`. Every merge is tagged.
- `.github/workflows/release-manual-dry-run.yml` is a dispatch-only caller of `release-manual.yml` with `dry-run: true` and a fixture manifest. Run it to see what `prepare` would do.
