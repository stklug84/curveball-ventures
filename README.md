# Curveball Ventures

[![Validate Jekyll Pages](https://github.com/stklug84/curveball-ventures/actions/workflows/validate-jekyll-pages.yml/badge.svg)](https://github.com/stklug84/curveball-ventures/actions/workflows/validate-jekyll-pages.yml)
[![Deploy Jekyll to GitHub Pages](https://github.com/stklug84/curveball-ventures/actions/workflows/deploy-jekyll-to-github-pages.yml/badge.svg)](https://github.com/stklug84/curveball-ventures/actions/workflows/deploy-jekyll-to-github-pages.yml)
[![Deploy per-commit preview](https://github.com/stklug84/curveball-ventures/actions/workflows/deploy-jekyll-preview-per-commit.yml/badge.svg)](https://github.com/stklug84/curveball-ventures/actions/workflows/deploy-jekyll-preview-per-commit.yml)
[![CodeQL](https://github.com/stklug84/curveball-ventures/actions/workflows/codeql.yml/badge.svg)](https://github.com/stklug84/curveball-ventures/actions/workflows/codeql.yml)

Source repository for the production website at **[curveball-ventures.com](https://curveball-ventures.com)** and the
per-commit preview site at **[curveball-ventures.info](https://curveball-ventures.info)**.

This README documents the entire deployment architecture, branching model, CI pipeline, and operational runbook. It is
intended both as onboarding material for new contributors and as a reference for the repository author.

> **Workflows are thin callers.** All build, deploy, preview, validation, PR-comment, and CodeQL logic lives in the
> central reusable workflows in [`stklug84/github-workflows`](https://github.com/stklug84/github-workflows), pinned to a
> full commit SHA with the release as a trailing comment (currently `1cfb19d…  # v4.3.0`). The repository setting
> *Require actions to be pinned to a full-length commit SHA* is on, so tag refs such as `@v4` fail at startup. The workflow
> files in this repo only declare triggers, permissions, concurrency, and inputs/secrets, then delegate via `uses:`.
> Behavioral details below describe what the reusable workflows do on this repo's behalf.

---

## Table of contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Repositories](#repositories)
- [Domains and DNS](#domains-and-dns)
- [Local repository layout](#local-repository-layout)
- [Workflows](#workflows)
  - [Production deploy (`deploy-jekyll-to-github-pages.yml`)](#production-deploy-deploy-jekyll-to-github-pagesyml)
  - [Preview deploy (`deploy-jekyll-preview-per-commit.yml`)](#preview-deploy-deploy-jekyll-preview-per-commityml)
  - [PR validation (`validate-jekyll-pages.yml`)](#pr-validation-validate-jekyll-pagesyml)
  - [PR preview comment (`pr-preview-comment.yml`)](#pr-preview-comment-pr-preview-commentyml)
  - [Code scanning (`codeql.yml`)](#code-scanning-codeqlyml)
- [Branching and PR process](#branching-and-pr-process)
- [Governance: the "Deploy productive" ruleset](#governance-the-deploy-productive-ruleset)
- [Secrets and environments](#secrets-and-environments)
- [Linters and code checks](#linters-and-code-checks)
- [Local development](#local-development)
- [Advent calendar](#advent-calendar)
- [Operational runbook](#operational-runbook)
- [Security model](#security-model)
- [FAQ and design rationale](#faq-and-design-rationale)

---

## Overview

The site is a [Jekyll](https://jekyllrb.com/) static site hosted on GitHub Pages. Two domains are served from two
separate repositories:

| Domain | Repository | Purpose | Trigger |
|---|---|---|---|
| `curveball-ventures.com` | `stklug84/curveball-ventures` (this repo) | Production website | Merge to `main` |
| `curveball-ventures.info` | `stklug84/curveball-ventures-previews` | Per-commit previews under `/<short-sha>/` | Every push, any branch |

The split exists because **GitHub Pages permits only one custom domain (`CNAME`) per repository**. Hosting both domains
from one repo is not possible without an external CDN, so the previews repo is a dedicated, write-only target for build
output.

The previews site also serves a plain top-level `index.html` that **HTTP-200 redirects** any visitor of
`curveball-ventures.info/` to `curveball-ventures.com/`. Individual previews remain reachable only by their direct URL
`curveball-ventures.info/<short-sha>/` — there is no index page listing them.

---

## Architecture

```mermaid
flowchart TD
    subgraph src["stklug84/curveball-ventures (this repo)"]
        direction TB
        srcFiles["_config.yml, _data/, index.html, advent/, assets/, CNAME"]
        wf["`.github/workflows/ — thin callers, SHA-pinned to v4.3.0:
        deploy-jekyll-to-github-pages.yml
        deploy-jekyll-preview-per-commit.yml
        validate-jekyll-pages.yml
        pr-preview-comment.yml
        codeql.yml`"]
    end

    src -- "uses: stklug84/github-workflows/…@SHA (v4.3.0)" --> reusable{{Reusable workflows}}

    reusable -->|push to main| deploy["`jekyll-deploy-pages
    build → deploy-pages
    github-pages env (approval gate)`"]
    reusable -->|push to ANY branch| preview["`jekyll-deploy-preview
    baseurl=/&lt;sha&gt;, url=…info
    build → push to previews repo
    prune to last 20`"]
    reusable -->|pull_request to main| validate["`jekyll-validate-pages
    build · html · links
    spell · yaml · actions · markdown`"]
    reusable -->|pull_request to main| comment["`misc-pr-preview-comment
    sticky PR comment`"]
    reusable -->|"pull_request + push + weekly"| codeql["`CodeQL
    actions · js/ts
    (js: assets/advent/advent.js)`"]

    deploy --> prod(["curveball-ventures.com"])
    preview --> previewsRepo["`stklug84/curveball-ventures-previews
    CNAME → curveball-ventures.info
    .nojekyll · index.html (redirect to .com)
    &lt;short-sha-1&gt;/ … &lt;short-sha-N&gt;/`"]
    previewsRepo --> info(["curveball-ventures.info/&lt;short-sha&gt;/"])
```

Every workflow file in this repo is a thin caller. The diagram's middle row names the **reusable workflows** in
`stklug84/github-workflows` that actually perform the work.

---

## Repositories

### Source repository (this one)

`stklug84/curveball-ventures`

- Holds the Jekyll source: `_config.yml`, `index.html`, `assets/`.
- Holds all GitHub Actions workflows.
- Holds linter configuration files.
- `CNAME` = `curveball-ventures.com` — production custom domain.
- Pages source: GitHub Actions (not branch-based).
- `preview/` is **git-ignored** locally; it is a local checkout of the previews repo for convenience, never committed here.

### Previews repository

`stklug84/curveball-ventures-previews`

- Pages source: `main` branch, root.
- `CNAME` = `curveball-ventures.info`.
- `.nojekyll` present at root — tells GitHub Pages to serve files verbatim without running Jekyll on them (the content
  is already-built Jekyll output).
- `index.html` at root — a minimal HTML page that meta-refreshes to `curveball-ventures.com` (still HTTP 200; the
  redirect is client-side).
- Per-commit folders: `<short-sha>/` — one directory per preview build, populated by the source repo's workflow via
  cross-repo push.
- The workflow keeps the **20 most recently committed** preview directories; older ones are pruned.

---

## Domains and DNS

| Domain | Records |
|---|---|
| `curveball-ventures.com` | Apex A records → `185.199.108.153`, `185.199.109.153`, `185.199.110.153`, `185.199.111.153` |
| `curveball-ventures.info` | Same four GitHub Pages apex A records |

Both domains terminate at GitHub Pages. The custom domain is asserted in each repository's `CNAME` file and in Pages
settings. HTTPS is provided automatically by GitHub Pages (Let's Encrypt) once DNS is validated.

---

## Local repository layout

```
.
├── _config.yml                  # Jekyll config (title + exclude; baseurl/url set at build time)
├── _data/
│   └── advent.yml               # Advent calendar settings + content of the 24 doors
├── _plugins/
│   └── advent_check.rb          # Build-time check of _data/advent.yml (fails the build on problems)
├── index.html                   # Production landing page (Jekyll-templated, dark-mode CSS)
├── advent/
│   └── index.html               # Advent calendar page (/advent/), rendered from _data/advent.yml
├── CNAME                        # curveball-ventures.com
├── assets/
│   ├── advent/                  # Advent calendar styles + behavior (advent.css, advent.js)
│   └── favicon.svg              # Hand-drawn curveball SVG icon
├── preview/                     # GIT-IGNORED — local clone of the previews repo
│   ├── .nojekyll
│   ├── CNAME                    # curveball-ventures.info
│   └── index.html               # Redirect to .com
├── Gemfile                      # Jekyll ~> 4.3 (+ webrick); used by CI and local builds alike
├── Gemfile.lock                 # Exact gem versions CI installs (Dependabot bundler updates)
├── .ruby-version                # Ruby 3.3 — read by ruby/setup-ruby in CI
├── .github/
│   ├── CODEOWNERS               # Auto-request review from @stklug84
│   ├── dependabot.yml           # Grouped weekly updates: bundler + github-actions
│   ├── pull_request_template.md # Default PR body
│   └── workflows/               # Thin callers into stklug84/github-workflows (SHA-pinned, v4.3.0)
│       ├── deploy-jekyll-to-github-pages.yml     # Production deploy
│       ├── deploy-jekyll-preview-per-commit.yml  # Per-commit preview deploy
│       ├── validate-jekyll-pages.yml             # PR build + quality checks
│       ├── pr-preview-comment.yml                # PR sticky comment with preview URL
│       └── codeql.yml                            # CodeQL code scanning (actions + js/ts)
├── .cspell.json                 # Spell-check config + allowlist
├── .cspell/
│   └── advent-words.txt         # German/Swahili words used by the advent calendar
├── .htmlvalidate.json           # HTML validator ruleset
├── .lycheeignore                # Link-checker URL exclusions
├── .markdownlint.yml            # Markdown lint rules
├── .yamllint.yml                # YAML lint rules
└── .gitignore                   # Excludes preview/, VSCodium files, etc.
```

---

## Workflows

Five workflows live in `.github/workflows/`. They are intentionally decoupled — each has a single responsibility — so
failures or changes in one do not cascade. Each is a **thin caller** that `uses:` a reusable workflow from
`stklug84/github-workflows`, pinned to a full commit SHA (currently `1cfb19d…`, release `v4.3.0`); the caller owns only
triggers, permissions, concurrency, and inputs/secrets. Dependabot's `github-actions` group proposes new pins.

### Production deploy (`deploy-jekyll-to-github-pages.yml`)

Calls `stklug84/github-workflows/.github/workflows/jekyll-deploy-pages.yml` (`v4.3.0`).

**Triggers**

- `push` to `main` (the normal case — happens automatically after a PR merge)
- `workflow_dispatch` (manual escape hatch from the Actions tab)

**Caller config**

- `permissions: contents: read, pages: write, id-token: write` — the scopes the reusable workflow needs to build and
  publish to Pages.
- `concurrency: { group: "pages", cancel-in-progress: false }`.

**What the reusable workflow does**

1. **Build job**: checkout, `ruby/setup-ruby` with the Ruby from `.ruby-version` and a Bundler cache built from this
   repo's `Gemfile.lock`, `actions/configure-pages`, then `bundle exec jekyll build` (`JEKYLL_ENV=production`) against
   the repo root → `_site/`, upload the Pages artifact. It runs repository code (`Gemfile`, gems, `_plugins/`), so it
   only gets `contents: read` and `pages: read` and checks out without persisted credentials.
2. **Deploy job**: `actions/deploy-pages` publishes the artifact under `environment: github-pages`, so the GitHub-managed
   `github-pages` environment gates the deploy. Only this job, which runs no repository code, holds `pages: write` and
   `id-token: write`.

**Why the environment matters**
The `github-pages` environment is configured (manually, in repo settings) with:

- **Required reviewer**: `@stklug84` — every production deploy pauses for explicit approval.
- **Wait timer**: 1 minute — the deploy job cannot start earlier, even once approved.
- **Deployment branches**: `main` only.

This means even an accidental merge into `main` cannot reach the live site without a deliberate human click. The
approval appears in the Actions run and as a deployment notification.

**Concurrency**
The caller declares `concurrency: { group: "pages", cancel-in-progress: false }`. Multiple in-flight production deploys
queue rather than cancel; the most recent build wins, but neither is interrupted mid-deploy.

### Preview deploy (`deploy-jekyll-preview-per-commit.yml`)

Calls `stklug84/github-workflows/.github/workflows/jekyll-deploy-preview.yml` (`v4.3.0`).

**Triggers**

- `push` to any branch (`branches: ['**']`)
- `workflow_dispatch`

**Caller config**

- `permissions: contents: read`.
- `concurrency: { group: preview-${{ github.ref }}, cancel-in-progress: false }`.
- Inputs: `previews-repo: stklug84/curveball-ventures-previews`, `preview-domain: https://curveball-ventures.info`.
- Secret: `previews-deploy-token: ${{ secrets.PREVIEWS_DEPLOY_TOKEN }}`.

**What the reusable workflow does**

Two jobs, so the token never shares a job with repository code:

- **`preview / build`** — no environment, no secret, `contents: read`:
  1. Checkout the source repo with `fetch-depth: 0`, without persisted credentials.
  2. **Override `_config.yml`** runner-locally (never committed back):
     - Add `baseurl: /<SHORT_SHA>` so all `relative_url` references in templates resolve under the subdirectory.
     - Add `url: <preview-domain>` so absolute URLs use the preview domain.
  3. Build the site → `_site/` with Bundler. The `Gemfile`, the gems and `_plugins/` run here.
  4. Upload `_site/` as the `preview-site` artifact (kept for one day).
- **`preview / preview`** — `environment: previews`, holds `PREVIEWS_DEPLOY_TOKEN`, never runs repository code:
  1. Download the `preview-site` artifact.
  2. Checkout the **previews repo** (`previews-repo` input) using the cross-repo PAT (`previews-deploy-token` secret).
  3. Stage the site under `<SHORT_SHA>/`, dropping any `.git` the artifact carries. Idempotent for re-runs of the same
     SHA.
  4. **Prune** to the newest 20 preview directories by git-commit timestamp (excluding `.git`, `CNAME`, `.nojekyll`,
     `index.html`); uncommitted dirs are treated as "now" so a fresh run is never pruned in its own run.
  5. Commit and push as `github-actions[bot]` (`Preview: <SHORT_SHA> from <branch>`). No-op if nothing changed. When
     another branch's preview pushed first, rebase and retry, up to five attempts.
  6. Write a job summary with the preview URL, branch, and commit.

**Environment binding**
The reusable workflow's publish job (`preview`) runs under `environment: previews`. The `previews` environment
(configured in this repo's settings) holds `PREVIEWS_DEPLOY_TOKEN` and explicitly allows **all branches**, without
reviewers. Workflows that do not declare the environment cannot read the PAT — but any pushed branch can declare it; see
[PAT exposure surface](#pat-exposure-surface).

**Concurrency**
`concurrency: { group: preview-${{ github.ref }}, cancel-in-progress: false }` — one preview build per branch at a time,
no cancellation of in-flight builds. Each push builds only its head commit, and GitHub keeps at most one pending run per
group (a newer push cancels the older pending one), so not every commit gets a preview. Built previews stay until pruned.

**Baseurl details**
The `baseurl` override is essential. Without it, a preview at `/abc1234/` would generate `<link
href="/assets/favicon.svg">` (resolving to the previews-repo root, returning 404). With `baseurl: /abc1234`, Jekyll's
`relative_url` filter expands it to `/abc1234/assets/favicon.svg`, which is correct.

### PR validation (`validate-jekyll-pages.yml`)

Calls `stklug84/github-workflows/.github/workflows/jekyll-validate-pages.yml` (`v4.3.0`).

**Triggers**

- `pull_request` to `main` on `[opened, synchronize, reopened]`

**Caller config**

- `permissions: contents: read`.
- `concurrency: pr-validate-${{ pr.number }}` with `cancel-in-progress: true` — new pushes to the PR branch cancel stale
  runs.
- Input: `yamllint-paths: ".github/ _config.yml _data/"` — also lints the site data, where yamllint's `key-duplicates`
  rule catches keys that YAML would otherwise silently overwrite.

**Checks (reported as `validate / <name>`)**

| Check | What it does |
|---|---|
| `build` | Builds the Jekyll site exactly as production would; uploads `_site/` artifact. |
| `html-validate` | Runs `html-validate` against `_site/**/*.html` using `.htmlvalidate.json`. |
| `link-check` | Runs `lychee` against `_site/` with caching to detect broken internal/external links. Honors `.lycheeignore`. |
| `spell-check` | Runs `cspell` (`cspell-action`) against all files except dot-files/dot-dirs, using `.cspell.json`. |
| `yaml-lint` | `yamllint -c .yamllint.yml .github/ _config.yml _data/` (this caller adds `_data/` via `yamllint-paths`). |
| `actions-lint` | `actionlint` against `.github/workflows/*.yml`. Catches workflow syntax errors and shellcheck issues in `run:` blocks. |
| `markdown-lint` | `markdownlint-cli2` against `**/*.md`. |

**Required merge gates**
As of reusable-workflow `v1.7.0` the quality checks dropped `continue-on-error`, so **every check reports a real
pass/fail status**. This repo's `Deploy productive` ruleset lists **all seven `validate / *` contexts** (plus `CodeQL`,
both `codeql / Analyze (...)` legs, `preview / preview` and `comment / comment`) as **required status checks** with a
strict up-to-date policy, so any red check **blocks the merge** (see
[Governance](#governance-the-deploy-productive-ruleset)).

### PR preview comment (`pr-preview-comment.yml`)

Calls `stklug84/github-workflows/.github/workflows/misc-pr-preview-comment.yml` (`v4.3.0`).

**Triggers**

- `pull_request` to `main` on `[opened, synchronize, reopened]`

**Caller config**

- `permissions: contents: read, pull-requests: write`.
- `concurrency: pr-preview-comment-${{ pr.number }}` with `cancel-in-progress: true`.
- Input: `preview-domain: https://curveball-ventures.info`.

**What the reusable workflow does**

1. Compute the short SHA from `github.event.pull_request.head.sha`.
2. Upsert a single **sticky** comment (`header: preview-url`) on the PR containing the deterministic preview URL
   (`<preview-domain>/<short-sha>/`), branch name, and full commit SHA.

**Why a separate workflow**
This workflow is intentionally decoupled from `deploy-jekyll-preview-per-commit.yml`. The preview URL is
**deterministic** — it is
`<short-sha>` of the PR head — so the comment can be posted immediately without waiting for the deploy to finish. The
note in the comment ("Preview may take ~30s to become available") manages user expectation. Keeping comment-and-deploy
in separate workflows means a comment-step failure does not delay deploys, and a deploy failure does not silently leave
the PR without a URL.

**Sticky comment behavior**
The `header: preview-url` key tells the action to find any prior comment with that header on the PR and update it in
place, rather than appending a new comment every push. The PR ends with exactly one preview comment, always reflecting
the latest commit.

### Code scanning (`codeql.yml`)

Calls `stklug84/github-workflows/.github/workflows/repo-codeql.yml` (`v4.3.0`). Since PR #34 it is a thin caller like the
other four; the checkout/init/analyze steps used to be hand-copied here.

**Triggers**

- `pull_request` to `main`
- `push` to `main`
- `schedule`: weekly (`cron: '45 5 * * 1'`) to pick up newly released queries.

**Caller config**

- `permissions: contents: read` at the top; the `codeql` job grants `security-events: write`, `contents: read`,
  `actions: read`.
- Input: `languages: '["actions", "javascript-typescript", "ruby"]'`. No concurrency group.

**What the reusable workflow does**

- One `Analyze (<language>)` job per entry of `languages`, reported as `codeql / Analyze (…)`:
  - `actions` analyzes the workflow files themselves (expression injection, excessive permissions, untrusted checkout,
    artifact/cache poisoning, …).
  - `javascript-typescript` analyzes the site's only script, `assets/advent/advent.js` (the
    [advent calendar](#advent-calendar)); before that it was a clean no-op.
  - `ruby` analyzes `_plugins/advent_check.rb`, which runs in every Jekyll build.
- `github/codeql-action/init` with `build-mode: none` and `queries: security-extended`, then
  `github/codeql-action/analyze`; results go to code scanning, which reports the aggregate `CodeQL` check.

CodeQL is **part of the governance ruleset** via its `code_scanning` rule (see below), so a failing analysis blocks the
production deploy path.

---

## Branching and PR process

### Branching model

- `main` — always reflects what is live on `curveball-ventures.com`. Protected by the `Deploy productive` ruleset.
- Feature branches — `feat/...`, `fix/...`, `chore/...`, `docs/...`. Created from `main`.
- Direct pushes to `main` are not allowed by the ruleset. The only way changes reach `main` is via PR + squash merge.

### Lifecycle of a change

1. **Create branch** from `main`:

   ```bash
   git checkout main
   git pull
   git checkout -b feat/landing-copy
   ```

2. **Commit and push** to the feature branch:

   ```bash
   git add .
   git commit -m "Add hero subtitle"
   git push -u origin feat/landing-copy
   ```

   On push, `deploy-jekyll-preview-per-commit.yml` fires, building the site and pushing it to
   `curveball-ventures-previews` under `/<short-sha>/`. The preview is reachable within ~30s.

3. **Open a PR** to `main`. The PR template populates the body with a reviewer checklist.
   - `validate-jekyll-pages.yml` runs the build plus all quality checks (each reporting real pass/fail status).
   - `pr-preview-comment.yml` posts a sticky comment with the preview URL.
   - CODEOWNERS auto-requests review from `@stklug84`.
4. **Review**: open the preview URL, walk through the checklist. Iterate by pushing more commits to the branch — both
   workflows re-run, and the sticky comment updates.
5. **Merge**: once the ruleset's requirements are satisfied (PR review, CodeQL/code-scanning clean, signed commits,
   linear history), **squash-merge**. The branch is auto-deleted.
6. **Deploy**: merging to `main` triggers `deploy-jekyll-to-github-pages.yml`. It builds and queues a deployment to the
   `github-pages` environment, which **pauses for approval**. The approver (you) reviews the production deploy in the
   Actions UI and clicks approve. The site goes live.

### Merge strategy

**Squash merge** is the only enabled strategy in repository settings. Each PR becomes one commit on `main`, named after
the PR title (GitHub uses the commit's own title when the PR has a single commit). Consequences:

- `main` history is linear and clean.
- The commit on `main` has a **different SHA** than the last commit on the feature branch. The `.info/<sha>/` preview
  that was reviewed remains at the feature branch's SHA; after merge a new preview is built at the squash commit's SHA.
  Both work; the URL just changes.
- Reverting a PR is a single commit revert.

### Protection on `main`

`main` is governed by the **`Deploy productive`** repository ruleset, not legacy branch-protection rules. See the
dedicated [Governance](#governance-the-deploy-productive-ruleset) section for the full rule list.

### Repo-level merge settings

In **Settings → General → Pull Requests**:

- ❌ Allow merge commits
- ✅ Allow squash merging — default commit message: GitHub's *Default message* (PR title plus the commit messages;
  a single-commit PR keeps that commit's title and message)
- ❌ Allow rebase merging
- ✅ Automatically delete head branches after merge

---

## Governance: the "Deploy productive" ruleset

`main` is protected by an **active repository ruleset** named **`Deploy productive`** (Settings → Rules → Rulesets), not
the legacy branch-protection UI. Rulesets are the current GitHub mechanism and compose better with org-level policy. The
ruleset targets the `main` branch and enforces:

This ruleset mirrors the equivalent `Deploy productive` ruleset in `stklug84/skcloud`.

| Rule | Effect |
|---|---|
| `pull_request` | Changes can only land on `main` via a pull request (code-owner review required; 0 required approvals; stale reviews dismissed on push). |
| `creation` / `deletion` | The branch cannot be recreated or deleted out-of-band. |
| `non_fast_forward` | No force-pushes / history rewrites on `main`. |
| `required_linear_history` | Merge commits are rejected — squash only (matches repo merge settings). |
| `required_signatures` | Every commit on `main` must be **signed** (verified GPG/SSH/S-MIME). |
| `required_status_checks` | All fourteen contexts below must pass (strict: branch must be up to date). |
| `required_deployments` | The **`previews`** environment deployment must succeed — every PR head must have a published preview. |
| `code_scanning` | **CodeQL** results must be clean (`high_or_higher` security alerts; `errors_and_warnings`). |
| `code_quality` | Code-quality gate must pass (severity: warnings). |

**Required status checks** (strict policy — the branch must be up to date before merge):

| Context | Source workflow |
|---|---|
| `validate / build` | `validate-jekyll-pages.yml` |
| `validate / html-validate` | `validate-jekyll-pages.yml` |
| `validate / link-check` | `validate-jekyll-pages.yml` |
| `validate / spell-check` | `validate-jekyll-pages.yml` |
| `validate / yaml-lint` | `validate-jekyll-pages.yml` |
| `validate / actions-lint` | `validate-jekyll-pages.yml` |
| `validate / markdown-lint` | `validate-jekyll-pages.yml` |
| `codeql / Analyze (actions)` | `codeql.yml` |
| `codeql / Analyze (javascript-typescript)` | `codeql.yml` |
| `codeql / Analyze (ruby)` | `codeql.yml` |
| `CodeQL` | Code scanning (aggregate of the results `codeql.yml` uploads) |
| `preview / build` | `deploy-jekyll-preview-per-commit.yml` (build job) |
| `preview / preview` | `deploy-jekyll-preview-per-commit.yml` (publish job) |
| `comment / comment` | `pr-preview-comment.yml` |

**Notes**

- The quality checks are now **hard merge gates**, not advisory. Since reusable-workflow `v1.7.0` they already report
  real pass/fail status; the ruleset now also requires them, so a red check blocks the merge.
- **`required_deployments: previews`** means each PR head must produce a successful `previews` environment deployment
  (from `deploy-jekyll-preview-per-commit.yml`). This is why the preview pipeline must run for **every** contributor —
  including **Dependabot** (see the [Dependabot](#dependabot) notes under Secrets and environments).
- **Required signatures** applies to the commits that land on `main`. Squash merges are committed and signed by GitHub,
  so feature-branch commits are not checked; signing them locally (`git config commit.gpgsign true`) is still good
  practice.

---

## Secrets and environments

### Environments

| Environment | Purpose | Branches | Reviewers | Secrets |
|---|---|---|---|---|
| `github-pages` | Production deploy to `.com` | `main` only | `@stklug84` (required), 1-minute wait timer | none (uses `GITHUB_TOKEN`) |
| `previews` | Per-commit preview deploy to `.info` | All branches | none | `PREVIEWS_DEPLOY_TOKEN` |

The `github-pages` environment is auto-created by the `actions/deploy-pages` action. Configure required reviewers and
branch restrictions manually in the UI.

The `previews` environment is created manually. It must allow **all branches** because the preview workflow runs on
every branch push by design.

### `PREVIEWS_DEPLOY_TOKEN`

A fine-grained GitHub Personal Access Token (PAT) used by the source repo's preview workflow to push build output into `stklug84/curveball-ventures-previews`.

- **Scope**: only `stklug84/curveball-ventures-previews`.
- **Permissions**: `Contents: Read and write`.
- **Expiration**: maximum 1 year. Set a calendar reminder to rotate.
- **Storage**: environment secret on the `previews` environment (not a repository-wide secret), so only jobs that
  declare `environment: previews` can read it; plus a copy in the **Dependabot** secrets store, which is not bound to an
  environment (see [Dependabot](#dependabot)).

### Why an environment secret instead of a repo secret

A repository secret is exposed to **every** workflow in the repo. An environment secret is exposed only to jobs that
declare that environment, which keeps it out of unrelated workflows. It does **not** stop a pushed branch from declaring
the environment itself, and CODEOWNERS only gates merges into `main` — see [PAT exposure surface](#pat-exposure-surface).

### Dependabot

Because the `Deploy productive` ruleset requires the `previews` deployment on every PR head (see
[Governance](#governance-the-deploy-productive-ruleset)), the preview pipeline must also run for **Dependabot** PRs —
otherwise grouped Dependabot updates could never satisfy the merge gate.

- **Trigger.** The preview workflow fires on `push: ['**']`, which also matches Dependabot's own branch pushes, so a
  Dependabot update gets a preview at `curveball-ventures.info/<short-sha>/` like any other branch.
- **Secret access.** Dependabot-triggered runs use a **restricted token** and can read secrets **only** from the
  repository's **Dependabot secrets** store — *not* from Actions or environment secrets. `PREVIEWS_DEPLOY_TOKEN` is
  therefore mirrored into **both** the `previews` environment secret (for ordinary runs) and the **Dependabot** secret
  store (for Dependabot runs). Keep the two copies in sync when rotating the PAT.
- **Gem code before review.** A Dependabot gem update runs `bundle install` and the new gems' code in
  `preview / build` before anyone has reviewed it. That job holds no secret; only `preview / preview`, which runs no
  repository code, sees the PAT. A **7-day cooldown** (`.github/dependabot.yml`, both ecosystems; own `stklug84/*`
  workflows and actions exempt) means a version is proposed only once it has been public for a week, so a hijacked
  release is likely to be yanked first. Security updates are never delayed.
- **Production deploy.** Dependabot reaches production the normal way — its PR merges to `main`, which triggers
  `deploy-jekyll-to-github-pages.yml`. There is no pre-merge production path: the `github-pages` environment only
  accepts deployments from `main`.

---

## Linters and code checks

Each linter has a dedicated config file at the repo root. All run inside the reusable validation workflow invoked by
`validate-jekyll-pages.yml`; as of `v1.7.0` each reports a real pass/fail status (see
[PR validation](#pr-validation-validate-jekyll-pagesyml)).

### `.htmlvalidate.json`

Extends `html-validate:recommended`. Currently relaxed: `no-inline-style: "warn"` (the landing page uses an inline
`<style>` block), `void-style: "off"`, `require-sri: "off"`. Tighten as content grows.

### `.cspell.json`

Project allowlist with terms like `Curveball`, `Jekyll`, `stklug`, `lychee`, `actionlint`, plus the custom dictionary
`.cspell/advent-words.txt` for the German/Swahili words of the advent calendar. Ignores `_site/**`, `preview/**`,
`vendor/**`, `.git/**`, `node_modules/**`. Note that the CI action skips dot-files and dot-directories
(`check_dot_files: explicit`), so a word that only fails locally in `.github/` or `.yamllint.yml` does not fail CI.

### `.markdownlint.yml`

Shared stklug84 baseline plus Jekyll content deviations. `MD013` line length
120 (tables and code blocks exempt), `MD010` allows hard tabs in code blocks,
`MD024` duplicate headings only flagged among siblings, `MD060` disabled. For
Jekyll-flavored markdown, `MD033` (inline HTML), `MD036` (emphasis as heading),
`MD040` (fenced code language), `MD041` (first line h1) and `MD049` (emphasis
style) are disabled.

### `.yamllint.yml`

Shared stklug84 baseline. `line-length` is a warning at 120 chars,
indentation 2 spaces, `truthy` configured for GitHub Actions' bare `on:` key,
`document-start` reported as a warning (every YAML file should begin with `---`). CI runs yamllint without `--strict`,
so warnings — this one and line length — do not fail the check; errors such as duplicate keys do.

### `.lycheeignore`

Initially empty. Add regex patterns of URLs to skip when external links prove flaky.

### `actionlint`

No config file — runs against all workflow files with defaults. Catches shell-injection patterns and YAML schema errors
in workflows.

### `.github/dependabot.yml`

Grouped weekly version updates (Monday 06:00 Europe/Berlin), one PR per ecosystem instead of one per dependency:

- **`bundler`** — Jekyll + plugins from the `Gemfile`. Minor/patch grouped into one PR; majors stay separate so breaking
  changes are reviewed individually. Security updates are their own group. Labels `dependencies`, `ruby`; commit prefix
  `chore(deps)`.
- **`github-actions`** — all action and reusable-workflow bumps grouped. Security updates separate. Labels
  `dependencies`, `ci`; commit prefix `ci(deps)`.

---

## Local development

### Prerequisites

- Ruby 3.3 (`.ruby-version`, the version CI builds with) and Bundler — only needed to run Jekyll locally.
- Git.

### Build the site locally

The `Gemfile` (Jekyll `~> 4.3` + `webrick`) and `Gemfile.lock` (currently Jekyll 4.4.1) drive **both** CI and local
builds: the reusable workflows run `ruby/setup-ruby` with the Ruby from `.ruby-version`, install the locked gems with
Bundler, then `bundle exec jekyll build`. A local build therefore matches production. To preview locally:

```bash
bundle install
bundle exec jekyll serve
```

Open `http://localhost:4000/`.

### Working with the previews repo

The `preview/` directory is git-ignored in this repo but is a checkout of `stklug84/curveball-ventures-previews`. If you
want to modify the previews repo's `index.html`, `CNAME`, or `.nojekyll`, do so inside `preview/` and push from there:

```bash
cd preview
git pull
# edit files
git add .
git commit -m "Update redirect target"
git push
```

The preview workflow only writes to `<short-sha>/` subdirectories; it never modifies the previews repo's root files.

### Running linters locally (optional)

```bash
# YAML
pipx install yamllint
yamllint -c .yamllint.yml .github/ _config.yml _data/

# Spelling
npm install -g cspell
cspell "**/*.{md,html,yml,yaml}"

# HTML (after a Jekyll build into _site/)
npm install --no-save html-validate
npx html-validate "_site/**/*.html"

# Workflows
brew install actionlint
actionlint
```

---

## Advent calendar

A 24-door Advent calendar for Maureen lives at `https://curveball-ventures.com/advent/`. It is one Jekyll page
rendered from data: no per-day HTML files, no runtime `fetch`, no daily deploys.

| File | Role |
|---|---|
| `_data/advent.yml` | Settings (year, time zone, door order) and the content of all 24 doors (Markdown) |
| `advent/index.html` | Liquid template: the door grid, one `<template>` per door, the `<dialog>` |
| `assets/advent/advent.js` | Date gate, dialog, remembered doors (ES module, no dependencies) |
| `assets/advent/advent.css` | MN purple/gold theme, CSS-only snow, container-query grid |
| `.cspell/advent-words.txt` | German/Swahili words for the spell check |

### How the doors unlock

- Door *N* unlocks at 00:00 on *N* December in the configured `timezone` (`Africa/Nairobi`). The browser computes the
  date with `Intl.DateTimeFormat`, so the device's own time zone does not matter. After 24 December all doors stay open.
- Opened doors are remembered per browser in `localStorage` under `advent:<recipient>:<year>`.
- **Previews** (`https://curveball-ventures.info/<short-sha>/advent/`) and local `bundle exec jekyll serve` builds unlock
  every door and show a ribbon. Append `?today=2026-12-07` to simulate a day; production ignores the parameter.
- Without JavaScript the doors stay closed and a notice says why.

### Editing a door

1. Edit the door in `_data/advent.yml` (`title`, `body`, `try`, `word`). `body` and `try` are Markdown; mark German or
   Swahili sentences for screen readers with a kramdown attribute list, e.g. `*Frohe Weihnachten*{: lang="de"}`.
2. Add new German/Swahili words to `.cspell/advent-words.txt` — `spell-check` is a required merge gate.
3. Add links as Markdown in `body`/`try` (`[text](https://…)`) or as a `links:` list (`url`, `label`) that renders as
   buttons below the text. Links to other sites open in a new tab (announced to screen readers); anything but `http(s)`
   and `mailto` is dropped. `link-check` is a required gate and checks the links of **every** door on each PR, opened
   or not, so prefer stable URLs and add a regex to `.lycheeignore` for hosts that block link checkers. Never link this
   repository: it holds every door.
4. Open a PR and click through every door in the preview.

### Checks on the calendar data

- **Build-time check** (`_plugins/advent_check.rb`): days 1–24 exactly once in `doors` and in `layout`, only known
  fields (with hints such as `size` → `shape`), required fields present, `timezone` an IANA zone, `preview_host` a host
  name, one emoji as `icon`, link URLs that start with `https://`, `http://`, `mailto:` or `/`, Markdown only in `body`
  and `try` (they are rendered unescaped, so no raw HTML and no attribute lists other than `{: lang="…"}`), and a
  `layout` that fills the 6-, 4- and 3-column grids without gaps (the check simulates the CSS grid's dense packing).
  Problems fail `validate / build` and the preview with one `Advent:` line each; `jekyll serve` prints them and keeps
  serving the last good build.
- **`validate / yaml-lint`** lints `_data/` as well and rejects duplicate keys. YAML silently keeps the last of two
  duplicate keys, so the build-time check cannot see them.

To reuse the calendar next year, bump `year` and rewrite the doors. Keep the `shape`s (3 `big`, 2 `wide`, 1 `tall`) or
adjust `layout` so the grid still packs into 36 cells (6×6, 4×9, 3×12) without gaps.

### Personal data and consent

The calendar names Maureen and publishes personal details about her: her plan to move to Germany and the roles she is
aiming for, that she is from Kenya, her business names (MN Consulting, MN German, MN Sales Lab, Curveball Marketing &
Events), and her connection to the author. **Maureen gave her consent to publishing this content on 1 December 2026.**

The consent covers the doors as published in December 2026. Before adding new personal details — or reusing the
calendar for someone else — ask again: everything in this repository is public the moment it is pushed (branches,
pull requests and previews included), and `noindex` does not hide it from GitHub. If consent is withdrawn, edit the
doors and deploy, then remove the affected `<short-sha>/` directories from `stklug84/curveball-ventures-previews`;
purging old commits from GitHub needs GitHub Support.

### Design notes

- **Spoilers.** All door content ships with the page and is public in this repository; the lock is a gentle UX gate,
  not access control. Publishing one door per day at build time would need a daily scheduled production deploy, and
  every production deploy waits for the `github-pages` approval: 24 approvals in December.
- **Strict CSP.** Content is cloned from `<template>` elements and text is set with `textContent`; there are no inline
  scripts, styles or style attributes, so the page can send `default-src 'none'; script-src 'self'; style-src 'self'`.
  Door links are limited to `http(s)` and `mailto`; a `javascript:` link would also be blocked by that policy.
- **Accessibility.** Native `<dialog>` with `showModal()` (focus trap, Esc, focus return), locked doors that stay
  focusable and announce when they open, a polite live region, `lang` on German/Swahili text, and no animation under
  `prefers-reduced-motion`.
- **Not indexed.** The page sends `noindex, nofollow`; share the link directly.

---

## Operational runbook

### "I want to ship a change to the live site"

1. Branch from `main`.
2. Commit, push.
3. Open a PR. Watch the sticky comment appear; open the preview URL.
4. Iterate until happy.
5. Merge (squash). Approve the production deploy when the `github-pages` environment prompt appears in the Actions tab.

### "The preview workflow is failing with 403 / authentication errors"

The PAT has likely expired or been revoked. Generate a new fine-grained PAT, update the `PREVIEWS_DEPLOY_TOKEN` secret
in the `previews` environment, and re-run the failed workflow.

### "The production deploy is stuck waiting"

It is paused at the `github-pages` environment approval gate. Open the run in Actions → Review deployments → Approve.

### "I need to roll back production"

- **Preferred**: revert the offending commit on `main` via a new PR. Merging the revert PR triggers a new deploy.
- **Hot path**: open the last good run of **Deploy Jekyll to GitHub Pages** in the Actions tab and choose **Re-run all
  jobs** (possible up to 30 days after that run). A re-run builds the run's original commit, so it redeploys the
  previous version after the usual approval. `workflow_dispatch` cannot do this: it always builds the current head of
  `main`. Follow up with a revert PR so `main` matches what is live again.

### "I want to delete an old preview manually"

The pruning step keeps the newest 20 by git timestamp. To force a delete:

```bash
cd preview
git pull
rm -rf <short-sha>
git add -A
git commit -m "Remove stale preview <short-sha>"
git push
```

### "I want to force a fresh production deploy without a code change"

Actions tab → **Deploy Jekyll to GitHub Pages** → Run workflow → branch `main`. This is the `workflow_dispatch` escape
hatch.

### "The DNS / HTTPS cert is failing for one of the domains"

Check Settings → Pages in the respective repository. Re-validate the custom domain. Wait up to 24h for certificate provisioning.

---

## Security model

### Trust boundaries

- **`main` is trusted**. The `Deploy productive` ruleset ensures every commit on `main` arrived via PR, passed the fourteen
  required checks (CodeQL/code scanning included) and is signed. Review means code-owner review with 0 required
  approvals, so with a single maintainer it is self-review.
- **Other branches are semi-trusted**. Anyone with write access can push. Their commits trigger the preview workflow —
  which can read `PREVIEWS_DEPLOY_TOKEN`, see below — but not production.
- **PRs from forks**: the repository is public, so forks can open PRs. `pull_request` runs from forks get a read-only
  token and no secrets, and pushes to a fork do not trigger this repository's preview workflow, so a fork PR gets no
  preview and cannot satisfy `required_deployments: previews` until a maintainer pushes its branch here.

### PAT exposure surface

**Push access is PAT access.** The preview workflow runs on a push to any branch, using that branch's own version of the
workflow, and the `previews` environment admits all branches without reviewers. Anyone who can push a branch can
therefore run code that reads `PREVIEWS_DEPLOY_TOKEN`, without a PR or a merge. CODEOWNERS and the `Deploy productive`
ruleset protect `main`, not the token.

Code that runs **during the build** no longer reaches it (since `github-workflows` v4.3.0): the `Gemfile`, gems and
`_plugins/` run in `preview / build`, which has no environment and no secret, and hand over only the built site as an
artifact. `preview / preview` holds the token, never checks out or runs repository code, and drops any `.git` from the
artifact before publishing. A malicious gem — including one Dependabot proposes — can therefore tamper with its own
preview, but cannot take the token.

What bounds the remaining risk:

1. **Write access** — a single maintainer, no collaborators. Before adding one, consider that they could read the PAT.
2. **Fine-grained PAT** scoped to the previews repo only — a leak can deface `curveball-ventures.info`, not production.
3. **Production is separate** — `github-pages` deploys only from `main`, behind the ruleset and a required reviewer.

### What this design does *not* protect against

- A compromised author account.
- A malicious code-owner approving their own bad PR (if approvals are raised to 1 from a collaborator).
- A malicious gem release that survives the 7-day cooldown: it cannot reach the PAT, but it runs in every build and,
  once its Dependabot PR is merged, can alter what the production build publishes. Review gem updates before merging.
- The PAT being leaked outside GitHub (e.g. pasted into chat). Rotate immediately if suspected.

### Already in place

- **CodeQL** code scanning (`codeql.yml`), enforced via the ruleset's `code_scanning` rule. All three legs analyze real
  code: `actions` the workflows, `javascript-typescript` the advent calendar's `assets/advent/advent.js`, and `ruby` the
  build-time check `_plugins/advent_check.rb`.
- **Strict Content-Security-Policy** on `/advent/` (`default-src 'none'; script-src 'self'; style-src 'self'; …;
  form-action 'none'`) — the page has no inline scripts, styles or style attributes, and the build rejects raw HTML and
  attribute lists other than `{: lang="…"}` in door content.
- **Required signed commits** on `main` (ruleset).
- **Secret scanning** with **push protection**, and **Dependabot security updates** (repository settings).
- **Actions pinned to full-length commit SHAs** (repository setting `sha_pinning_required`), with an allow-list of
  selected actions.
- **No repository code next to a credential** (`github-workflows` v4.3.0): the preview build and its publish job are
  separate, and the production `build` job only has `contents: read` and `pages: read`; `pages: write` and
  `id-token: write` belong to the `deploy` job. Checkouts in build jobs do not persist credentials.
- **Dependabot cooldown** of 7 days for version updates (own `stklug84/*` workflows and actions exempt).
- **Pinned lint tools** in the reusable validate workflow (`yamllint` 1.38.0, `html-validate` 9.7.2), so an upstream
  release cannot turn a required check red on an unrelated PR. Dependabot cannot bump them; do it deliberately.
- **Preview pushes rebase and retry** when two branches publish at the same time.

### Hardening upgrades to consider later

- Replace the PAT with a **GitHub App installation token**: short-lived (~1h), no yearly rotation, explicit per-repo
  permissions. Creating and installing the App needs the GitHub web UI. It does not change "push access is PAT
  access": the App's private key would sit in the same environment secret.

---

## FAQ and design rationale

### Why two domains and two repos?

GitHub Pages allows only one custom domain per repository. We need both a stable production URL and per-commit preview
URLs accessible simultaneously. Two repos is the simplest solution that avoids introducing a third-party host
(Cloudflare Pages, Netlify, etc.).

### Why not Cloudflare Pages or Netlify for previews?

Considered and rejected. Either would give native per-commit preview URLs out of the box, but introduces a third vendor,
a separate auth model, and pricing/quota considerations. The two-repo approach keeps everything inside GitHub.

### Why not a git submodule for the previews repo?

Considered and rejected. A submodule pins a specific commit, meaning the source repo would need a follow-up commit after
every preview push to update the pointer. This adds noise to `main`'s history without operational benefit. The current
design uses a runtime `actions/checkout` of the previews repo, which has identical access without coupling.

### Why is the previews repo's `index.html` a meta-refresh redirect and not a directory listing?

By design: we wanted preview URLs to be **unguessable** by random visitors. The root page sends visitors back to
`curveball-ventures.com`. Individual previews remain accessible to anyone who has the URL (the PR sticky comment, the
workflow summary, or a direct share), but are not enumerable from the root.

### Why HTTP 200 with a meta-refresh instead of a real HTTP 301?

GitHub Pages does not allow custom HTTP status codes for arbitrary paths. A real 301 would require either the
`jekyll-redirect-from` plugin (overkill — would re-enable Jekyll on the previews repo, conflicting with `.nojekyll`) or
an external host. Meta-refresh is functionally equivalent for users and well-understood by search engines, especially
when paired with `<link rel="canonical">`.

### Why are the lint checks required merge gates?

The `Deploy productive` ruleset enforces the full set of gates that matter for a static site — a PR with code-owner
review, signed commits, a clean **CodeQL** scan, a successful **`previews`** deployment, and **all seven `validate / *`
lint contexts** — so a red check blocks the merge. Since reusable-workflow `v1.7.0` the lint checks report real
pass/fail status (no more `continue-on-error`), which is what makes them safe to require. This mirrors the equivalent
ruleset in `stklug84/skcloud` so the two repos enforce the same bar.

Note that `required_deployments` points at the **`previews`** environment, not `github-pages`: the gate is "this PR head
published a working preview", which every contributor (including Dependabot) can satisfy before merge. Production
(`github-pages`) deploys only after the PR merges to `main`.

### Why is `prefers-color-scheme` dark-mode support inline in the page?

The site is currently a single page with a heading. An external stylesheet would add one HTTP request and a separate
file to manage for ~15 lines of CSS. As the site grows, extract to `assets/main.css`.

### Why does the workflow only keep 20 previews?

Pragmatic balance: enough to compare branches across a sprint, few enough that the previews repo doesn't bloat. The
prune count lives in the reusable workflow (`stklug84/github-workflows`), so adjusting it is a change there (and a
version bump in this repo's caller), not a local edit.

### What happens if I push the same commit twice (e.g. force-push, rebase)?

The preview workflow runs again. The `<short-sha>` directory in the previews repo is deleted and re-created; the commit
message in the previews repo reflects the new push. No corruption, no duplicate previews.

### What if two branches contain the same commit SHA?

Both pushes target the same `<short-sha>/` folder. The first push deploys, the second push sees no content change and
skips the commit (`git diff --cached --quiet && exit 0`). The preview reflects whichever ran first; both branches' PR
comments point to the same valid URL.

### Why is the `.com` build's `_config.yml` minimal (just `title:` and `exclude:`)?

The production deploy serves the site at the apex of `curveball-ventures.com`, so `baseurl` is empty and `url` would
only matter for absolute URL helpers (which the pages don't use). The preview workflow appends those keys at build
time. Keeping `_config.yml` minimal avoids confusion about whether values apply to prod, preview, or both.

`exclude:` keeps `README.md`, `CONTRIBUTING.md` and the local `preview/` checkout out of `_site/`; without it Jekyll
copies the Markdown files verbatim and publishes them at `curveball-ventures.com/README.md`. Jekyll appends its own
defaults (`Gemfile`, `vendor/bundle/`, `node_modules/`, …) to the list. Because these files are no longer in `_site/`,
`link-check` no longer checks the links inside them.

### How do I add a new linter to the PR pipeline?

The quality checks live in the reusable workflow (`jekyll-validate-pages.yml` in `stklug84/github-workflows`), so a new
linter is added there, not in this repo:

1. Add the check job to the reusable workflow in `stklug84/github-workflows`; release a new tag.
2. Add the linter's config file at this repo's root if it needs one.
3. Bump the SHA pin and its `# vX.Y.Z` comment in `validate-jekyll-pages.yml` (Dependabot's `github-actions` group opens
   that PR on its weekly run).
4. Open a PR, verify the new check runs.
5. Optionally promote it to a required gate by adding its context to the `Deploy productive` ruleset.

---

## Quick reference

### Key URLs

- Production: <https://curveball-ventures.com>
- Previews root (redirects): <https://curveball-ventures.info>
- Preview pattern: `https://curveball-ventures.info/<short-sha>/`

### Key files

- `.github/workflows/deploy-jekyll-to-github-pages.yml` — production deploy (caller)
- `.github/workflows/deploy-jekyll-preview-per-commit.yml` — preview deploy (caller)
- `.github/workflows/validate-jekyll-pages.yml` — PR CI (caller)
- `.github/workflows/pr-preview-comment.yml` — PR sticky comment (caller)
- `.github/workflows/codeql.yml` — CodeQL code scanning
- `.github/dependabot.yml` — grouped weekly updates (bundler + github-actions)
- `.github/CODEOWNERS` — review routing
- `_config.yml` — Jekyll site config (title + exclude)
- `Gemfile`, `Gemfile.lock`, `.ruby-version` — the Ruby/Jekyll toolchain for CI and local builds
- `index.html` — production landing page
- `_data/advent.yml` — advent calendar content; `advent/index.html` renders it at `/advent/`;
  `_plugins/advent_check.rb` checks it on every build

### Key commands

```bash
# Start a change
git checkout -b feat/your-thing main

# Push (triggers preview)
git push -u origin feat/your-thing

# Sync the local previews repo
cd preview && git pull && cd ..

# Manual production deploy (escape hatch)
# Actions tab → "Deploy Jekyll to GitHub Pages" → Run workflow
```

### Maintenance calendar

- **PAT rotation**: ~2 weeks before `PREVIEWS_DEPLOY_TOKEN` expires (max 1 year). GitHub emails reminders.
- **Dependabot PRs**: weekly (Monday), grouped per ecosystem; once all fourteen required checks pass, approve as code
  owner, squash-merge, then approve the `github-pages` deploy.
- **Reusable-workflow bumps**: review the `github-workflows` SHA-pin bumps (`# vX.Y.Z` comments) from Dependabot's
  `github-actions` group — compare the upstream diff before approving.
- **Lint check review**: revisit the linter configs quarterly (all seven checks are already ruleset-required).

---

*Last updated: 2026-12-01*
