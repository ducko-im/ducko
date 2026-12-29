---
name: release
description: "Cut a Ducko release: update CHANGELOG.md on main, then push the X.Y.Z tag that triggers the release.yml CI workflow (build, sign, notarize, DMG, Sparkle appcast, GitHub Release). Use when the user asks to \"cut a release\", \"publish a new version\", \"prepare a release\", \"tag a release\", or \"ship it\"."
---

# Release

Cut a release straight from `main`: update the changelog, then push an `X.Y.Z` tag. CI does the build — the tag triggers `.github/workflows/release.yml`, which builds, signs, notarizes, packages a DMG, regenerates the Sparkle appcast, publishes a GitHub Release whose body comes from `CHANGELOG.md`, asks ducko.im to rebuild, and updates the Homebrew cask in `ducko-im/homebrew-tap`. The signing, Sparkle, site rebuild and Homebrew tap secrets are already configured in CI. Published builds come from GitHub Actions, except in the manual fallback under Notes. The local release build in Step 5 only checks that the release configuration compiles.

There is no version file to bump — the marketing version comes from the tag, and `CHANGELOG.md` is the only prep artifact (`version.env` holds names, not the version; the build number is the commit count).

## Step 1: Update WebRTC and the dependencies

Make sure `main` is clean and current (`git checkout main && git pull origin main`). Then check whether the WebRTC build that `Package.swift` pins lacks patches from Google, since no package update moves that pin:

```bash
version=$(sed -nE 's|.*/webrtc-build/releases/download/([^/]+)/.*|\1|p' Package.swift)
eval "$(curl -fsS "https://raw.githubusercontent.com/ducko-im/webrtc-build/${version:?}/versions.env")"
echo "pinned: M$WEBRTC_MILESTONE $WEBRTC_COMMIT"
echo "newest: $(git ls-remote https://webrtc.googlesource.com/src.git "refs/$WEBRTC_BRANCH" | cut -f1)"
curl -fsS 'https://chromiumdash.appspot.com/fetch_milestones?only_branched=true&num=10' | jq -r '.[] | "M\(.milestone) \(.webrtc_branch) \(.schedule_phase)"'
```

When a commit is blank or the milestone list is empty, the check itself failed, so find the cause before judging the build. The build is behind when the two commits differ, and the newest commit then replaces it. It is also behind when its milestone's phase is `null` or the list lacks it, because Google no longer patches that milestone. In that case, the milestone in phase `stable` replaces it.

Then use `AskUserQuestion` to offer updating the dependencies before the release, since the version and the changelog in the next steps are built from what is on `main`:

- **Update WebRTC first** — only when the build is behind, naming what it lacks: follow "Updates" in `Resources/ThirdPartyLicenses/README.md`, then commit the result and push `main`
- **Update dependencies first** — run the `/turbo:update-dependencies` skill on `main`, then commit the result and push `main`
- **Release as is** — keep the current versions

When the update changed files and its checks passed, commit them as `Update WebRTC to <version>`, or as `Update Swift dependencies` naming each major upgrade and held version, and push `main`. Then watch the `ci.yml` run on that commit with `gh run watch <run-id> --exit-status` before Step 2, since a later push to `main` cancels it, and fix forward on `main` when it fails. When the update's checks still fail, use `AskUserQuestion` to offer discarding the update (`git restore .`, and deleting the files it added) and releasing as is, or ending the release here.

After an update that changed nothing or whose CI run passed, ask which update to make again, without the one just made. **Skip** this when no update is left to offer.

## Step 2: Determine the version

If the user did not give one, infer the next `X.Y.Z` from the latest tag and propose a patch/minor/major bump, then confirm:

```bash
git tag --sort=-v:refname | head -1
```

## Step 3: Update the changelog

`CHANGELOG.md` keeps a running `## [Unreleased]` section, so a release completes that section and then promotes it to a version heading.

**Scope: user-facing only, framed as a net delta.** `CHANGELOG.md` becomes the GitHub Release notes and the Sparkle update notes, so it must describe only what a user experiences between releases. Before promoting, review every `[Unreleased]` entry and:

- **Drop non-user changes.** CI, scripts, skills, tests, and refactors don't ship to users. `DuckoCLI`-only changes belong only when the CLI is part of what the release ships.
- **State the net delta from the last released version, not the development history.** The `[Unreleased]` section accumulates commit-by-commit, so it collects entries that only make sense relative to an intermediate unreleased build (e.g. "no longer does X" / "removed the Y glitch" where X or the Y bug never shipped). Rewrite or drop those so each entry reads as a change the previous release's users will actually notice.
- **Check each entry's subject against the last tag, don't just scan the phrasing.** A positively-phrased entry hides the same trap: a fix for a feature that arrived in this same cycle reads like something users would notice, but nobody on the previous release ever hit that bug. For every entry, confirm the thing it changes or fixes existed at the last tag — `git show <last-tag>:<path>`, plus `git log --follow -- <path>` when the file moved. When it did not, fold the entry into whatever introduced the feature, or drop it. One entry per net user-visible change, not one per commit.
- **Describe the experience, not the mechanism.** "Rooms remember their bookmark autojoin flag" is what a user sees; the stanza or storage detail belongs in the commit, not the release notes.
- **One short line per change.** Write each entry as one imperative line of about 6–18 words naming the user-visible outcome. Add the XEP number where one applies as a trailing ` (XEP-NNNN)`, then the resolved issue as ` ([#N](https://github.com/ducko-im/ducko/issues/N))`. No second sentence, and never another client's limitation. Compare the length with the latest released section.

1. **Complete `[Unreleased]` via `/update-changelog`.** Run it to capture anything missing, then double-check completeness against `git log <last-tag>..HEAD --oneline` — that range always includes the prior `Update appcast.xml for <last>` commit (CI pushes it to `main` after the tag) as noise, and real changes can land *after* it, so don't stop scanning there.
2. **Promote** by inserting the version heading (`## [X.Y.Z] - YYYY-MM-DD`, today's date) under the kept-empty `## [Unreleased]` heading so the accumulated entries fall under the new version, add the `[X.Y.Z]: https://github.com/ducko-im/ducko/compare/<last-tag>...X.Y.Z` link reference (`.../releases/tag/X.Y.Z` for the first release), and repoint `[Unreleased]` to `compare/X.Y.Z...HEAD` (mirror the previous `Prepare release X.Y.Z` commit's changelog diff). `release.yml` extracts this version section as the GitHub Release notes and embeds it in the appcast.

## Step 4: Commit and push to main

```bash
git add CHANGELOG.md
git commit -m "Prepare release X.Y.Z"
git push origin main
```

The tag must land on a `main` commit: `release.yml` signs only commits reachable from `origin/main`, and it reads `CHANGELOG.md` at the tagged commit.

## Step 5: Build release and run the integration suites on the candidate

Both checks must test the commit that will be tagged, but they build the working tree, uncommitted files included. So first check that `git status --porcelain` prints nothing, then record `git rev-parse HEAD` as the release candidate. Run both checks outside the sandbox.

Build the release configuration, since `ci.yml` only builds debug and a release-only break could otherwise first show up after the tag is pushed:

```bash
swift build -c release
```

When it fails, fix the cause on `main`, push, and run this step again on the new commit. `release.yml` would fail on the same break, so don't tag past it.

Once it passes, run the live suites against every Lume VM test server, Openfire included, so an interop regression is caught before it ships:

```bash
zsh Skills/lume-vm/scripts/vm.sh itest --server all
```

When they fail, rerun only the suites with a failure, which starts from freshly reset accounts:

```bash
zsh Skills/lume-vm/scripts/vm.sh itest --server all --filter '<SuiteA>|<SuiteB>'
```

Then name the failing tests and what the rerun showed for each, and use `AskUserQuestion` to offer, even when the rerun passed:

- **Fix forward first** — fix the failure on `main`, push, and run this step again on the new commit
- **Release anyway** — continue with the recorded candidate despite the failure

Step 6 tags exactly the recorded candidate. When a fix adds a commit, whether here or in Step 6, run this step again on that commit before tagging it.

## Step 6: Tag and trigger the release

Dispatch a dry run and wait for it to pass before tagging when the signing or packaging inputs changed since the last tag:

```bash
git diff --stat <last-tag>..HEAD -- Package.swift Package.resolved Resources/Entitlements.plist Scripts/package_app.sh Scripts/create_dmg.sh Scripts/release.sh Scripts/release_notes.sh Scripts/generate_appcast.sh .github/workflows/release.yml
```

**Skip** the dry run when that diff is empty. It is the only check that signs, notarizes, and staples the real arm64 build, since CI's release smoke test stubs those tools:

```bash
gh workflow run release.yml --ref main -f version=X.Y.Z -f dry_run=true
gh run list --workflow release.yml --limit 1   # run ID, when the dispatch prints no URL
gh run watch <run-id> --exit-status
```

If the dry run fails, fix the cause on `main`, push, run Step 5 on the fix, and dispatch again. Tag only after a dry run passes. A passing dry run uploads its artifacts for inspection.

Before tagging, wait for `ci.yml` to pass on the candidate too, since a published version cannot be taken back:

```bash
gh run list --workflow ci.yml --commit <candidate>   # needs the full commit hash
gh run watch <run-id> --exit-status
```

When a later push to `main` cancelled that run, rerun it with `gh run rerun <run-id>`. Wait for the newer commit's run to finish first, since a rerun on `main` can cancel it in turn.

When a job failed there, find out whether the app is at fault, name the failure, and use `AskUserQuestion` to offer:

- **Rerun CI** — only when the app is not at fault: rerun the failed job on the same commit and tag once it passes. When a test was at fault, fix it on `main` after the release
- **Fix forward first** — fix the failure on `main`, push, and run Step 5 again on the new commit
- **Release anyway** — tag the recorded candidate despite the failure

In any run of this skill, a job that never gets a runner shows as `cancelled` after about 15 minutes, with the annotation "The job was not acquired by Runner of type hosted even after multiple attempts" in plain `gh run view <run-id>`. None of its steps ran, so rerun it with `gh run rerun <run-id> --failed` without asking, for the release run of a pushed tag as well. Once the Release is published, rerun only that job, as Step 7 describes. After six attempts without a runner, use `AskUserQuestion` to offer going on with the reruns or releasing by hand with [references/local-release.md](references/local-release.md).

Tag the candidate Step 5 recorded (the changelog commit, or a later fix) and push the tag — this is what starts the release:

```bash
git tag -a X.Y.Z -m "X.Y.Z" <candidate>
git push origin X.Y.Z
```

`release.yml` then builds, signs, notarizes, generates the appcast, creates the `X.Y.Z` GitHub Release (notes from the changelog section), commits the updated `appcast.xml` back to `main`, and asks ducko.im to rebuild for the new version. Its separate `Update Homebrew cask` job then writes the version and the zip's SHA-256 from the Release's `checksums.txt` into `Casks/ducko.rb` in `ducko-im/homebrew-tap`.

## Step 7: Finish

```bash
git pull origin main    # pick up the appcast commit CI pushed
gh release view X.Y.Z   # verify the Release and its assets
gh run list --commit "$(git rev-parse X.Y.Z^{commit})"   # every workflow on the tagged commit
```

Report the release as done only once every run on the tagged commit has passed, waiting on an unfinished one with `gh run watch <run-id> --exit-status`. The one exception is a CI failure the user chose to release despite: name it in the report and fix it on `main`.

When only the `Rebuild ducko.im` step failed, the release is already published, so don't re-run the release. That step authenticates with `SITE_DISPATCH_TOKEN`, a fine-grained token with Actions: Read and write on `ducko-im/ducko-im.github.io`. When it has expired, first have the user renew it and set it with `gh secret set SITE_DISPATCH_TOKEN --env release`. Whatever the cause, ask for the rebuild by hand:

```bash
gh workflow run deploy.yml -R ducko-im/ducko-im.github.io --ref main -f version=X.Y.Z
```

Without that, the site picks up the release on its next daily build.

The `Update Homebrew cask` job runs once the Release is published, even when a later release step failed, but not when the run was cancelled. When the job failed, re-run it alone (`gh run rerun <run-id> --job <job-id>`, with the job ID from `gh run view <run-id>`). Never re-run the whole release: the Release already exists, so its publish step fails. A re-run is safe after a newer release, because the job leaves a cask that already holds a newer version alone. When a cancelled run had already published the Release, bump the cask by hand, unless the tap already holds a newer version. A dry run, or a run that failed before publishing, needs no cask change.

To bump the cask by hand, set `version` in `Casks/ducko.rb` to `X.Y.Z` and `sha256` to the hash on the `Ducko-X.Y.Z.zip` line of the Release's `checksums.txt`, then push to the tap's `main`.

## Notes

- The release secrets live in the `release` environment, which admits only workflow runs on `main` or a version tag. Always set them with `--env release`: a repository secret would be readable by a workflow on any branch.
- The `Update Homebrew cask` job pushes with `HOMEBREW_TAP_DEPLOY_KEY`, the private half of a deploy key with write access to `ducko-im/homebrew-tap` only. When the key is gone, generate a new ed25519 pair. Add the public half with `gh repo deploy-key add <file>.pub --repo ducko-im/homebrew-tap --allow-write`, set the secret with `gh secret set HOMEBREW_TAP_DEPLOY_KEY --env release < <file>`, and delete both files.
- To check `Casks/ducko.rb` with `brew audit` or `brew livecheck`, such as after a hand bump, first run `brew trust --cask ducko-im/tap/ducko` unless the cask is installed. Homebrew trusts a non-official tap's casks one at a time, so `brew tap ducko-im/tap` trusts none of them and `brew install ducko-im/tap/ducko` trusts only that cask. Afterwards undo only what the check added: `brew untrust --cask ducko-im/tap/ducko` if you trusted it, and `brew untap ducko-im/tap` if you tapped it. Ignore the notability failure from `brew audit --new`, because that rule is for Homebrew's official repository. Leave `verified:` off the cask's `url`, since Homebrew deprecated it.
- Reserve each `X.Y.Z` for one set of artifacts — re-tagging a published version reuses the Release and appcast URLs for different content.
- The Sparkle EdDSA private key lives in the login Keychain under `generate_keys --account ducko` and is backed up in 1Password. `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account ducko -p` must print the `SUPublicEDKey` in `Scripts/package_app.sh`. GitHub cannot show the `SPARKLE_PRIVATE_KEY` secret, so when its contents are in doubt, re-set it from that key (`generate_keys --account ducko -x <file>`, then `gh secret set SPARKLE_PRIVATE_KEY --env release < <file>` and delete the file) rather than generating a new pair. A private key that does not match stops the release at its appcast step, before anything is published.
- To try a change to `Scripts/generate_appcast.sh` without the real key, run it with `MARKETING_VERSION=X.Y.Z` in a throwaway clone. Copy your uncommitted script changes into the clone, since it holds only committed files. Add a published `Ducko-X.Y.Z.zip`, the `appcast.xml` from before that release, and a link to this checkout's `.build/artifacts`. Pass the script a file with the output of `openssl rand -base64 32` as the key, and run it outside the Bash sandbox. The entry is then complete except for its signature, so the script ends with "Missing signature" by design. Afterwards delete the folder it added to `~/Library/Caches/Sparkle_generate_appcast`. To see the feed in the update window, follow the `/ducko-ui` skill's "Sparkle update check test".
- If CI is unavailable, see [references/local-release.md](references/local-release.md) for the manual release procedure.
- When a published version's changelog section changes, update its GitHub Release body to match. First check that `gh release view <tag> --json body --jq .body` still equals the old section, then run `gh release edit <tag> --notes-file <file>`, where the file holds the output of `Scripts/release_notes.sh X.Y.Z`. If the version has a `<description>` in `appcast.xml`, put the same text there too, since Sparkle shows it in the update window. Commit an edit that touches only `CHANGELOG.md` and `appcast.xml` with `[ci skip]` in the subject, but never a commit that will be tagged, such as `Prepare release X.Y.Z` or a fix after it, since Step 6 needs `ci.yml` to run on the candidate.
