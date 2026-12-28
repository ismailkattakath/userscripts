# Contributing

Thanks for considering a contribution. This document is the whole working
method — read the section that matches what you are doing.

- [Quick start](#quick-start)
- [Repository shape](#repository-shape)
- [The metadata block](#the-metadata-block)
- [Which fork does my script go to?](#which-fork-does-my-script-go-to)
- [The `@version` trap](#the-version-trap)
- [Measure the live page — never guess a selector](#measure-the-live-page--never-guess-a-selector)
- [Lint gates](#lint-gates)
- [Adding a new script](#adding-a-new-script)
- [Commit and PR conventions](#commit-and-pr-conventions)

## Quick start

```bash
git clone https://github.com/ismailkattakath/userscripts.git
cd userscripts
npm install          # devDependencies only — eslint and its userscript plugin
npm run lint         # both gates
```

There is **no build**. `npm install` exists solely to run the linters.

## Repository shape

```
.
├── <name>.user.js          one install unit per file, at the repo root
├── eslint.config.mjs       flat config, correctness + metadata rules
├── scripts/meta-lint.mjs   Greasy Fork publish-readiness checks
└── .github/workflows/      CI runs both gates on every PR
```

**One `.user.js` per install unit, at the root.** No `src/`, no `dist/`, no
bundler. The file that is committed is the file that runs; a reviewer reading the
diff is reading exactly what a user will execute. Do not introduce a build step
without opening an issue first — it changes the security properties of the whole
repository.

## The metadata block

Every script opens with a `// ==UserScript== … // ==/UserScript==` block. It is
metadata, not JavaScript, and both linters parse it.

### Required keys

| Key | Why |
|---|---|
| `@name` | Greasy Fork requires it |
| `@namespace` | Disambiguates scripts that share a name |
| `@version` | Dotted-numeric and **monotonic** — see below |
| `@description` | Greasy Fork requires it |
| `@license` | **MIT**, to match the repository |
| `@match` | Prefer over `@include`; `@include` takes no origin and over-matches |
| `@homepageURL` | Attribution — points at this repository |
| `@supportURL` | Where bugs go — points at this repository's issues |

### Banned keys

| Key | Why |
|---|---|
| `@downloadURL` | Stripped on upload by Greasy Fork. Pointed at a repo, it lets a push to `main` mutate every installed copy with no review. |
| `@updateURL` | Same. |
| `@installURL` | Same. |

This is enforced in CI. A PR that adds any of them fails.

### Other hard rules

- **Longest line ≤ 500 characters.** Greasy Fork reads longer lines as
  minified/bundled code and rejects the upload.
- **Vendored code needs a source URL within 5 lines of it.** Inline a library
  only when you must, and say where it came from.
- **No selectors built from ephemeral, tool-generated ids.** They evaporate on
  reload, so the script dies silently after the session it was written in.

## Which fork does my script go to?

[Greasy Fork](https://greasyfork.org) and [Sleazy Fork](https://sleazyfork.org)
are the **same application, same account, same rulebook** — Sleazy Fork exists
because advertisers will not sit next to adult content, so it is hidden from the
main site by default.

| Your script targets | Publish to |
|---|---|
| Any ordinary site | **Greasy Fork** |
| An adult site | **Sleazy Fork** |

Uploading an adult-site script to Greasy Fork gets it rejected or relocated.
Pick the right one up front. Record which in the README catalogue table.

## The `@version` trap

**This has bitten this project more than once. Read it.**

- **Bump `@version` in the same commit as any behaviour change.** A re-install at
  the same version is a **silent no-op** — the right code, the wrong browser, and
  nothing anywhere says so.
- **Violentmonkey never downgrades.** If a test build ever pushed a higher version
  into its database, jump *past* that number. Never reuse one.
- Greasy Fork rejects versions it cannot order. Use dotted-numeric
  (`1.4.0`, `2.0.0`), not `v1.4` or `1.4-beta`.

CI fails a PR that changes a `.user.js` without raising its `@version`.

## Measure the live page — never guess a selector

A selector that was not verified against the live page is a guess, and guesses
rot silently. Before you write one:

1. Open the target page **with every userscript disabled** — otherwise you are
   measuring your own output, not the site.
2. Confirm your selector matches **exactly** the node count you intend.
3. Confirm it does not rely on a generated class name.
4. Note the date you measured in the script's header comment.

A header comment asserting behaviour the code does not perform is a **defect**,
not stale documentation. Update the comment and the measurement together.

## Lint gates

Two gates, both run in CI on every pull request:

```bash
npm run lint:eslint   # correctness + metadata block validity
npm run lint:meta     # Greasy Fork publish-readiness
npm run lint          # both
npm run lint:fix      # auto-fix what can be auto-fixed
```

**Run `npm run lint:fix` before you push.** The metadata block has an enforced
alignment (`userscripts/align-attributes`) and requires a blank line before the
code (`userscripts/metadata-spacing`). Both are mechanical and both auto-fix, so
there is no reason to hand-align anything or to argue about it in review:

```
// ==UserScript==
// @name         Example
// @namespace    kattakath.com
// @version      1.0.0
// ==/UserScript==

(() => {
```

**1. ESLint** — `no-undef`, `no-unused-vars`, `eqeqeq`, `prefer-const` and
friends, plus [`eslint-plugin-userscripts`](https://github.com/Yash-Singh1/eslint-plugin-userscripts)
for metadata-block validity (`@grant` arguments, header names, `@match` shape).

Globals are **listed by hand** in `eslint.config.mjs` rather than pulled from the
`globals` package. The list documents exactly which platform APIs these scripts
depend on, and `@grant`-ed manager APIs are separate — an ungranted API is
`undefined` at runtime and `no-undef` should say so. If your script needs a
global that is not listed, add it **with a comment naming the script and the
reason**.

**2. Meta lint** — the Greasy Fork rules ESLint does not cover: the required key
set, the banned keys, the 500-character line cap, and version monotonicity.

## Adding a new script

1. **Measure the live page first.** See above.
2. Create `<name>.user.js` at the repo root. `@homepageURL` and `@supportURL`
   point at this repository.
3. Add a row to the README catalogue table, including which fork it publishes to.
4. Add a `CHANGELOG.md` entry under `## [Unreleased]`.
5. Run `npm run lint` — both gates must pass.
6. **Exercise the site's primary actions.** Geometry proves a control is
   *present*, never that it *works*. Click through every primary action on the
   redesigned page before opening the PR.
7. Confirm the failure mode: break your own selector on purpose and check the
   page renders **stock**, not mangled.

## Publishing a script

The repository is the source; the **Greasy Fork listing is the install
channel**, because only that copy carries an `@updateURL`.

### Updating a listed script: merging is publishing

1. Bump `@version` and add the `CHANGELOG.md` entry.
2. Update `listings/<script>.md` - the listing's Additional info body - if the
   behaviour changed. Greasy Fork requires a script to be properly described; an
   undisclosed behaviour is the most common reason a script is taken down.
3. Merge. Once both checks pass on `main`, the `publish` workflow
   fast-forwards the `published` branch, and Greasy Fork's webhook syncs every
   script and listing body that the push modified. There is no step on Greasy
   Fork.

- **Only modified files sync.** A script the commit did not touch gets no new
  version entry.
- **`@version` must go up.** Lint enforces it on pull requests; `publish`
  checks it again against `published` and fails rather than ship code that
  installed copies would never pick up.

### Listing a new script: once, by hand

The webhook can update a listing but cannot create one.

1. Give the script its first `@version`, add the `CHANGELOG.md` entry, write
   `listings/<script>.md`, and merge, so both files are on `published`.
2. Post it on [Greasy Fork](https://greasyfork.org) (a script targeting an adult
   site goes to Sleazy Fork and lives in a different repository). Paste the code,
   select **Markdown**, paste the listing body.
3. On the listing's **Admin** page, set the sync URL to
   `https://raw.githubusercontent.com/ismailkattakath/userscripts/published/<script>.user.js`
   and choose **Manual**. In the **Default additional info** row - the body you
   just pasted - set the URL to `…/published/listings/<script>.md`, keep
   **Markdown** selected, and click **Update and sync now**. Do not use **Add a
   localized, synced additional info**: that adds a second, per-locale body
   reading `(Awaiting sync)`. The first push that modifies the script switches
   it to **Webhook** by itself; Greasy Fork does not offer that choice by hand.
4. Add the listing link to the README catalogue row.

Renaming a `.user.js` or a listing file breaks its sync: the webhook follows
only *modified* files, and a rename is an add plus a delete. Update the sync URL
when you rename.

The webhook is set once for the repository, under **Settings → Webhooks**: the
payload URL and secret from Greasy Fork's webhook page, content type
`application/json`, **push events only**.

Greasy Fork rewrites `@downloadURL`/`@updateURL` to its own copy on upload, which
is why this repository must not carry them.

## Commit and PR conventions

- **Subject line**: `<script-name>: what changed` — e.g.
  `google-photos-icon-nav: leave the photo viewer unmodified`. For repo-wide changes use a scope
  like `ci:`, `docs:` or `lint:`.
- **Body**: explain *why*, and include the measurement if you changed a selector.
  "What" is visible in the diff; "why" is not.
- **One logical change per PR.** A selector fix and a redesign are two PRs.
- Fill in the pull request template. The checklist is the review criteria.
- By contributing you agree your work is licensed under the MIT Licence.

### How pull requests get opened and merged

Nobody needs to press either button for the maintainer's own branches. The
**ismailkattakath-ci** GitHub App does both:

- **push a branch** (any name but `main`) and the `open-pr` workflow **opens the
  pull request** from the head commit's message - first line as title, the rest
  as body;
- the `auto-merge` workflow **arms squash auto-merge** on every same-repo,
  non-draft pull request; `arm-dependabot` arms dependabot's on a schedule;
- **`gate` is the only required check.** It passes only when every CI job ended
  as expected (`gitleaks`, `flake-check` — which runs eslint, meta and
  `node --check` — and, on a pull request, `@version monotonicity`). With `gate` green
  and every review thread resolved, GitHub squash-merges and deletes the branch.

**Fork pull requests** run the full lint suite on the pull request itself, so a
contributor sees a real failure before review. They are never auto-merged: a
maintainer merges them after review.

"Up to date with `main`" is deliberately **not** required. CI is one linter on
one file with no runtime dependencies, so the only thing a stale branch can hide
is two pull requests bumping `@version` to the same number - which the push to
`main` lint run reports. A real conflict still blocks the merge; GitHub's
three-way merge, not check colour, is the gate.
