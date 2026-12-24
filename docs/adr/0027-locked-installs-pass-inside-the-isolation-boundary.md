---
status: accepted
date: 2026-12-24
---

# ロックファイルどおりの復元だけを、隔離の境界の内側で確認なしに通す

`npm ci` と `pnpm install` は `permissions.ask` に置いていた。素の `pnpm install` は、package.json を書き換えてから打てば依存を足す操作と同じになり、「依存の追加は確認、復元は素通り」という線引きが効かないためである。しかし `pnpm install --frozen-lockfile`・`pnpm ci`・`npm ci` は、package.json とロックファイルが食い違えばインストールせずに失敗するので、この理由が当てはまらない。30 日分の対話セッションで、確認が出た復元はすべてこの形で、拒否は 1 件も無かった。前方一致のルールでは固定ロックの形だけを分けられないので、`Bash(npm ci:*)` と `Bash(pnpm install:*)` を ask から外し、PreToolUse の package-install-guard が、復元だと示せないインストールに `ask` を返す([ADR 0009](0009-command-guard-hooks-gate-without-allow.md) と同じ向き)。

無出力にするのは、固定ロックの形で、フラグが許可リストだけで、位置引数・変数・置換・展開が無く、隔離の境界の内側で走るものに限る。境界を条件にするのは、復元でも依存のスクリプトは動きうるため。境界の判定は [ADR 0026](0026-curl-guard-defers-remote-get-to-the-egress-boundary.md) と同じで、`lib/command-guard.bash` の `command_guard_isolation_enforced` を curl-localhost-guard と共有する。前方一致の ask に当たらず `Bash(pnpm:*)` の allow でそのまま通っていた `pnpm i` と `pnpm -C <dir> install` も、同じ条件で判定する。

## Considered Options

- **`Bash(pnpm install --frozen-lockfile:*)` を allow に足す** — 却下。ask が allow に勝つので、`Bash(pnpm install:*)` が ask にある限り効かない。
- **ask の 2 行を消すだけにする** — 却下。`Bash(npm:*)` / `Bash(pnpm:*)` の allow に当たり、素の `pnpm install` も `pnpm install <パッケージ>` も確認なしで通る。
- **`npm install` と `pnpm add` もフックに移す** — 却下。どの引数でも依存を足しうるので、引数を読む必要が無い。`pnpm -C <dir> add` や `npm --prefix <dir> install` のように、オプションをサブコマンドの前に置くと前方一致の ask に当たらず allow で通る抜けは以前からあり、この決定では塞がない。

## Consequences

- **フックが死ぬと、`npm ci` と `pnpm install` は確認なしで通る。** git push や curl と違い、classifier ではなく allow の `Bash(npm:*)` / `Bash(pnpm:*)` に当たる。`pnpm install <パッケージ>` も含む。未配線は `test/settings-hooks.bats` が捕まえる。
- **ロックファイル自体の書き換えは見ない。** ロックファイルを手で書き換えてから復元すれば、確認なしで任意のパッケージが入る。書き換えは差分に残り、実行は境界の内側に限られる。
- **コマンド文字列の外は見ない。** `bash -c "pnpm install"` の内側、`$PM install`、`pnpm $SUB`、起動時の環境や読み込んだファイルが設定した `npm_config_*`、`.npmrc`(同じコマンドの `npm config set` を含む)は判定に入らない。同じコマンドの文字列に `npm_config_` があれば `ask` にする。
- **読み切れない復元は `ask` のまま。** `--store-dir` のような許可リストに無いフラグ、`> ${DIR}/log` のような引用符の無い `${…}`、同じコマンドにプロセス置換があるものは確認が出る。引用符の中に埋まった行は `--frozen-lockfile` やサブコマンドの区別まで読まないので、`npm ci` の行があるだけのコミットメッセージは `ask`、heredoc で渡す PR 本文は書き直しの `deny` になる。
- **バッククォートの中のインストールは、固定ロックの復元でも `ask`。** 二重引用符の中のバッククォートはシェルが実行するので、``gh pr edit --body "… `pnpm install` …"`` は言及ではなくインストールになる。単引用符の中、`\` でエスケープしたもの、区切りの語を引用した heredoc の本文は実行されないので数えない。
