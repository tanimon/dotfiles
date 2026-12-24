---
date: 2026-03-28
trigger: "Agent uses wrong chezmoi file pattern or mishandles modify_ scripts"
paths:
  - "**/modify_*"
  - "**/*.tmpl"
  - ".chezmoiignore"
  - ".chezmoiscripts/**"
---

# chezmoi Patterns

Project-specific rules for working in this chezmoi dotfiles repository.

## File Type Selection

When adding or modifying managed files, choose the right chezmoi pattern:

| Pattern | When to use | Example |
|---------|-------------|---------|
| `.tmpl` (regular template) | chezmoi fully owns the file; no external tool modifies it | `dot_gitconfig.tmpl`, `dot_claude/settings.json.tmpl` |
| `create_` | Provision-once files that should not be overwritten on subsequent applies | (none currently in this repo) |
| `modify_` script | Runtime-mutable files where chezmoi owns a subset of keys (e.g., IDE configs) | `dot_config/karabiner/modify_karabiner.json` |
| `.chezmoiignore` + `run_onchange_` | Files managed entirely by external tools (plugin state, extension lists) | `dot_config/gh/extensions.txt` + `.chezmoiscripts/run_onchange_after_install-gh-extensions.sh.tmpl` |

## modify_ Script Safety

- Always include `set -e` at the top
- Never use OS guards (`{{ if eq .chezmoi.os "darwin" }}`) that wrap the entire script — on non-matching OS the script outputs nothing and chezmoi deletes the target。包んではいけないのは `modify_` だけで、`run_` スクリプトは描画結果が空なら実行されない(chezmoi 2.75.0 で実測)ので、shebang ごと包んでよい
- Use `printf '%s\n'` (not `printf '%s'`) to preserve trailing newlines stripped by `$(cat)`
- For new-machine bootstrap (empty stdin), seed a minimal valid document inside the script before merging (see the `Bootstrap` block in `dot_config/karabiner/modify_karabiner.json`); never emit empty output
- See `dot_config/karabiner/modify_karabiner.json` for a well-documented example of partial JSON management
- Never target a path that may be a symlink managed outside this repo (e.g. `~/.claude.json`, which nono re-links to its real file (`~/.claude/.claude.json` on nono 0.79.0, not re-measured on 0.81.0) on every `nono run --profile claude-seal`; the topology has changed before, so check it with `ls -la` before relying on it) — chezmoi reads through the symlink for stdin but writes a plain file back, silently deleting the symlink. 管理が要るなら symlink ではなく実体を target し、symlink を `.chezmoiignore` に入れる。`~/.claude.json` は chezmoi で管理しないので、symlink と実体の**両方**を `.chezmoiignore` に入れる(前者だけでは一括 add が実体を拾う)。
- モードも固定したいときは、接頭辞を `modify_private_<名前>` の順に書く(chezmoi 2.75.0 で実測。`modify_` として動き、0600 で配置される)。逆の `private_modify_<名前>` は、`modify_<名前>` という名前の通常ファイルとして黙って配置され、本来の target は管理から外れる。名前を変えたら `chezmoi managed --source "$(pwd)"` で target のパスを確かめる
- `modify_` が管理するファイルを別のプロセスが書いている最中に `chezmoi apply` を流すと、内容を失いうる(原因は未確定)。流す前にバックアップを取る

## サンドボックスの中の `chezmoi add`

エージェントの Bash で `chezmoi add` を打つと、状態 DB(`~/.config/chezmoi/chezmoistate.boltdb`)に書けず「operation not permitted」の exit 1 になる(chezmoi 2.75.0、ネイティブの Bash サンドボックスで実測)。source への配置はその前に済んでいるので、作り直す前に source を見る。chezmoi は source のディレクトリを走査するので状態 DB への登録は要らず、作業中の worktree に命名規約どおりのファイルを直接置けばよい。DB を書ける場所へ向けるなら `--persistent-state` を使う。

## `chezmoi diff` の読み方

- **`chezmoi diff` の出力に `diff --git` ヘッダは無い。** このマシンの chezmoi は `[diff] command` が `chezmoi-json-diff`
  (`diff -u --label`)なので、`chezmoi diff | grep '^diff --git'` は差分があっても 0 件になる。apply で変わるファイルの一覧は
  `chezmoi status` で見て、差分の中身は `chezmoi diff` をそのまま読む。chezmoi-json-diff は JSON のキーの並びとファイルモードの差を
  出さないので、status に載っても diff が空のファイルがある(apply でバイト列やモードは変わる)。

## Declarative Sync Pattern

For files managed by external tools (plugins, extensions):
1. Maintain a text list of entries (one per line)
2. Use `run_onchange_` script tracking the list's hash
3. Script installs/adds each entry from the list
4. Use a `scripts/update-*.sh` helper to regenerate the list from current state
5. Removal requires manual action — removing a line does not uninstall

Examples: gh extensions (`dot_config/gh/extensions.txt` + `.chezmoiscripts/run_onchange_after_install-gh-extensions.sh.tmpl` + `scripts/update-gh-extensions.sh`)

同期は source から外部ツールへの一方向にし、双方向にしない:

- 双方向にすると正本が増え、マシンごとに食い違った JSON のマージが要る。追記だけのマージでは削除が伝わらない。共有が要るのは登録の一覧だけで、インストールや有効化の状態はマシン固有なので `.chezmoiignore` で外す。
- アプリが実行時に書いた変更を `run_after_` で source へ写す方法は間に合わない。chezmoi は「source state を計算 → target を上書き → `run_after_` を実行」の順に動くので、読む時点で変更はもう上書きされている。
- `chezmoi merge` は対話専用。`chezmoi re-add` は、`run_` スクリプトの中では状態 DB のロックで動かず、テンプレートを飛ばす。

外部ツールが書き込む設定ファイルを、chezmoi 所有の `.tmpl` も毎 apply で再レンダリングする（= 2 者が同じファイルを取り合う）場合だけ、ハッシュゲート(`run_onchange_`)ではなく無条件で毎回実行する `run_after_` を使う。競合する `.tmpl` が無ければ `run_onchange_` で足りる。例: `apm-install` が書くのは `~/.claude.json` の `mcpServers` と `~/.codex/config.toml` の `[mcp_servers.*]` で、どちらも chezmoi は管理しないので `run_onchange_after_apm-install.sh.tmpl`。

取り合う場合に `run_onchange_` で足りないのは、`.tmpl` がスクリプトの見ているハッシュと無関係に毎回再レンダリングされ、「直前に上書きされたか」とゲートの条件が一致しないため。変更直後の 1 回目の apply は必ず通り、変更の無い 2 回目以降の apply で外部ツールの書き込みがエラー無しで消える。確かめるときは、何も変えずに apply を 2 回続けて、書き込みが残っているかを見る。
