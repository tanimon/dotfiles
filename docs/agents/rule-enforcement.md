# ルールと強制の対応表

繰り返された誤りのうち、仕組みが止めるもの。ここに載るルールは文書で守らせない — 違反すれば右列が落とす
(または、誤りそのものが起こらなくなる)。

訂正を受けたら、次の順で直す: 誤りが起こらない構造にする → lint / テストで落とす → それも無理な判断だけを
`CLAUDE.md` の Known Pitfalls や `.claude/rules/` に書く。仕組みを作ったらこの表に 1 行足す。表に載ったルールを
守らせるための注意書き(Known Pitfalls の項目など)が指示ファイルに残っていたら消す(強制されているものを文書で
二重に持たない)。仕組みそのものの説明や、症状が出たときの確かめ方として触れる記述は残してよい。ルールの文章が既にあるのに
同じ誤りが繰り返されたら、それは文書では止まらないという証拠なので、同じ変更で仕組みに上げる。

| ルール | 強制する仕組み |
|---|---|
| Markdown の相対リンクは git 管理下のパスを指す(`harness/modules/` の下と `/` 始まりはルートから、他はファイルから解決する。ルート合成のモジュールから nested `CLAUDE.md` へ段落を移すとリンクの解決元が変わる) | `just check-md-links` |
| 生成物の `CLAUDE.md` / `AGENTS.md` / `.cursor/rules/*.mdc` を手で直さない(`harness/modules/` を直して `just harness-sync`) | `just check-instructions` |
| 指示ファイルとルールはサイズの上限を超えない | `just check-instruction-size`(上限は `scripts/instruction-size-limits.txt`) |
| ADR の番号を重複させない | `just check-adr-numbers` |
| ループの PR は Guarded Path を変えない | `just check-guarded-paths` |
| Guarded Path のシェルスクリプトが使うスクリプトと、そのテストと、テストが load する helper も Guarded Path に載せる | `just test-guarded-paths`(参照から導く。シェル以外の依存は見ない) |
| 新しい suite は `lint:` と `.github/workflows/lint.yml` の両方に足す | `just test-ci-parity` |
| Slow Suite が検査する対象を変えたら、そのレシピも手元で流す(`lint-fast` は飛ばす) | pre-push の `slow-suites` フック(`scripts/slow-suites-for-files.sh`。フックの無い `@claude` の実行では CI の全件だけが止める) |
| work 用 org 名とローカルアカウント名を書かない | `just scan-sensitive` |
| Claude Code の Bash ツールで、bash の書き方(`G="git -c x"; $G add`・クォートしない glob や `?` を含む URL・`=` で始まる語・`$VAR:h`)が zsh に化けない | `dot_config/zsh/claude-code.zsh` の option(`test/claude-code-zsh.bats`) |
| `git push` の破壊的な綴り(force / delete / `+refspec` など)を通さない | `PreToolUse` の `executable_git-push-guard.sh`(`test/git-push-guard.bats`) |
| orca や `/config` が live の `~/.claude/settings.json` に書いた変更は、`chezmoi apply` で消える前に `dot_claude/settings.json.tmpl` に取り込む | SessionStart の briefing(`executable_harness-briefing.sh`)が、描画した source と live の食い違いを ATTENTION で出し続ける(`test/harness-briefing.bats`) |
| 指示ファイル(CLAUDE.md・ルール・SKILL.md・Content Module)に経緯(「初版は」「以前は」、出来事の日付、「#N で実装」)を書かない。コードコメント(`#` と `//` の行。`{{/* */}}` は対象外)にも、日付を除く同じ経緯を書かない | `just check-comment-noise`(範囲は `scripts/instruction-pathspecs.bash`) |
| シェルスクリプトは bash 3.2 で壊れる書き方(`$VAR` の直後の非 ASCII・bash 4 の構文・`"$(printf '\n')"`)をせず、`set -u` と `pipefail` を書く。source 専用の lib は `.bash` にし、`set` せず、ヘッダに「set は呼び出し側に従う」と書く。chezmoi の `run_` スクリプトは `.chezmoiscripts/` に置いて `chezmoi add` を呼ばない。フックは `CLAUDE_FILE` を読まない。chezmoi の external の `url` は Renovate の regex に当たる形にする。定期実行の workflow は job ごとに失敗を issue にする。CI に node / pnpm の版を書かない。justfile と pre-commit の hook は、検査の道具が無いときに飛ばさず失敗する。`pipefail` の下でパイプの右側に、入力を読み切る前に終わるコマンド(`grep -q`・`head`・`sed q`・`awk … exit`)を置かない。`@test` 名が非 ASCII の bats は `LC_ALL=C` で走らせる。`.chezmoiremove` の行の末尾に `/*` や `/**` を書かない。source のルートに置く repo-only のファイルは `.chezmoiignore` に足す(下の階層は見ない)。`modify_` スクリプトは `set -e` を書き、テンプレートの `{{ if }}` で OS を分岐しない | `just check-conventions`(規約ごとの理由は `scripts/check-conventions.sh` と `scripts/check-conventions/` の各 check のコメント) |
| `git push` と `curl` を `permissions.ask` に戻さない。force push の先頭フラグ形の `deny` を消さない。ガードをラッパーなしで配線する。自前のフックの `command` に処理をインラインで書かない | `just test-settings-hooks` |
| `apm install --global` を素で打たず `scripts/apm-install-global.sh` を使う | `permissions.deny`(フラグが `install` の直後に来る綴りだけ。Claude Code だけに効く) |
| Content Module の並びを変えない(`AGENTS.md` の切り捨てが Key Patterns の内側で起きる)。Cursor の rule に共有モジュールを入れない | `just test-harness-instructions` |
| lint とテストで chezmoi に source を読ませるときは、リポジトリそのものではなく写しを渡す | `just test-source-snapshot`(`scripts/` の個々のスクリプトは見ない) |
| 素の `git push` が `.git/config` に upstream を書かない | `dot_gitconfig.tmpl` の設定(`just test-gitconfig`) |
