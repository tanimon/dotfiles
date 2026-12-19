---
date: 2026-09-28
trigger: "Bash ツール・サンドボックス・権限照合の同じ落とし穴を、リポジトリを跨いで毎回再発見していた"
---

# Bash ツール・サンドボックス・権限照合の落とし穴

Claude Code 専用のルール。どのリポジトリでも成立する。

## Bash ツールは zsh で動く

- **bash の書き方とずれる 4 つの option は `~/.config/zsh/claude-code.zsh` が bash 側に寄せてある**(各 option が
  止める書き方はそのファイルのヘッダコメント)。書き方に効くのは配列で、`ksh_arrays` により添字は 0 から、`$arr` は
  先頭の要素だけになる(全要素は `"${arr[@]}"`)。`== not found`・`bad substitution`・`no matches found`・
  `command not found: git -c …` が出たら、最新の `~/.claude/shell-snapshots/*.sh` に
  `noequals` `ksharrays` `nonomatch` `shwordsplit` が写っているかを確かめる。
  他のシェルでも同じ意味になるよう、`$VAR` の直後に `:` が続くときは `${VAR}` で閉じる。
  **理由:** クォートや配列で避けるルールを書いても、`command not found: git -c …` が 8 つの transcript で 40 回出ていた。
  文書では止まらなかったので、シェルの側で起こらなくした。
- **空になりうる glob のループには、コマンドの先頭に `setopt nullglob;` を置く。** `no_nomatch` の下では一致しない
  `for f in dir/*.md` が bash と同じくパターンの文字列のまま 1 回回る。glob 修飾子 `(N)` はこのシェルが
  `nobareglobqual` で動くため効かない(実測)。
- **`path` `fpath` `cdpath` `manpath` `status` `argv` を変数名にしない。** `for path in …` は `PATH` を書き換え、
  以降の外部コマンドが `command not found` になる。症状は代入から離れた場所で出る。
- **Bash の `grep` はシェルスナップショットが定義する関数で、実体は同梱の ugrep。** ugrep は `.` を UTF-8 のバイト列の
  選択肢に展開するので、マッチの前後の両側を `'.\{0,N\}X.\{0,N\}'` で切り出すと `exceeds complexity limits`(rc=2)で止まる。
  止まる N は `X` で変わり、1 文字や日本語の `X` では N=16 前後でも止まる(実測)ので、N を小さくして通す回避は当てにしない。
  `command grep`(BSD grep)も繰り返しが 255 を超えると止まる。前後の切り出しは `rg -o '.{0,300}X.{0,300}'` で行う。
  `| head` などのパイプの途中で止まると全体は exit 0 で返るので、空の結果を「該当なし」と読まない。
  **理由:** 少なくとも 5 セッションで同じエラーが出て、そのたびに書き直しの往復が要った。

## 権限とサンドボックス除外はコマンド文字列の前方一致

`permissions.allow` / `ask` / `deny` と `sandbox.excludedCommands` は、Bash に渡した文字列の先頭で照合する。

- **ラッパー経由のコマンドは除外されない。** `excludedCommands` の `gh *` / `docker *` は、先頭が `gh` / `docker`
  のときだけ効く。`$(gh …)`、`sh -c "gh …"`、内部で gh や docker を呼ぶスクリプト(`./scripts/worktree/*` など)は
  サンドボックス内で走る。
- **制御構文で包むと allow に当たらない。** `if … fi` や `for` で包んだコマンドは allow ルールにマッチせず(実測)、
  非決定的な分類器の判定に落ちる。`&&` / `;` / `|` で繋いだものはサブコマンドごとに照合されるので、1 つでも
  allow に無いサブコマンドがあれば全体が当たらない。決定的に通したいコマンドは単独の 1 コマンドにし、
  分岐はツール呼び出しの外に置く。
- **`gh api` はエンドポイントを最初の引数にする。** `gh api repos/<o>/<r>/pulls/<n>/reviews -X POST --input <file>` の順に書く。
  `-X POST` を前に置くか先頭に `/` を付けると allow の `Bash(gh api repos/…)` に当たらない。

**理由:** 無人 PR レビューの投稿が `if … fi` で包まれていたため 26 回拒否され、完成済みレビューが捨てられた。
`gh api -X POST …` の形でも 1 か月おいて 2 回ブロックされた。

## 症状から引く項目

次の症状が出たら、調査や再実行の前に `~/.claude/references/bash-tool-symptoms.md` の該当節を読む
(どれもサンドボックスが原因で、対処が決まっている):

- `~/.docker/buildx/activity` への `operation not permitted`、または `permission denied … docker.sock`(Docker)
- `Operation not permitted …/.aws/cli/cache`(aws CLI)
- `dangerouslyDisableSandbox: true` のコマンドが 60s/120s で「background に移した」と報告された。**再実行の前に必ず読む** —
  完了済みの破壊的操作を二度走らせうる

## サンドボックス内の git 操作は途中で止まることがある

保護されたパスや `.git/config` への書き込みで、git 操作が途中で止まる。次のどれかが出たら、調査や再実行の前に
`~/.claude/references/sandbox-git.md` を読む(残骸の確認とやり直し方が操作ごとに書いてある):
`Operation not permitted`(`merge` / `rebase` / `checkout` / `worktree add`)、`could not lock config file`、
`branch is renamed, but update of config-file failed`、`already exists`(`worktree add -b` のやり直し)、`is already used by worktree`、
`git switch -c` の後に HEAD が新しいブランチへ移っていない。

- **`git push -u`:** 付けなくてよい。素の `git push` は upstream を書かずに同名のリモートブランチへ push する(`push.default = current`)。
  付けてしまって `could not lock config file` が出ても push 自体は成功している。このエラーは調査せず、ユーザーへの報告にも書かない
  (`git branch --set-upstream-to=…` などの再設定も案内しない)。
  **理由:** 任意の許可(「報告しなくてよい」)の書き方では、「注意として一言添える」判断で 3 セッション続けて報告された。
- **ローカルのブランチ名が PR の head と違うときは素の `git push` を打たない。** 素の push はローカル名で push するので別のリモートブランチができ、その削除は
  push guard が止める。既存 PR へ push するときは `gh pr view --json headRefName -q .headRefName` で head を引き、
  `git push origin HEAD:<headRefName>` と明示する。

## 一時ファイルとファイルの置き場所

- **`$TMPDIR` はサンドボックスの有無で変わる。** サンドボックス内で `$TMPDIR` に書いたファイルは、
  サンドボックス外のコマンドからは見えない。`$TMPDIR` は並行セッション間で共有されることもある。
  呼び出しを跨ぐファイルは scratchpad の絶対パスに置く。
- **scratchpad は数日で消える。** ユーザーが後で開く・実行する・貼り付ける成果物(依頼用 SQL、返信文面など)は
  scratchpad に置かず、リポジトリ内かユーザーが指定した場所に置く。パスを案内する前に `ls` で実在を確かめる。
- **scratchpad を `rm -rf` で片付けない。** 数日で消えるので片付けは要らない。前の実行の残骸と混ざるのを避けたいときは、
  消さずに前回と別の名前のディレクトリ(`verify-2` など)を scratchpad の下に `mkdir -p` で切る。`mkdir` は allow にあるが
  `mktemp` は無く、素の `mktemp -d` は `$TMPDIR` に作る。特に `rm -rf` を検証や検索のコマンドの前に `;` / `&&` で繋がない。
  繋いだ全体が allow に当たらなくなり(「権限とサンドボックス除外はコマンド文字列の前方一致」節)、確認待ちか拒否になって検証も走らない。
  **理由:** この形で検証コマンドごと拒否されたセッションが 2 つのリポジトリで 3 つあった。
- **エージェントが実行するスクリプトが書く永続ファイル(cookie・トークン・状態)は `~/.cache/<名前>/` か `~/.local/state/<名前>/` に置く。**
  消えても作り直せるもの(cookie・キャッシュ)は `~/.cache`、消えると困る状態・ログ・ロックは `~/.local/state` を選ぶ。
  ネイティブサンドボックスで書けるホーム配下の場所は `~/.claude/settings.json` の `sandbox.filesystem.allowWrite`
  に列挙したものだけで、`~/.local/share` など XDG の他の場所を選ぶと書き込みが拒否される。`~/.local/state` の中にも
  `sandbox.filesystem.denyWrite` で外したサブディレクトリがある。置き場所を設計で決める前にこの 2 つの一覧を確かめる。
  **理由:** 一覧に無い場所に置く設計を実装段階でやり直した。

## その他

- **`gh auth token` の出力を表示しない。** `| head -c 20` のように一部だけ出しても分類器が拒否する。
  認証の確認は `gh auth status` か `gh auth token >/dev/null 2>&1 && echo ok` で行う。
- **`git diff` は difftastic で表示される。** このマシンは `diff.external = difft` なので、出力に `+` / `-` の行頭記号が無い。
  grep や wc で機械処理するときは `git diff --no-ext-diff` を使う。行頭記号の grep が 0 行でも「差分なし」の証拠にならない。
- **`git rev-parse --short` には 1 つのリビジョンだけを渡す。** `--short` は `--verify` を含意するので、
  `git rev-parse --short HEAD origin/main` は `fatal: Needed a single revision`(exit 128)で止まり、`&&` で繋いだ後続
  (`git switch` など)が走らない。複数を並べるときは `git rev-parse HEAD origin/main | cut -c1-8` か、1 つずつ
  `git rev-parse --short <rev>` を呼ぶ。**理由:** 14 セッションで同じ書き方が繰り返され、push 後のブランチの切り替えが飛んだ例がある。
- **Bash で読んだだけのファイルは Edit できない。** `Edit` / `Write` は `Read` ツールで読んだファイルにしか使えず、
  `cat` や `sed -n` で読んでも `File has not been read yet` で失敗する。直前に `Read` するか、編集も Bash で行う。
