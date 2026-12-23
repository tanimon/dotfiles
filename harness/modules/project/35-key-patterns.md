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
