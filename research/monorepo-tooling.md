# Research: monorepo tooling for a TypeScript + Go repo

Ticket: [#2](https://github.com/oli-roboter/architecture-monorepo/issues/2) (map [#1](https://github.com/oli-roboter/architecture-monorepo/issues/1)). Researched 2026-12-03 against official docs and project repos. Terms (**Pattern**, **Example**, **Service**) are as defined in [`GLOSSARY.md`](../GLOSSARY.md).

## Question

Which task runner and build-orchestration tooling should a polyglot (TypeScript + Go, more languages later) monorepo of self-contained Examples use, so that every Example exposes the same commands, CI builds and tests only changed Examples, and adding a language is cheap?

## Recommendation

**Use [Task](https://taskfile.dev) (Taskfile) as the single task runner. Do change detection in GitHub Actions, not in the task runner.**

1. **Every Example has its own `Taskfile.yml`** that implements a fixed set of task names (the Example contract, for example `up`, `down`, `test`, `lint`, `build`, `deploy`, `destroy`). Each task calls `docker compose`, `docker build` or `terraform`, so the reader needs only Docker plus `task`. A reader can `cd` into one Example and run `task --list`. Nothing in that folder points outside it.
2. **The root Taskfile is optional and kept thin.** At most it holds repo-wide helpers (for example `task new-example`, or "run `test` in a given Example" via `task -d examples/<name> test`). It is never needed to understand or run an Example.
3. **CI works out which Examples changed** with `git diff --name-only <base>...<head>`, mapped to top-level Example directories (or with `dorny/paths-filter`). That list becomes a job matrix, and each job runs `task ci` inside one Example. Examples share no code, so "changed directory" is the same as "affected Example", and no dependency graph is needed.
4. **Adding a language costs nothing at the tooling level:** a new Example in Rust, Python or anything else ships a Dockerfile plus a Taskfile with the same task names. Task, CI and the root do not change.

**Why not a build-graph tool (Nx, moon, Turborepo, Bazel, Pants):** their main value is a graph of dependencies *between* projects, plus caching over that graph. The map's standing constraint ("no shared code between Examples") removes those edges, so we would pay their costs (extra config files in each Example, a learning curve for readers, language-plugin coverage) for little gain. Detail below.

**Runner-up: [mise](https://mise.jdx.dev).** It is one binary that combines tool-version pinning, tasks, a monorepo mode, and a built-in `mise run --affected`. Pick it instead if pinning native toolchains for contributors matters (see Open trade-offs). It loses for now because its affected feature is only four months old and shipped as experimental.

## Comparison

Columns are the ticket's criteria. "Per-Example readability" means: can a reader open one Example folder and understand it alone?

| Tool | Polyglot support | Change detection (affected-only) | Learning curve for readers | Docker-first fit | Per-Example readability |
|---|---|---|---|---|---|
| **Task** | Language-agnostic: runs shell commands | None based on git. Local `sources`/`generates` checksums skip up-to-date tasks [T2] | Low: YAML, one binary [T3] | Good: tasks wrap `docker compose` | Good: an included Taskfile can run in its own `dir` [T1] |
| **just** | Language-agnostic | None. "a command runner, not a build system" [J1] | Lowest: Make-like recipes | Good | Good: module recipes run in the module's directory [J2] |
| **Make** | Language-agnostic | None based on git | Familiar to many, but has quirks such as `.PHONY` [J1] | Good | Good |
| **mise** | Language-agnostic tasks, plus tool installs | `mise run --affected` from git base/head [M2]. Added as experimental in v2026.8.1 [M4] | Medium: TOML, and it is also a version manager | Good | Good: each project has its own `mise.toml` [M1] |
| **moon** | Tier 3 (full) for Bun, Deno, Go, Node, Rust; other languages run as "system" tasks [O1] | `moon ci` runs affected tasks [O2] from base/head and needs full git history [O3] | Medium-high: `.moon/` workspace config plus `moon.yml` per project | Has `moon docker` helpers, but moon runs inside the image [O4] | Medium: moon config in every Example |
| **Nx** | JS-first. Go only through community plugins (`@nx-go/nx-go`, `@naxodev/gonx`) [N2][N3] | `nx affected` from git base/head [N1] | High for non-JS readers | Neutral | Medium: `project.json`/`package.json` plus `nx.json` |
| **Turborepo** | Non-JS projects need a `package.json` wrapper inside a JS package-manager workspace [U1]. Native Go is experimental (`experimentalGoWorkspaces`, needs a root `go.work`) [U2] | Has git-based filtering (not assessed here; moot given the JS-workspace requirement) | Medium | Neutral | Poor for Go Examples: JS scaffolding in a Go folder |
| **Bazel** | Very broad (rules_go [B1], rules_js/rules_ts [B2]) | Precise target-level, but not assessed here | Very high: BUILD files, Starlark, Gazelle | Builds images itself | Poor: BUILD files and a root module graph |
| **Pants** | Go is supported; JavaScript is "beta stage" [P1][P2] | Git-based (not assessed here) | High | Builds Docker images [P1] | Poor: BUILD files, central config |

### Why Task over just and Make

- All three are language-agnostic command runners, and any of them meets the contract. Task wins on: YAML (readers of a cloud/Terraform repo already know it); built-in up-to-date checks with `sources`/`generates` and a `checksum` method [T2]; an official GitHub Action `go-task/setup-task@v2` and a checksum-verifying install script that needs no Go toolchain [T3]; and includes with their own `dir`, `optional` and `internal` [T1].
- just is a very close second. Its modules have been stable since 1.31.0, and module recipes run in the module's directory [J2]. Its README itself says modules "are still missing a lot of features" [J2], and it has no freshness tracking [J1]. It has a GitHub Action, `extractions/setup-just@v3` [J3].
- Make needs no install on Linux and macOS. Its idiosyncrasies (`.PHONY`, tab indentation) are a known barrier for readers [J1], and on Windows it is not native.

### Why change detection belongs in CI, not in the runner

- Examples are independent by rule (map Notes). So "affected" is just "which top-level Example directories have changed files", which is one `git diff` plus `cut`/`sort -u`. It needs no per-Example filter list, so a new Example is picked up automatically.
- Public-repo GitHub Actions on standard hosted runners are free [G1]. A matrix with one job per changed Example keeps runs small and parallel.
- Workflow-level `on.push.paths` / `on.pull_request.paths` can skip CI for docs-only changes. Note the documented edge cases: the workflow always runs if a push has more than 1,000 commits or the diff times out, and matches beyond the first 3,000 changed files are missed [G2]. These filters are workflow-level only. For job-level fan-out, use a "detect" job that outputs a JSON list feeding `strategy.matrix` [G3].
- If a third-party action is used, prefer `dorny/paths-filter@v4` (it compares against the PR base, or the merge-base for pushes, and outputs a `changes` JSON array that fits a matrix) [G3], pinned to a commit SHA. The tj-actions/changed-files compromise (CVE-2025-30066) leaked CI secrets from public repos [G4]. A plain `git diff` script avoids that dependency entirely.
- Task's own `sources` checksums are a local "skip unchanged work" aid [T2], not git-based CI selection. That is fine, because CI selection happens one level up.

### Why not mise (yet)

- mise covers almost everything in one binary: a monorepo mode with `//path:task` names and wildcards such as `mise //...:test`; per-project tools and environment; `config_roots` globs such as `examples/*` [M1]; and `mise run --affected` with `--affected-base/--affected-head`, CI auto-detection for GitHub Actions, `--affected-json` and `--affected-explain` [M2][M3].
- Against it: `--affected` arrived as **experimental** in v2026.8.1 (Aug 2026) [M4], and its behaviour was still changing as late as v2026.11.3 (it now also works outside a monorepo root) [M5]. The remote task cache is still marked experimental [M6]. mise releases very often (v2026.12.2 is the latest as of today) [M7].
- It also nudges toward native toolchains ("tools" per project), while our constraint is Docker-only for readers.
- The repo already has a `.tool-versions` file (`nodejs`), which asdf and mise both read. If maintainers pin native toolchains anyway, mise is the natural upgrade path.

### Why not moon / Nx / Turborepo / Bazel / Pants

- **moon:** a strong polyglot fit (Go and Node are Tier 3) [O1], with good CI support (`moon ci`, `--job/--job-total` sharding) [O3]. But it adds `.moon/` config at the root plus `moon.yml` in each Example, and its Docker flow runs moon inside the image [O4]. That means more moving parts in every Example, for a dependency graph we don't have.
- **Nx:** there is no first-party Go plugin. Go support comes from community plugins [N2][N3]. It is JS/Node-centric.
- **Turborepo:** non-JS projects are modelled as `package.json` packages in a pnpm/npm/yarn/bun workspace [U1], and native Go is experimental [U2]. Go Examples would carry JS scaffolding, which hurts per-Example readability.
- **Bazel / Pants:** most powerful, but the steepest learning curve. BUILD files and a central graph go against "open one folder and understand it alone". Pants JavaScript support is beta [P2]. rules_go needs Bazel ≥ 7.7.0 and recommends Gazelle-generated BUILD files [B1].

## Open trade-offs for the human

1. **Task vs just:** YAML with up-to-date checks (Task), or Make-like syntax that reads more simply (just)? Both satisfy every constraint. The recommendation picks Task, but this is close to a matter of taste.
2. **Pin native toolchains, or stay Docker-only?** If contributors (not readers) should get pinned Go/Node versions on the host, mise becomes attractive: it replaces Task, and the existing `.tool-versions` hints at this. If Docker-only holds for everyone, Task is enough.
3. **CI detection: hand-rolled `git diff` script or `dorny/paths-filter`?** The script has zero third-party supply-chain risk and auto-discovers Examples. The action is more declarative but needs one filter entry per Example (or a glob-to-name convention), plus SHA pinning.
4. **What counts as "changed"?** Changes to shared tooling or conventions (root Taskfile, CI workflow, Example template) probably should trigger *all* Examples. Decide which root paths are "global inputs".
5. **Root Taskfile includes:** Task includes have no glob support [T1], so a root that includes every Example must list them, which drifts. The alternative is no includes at all: just `task -d examples/<name> <task>`.

## Sources

- [T1] Task: Includes. https://taskfile.dev/docs/guide/includes
- [T2] Task: Up-to-date checks (source: https://github.com/go-task/task/blob/main/website/src/latest/docs/guide/up-to-date.md). https://taskfile.dev/docs/guide
- [T3] Task: Installation. https://taskfile.dev/docs/installation ; latest release v3.55.0 (2026-12-01): https://github.com/go-task/task/releases
- [J1] just README, "a command runner, not a build system… No need for `.PHONY` recipes". https://github.com/casey/just/blob/master/README.md
- [J2] just README, Modules section (stabilized in 1.31.0; working directory; "still missing a lot of features"). https://github.com/casey/just/blob/master/README.md#modules
- [J3] just README, GitHub Actions (`extractions/setup-just@v3`). https://github.com/casey/just/blob/master/README.md
- [M1] mise: Monorepo tasks. https://mise.jdx.dev/tasks/monorepo.html
- [M2] mise: Workspace project graph (affected). https://mise.jdx.dev/tasks/workspace-graph.html
- [M3] mise CLI: `mise run` flags. https://github.com/jdx/mise/blob/main/docs/cli/run.md
- [M4] mise v2026.8.1 release notes ("adds experimental `mise run --affected`"). https://github.com/jdx/mise/releases/tag/v2026.8.1
- [M5] mise v2026.11.3 release notes. https://github.com/jdx/mise/releases/tag/v2026.11.3
- [M6] mise: Task caching (artifact cache experimental; sources/outputs stable). https://mise.jdx.dev/tasks/caching.html
- [M7] mise releases. https://github.com/jdx/mise/releases
- [O1] moon docs overview (language tiers). https://moonrepo.dev/docs
- [O2] moon: `moon ci` command. https://moonrepo.dev/docs/commands/ci
- [O3] moon: CI guide (base/head, `MOON_BASE`, full history, `--job/--job-total`). https://moonrepo.dev/docs/guides/ci
- [O4] moon: Docker guide. https://moonrepo.dev/docs/guides/docker
- [N1] Nx: Affected. https://nx.dev/docs/features/ci-features/affected
- [N2] `@nx-go/nx-go` (community plugin). https://www.npmjs.com/package/@nx-go/nx-go
- [N3] Nx PR adding the `@naxodev/gonx` community plugin to the registry. https://github.com/nrwl/nx/pull/31034
- [U1] Turborepo: Multi-language guide. https://turborepo.dev/docs/guides/multi-language
- [U2] Turborepo: Go guide ("Native Go workspace support is experimental"). https://turborepo.dev/docs/guides/tools/go
- [B1] rules_go. https://github.com/bazel-contrib/rules_go
- [B2] rules_js. https://github.com/aspect-build/rules_js
- [P1] Pants: Welcome to Pants. https://www.pantsbuild.org/stable/docs/introduction/welcome-to-pants
- [P2] Pants: JavaScript overview ("Javascript support is beta stage"). https://www.pantsbuild.org/stable/docs/javascript/overview
- [G1] GitHub Actions billing (standard runners free in public repos). https://docs.github.com/en/billing/concepts/product-billing/github-actions
- [G2] GitHub Actions workflow syntax (`paths` filters and diff limits). https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax
- [G3] dorny/paths-filter. https://github.com/dorny/paths-filter
- [G4] CISA alert on CVE-2025-30066 (tj-actions/changed-files). https://www.cisa.gov/news-events/alerts/2025/03/18/supply-chain-compromise-third-party-github-action-cve-2025-30066
