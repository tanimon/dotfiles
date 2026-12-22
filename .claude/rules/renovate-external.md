---
date: 2026-04-12
trigger: "Agent breaks Renovate adjacency contract in .chezmoiexternal.toml"
paths:
  - ".chezmoiexternal.toml"
  - "renovate.json"
---

# Renovate + .chezmoiexternal.toml

Rules for managing external dependencies in `.chezmoiexternal.toml` with Renovate auto-updates. `dot_apm/apm.yml` には Renovate 管理対象が無い（`dependencies.mcp` のみ。経緯は `docs/solutions/tooling-decisions/apm-skills-vs-native-claude-code-marketplace.md`）。

## Renovate Contract — .chezmoiexternal.toml

`url` は完全なコミット SHA を埋めた GitHub の archive URL にし、次の行に `# renovate: branch=<branch>` を置く(`renovate.json` の regex manager がこの 2 行を 1 つの regex で読む)。当たらないエントリは Renovate が黙って更新しなくなるので、`just check-conventions` が各 `url` をその regex で検査する。

**Why archive, not git-repo:** chezmoi's `git-repo` type has no `ref` field — there is no way to pin a `git-repo` entry to a specific commit. `type = "archive"` embeds the SHA in the URL, achieving actual supply-chain pinning. chezmoi v2.70.1+ enforces strict TOML parsing and rejects unknown fields.

## Adding a New External Entry

1. Add the TOML block with `type = "archive"` (a whole directory; narrow with `include`) or `type = "archive-file"` (one file, named by `path`)
2. `url` と `# renovate:` の行を上の形で書く
3. Add `stripComponents` to strip the archive's top-level directory (`1` for the repo root; deeper when the target is a subdirectory — the ECC entries use `2` / `3`)
4. Include `refreshPeriod` for chezmoi's own refresh cycle
5. Verify Renovate detects the entry: check the Renovate dashboard or dry-run

## Existing Entries

エントリと取り込む理由は `.chezmoiexternal.toml` のコメントにある。rules/typescript・rules/web は `include` にファイルを列挙しているので、upstream の追加・改名には追随しない(改名されると古いファイルが管理外のまま残り、読み込まれ続ける)。ECC の SHA を上げる PR では、`rules/{typescript,web}/` のファイル一覧が変わっていないかを確認する。

## ここに入れないもの — 配布元がパスを所有する外部スキル

`.chezmoiexternal.toml` が使えるのは、**展開先を chezmoi が単独で所有する**外部リソースだけ。専用インストーラと更新機構を持つツールのスキルは対象外で、そのツールの方式に従う。

**Orca（`stablyai/orca` の `skills/*`）:** `npx skills add https://github.com/stablyai/orca --skill <name> --global`（headless なら `orca skills install --skill <name>`）を使う。理由は 2 つ:

- **バージョン一致が壊れる。** 公開されている `SKILL.md` は 3.5KB の discovery stub で、実体のガイドは `orca skills get <name>` がインストール済み Orca バイナリのバージョンに合わせて返す。stub をバイナリと無関係に Renovate で SHA 更新すると、この設計が意図的に避けているドリフトを自分で作ることになる。
- **所有権が衝突する。** Orca は正本を `~/.agents/skills/<name>/` に置き、`~/.claude/skills/<name>` から相対 symlink を張り、install receipt で更新・削除・ドリフトを追跡する。Orca のドキュメントは "Orca never replaces a path it does not own" と明記しており、chezmoi が置いたファイルはアプリ内アップデータから永久に Skipped / Needs attention 扱いになる（`stablyai/orca` の `docs/reference/agent-skill-provider-paths.md`）。

`~/.agents/` は `.chezmoiignore` 済みなので、この方式で入ったスキルはリポジトリに現れない。新マシンでは `npx skills add` の再実行が必要 — 宣言的な再現性より配布元の所有権を優先した判断。

## Related

- `renovate.json` — Renovate configuration with regex custom manager
- `docs/solutions/integration-issues/chezmoi-external-script-repo-with-renovate-sha-pinning.md` — Detailed solution record
