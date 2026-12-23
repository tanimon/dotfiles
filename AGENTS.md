<!-- 自動生成 — 直接編集しないこと。Source: harness/modules/ + harness/project.json。再生成: just harness-sync / 検査: just check-instructions -->

# AGENTS.md

This file provides guidance to agents other than Claude Code — Codex and Cursor both read `AGENTS.md` from the project root — when working with code in this repository. The shared sections are identical to what Claude Code receives via `CLAUDE.md` — both files are generated from the same Content Modules under `harness/modules/` — and each file additionally carries one section that applies only to its own readers.

## Notes for non-Claude agents

This section records what does **not** apply to you, because the repository also configures Claude Code and it is easy to mistake its machinery for repository-wide instructions. (Markdown links inside `harness/modules/` are written relative to the repository root, because the modules are composed into files that live there.)

- **Claude Code slash commands do not exist here.** `/harness-reflect`, `/harness-review` and similar are Claude Code entry points. Use the `just` recipes (`just lint`, `just harness-sync`, `just check-instructions`) and the documents under `docs/` directly.
- **`~/.claude/` is a deploy target, not your configuration.** Paths under `~/.claude/` are described below because this repository generates them from `dot_claude/`. They are not where your own settings live, and editing them does not change your behavior.
- **The nono wrapper is on Claude Code's launch path only.** `claude-nono` in `dot_config/zsh/sandbox.zsh` wraps `claude`. Whatever isolation you run under is configured by your own product, not by this repository. Do not assume the grants in `dot_config/nono/profiles/claude-seal.json` apply to you.
- **Global instructions are out of scope for this file.** `AGENTS.md` here covers this repository only. Your user-global instructions live in `~/.codex/AGENTS.md`, which chezmoi generates from the same shared body as Claude Code's `~/.claude/CLAUDE.md` (`.chezmoitemplates/agent-instructions-common` via `dot_codex/AGENTS.md.tmpl`) — a separate mechanism from this file, which comes from `harness/`.

## What This Is

A chezmoi-managed dotfiles repository for macOS. Source directory is `~/.local/share/chezmoi/`, targeting `~/` as the destination.

## Common Commands

`chezmoi --help` covers the everyday subcommands (`apply`, `diff`, `add`, `edit`, `managed`, `data`). The ones below are not guessable from a tool's own help:

```sh
# Linting (`lint` mirrors CI — a subset of these checks also runs on commit via prek, see .pre-commit-config.yaml; requires the tools in `mise.toml`)
just lint-fast                 # 手元の既定。全件は `just lint`
pnpm exec secretlint '**/*'   # Scan for leaked secrets only

# Branch / PR context — replaces the fetch + merge-base + diff --stat + gh pr view chain.
# Never touches the worktree, the index, HEAD, or branch state (git fetch updates remote-tracking refs)
bash scripts/pr-context.sh [<base>]   # base defaults to origin/main; PR_CONTEXT_SKIP_FETCH=1 when offline

# Agent instructions (CLAUDE.md / AGENTS.md / .cursor/rules are GENERATED — see below)
just harness-sync              # Regenerate them from harness/modules/ + harness/project.json
just check-instructions        # Fail if a generated file was hand-edited (drift)

# Security alerts (scheduled weekly in CI, also manual)
gh workflow run security-alerts.yml  # Trigger security alert sweep manually
```

## Architecture

### `.chezmoiexternal.toml`

Pulls external archives into the managed tree with auto-refresh. The entry list lives in `.chezmoiexternal.toml` itself, with each group's rationale in its comments — do not copy it here, it drifts. エントリの足し方と、commit SHA を URL に埋める理由は `.claude/rules/renovate-external.md`。

### Directory Layout

Only directories whose contents carry a contract an `ls` would not reveal are listed. `darwin/`, `windows/`, `scripts/`, and `test/` hold exactly what their names say; all four are repo-only (`.chezmoiignore`d, never deployed to `~/`).

| Directory | Purpose |
|-----------|---------|
| `dot_claude/` | Claude Code config (`~/.claude/`): settings (`settings.json.tmpl`), rules, plugins, scripts (hooks), skills, keybindings |
| `dot_apm/` | APM (microsoft/apm) global manifest `apm.yml` — declares MCP servers only, deployed to `~/.apm/apm.yml`. Operating contract in `dot_apm/CLAUDE.md` |
| `dot_config/nono/` | nono sandbox policy: `profiles/claude-seal.json` (the boundary), `packs.txt` (declarative pack list) |
| `.cursor/rules/` | 生成される Cursor の Project Rule(`.mdc`)。chezmoi からは不可視(source 直下の `.` 始まりは `.chezmoi*` を除き source state に入らない)なので `.chezmoiignore` の記載は不要 |
| `GLOSSARY.md` | Shared domain vocabulary (entities, named processes, status concepts) — relevant when orienting to the codebase or discussing domain concepts. Format and conventions in `docs/agents/domain.md` |
| `CONCEPTS.md` | **Deprecated** predecessor of the glossary. Read-only archive: keeps the longer background paragraphs that don't fit the glossary's one-to-two-sentence limit — **read the relevant section before deciding on permission rules, boundary exclusions, verification design, or `modify_` partial ownership** (inventory in `docs/agents/domain.md`). Never add new terms here |

## Verification

```sh
just lint-fast                 # 手元の既定。全件は `just lint`
chezmoi apply --dry-run --source "$(pwd)"   # この branch が配置するものを見る(素だと main を見る)
```

`just --list` enumerates the individual recipes — do not maintain a copy of that list here, it drifts. `lint-fast` skips the `slow` group; pre-push runs the suites the push affects. A recipe goes in the `local-only` group only when CI cannot run it. CI job steps get their tools from `.github/actions/setup-lint`, the only place their action pins are written — except `actions/checkout`, which every job must run first to read that local action (ADR 0013; tool versions: `mise.toml`, ADR 0023). Green locally does not guarantee green in CI: CI runs on ubuntu, and BSD/GNU differences in `stat` / `sed` / `grep` can turn CI red while local is green. After pushing, check the PR's CI before reporting done.

For similar past issues, search `docs/solutions/`.

検証コマンドは手で組まない。`shellcheck -x <files>` や `shfmt -i 4 -d <files>` を並べず `just lint` か個別レシピを呼ぶ — 手組みは対象の漏れや `-i 4` の落としで CI と静かにずれる。ブランチ / PR の状態も同じ理由で `bash scripts/pr-context.sh` を使う。

繰り返された誤りのうち仕組みが止めるものは、[ルールと強制の仕組みの対応表](docs/agents/rule-enforcement.md)に載せる。訂正を受けたら、文書を足す前にまず強制の仕組みを作れないかを考え、作ったらこの表に 1 行足す。

## Known Pitfalls

### chezmoi CLI & File Management

- **`chezmoi add --autotemplate` breaks JSON** — `:` and `/` get over-substituted. Use `chezmoi add --template` + manual `sed` for homeDir substitution instead.
- **`.chezmoiignore` silently skips** — If `chezmoi add` does nothing, check `.chezmoiignore`.
- **`.chezmoiignore` `*.txt` is root-level only** — `*.txt` does NOT match nested paths like `.config/gh/extensions.txt`. Use `**/*.txt` for recursive matching, or add explicit entries for nested files. Always verify with `chezmoi managed --source "$(pwd)" | grep <pattern>`.
- **`.chezmoiignore` bare filenames match target paths** — `.chezmoiignore` evaluates target paths, not source filenames. Adding `.gitignore` blocks `dot_gitignore` → `~/.gitignore` deployment because the target path is `.gitignore`. Likewise, non-prefixed source files (`README.md`, `LICENSE`) are still managed and need explicit entries to stay out of `~/`. `dot_` / `private_` are name-mapping conventions, not a gate on whether chezmoi treats a file as a source.
- **chezmoi のファイル種別の選び方と `modify_` スクリプトの書き方** — `.claude/rules/chezmoi-patterns.md`。`modify_` は stdout が空だと配置先を消す。
- **Never edit deployed targets directly** — Always edit the chezmoi source file (under `~/.local/share/chezmoi/`), never the deployed target under `~/`: changes there are overwritten on the next `chezmoi apply` and are not version-controlled. `chezmoi source-path <target>` finds the source file for any managed target.
- **`docs/` は commit される** — spec と plan(置き場所: `docs/agents/issue-tracker.md`。旧 `docs/plans/`)と EGM の設計書(`docs/designs/`)と `docs/solutions/`(書式は `docs/solutions/README.md`)が対象。個人情報や機密は書かない。`just scan-sensitive` が全ファイルを検査する("Identity leak guard")。
- **Do not judge `modify_*` files by extension** — `dot_config/karabiner/modify_karabiner.json` has a `.json` extension but is a bash script. Add `! -name 'modify_*'` exclusions to file-type-based linter/formatter globs (`*.json`, `*.yaml`, etc.). Also include `modify_` patterns in pre-commit excludes.
- **`~/.claude.json` は nono が張る symlink で、トポロジは変わりうる — 仮定せず、書く前に必ず `ls -la` で確かめる。** symlink 越しに書き戻すと平のファイルに置き換わる。手で消しても次の nono 起動で戻る。`.chezmoiignore` は symlink と新旧の実体の 3 つを除外している(どれも消さない)。APM も symlink を壊すので、**`apm install --global` は素で叩かず `bash scripts/apm-install-global.sh` を使う**。**手で de-link したときは、戻す `mv` の前に、de-link 前に `readlink ~/.claude.json` で控えた実体のパスが存在しないことを必ず確認する** — 怠ると、de-link 中に nono が復活させた実体を symlink で上書きして設定を失う。仕組みと実測は `dot_apm/CLAUDE.md` の「`~/.claude.json` symlink と APM」節。
- **symlink と現行の実体の 2 パスはどちらも消せない** — 両パスがそれぞれなぜ必要かと測定手順は [chezmoi-modify-script-symlink-target.md](docs/solutions/integration-issues/chezmoi-modify-script-symlink-target.md) の追記節。
- **`chezmoi apply` deploys from `main`, not from your branch** — The chezmoi source directory `~/.local/share/chezmoi` is a *separate git worktree pinned to `main`*; feature work happens in sibling worktrees (`~/orca/workspaces/chezmoi/<name>`). chezmoi resolves its source from its own config, not from the current directory, so `chezmoi diff` and `chezmoi apply` therefore read `main`'s templates and show **nothing** for unmerged branch changes — which reads as "no drift", not as "wrong source". Verify branch changes against the worktree instead: every read-only chezmoi command that reads source state needs `--source "$(pwd)"` (`managed`, `ignored`, `diff`, `apply --dry-run`, and `execute-template`, which for templates also needs `--config test/fixtures/chezmoi-personal.toml`). Deploy only after the branch merges (`git -C ~/.local/share/chezmoi rev-parse --abbrev-ref HEAD` confirms which branch the source is on). worktree からの本番の `apply` は未マージの変更を `~/` に配置するので、配置先を読まないと確かめられない検証に限り、リンク先の文書の Guidance 節にある対象を絞った形(`apply --force --source "$(pwd)" -- <target>`)で打つ。The check passes *vacuously* — see [verification through the wrong resolution path](docs/solutions/workflow-issues/verification-through-the-wrong-resolution-path.md).

### Template Syntax

- **Template escaping** — To output literal `{{ .chezmoi.homeDir }}` in a `.tmpl` file, use `{{ "{{ .chezmoi.homeDir }}" }}`.
- **テストとスクリプトでのテンプレートの描画に `chezmoi execute-template` を手で組まない** — bash で `scripts/chezmoi-render.bash` を source し、`render_init` の後に `render_template` を使う(zsh では動かない)。`--init --promptString` は、テンプレートが参照する `.data`(`.ghOrg`・`.profile`)を埋めない。`[data]` の正本は `test/fixtures/chezmoi-<profile>.toml` なので、別に書かない。
- **`scripts/update-brewfile.sh` regenerates the whole Brewfile, drift included** — it runs `brew bundle dump --force`, so its diff is "this machine's current state" and not "the one package you just installed" — on a machine with packages installed outside chezmoi that is a ~100-line diff of unrelated taps/casks/mas apps. To add a single package, hand-add the one `brew "..."` line in alphabetical position, note in the commit that the file is no longer a faithful dump, and reconcile the accumulated drift as its own separate change. Verify with `git diff --stat darwin/Brewfile` that exactly one line was added and none removed.

### Script Safety

- **Hook scripts: set one-shot flags after guards, not before** — When using `/tmp` flag files for "run once per session" behavior, place the `touch` **after** context guards (directory exclusions, git checks), not before. If the flag is set before guards, a non-project context (e.g., `$HOME`) consumes the one-shot flag, and navigating to a project later in the same session silently skips the hook.

### External Constraints & Tool Integration

- **Git commit signing** — 対話ターミナルの git は 1Password SSH agent で署名するので、1Password が動いていないと commit が失敗する。**Claude Code の git は別**で、`dot_config/git/claude-code.inc` がローカルの専用鍵に差し替える(理由と鍵の置き場所は同ファイルのコメント)。その公開鍵を GitHub に **signing key として登録**するのは人手ステップで、未登録だと Unverified になり、`required_signatures` ルールのあるリポジトリ(このリポジトリを含む)ではマージできない。
- **Plugin marketplace renames silently break `enabledPlugins`** — When the `plugin@marketplace` key in `settings.json.tmpl` stops matching the upstream name, the plugin stops loading with no error. After any upstream rename, verify with `claude plugin list` that the key you expect is present.
- **`git diff | grep '^[+-]'` verifies nothing** — `diff.external = difft` strips the `+`/`-` prefixes, so the grep matches zero lines and looks like a pass. Use `git diff --no-ext-diff`. The rule lives in `dot_claude/rules/claude-code/bash-tool.md`; see also [verification through the wrong resolution path](docs/solutions/workflow-issues/verification-through-the-wrong-resolution-path.md).
- **Moving an entry out of `permissions.ask` widens more than the `deny` prefixes catch** — Permission rules are prefix matches, so a narrow `deny` such as `Bash(git push --force:*)` only fires when the flag immediately follows the command; `git push origin main --force` and `git push origin +main` match no `deny` entry at all. Before moving any entry out of `ask`, enumerate the argument spellings the remaining `deny` rules do **not** match. If write intent can migrate into a flag position, the entry stays in `ask` **unless a third channel enforces it**; a narrow `deny` is not a substitute for a broad `ask`. See the Tier 1 enforceability requirement in `docs/superpowers/specs/2026-07-25-permission-tier-model-design.md`.
- **`PreToolUse` フックは、rule syntax で表現できない判定の受け皿になる(ただし Tier 1 ではなく hook-enforced という別枠)** — 引数位置に依存しない判定が書ける。`ask` から外す前に次の 3 点を設計判断として明記する: (1) 未配置・未配線・クラッシュ時は**フェイルオープン**するので、最も一般的な綴りの `deny` 行を多層防御として残す。(2) alias・シェル関数・`eval` / `bash -c` の内側・`gh api` 経由の等価操作は素通りする。(3) 読み切れない入力を `ask` に倒す判定を「認識に成功したセグメント」の内側にだけ置くと、認識が外れた瞬間に保険ごと無効になる。認識の失敗自体を fail-closed に落とす経路を用意する。実装の要点は `.claude/rules/git-push-guard.md`。

### nono Sandbox

nono プロファイル(`dot_config/nono/profiles/`)を編集するときの落とし穴(テンプレート化の禁止・`bypass_protection` と `filesystem.deny` の効き方・`nono why` と `nono profile schema` の限界・pack profile の名前解決)は `dot_config/nono/CLAUDE.md` の「Profile editing pitfalls」節にある。

- **`nono run` needs `--allow-cwd`** — `workdir.access` sets the access *level*, not the grant. Without the flag the working directory is denied outright (`Sandbox denial: … (read)`) and nono falls back to an interactive prompt a non-interactive run cannot answer. Any wrapper must pass it, or stay inside a directory the profile already grants (e.g. `~/ghq`).
- **MCP stdio servers do not pass through zsh wrapper functions** — MCP entries (declared in `dot_apm/apm.yml`, written by APM into `~/.claude.json`'s `mcpServers` and `~/.codex/config.toml`'s `[mcp_servers.*]`) are exec'd directly, so a `foo()` wrapper defined in `dot_config/zsh/` never runs for a server whose `command` is `foo`. For a server that *does* need a wrapper's behaviour, the flag must go in `args` or the command must point at a shim script.
- **APM の MCP の所有は lock の Target 単位の記録で決まる** — `dot_apm/apm.yml` から外したサーバーは、lock が所有者と記録した Target からだけ消える。同名の既存エントリは prune されず、定義が違えば install が exit 1 になる(APM 0.35、#349)ので、`apm.yml` と同じ名前で手書きしない。実測と回避策は `docs/adr/0006-apm-owns-only-the-mcp-servers-table-of-codex-config.md`。
- **Verify Homebrew formula names before uninstalling** — a formula name can differ from the command it installs, and `brew uninstall <wrong-name>` silently no-ops and leaves the tool installed. Confirm with `brew list | grep <name>` after any removal.

## Agent docs

### Issue tracker

Issues live in this repo's GitHub Issues (`tanimon/dotfiles`, via the `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles, each label string equal to its name. `triage` does not create labels itself — see the creation commands in `docs/agents/triage-labels.md`.

### Domain docs

Single-context, on mattpocock-skills' default layout: the glossary is `GLOSSARY.md` (`CONCEPTS.md` is its deprecated predecessor, kept as a read-only archive) and ADRs live in `docs/adr/` — distinct from `docs/solutions/`, which records past breakages rather than decisions. See `docs/agents/domain.md`.

### Key Patterns

**`dot_apm/apm.yml` + APM (microsoft/apm)** — MCP サーバーだけを宣言する APM のグローバル manifest(`~/.apm/apm.yml` に配置)。Skills / plugins は APM ではなく Claude Code ネイティブの marketplace で管理する(次項)。ターゲットの二重宣言・APM の所有境界・`~/.claude.json` symlink との関係・手動 `apm install` が apply で消える点など運用上の契約は `dot_apm/CLAUDE.md`(`dot_apm/` 配下の作業時に読み込まれる)にまとめてある。

**`dot_config/karabiner/modify_karabiner.json`** — `~/.config/karabiner/karabiner.json` の `profiles[*].complex_modifications.rules` だけを所有する部分管理(`modify_` スクリプト。ルールの実体は `complex_modifications.json`)。所有範囲・空 stdin の扱い・ファイルモードの挙動は `dot_config/karabiner/CLAUDE.md`(`dot_config/karabiner/` 配下の作業時に読み込まれる)にまとめてある。Smoke-tested by `just test-modify`.

**Skill/plugin management via native Claude Code marketplace** — Skills and plugins are managed by Claude Code's own marketplace mechanism, not APM: only it namespaces Skills per plugin (`plugin:skill`). `dot_claude/settings.json.tmpl` declares `enabledPlugins` and `extraKnownMarketplaces`. There is deliberately **no automation** for marketplace registration — `extraKnownMarketplaces` alone does not fetch a marketplace, so on a new machine run `claude plugin marketplace add <owner/repo>` once per `github`-source marketplace listed there. Trade-offs: `docs/solutions/tooling-decisions/apm-skills-vs-native-claude-code-marketplace.md`. `nono@nolabs-ai` has no `extraKnownMarketplaces` entry on purpose (see the comment above that key in `settings.json.tmpl`).

**リポジトリの場所ベースの gitignore 切り替え(includeIf)** — Working Document(`docs/superpowers/` など)を仕事リポジトリでは除外し個人リポジトリでだけ commit する仕組みと不採用案は、`.claude/rules/gitignore-includeif.md`(関連ファイルを扱うときだけ読み込まれる)にある。

**Identity leak guard(`scripts/scan-sensitive-info.sh`)** — このリポジトリは **public** なので、work 用 GitHub org 名とローカルアカウント名を git 管理下のファイルに**書かない**(散文中の言及・プロジェクトスラグ `-Users-<user>--` の形も含む。テンプレートでは `{{ .ghOrg }}`、例示はプレースホルダにする)。CI が強制するのは形のパターンだけで、散文中の名前は手元の `just scan-sensitive` しか見つけないので、push の前に手元で流す。ガードの仕組み・出力の redact・allowlist の書式は `.claude/rules/identity-leak-guard.md`。

**Claude Code sandbox (nono)** — `claude-nono` in `dot_config/zsh/sandbox.zsh` (on trial; plain `claude` is unwrapped) runs Claude Code inside [nono](https://github.com/nolabs-ai/nono) (Homebrew, macOS Seatbelt / Linux Landlock, deny-all default), extending the official `nolabs-ai/claude` pack via `dot_config/nono/profiles/claude-seal.json`. See `dot_config/nono/CLAUDE.md` for the full policy detail (egress control, git/gh-inside-the-boundary, 1Password signing, accepted security residuals, the native Bash sandbox).

**Command Guard hooks** — `dot_claude/scripts/executable_git-push-guard.sh` と `executable_curl-localhost-guard.sh` は `PreToolUse`(`matcher: "Bash"`)で走り、`deny` / `ask` / 無出力だけを返す。`allow` は返さない: フックの `allow` は ask ルールに負ける(`docs/adr/0009-command-guard-hooks-gate-without-allow.md`)。フックが死ぬと確認は外れる(フェイルオープン)。判定と残存リスクは `.claude/rules/git-push-guard.md` と `.claude/rules/curl-localhost-guard.md`、共有の reader は `.claude/rules/shell-reader.md`。ほかのフック(通知・worktree の seeding・secretlint)は `dot_claude/scripts/CLAUDE.md`。

**Harness self-improvement loop** — Local-only, PR-gated. A SessionEnd hook
(`harness-reflect-trigger.sh`) records substantial sessions (>= 10 assistant turns) to
`~/.claude/harness/pending.jsonl` — deterministic, no LLM. Claude Code's `/harness-reflect`
slash command extracts learnings from the current session and pending transcripts into
`~/.claude/harness/queue.md`. Claude Code's `/harness-review` (nudged by the SessionStart briefing when
overdue >7 days) runs `harness-doctor.sh`, triages the queue against existing rules, and
opens one PR per run; humans review and merge — no auto-apply. Runtime state in
`~/.claude/harness/` is chezmoi-ignored; only rule changes are version-controlled. All
monitoring is deterministic shell — the briefing prints a status block every session
except unattended runs (`HARNESS_UNATTENDED=1`), so silence elsewhere signals a dead hook, and a warning that stays for weeks is itself a harness bug to queue. Design:
`docs/superpowers/specs/2026-07-06-harness-engineering-rebuild-design.md`.
人の起動に頼らないよう、抽出と選別(採用があれば draft PR まで)は launchd の週次ジョブでも回る(ADR 0012。plist は `private_Library/LaunchAgents/local.dotfiles.harness-weekly.plist.tmpl`、入口は `dot_claude/scripts/executable_harness-weekly.sh`)。入口スクリプトは nono の内側から書けるので、nono はスクリプトの中ではなく plist で掛ける。起動方法・heartbeat・lock・予算は `.claude/rules/harness-weekly.md`。
ループの PR は Guarded Path(Evaluator と改善ループ自身)を変えられない(ADR 0011)。

**Harness sync seam (`harness/`)** — runtime(Claude Code / Codex / Cursor / APM)を Capability Probe で検証し、このリポジトリの指示文(Content Module)を Target へ同期する repo-only ツール。使い方は `bash harness/bin/harness.sh --help`、同期の範囲を指示文に限る理由は ADR 0005。manifest は 2 つある: `harness/project.json` がこのリポジトリの 3 Target を持ち、`harness/manifest.json` はグローバル用で **runtime 宣言のみ、`targets` は空のまま**にする(グローバル指示は chezmoi テンプレートが合成する)。

**Generated agent instructions (`CLAUDE.md` / `AGENTS.md` / `.cursor/rules/dotfiles.mdc`)** — この 3 ファイルは**生成物**。Source は `harness/modules/` の Content Module 群で、`harness/project.json` がどの Target がどのモジュールを持つかを宣言する。直したら `just harness-sync` で再生成する。分割の原則は **「このリポジトリについての事実」= `harness/modules/project/` / 「あなた(この製品)がここでどう動くか」= `harness/modules/runtime/`**。`dot_claude/` や `~/.claude/` への言及も、リポジトリの中身の説明であるかぎり共有側に置く(Codex がこのリポジトリを編集するのに必要な事実だから)。`AGENTS.md` は Codex が黙って切り捨てる 32 KiB(`project_doc_max_bytes`)に収める。設計: `docs/superpowers/specs/2026-09-12-project-instruction-sync-design.md`

**Global agent instructions (`~/.claude/CLAUDE.md` / `~/.codex/AGENTS.md`)** — グローバル指示は `harness/` を通らず、chezmoi テンプレートだけで合成する(ADR 0005)。合成の構成・rules の取り込み方・検査は `.claude/rules/global-agent-instructions.md`(その rule の `paths` に挙げたファイルを扱うときだけ読み込まれる)。

**Autonomous review (`review-verify`)** — 入口 skill `dot_claude/skills/review-verify/` が Workflow `dot_claude/workflows/review-verify.js` を起動し、既存のブランチにレビュー修正ループと動作確認だけをかける(実装・push・PR の作成はしない)。設計判断は ADR 0007・0014・0020・0022。
