# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A single-page static CV/resume site (HTML + CSS, no JS framework) published at https://dmitrymarkov.pro. Source lives in `src/` (one HTML file, light-theme `main.css`, `dark-theme.css`); a Vite-driven pipeline emits a minified, versioned site to `build/`.

## Common commands

Yarn 4.14.1 is pinned via the `packageManager` field in `package.json`; Corepack downloads it on demand. First-time setup on a new machine: `corepack enable` (one-time, may need sudo on macOS), then `yarn install --immutable`.

- `yarn build` — `vite build`. Output → `build/` (HTML minified, `$version` replaced with `package.json#version`, `main.css` and `dark-theme.css` processed through PostCSS with autoprefixer + cssnano, `assets/` copied verbatim into `build/assets/`).
- `yarn serve` / `yarn start` — `vite` dev server with HMR. CSS files served live (autoprefixer applied on the fly, no minification); assets/ available at `/assets/...`; HTML transforms (`$version` and CSS-link injection) apply on every reload.
- `yarn preview` — `vite preview --host 127.0.0.1 --port 4444`, serves the production `build/` for manual smoke-testing or visual-regression tests. The explicit `--host 127.0.0.1` is required for Playwright's `webServer` health check (bare default `localhost` resolves IPv6 first on Linux while Playwright uses IPv4).
- `yarn deploy` — `bash scripts/deploy.sh`. Rebuilds and mirrors `build/` to the production host via FTPS (forced TLS) using `lftp`. See "Deployment" below for one-time setup; requires `.env.deploy` to be filled in locally. Will fail loudly if any required env var is missing.
- `yarn build:favicons` — `node scripts/generate-favicons.mjs`. Manual, offline regeneration of favicon set from `materials/icon-transparent.png`. Writes 33 files into `assets/favicons/` and prints HTML tags into `src/_favicon-tags.html` (gitignored scratch file) for manual integration into `src/index.html`. Re-run only when the source icon changes — the generated files are committed and copied as-is during `yarn build`.
- `yarn build:images` — `node scripts/generate-image-variants.mjs`. Manual, offline regeneration of WebP variants for `assets/images/avatar-dm.png` and `avatar-dm-2x.png` (sharp at quality 85). Output sits alongside the PNGs and is committed; `<picture>` in `src/index.html` uses WebP as primary source with PNG fallback. Re-run only when the source PNGs change.
- `yarn test` — runs Playwright visual-regression tests *inside* the official Microsoft Playwright Docker container (`mcr.microsoft.com/playwright:v1.59.1-noble`) via `docker compose run --rm test`. The container does its own `yarn install --immutable && yarn build && yarn test:run`. This is the only sane way to run these tests: the assertion is `maxDiffPixels: 0` and font rendering differs Linux vs macOS, so the container guarantees identical rendering between local dev (mac) and CI (ubuntu-latest, same image).
- `yarn test:run` — direct `playwright test` invocation. Only useful inside the test container or in a CI job that already runs in the playwright image; running on macOS host will produce snapshots that the next Linux run rejects.
- `yarn test:update` — same as `yarn test` but with `--update-snapshots`; regenerates `tests/__screenshots__/<viewport>-<route>.png`. Run this after any intentional visual change.
- Lint: `yarn css` (stylelint 18), `yarn css:fix`, `yarn html` (`html-validate` 10, pure JS, config in `.htmlvalidate.json`), `yarn markdown` (remark, scoped to CHANGELOG/README/TODO), `yarn editorconfig`, `yarn prettier` / `yarn prettier:fix`.
- `yarn security-audit` — `yarn npm audit --severity critical`; exits 0 unless a critical advisory is found.
- `yarn up` — interactive dependency upgrade (`yarn upgrade-interactive`, built-in to Yarn 4). Exact versions are enforced project-wide via `defaultSemverRangePrefix: ""` in `.yarnrc.yml`.


## Architecture

### Build pipeline (`vite.config.js`)

Vite's HTML/CSS bundling is too aggressive for this project (it inlines small CSS as base64 and renames bundles after the HTML page). Instead the config uses Vite as a thin orchestrator and handles CSS through a custom PostCSS plugin so filenames stay stable.

- `src/index.html` is the only Rollup input. The `inject-version-and-css` plugin runs `transformIndexHtml` with `order: 'post'` (after Vite's own asset rewrite) and: (a) substitutes `$version` for `package.json#version` and (b) replaces the `<!-- vite-css-injection -->` placeholder with the three `<link>` tags for `main.css` (preload + stylesheet) and `dark-theme.css` (media-query-gated). The `order: 'post'` is load-bearing — putting it `pre` lets Rolldown pick up `main.css` and bundle it under a hashed name.
- The `postcss-static-build` plugin runs in `closeBundle` (build only) and processes `src/main.css` and `src/dark-theme.css` through autoprefixer + cssnano (`discardComments: { removeAll: true }`), writing `build/main.css(+.map)` and `build/dark-theme.css(+.map)`.
- The `postcss-static-dev` plugin (serve only) installs a middleware that intercepts `/main.css` and `/dark-theme.css` and runs autoprefixer (no minification) on the fly.
- `vite-plugin-static-copy` copies `assets/` → `build/assets/` and `src/robots.txt` → `build/robots.txt` and serves the same files at the matching dev-server paths. Source is an absolute path against `import.meta.dirname` because the plugin's fast-glob doesn't accept Vite's `root: 'src'`-relative paths well.
- `publicDir` is `false` — there is no Vite public folder; everything served at the site root comes from the static-copy plugin or build outputs. Favicons live under `/assets/favicons/` (see "Favicons" below); `robots.txt` sits at the site root because `yarn preview`'s SPA fallback otherwise serves `index.html` for `/robots.txt`, which Lighthouse parses as invalid robots and drops SEO to 92.

### Visual regression tests (`tests/`, `playwright.config.js`, `docker-compose.yml`)

`@playwright/test` 1.59.1 with full-page `toHaveScreenshot()` assertions and `maxDiffPixels: 0` (zero-tolerance). The harness covers two viewports — `desktop` 1280×1080 and `mobile` 375×667 — over the single `/` route. Reference snapshots live in `tests/__screenshots__/`.

The whole test run is wrapped in Docker:

- `docker-compose.yml` defines a single `test` service using `mcr.microsoft.com/playwright:v1.59.1-noble`. The image tag must stay in sync with the `@playwright/test` package version (mismatch makes Playwright unable to find browser executables) — both are pinned exactly and Renovate is configured (in `package.json#renovate.packageRules`) to group them into one PR with shared semver versioning.
- The container bind-mounts the repo to `/work` and uses a named volume `playwright-node-modules` for `/work/node_modules` — keeps the host's macOS-native sharp/etc binaries separate from the container's Linux ones.
- Container runs as root (the playwright image's default) because non-root + `corepack enable` runs into `/usr/bin` write permission errors and named-volume-init ownership issues. To keep generated files owned by the dev rather than `root:root` on Linux hosts, the entrypoint sets a `trap '... chown -R "$HOST_UID:$HOST_GID" ...' EXIT` that fires on success or failure. On macOS Docker Desktop this is a no-op (VirtioFS already translates UIDs); on Linux it makes `build/`, `tests/__screenshots__/`, `playwright-report/`, and `test-results/` writable by the dev. `yarn test`/`yarn test:update` export `HOST_UID`/`HOST_GID` from `id -u`/`id -g` before invoking docker compose.
- Container start sequence: `npm install -g --force corepack@0.37.0 && corepack enable && yarn install --immutable && yarn build && yarn test:run` (plus `--update-snapshots` if `yarn test:update` was the entrypoint). The Yarn 4 cache lives in `.yarn/cache` (per-project, gitignored) and persists across runs via the bind mount.
- `playwright.config.js` boots `yarn preview` as the `webServer` on `127.0.0.1:4444`. On failure, the HTML report writes into `playwright-report/`.
- CI runs the test job directly inside the same `mcr.microsoft.com/playwright:v1.59.1-noble` image (via the workflow's `container:` field) — no docker-compose involvement on the runner. The chown trap doesn't run there; the runner uploads `playwright-report` and `test-results` directly via `actions/upload-artifact` on failure.

To regenerate snapshots after an intentional visual change: `yarn test:update`, commit `tests/__screenshots__/`. Snapshots are platform-specific to the Playwright Linux image — never run `yarn test:run` directly on macOS.

## Favicons

Generated offline by `scripts/generate-favicons.mjs` (the `favicons` npm package, depends on `sharp`). Output lives in `assets/favicons/` (33 PNG/ICO files plus `manifest.webmanifest` and `browserconfig.xml`) and gets copied into `build/assets/favicons/` by the same `vite-plugin-static-copy` target that handles `assets/`. URLs in HTML reference `/assets/favicons/...?v=$version` (Vite substitutes the version at build time). The manifest and browserconfig themselves do not carry cache-busting params on icon refs — they're loaded with `?v=$version` from the HTML and contain stable paths into the same icons folder.

`sharp` requires a postinstall build script. Yarn 4 disables those by default for security; the project enables it explicitly via `dependenciesMeta.sharp.built: true` in `package.json` (bare ident, so it covers any sharp version Renovate bumps to).

## Deployment

Static site deploys to OrangeHost shared hosting (Micro plan, cPanel) via FTPS using `lftp`. Single command: `yarn deploy`. The script (`scripts/deploy.sh`) contains zero hardcoded credentials or host-specific values — everything is sourced from `.env.deploy` (gitignored). The committed template is `.env.deploy.example` with empty placeholders.

SSH/rsync was the original choice but OrangeHost support confirmed SSH is not available on the Micro plan despite "SSH Access (Jailed)" being listed in the marketing copy — only the cPanel key manager is exposed; sshd does not accept connections. FTPS is the working alternative.

### One-time local setup

1. Install `lftp`: `brew install lftp` (macOS) or `apt install lftp` (Debian/CI).
2. In cPanel → **FTP Accounts** → create a **dedicated** FTP user scoped to the document-root directory only (do **not** reuse the main cPanel password). Generate a strong password — it will live in `.env.deploy` and pass through `lftp` argv. Limiting the user's directory means a leaked password can only overwrite the public site, not touch other files.
3. Look up the FTP host + port in cPanel → FTP Accounts → "Configure FTP Client". Port is typically 21 (explicit FTPS via AUTH TLS).
4. `cp .env.deploy.example .env.deploy` and fill in: `DEPLOY_HOST`, `DEPLOY_PORT`, `DEPLOY_USER` (the dedicated FTP login, often `something@<your-domain>`), `DEPLOY_PASSWORD`, `DEPLOY_PATH`. Optionally set `DEPLOY_VERIFY_URL` to the public URL of the site — when set, the script does a post-deploy `curl` smoke check and fails on non-2xx/3xx. Leave empty to skip verification. The file is gitignored — never commit it.
5. Sanity-check FTPS before the first deploy: `lftp -c "set ftp:ssl-force true; open -u $DEPLOY_USER,$DEPLOY_PASSWORD ftp://$DEPLOY_HOST; ls $DEPLOY_PATH/"` should list the current site files.

### What `yarn deploy` does

- Sources `.env.deploy`, validates required vars (`DEPLOY_PORT` defaults to 21).
- Always runs `yarn build` first — guarantees the deployed bundle matches current HEAD; no risk of shipping a stale `build/`.
- `lftp mirror --reverse --delete` from `build/` to `$DEPLOY_PATH/` over **forced FTPS** (`ftp:ssl-force true`, `ftp:ssl-protect-data true`, `ssl:verify-certificate true` — connection aborts if the server can't do TLS or has a bad cert). Excludes (anchored regex, top-level only): `^\.well-known/`, `^cgi-bin/`, `^\.htaccess$`, `^\.ftpquota$`. These are cPanel/Let's-Encrypt-managed; `--delete` would otherwise wipe them every deploy. Anchored on purpose — same-named files deeper in the tree (e.g. `dm/.ftpquota` from a stale FTP user's dir) are not protected and get cleaned up.
- If `DEPLOY_VERIFY_URL` is set, does a `curl` smoke check at the end and exits non-zero on non-2xx/3xx; otherwise prints "Skipping verification".

### CI deploy (GitHub Actions)

`.github/workflows/pipeline.yml` contains a `deploy` job that runs the same `scripts/deploy.sh` on every push to `master` (and via manual `workflow_dispatch`). It `needs:` both `checks` and `test` — a red CI blocks the deploy. The job is also gated by `if: github.ref == 'refs/heads/master'`, so pushes to feature branches never touch production. A `concurrency: deploy-production` group serialises overlapping runs (the second waits for the first; nothing is cancelled mid-upload).

Manual run: `gh workflow run "CI Pipeline" --ref master` (or the "Run workflow" button on the Actions tab).

GitHub Secrets (Settings → Secrets and variables → Actions → New repository secret):

- Required: `DEPLOY_HOST`, `DEPLOY_PORT`, `DEPLOY_USER`, `DEPLOY_PASSWORD`, `DEPLOY_PATH` — same values as in your local `.env.deploy`
- Optional: `DEPLOY_VERIFY_URL` — public site URL; when set, the post-deploy smoke check fails the job on non-2xx/3xx. When unset, the check is skipped and the deploy job stays green based on the `lftp` exit status alone.

All are referenced as `${{ secrets.X }}` only inside the `Deploy` step's `env:` block; they never appear in the workflow file as plain text. Rotation: change the FTP password in cPanel, update both `.env.deploy` and the `DEPLOY_PASSWORD` secret.

A "Detect stale revision" step runs before `Deploy`: it compares `$GITHUB_SHA` against `origin/master` and skips the upload (logging a `::notice::`) if a newer commit has overtaken this run. The `concurrency` group alone doesn't enforce push order — it serialises by ready-time — so without this guard a slower-tested older commit could deploy after a faster-tested newer one and roll production back.

### Security

The repo is public; `scripts/deploy.sh` and `.env.deploy.example` must stay free of usernames, hostnames, ports, or absolute paths. Real values live only in `.env.deploy` on disk (locally) and in GitHub Secrets (CI).

`DEPLOY_PASSWORD` passes through `lftp` argv. Locally it's briefly visible in `ps` on the dev machine; in CI it's shielded by GitHub's job-level secret masking (any literal match of the secret in logs gets replaced with `***`). Both contexts are mitigated by using a dedicated path-restricted FTP account: a leaked password can only overwrite the public site, recoverable via `yarn deploy` from git. To rotate: change the password in cPanel → FTP Accounts, update `.env.deploy` and the GitHub `DEPLOY_PASSWORD` secret.

## Lighthouse CI

`.github/workflows/pipeline.yml` runs Lighthouse as the last step of the `checks` job (after the lints and `yarn build`), so it gates the `deploy` job. Config lives in `.lighthouserc.json` at the repo root.

- Server: `yarn preview` started by the action (same pattern Playwright uses) — checks the production build before any FTPS upload.
- Profile: mobile-only with `--headless=new`; desktop scores equal-or-higher than mobile, so a passing mobile run implies desktop also passes. Adding a desktop run would double CI time without changing the gating outcome.
- 3 runs averaged (`numberOfRuns: 3`) — Lighthouse fluctuates ±1–2 points per category run-to-run; averaging keeps the gate stable.
- `skipAudits: ["is-on-https"]` — `yarn preview` serves over HTTP on localhost, and Lighthouse v12 stopped exempting localhost from `is-on-https`. Without the skip, best-practices drops to 0.82 (single audit, weight 5/32). Production is on HTTPS and scores 1.00 regardless.
- Thresholds (`assert.assertions`): **>=0.9** on `performance`, `accessibility`, `best-practices`, `seo`. Set as `error` level — below 0.9 fails the job and blocks deploy. Current baseline (measured against prod v4.2.0): perf 99, a11y 97, best-practices 100, seo 100 — well above the floor.
- Reports: `uploadArtifacts: true` saves the JSON + HTML report on every run; `upload.target: temporary-public-storage` posts a Lighthouse-CI public URL in the action log for quick visual diff.

The page content is wrapped in `<main>` so the `landmark-one-main` audit passes; `<header>` stays outside `<main>` per the standard pattern.

## HTML validation

`.htmlvalidate.json` extends `html-validate:recommended` but overrides two stylistic rules to align with Prettier (the source of truth for formatting): `doctype-style` accepts `lowercase` (Prettier 3 always lowercases `<!doctype html>`) and `void-style` accepts `selfclose` (Prettier outputs `<meta />`). Without these overrides, the formatter and the linter would chase each other forever. Substantive rules (alt text, attribute names, deprecated tags, accessibility) stay strict. The CI `html-validate` step no longer needs `actions/setup-java` — pure JS.

## Conventions enforced by tooling

- **Yarn 4** with `nodeLinker: node-modules` (no PnP). `.yarnrc.yml` sets `defaultSemverRangePrefix: ""` so every `yarn add` writes exact versions — preserve this when editing `package.json` by hand.
- **Conventional Commits** via commitlint (`commit-msg` husky 9 hook).
- **No direct commits to `master`** — `pre-commit` husky hook hard-fails. Work on a feature branch.
- `pre-commit` runs `lint-staged`: prettier + stylelint on `*.{css,html}`, remark on `!(CLAUDE).md` (CLAUDE.md is excluded from the markdown style-guide lint).
- Prettier config lives in `package.json`: `singleQuote`, no semicolons, `printWidth: 76`, `arrowParens: avoid`. Stylelint registers `stylelint-prettier` via `plugins` + `"prettier/prettier": true` directly instead of `extends: "stylelint-prettier/recommended"` — that preset uses `plugins: ["."]`, which stylelint 18 can no longer resolve (upstream fix pending in prettier/stylelint-prettier#395). Once a compatible release ships, switching back to `extends` is optional.
- Renovate (config in `package.json#renovate`) comes **once a week, before 7am on Monday** (Europe/Berlin). Every minor, patch, pin and digest update comes together in one branch, `renovate/all-minor-patch`; Renovate merges it by itself on green CI, which makes one run and one deploy a week. Playwright keeps a group of its own, because the npm package and the Docker image must move together. A major update gets a pull request of its own and waits for review (`major.automerge: false`). Security updates (vulnerability alerts) don't wait for the schedule. The pinned `corepack@x.y.z` in `pipeline.yml`, `docker-compose.yml` and `Dockerfile` is not a package dependency, so a regex `customManagers` entry makes Renovate track it too.

## CI specifics

Which runs happen (`.github/workflows/pipeline.yml`) — each branch is tested once:

- push to `master` → `checks` + `test`, then `deploy`;
- push to `renovate/**` → `checks` + `test`. Renovate merges its branches itself (`automergeType: branch`, no pull request) once they are green, so it needs these runs on push. A major update is the exception: automerge is off for it, so Renovate opens a pull request — and its checks still come from these push runs;
- `pull_request` → `checks` + `test`, except for a Renovate branch of this repository with a pull request (a major update): that one is already tested on push. A pull request from a fork is always tested, whatever its branch is named;
- pushes to other branches run nothing until they have a pull request;
- `concurrency: ci-<ref>`: a newer push cancels the run before it, except on `master`.

Jobs: `checks` (one install, then the steps `lint`, `editor-config`, `html-validate`, `markdown`, `security-audit`, `Build`, `lighthouse` — the lints, the audit and the build each run even if one before them failed, so a run shows everything that is wrong; none runs if the install failed, and `lighthouse` runs only after a successful `Build`), `test` (Playwright, in its container), `deploy` (master only; it installs and builds on its own, as before). The checks and Lighthouse used to be six jobs of their own besides `test`, each paying for checkout, Node and the dependencies again.

In `.github/workflows/pipeline.yml`, every job runs steps in this order: `actions/checkout` → `corepack enable` → `actions/setup-node@v6.4.0` (with `cache: 'yarn'`) → `yarn install --immutable`. `corepack enable` must come *before* `setup-node@cache:'yarn'`: setup-node calls `yarn cache dir` internally to locate the cache directory, and without corepack already enabled that call resolves to the runner's preinstalled Yarn 1.22, which refuses to run because of the `packageManager` mismatch. Corepack's shims read the active Node from PATH at call time, so enabling it before setup-node still picks up setup-node's Node correctly.

## Notes

- Node engines field requires `>=24`; CI jobs run on 24.x; `Dockerfile` uses `node:26`. The Playwright test container ships its own Node — that's fine because `yarn install --immutable` runs inside the container. Newer Playwright images ship a Node without bundled corepack (Node 25+ dropped it), so both the CI `test` job and the `docker-compose.yml` entrypoint run `npm install -g --force corepack@0.37.0` before `corepack enable` (`--force` because the image also ships a global Yarn at `/usr/bin/yarn` that collides with corepack's shim; overwriting it is intended). `Dockerfile` (`node:26`, which ships no Yarn) runs the same install without `--force`. Microsoft re-pushes Playwright tags in place (the `v1.64.1-noble` digest changed between 2026-10-29 and 2026-11-03), so this kind of breakage can appear without any repo change.
- `assets/documents/*.pdf|.docx` are the downloadable CV files and are served as-is from `build/assets/`.
- `materials/` contains source artwork (PSD, master icon) — not shipped.
- `sharp` is used directly by `scripts/generate-image-variants.mjs` but is intentionally **not** declared in `package.json`. The `favicons` package depends on it via `^0.33.1`, and for major-zero semver that range matches `0.33.x` only. Declaring sharp here at any other version would land a duplicate install in `node_modules` (sharp is a ~70 MB native addon). The trade-off: when favicons widens its sharp constraint (or jumps to a newer sharp major), Renovate will bump the chain transitively and our script will get the new sharp for free. Until then we deliberately share favicons' resolution. If `yarn build:images` ever errors out with `Cannot find module 'sharp'`, that's the signal — at that point declare sharp directly with the version favicons currently pulls.
