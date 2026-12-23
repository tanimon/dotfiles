#!/usr/bin/env bats

setup() {
    load 'helpers/setup'
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/check-conventions.sh"
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO"
    git -C "$REPO" init -q
}

# 一時リポジトリに 1 ファイル置いて git に登録する。内容は stdin から読む
put() {
    mkdir -p "$REPO/$(dirname "$1")"
    cat >"$REPO/$1"
    git -C "$REPO" add -- "$1"
}

scan() {
    (cd "$REPO" && bash "$SCRIPT")
}

strict_header() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
}

@test "違反が無ければ exit 0 で、検査したシェルスクリプトの本数を出す" {
    strict_header | put scripts/ok.sh
    run scan
    assert_success
    assert_output --partial 'シェルスクリプト 1 本'
}

@test "bash32-var-non-ascii: \$VAR の直後の非 ASCII で落ち、\${VAR} で通る" {
    { strict_header && printf 'echo "対象は $COUNT件"\n'; } | put scripts/a.sh
    run scan
    assert_failure
    assert_output --partial 'scripts/a.sh:3: [bash32-var-non-ascii] $COUNT'
    assert_output --partial '${COUNT} と書く'

    { strict_header && printf 'echo "対象は ${COUNT}件"\n# $COUNT件 はコメントなので見ない\n'; } | put scripts/a.sh
    run scan
    assert_success
}

@test "bash32-var-non-ascii: 1 行目がテンプレートの .sh.tmpl と拡張子の無い executable_ も検査する" {
    { printf '{{ if eq .chezmoi.os "darwin" -}}\n' && strict_header && printf 'echo "$X件"\n{{ end -}}\n'; } | put .chezmoiscripts/run_onchange_x.sh.tmpl
    { strict_header && printf 'echo "$Y件"\n'; } | put dot_local/bin/executable_tool
    run scan
    assert_failure
    assert_output --partial '.chezmoiscripts/run_onchange_x.sh.tmpl:4: [bash32-var-non-ascii]'
    assert_output --partial 'dot_local/bin/executable_tool:3: [bash32-var-non-ascii]'
}

@test "bash4-syntax: mapfile・連想配列・大文字小文字変換で落ちる" {
    { strict_header && printf 'mapfile -t lines <f\ndeclare -A map\necho "${name^^}"\n'; } | put scripts/b.sh
    run scan
    assert_failure
    assert_output --partial 'scripts/b.sh:3: [bash4-syntax] mapfile'
    assert_output --partial 'scripts/b.sh:4: [bash4-syntax] 連想配列'
    assert_output --partial 'scripts/b.sh:5: [bash4-syntax] ${var^^}'
}

@test "bash4-syntax: 似た綴りの bash 3.2 の構文では落ちない" {
    { strict_header && printf 'declare -a list\necho "${name:-x}" "${#name}"\nwhile IFS= read -r l; do :; done <f\n'; } | put scripts/b.sh
    run scan
    assert_success
}

@test "printf-newline-substitution: \"\$(printf '\\n')\" で落ち、\$'\\n' で通る" {
    { strict_header && printf '%s\n' 'case $v in *"$(printf '"'"'\n'"'"')"*) exit 1 ;; esac'; } | put scripts/c.sh
    run scan
    assert_failure
    assert_output --partial "scripts/c.sh:3: [printf-newline-substitution]"

    { strict_header && printf '%s\n' 'case $v in *$'"'"'\n'"'"'*) exit 1 ;; esac'; } | put scripts/c.sh
    run scan
    assert_success
}

@test "pipefail-early-exit: パイプの右側の grep -q・head・sed q・awk exit で落ちる" {
    {
        strict_header
        cat <<'EOF'
if printf '%s\n' "$big" | grep -qxF needle; then :; fi
first=$(printf '%s\n' "$big" | sort | head -n1)
git log | sed 5q
git log | awk '/x/ { print; exit }'
git log | LC_ALL=C grep -m1 x | wc -l
EOF
    } | put scripts/p.sh
    run scan
    assert_failure
    for line in 3 4 5 6 7; do
        assert_output --partial "scripts/p.sh:$line: [pipefail-early-exit]"
    done
}

@test "pipefail-early-exit: source 専用の lib でも落ちる" {
    printf '# set は呼び出し側に従う\nf() { git remote | grep -q origin; }\n' | put scripts/l.bash
    run scan
    assert_failure
    assert_output --partial 'scripts/l.bash:2: [pipefail-early-exit]'
}

@test "pipefail-early-exit: 入力を読み切る形・here-string・終了コードを捨てる形では落ちない" {
    {
        strict_header
        cat <<'EOF'
if grep -q needle <<<"$big"; then :; fi
git log | grep -c x
git log | grep -e -q
git log | tail -n 1
git log | head -n -1
git log | sed 's/a/q/'
git log | awk '{ n++ } END { exit n }'
git log | sort | head -n 5 || true
echo '| grep -q x'
EOF
    } | put scripts/p.sh
    run scan
    assert_success
}

@test "pipefail-early-exit: 変数を含む sed・awk のプログラム、パスや env 越しの起動、{ } と ( ) の中でも落ちる" {
    {
        strict_header
        cat <<'EOF'
git log | sed "${n}q"
git log | sed -n "${n}{p;q;}"
git log | sed "/$pat/q"
git log | awk "NR==$n {print; exit}"
git log | awk -v s="$x" '/"/ { print "a"; exit 1 }'
git log | /usr/bin/grep -q x
git log | env -u A LC_ALL=C grep -q x
git log | command grep "$pat" -q
git log | { head -n 1; }
git log | (head -n "$n"; echo done)
if { git log | grep -q x && echo y; } || true; then :; fi
x=$(git log | grep -q x && echo y) || true
EOF
    } | put scripts/p.sh
    run scan
    assert_failure
    for line in 3 4 5 6 7 8 9 10 11 12 13 14; do
        assert_line --partial "scripts/p.sh:$line: [pipefail-early-exit]"
    done
}

@test "pipefail-early-exit: 語としての exit・標準入力から読むパターン・終了コードが捨てられる位置では落ちない" {
    {
        strict_header
        cat <<'EOF'
git log | awk '/exit code/ { n++ } END { print n }'
git log | awk '{ print "exit " $1 } # exit'
git log | awk '$2 == "exit" { n++ } $3 ~ /[/] exit/ { n++ }'
git log | awk -v word=exit '{ print word }'
git log | grep -qxFf - list
git log | { head -n 1; cat >/dev/null; }
git log | sed "s/$a/$b/"
git log | head -n "-$n"
x=$(git log | head -n1) || true
{ git log | head -n 1; } || true
[[ -z $x ]] && git log | head -n 1 || true
while read -r l; do :; done < <(git log | head -n5)
EOF
    } | put scripts/p.sh
    run scan
    assert_success
}

@test "lint-tool-skip: justfile と pre-commit の hook が、道具の無いときに検査を飛ばすと落ちる" {
    printf 'zizmor:\n    if command -v zizmor >/dev/null; then zizmor .; else echo skipping; fi\nshfmt:\n    command -v shfmt || { echo skip; exit 0; }\n' | put justfile
    printf "      entry: bash -c 'if command -v just &>/dev/null; then just x; else echo skipping; fi' --\n" | put .pre-commit-config.yaml
    run scan
    assert_failure
    assert_output --partial 'justfile:2: [lint-tool-skip]'
    assert_output --partial 'justfile:4: [lint-tool-skip]'
    assert_output --partial '.pre-commit-config.yaml:1: [lint-tool-skip]'
}

@test "lint-tool-skip: 道具が無いと失敗する形と、検査を飛ばさない分岐では落ちない" {
    printf '%s\n' 'jobs := `command -v parallel >/dev/null 2>&1 && echo "--jobs 4" || true`' '# if command -v x はコメント' \
        '_require tool:' '    command -v {{tool}} >/dev/null || { echo missing >&2; exit 1; }' | put justfile
    run scan
    assert_success
}

@test "lint-tool-skip: 複数行・&& と ||・[ ] の中・type と hash の綴りでも、道具が無いと成功する形で落ちる" {
    put justfile <<'EOF'
multi:
    #!/usr/bin/env bash
    command -v x >/dev/null || {
        echo skipping
        exit 0
    }
    x .
chain:
    command -v x >/dev/null && x . || echo skipping
empty:
    if [ -z "$(command -v x)" ]; then echo skipping; exit 0; fi
executable:
    if [ -x "$(command -v x)" ]; then x .; fi
double-bracket:
    [[ -n "$(command -v x)" ]] || exit 0
type:
    type x >/dev/null 2>&1 || { echo skipping; exit 0; }
hash:
    @hash x || exit 0
negated:
    ! command -v x && { echo skipping; exit; }
or-run base="main" *files:
    [ -z "$(command -v x)" ] || x {{ files }}
EOF
    put .pre-commit-config.yaml <<'EOF'
# 先頭のコメント
repos:
  - repo: local
    hooks:
      - id: a
        entry: bash -c 'command -v x || exit 0; x "$@"' --
      - id: b
        entry: bash
        args: [-c, 'if command -v x; then x .; fi']
EOF
    run scan
    assert_failure 1
    for line in 3 9 11 13 15 17 19 21 23; do
        assert_line --partial "justfile:$line: [lint-tool-skip]"
    done
    assert_line --partial '.pre-commit-config.yaml:6: [lint-tool-skip]'
    assert_line --partial '.pre-commit-config.yaml:8: [lint-tool-skip]'
    assert_line --partial '11 件の規約違反'
}

@test "lint-tool-skip: 道具が無いと失敗する分岐・代わりの道具・速くするだけの分岐では落ちない" {
    put justfile <<'EOF'
fail:
    if ! command -v x >/dev/null; then echo "x が無い" >&2; exit 1; fi
fail-else:
    if command -v x; then x .; else echo "x が無い" >&2; exit 1; fi
fail-bare:
    command -v x || exit
fail-empty:
    [ -n "$(command -v x)" ] || { echo "x が無い"; false; }
speed:
    #!/usr/bin/env bash
    jobs=
    if command -v parallel >/dev/null; then jobs="--jobs $(getconf _NPROCESSORS_ONLN)"; fi
    bats $jobs test
fallback:
    if command -v gsed; then gsed -n p f; else sed -n p f; fi
other:
    #!/usr/bin/env python3
    print("if command -v x")
quoted:
    echo 'command -v x || exit 0'
EOF
    printf 'repos:\n  - hooks:\n      - entry: bash -c "command -v x || exit 1"\n      - entry: "(["\n' | put .pre-commit-config.yaml
    run scan
    assert_success
}

@test "リポジトリの lint のレシピは、道具が PATH に無ければ失敗する" {
    local root="$BATS_TEST_DIRNAME/.." tool bin="$BATS_TEST_TMPDIR/bin"
    # just が justfile を読むのに要るコマンドだけを置いた PATH。lint の道具はどこからも見つからない
    mkdir -p "$bin"
    for tool in sh bash env find tr getconf; do ln -s "$(command -v "$tool")" "$bin/$tool"; done
    ln -s "$(mise which just 2>/dev/null || command -v just)" "$bin/just"
    for tool in shellcheck shfmt actionlint zizmor; do
        PATH="$bin" run just --justfile "$root/justfile" "$tool"
        assert_failure
        assert_output --partial "$tool が PATH に無い"
    done
}

@test "bash-strict-mode: set -u と pipefail が無い bash スクリプトで落ちる" {
    printf '#!/usr/bin/env bash\nset -e\n' | put scripts/d.sh
    run scan
    assert_failure
    assert_output --partial 'scripts/d.sh:1: [bash-strict-mode]'
}

@test "bash-strict-mode: -e の無い set -uo pipefail と set -Eeuo pipefail は通り、/bin/sh は対象外" {
    printf '#!/usr/bin/env bash\nset -uo pipefail\n' | put scripts/d.sh
    printf '#!/bin/bash\nset -Eeuo pipefail\n' | put scripts/e.sh
    printf '#!/bin/sh\nset -eu\n' | put scripts/f.sh
    run scan
    assert_success
}

@test "lib-no-set: source 専用の *.bash が set すると落ちる" {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nf() { :; }\n' | put harness/lib/g.bash
    run scan
    assert_failure
    assert_output --partial 'harness/lib/g.bash:2: [lib-no-set]'

    printf '#!/usr/bin/env bash\n# set は呼び出し側に従う\nf() { :; }\n' | put harness/lib/g.bash
    run scan
    assert_success
}

@test "run-script-location: .chezmoiscripts/ の外の run_ スクリプトで落ちる" {
    strict_header | put run_onchange_after_x.sh
    strict_header | put .chezmoiscripts/run_onchange_after_y.sh
    run scan
    assert_failure
    assert_output --partial 'run_onchange_after_x.sh:1: [run-script-location]'
    refute_output --partial 'run_onchange_after_y.sh:1: [run-script-location]'
}

@test "run-script-chezmoi-add: run_ スクリプトの chezmoi add で落ち、chezmoi apply では落ちない" {
    { strict_header && printf 'chezmoi add ~/.foo\n'; } | put .chezmoiscripts/run_after_x.sh
    run scan
    assert_failure
    assert_output --partial '.chezmoiscripts/run_after_x.sh:3: [run-script-chezmoi-add]'

    { strict_header && printf 'chezmoi apply\n'; } | put .chezmoiscripts/run_after_x.sh
    run scan
    assert_success
}

@test "claude-file-env: dot_claude/ のスクリプトが CLAUDE_FILE を読むと落ち、コメントでは落ちない" {
    { strict_header && printf 'f="$CLAUDE_FILE"\n'; } | put dot_claude/scripts/executable_h.sh
    run scan
    assert_failure
    assert_output --partial 'dot_claude/scripts/executable_h.sh:3: [claude-file-env]'
    assert_output --partial '.tool_input.file_path'

    { strict_header && printf '# CLAUDE_FILE は渡らない\n'; } | put dot_claude/scripts/executable_h.sh
    run scan
    assert_success
}

renovate_json() {
    put renovate.json <<'EOF'
{
  "customManagers": [
    {
      "customType": "regex",
      "managerFilePatterns": ["/\\.chezmoiexternal\\.toml$/"],
      "matchStrings": [
        "url\\s*=\\s*\"https://github\\.com/(?<depName>[^/]+/[^/]+)/archive/(?<currentDigest>[a-f0-9]{40})\\.tar\\.gz\"\\s+#\\s*renovate:\\s*branch=(?<currentValue>\\S+)"
      ]
    }
  ]
}
EOF
}

@test "renovate-adjacency: url の直後に renovate のコメントがあれば通る" {
    renovate_json
    put .chezmoiexternal.toml <<'EOF'
[".x"]
  type = "archive"
  url = "https://github.com/o/r/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  # renovate: branch=main
EOF
    run scan
    assert_success
}

@test "renovate-adjacency: url と renovate のコメントの間に別のキーがあると落ちる" {
    renovate_json
    put .chezmoiexternal.toml <<'EOF'
[".x"]
  type = "archive"
  url = "https://github.com/o/r/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  stripComponents = 1
  # renovate: branch=main
EOF
    run scan
    assert_failure
    assert_output --partial '.chezmoiexternal.toml:3: [renovate-adjacency]'
}

@test "renovate-adjacency: SHA でなくタグの url は落ちる" {
    renovate_json
    put .chezmoiexternal.toml <<'EOF'
[".x"]
  url = "https://github.com/o/r/archive/refs/tags/v1.0.0.tar.gz"
  # renovate: branch=main
EOF
    run scan
    assert_failure
    assert_output --partial '.chezmoiexternal.toml:2: [renovate-adjacency]'
}

@test "scheduled-workflow-alert: 定期実行で失敗の通知と issues: write が無いと落ちる" {
    put .github/workflows/w.yml <<'EOF'
on:
  schedule:
    - cron: '0 0 * * 1'
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
EOF
    run scan
    assert_failure
    assert_output --partial '.github/workflows/w.yml:5: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/w.yml:5: [scheduled-workflow-alert] issues: write が無い'
}

@test "scheduled-workflow-alert: 通知の step と issues: write があれば通り、定期実行でない workflow は対象外" {
    put .github/workflows/w.yml <<'EOF'
on:
  schedule:
    - cron: '0 0 * * 1'
permissions:
  issues: write
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
      - if: failure()
        uses: ./.github/actions/harness-issue-alert
EOF
    put .github/workflows/push.yml <<'EOF'
on: push
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
EOF
    run scan
    assert_success
}

@test "node-pnpm-version-pin: node-version と pnpm/action-setup の version で落ちる" {
    put .github/actions/setup/action.yml <<'EOF'
runs:
  using: composite
  steps:
    - uses: pnpm/action-setup@abc # v6
      with:
        version: 10
    - uses: actions/setup-node@abc # v7
      with:
        node-version: 22
EOF
    run scan
    assert_failure
    assert_output --partial '.github/actions/setup/action.yml:6: [node-pnpm-version-pin] pnpm'
    assert_output --partial '.github/actions/setup/action.yml:9: [node-pnpm-version-pin] node'
}

@test "node-pnpm-version-pin: 別の step の version と node-version-file では落ちない" {
    put .github/actions/setup/action.yml <<'EOF'
runs:
  using: composite
  steps:
    - uses: pnpm/action-setup@abc # v6
    - uses: actions/setup-node@abc # v7
      with:
        node-version-file: '.node-version'
    - name: mise
      uses: jdx/mise-action@abc # v3
      with:
        version: 2026.10.11
EOF
    run scan
    assert_success
}

@test "検査のスクリプト自身は自分の規約の照合パターンに当たらない" {
    cp "$SCRIPT" "$REPO/check-conventions.sh"
    git -C "$REPO" add check-conventions.sh
    run scan
    assert_success
}

# PATH の先頭に置く、失敗する stub
stub_failing() {
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat >"$BATS_TEST_TMPDIR/bin/$1" <<'EOF'
#!/bin/sh
echo "stub: 失敗" >&2
exit 3
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/$1"
}

@test "道具の失敗: shfmt・jq・yq・chezmoi のどれが失敗しても exit 2 で止まり、perl が失敗しても違反を見逃さない" {
    { strict_header && printf 'mapfile -t x <f\n'; } | put .chezmoiscripts/run_after_x.sh
    printf 'on: push\njobs: {}\n' | put .github/workflows/w.yml
    for tool in shfmt jq yq chezmoi; do
        rm -rf "$BATS_TEST_TMPDIR/bin"
        stub_failing "$tool"
        PATH="$BATS_TEST_TMPDIR/bin:$PATH" run scan
        assert_failure 2
    done

    rm -rf "$BATS_TEST_TMPDIR/bin"
    stub_failing perl
    PATH="$BATS_TEST_TMPDIR/bin:$PATH" run scan
    assert_failure 1
    assert_output --partial '.chezmoiscripts/run_after_x.sh:3: [bash4-syntax] mapfile'
}

@test "道具の失敗: renovate.json の matchStrings の正規表現が読めなければ exit 2 で止まる" {
    # 括弧が 1 つ閉じていない(どの正規表現のエンジンでも読めない)
    put renovate.json <<'EOF'
{"customManagers":[{"customType":"regex","managerFilePatterns":["/\\.chezmoiexternal\\.toml$/"],
 "matchStrings":["url\\s*=\\s*\"https://github\\.com/(?<depName>[^/]+/archive/(?<currentDigest>[a-f0-9]{40})\\.tar\\.gz\""]}]}
EOF
    put .chezmoiexternal.toml <<'EOF'
[".a"]
  type = "archive"
  url = "https://github.com/o/r/archive/refs/heads/main.tar.gz"
EOF
    run scan
    assert_failure 2
}

@test "行番号: 最終行がコメントのファイルの後ろでも、次のファイルの違反の行番号がずれない" {
    { strict_header && printf 'echo ok\n# 最後の行がコメント\n'; } | put scripts/a.sh
    { strict_header && printf 'mapfile -t x <f\n'; } | put scripts/b.sh
    run scan
    assert_failure
    assert_output --partial 'scripts/b.sh:3: [bash4-syntax] mapfile'
}

@test "bash4-syntax: 大文字小文字変換のメッセージが、検査を走らせる bash に依らず \${var,,} のまま出る" {
    { strict_header && printf 'echo "${name^^}" "${name,,}"\n'; } | put scripts/b.sh
    run scan
    assert_failure
    assert_output --partial 'scripts/b.sh:3: [bash4-syntax] ${var^^}・${var,,} は bash 3.2 に無い'
}

@test "ファイル名: > や | を含む名前・先頭が空白の名前を、開くファイルの名前としてだけ扱う" {
    { strict_header && printf 'echo "大事な中身"\n'; } | put victim.sh
    strict_header | put '>victim.sh'
    strict_header | put 'touch pwned-by-check |'
    { strict_header && printf 'mapfile -t x <f\n'; } | put ' leading-space.sh'
    before=$(cat "$REPO/victim.sh")
    run scan
    assert_failure
    assert_output --partial ' leading-space.sh:3: [bash4-syntax] mapfile'
    assert_equal "$(cat "$REPO/victim.sh")" "$before"
    assert [ ! -e "$REPO/pwned-by-check" ]
}

@test "シェルの判定: 拡張子が .json の modify_ スクリプトも shebang で検査し、実物の modify_karabiner.json も対象に入る" {
    put dot_config/foo/modify_settings.json <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mapfile -t lines
EOF
    run scan
    assert_failure
    assert_output --partial 'dot_config/foo/modify_settings.json:3: [bash4-syntax] mapfile'

    git -C "$REPO" rm -q -f dot_config/foo/modify_settings.json
    put dot_config/karabiner/modify_karabiner.json <"$BATS_TEST_DIRNAME/../dot_config/karabiner/modify_karabiner.json"
    run scan
    assert_success
    assert_output --partial 'シェルスクリプト 1 本'
}

@test "scheduled-workflow-alert: コメントアウト・if: failure() の無い step・flow 形式の on・別の job にある通知や権限を通さない" {
    put .github/workflows/commented.yml <<'EOF'
on:
  schedule:
    - cron: '0 0 * * 1'
permissions:
  issues: write
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: exit 1
      # - if: failure()
      #   uses: ./.github/actions/harness-issue-alert
EOF
    put .github/workflows/no-if.yml <<'EOF'
on:
  schedule:
    - cron: '0 0 * * 1'
permissions:
  issues: write
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: exit 1
      - uses: ./.github/actions/harness-issue-alert
EOF
    put .github/workflows/flow.yml <<'EOF'
on: {schedule: [{cron: '0 0 * * 1'}]}
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: exit 1
EOF
    put .github/workflows/other-job.yml <<'EOF'
on:
  schedule:
    - cron: '0 0 * * 1'
jobs:
  nightly:
    runs-on: ubuntu-latest
    steps:
      - run: exit 1
  manual:
    runs-on: ubuntu-latest
    permissions:
      issues: write
    steps:
      - if: failure()
        uses: ./.github/actions/harness-issue-alert
EOF
    run scan
    assert_failure
    assert_output --partial '.github/workflows/commented.yml:7: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/no-if.yml:7: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/flow.yml:3: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/flow.yml:3: [scheduled-workflow-alert] issues: write が無い'
    assert_output --partial '.github/workflows/other-job.yml:5: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/other-job.yml:5: [scheduled-workflow-alert] issues: write が無い'
    refute_output --partial '.github/workflows/other-job.yml:9:'
}

@test "claude-file-env: settings.json.tmpl のインラインのフック・.ts と .mjs・hooks.json・.claude/hooks/ のシェルで CLAUDE_FILE を読むと落ちる" {
    put dot_claude/settings.json.tmpl <<'EOF'
{"hooks":{"PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"bash -c 'case \"$CLAUDE_FILE\" in *.go) gofmt -w \"$CLAUDE_FILE\";; esac'"}]}]}}
EOF
    put dot_claude/scripts/executable_fmt-hook.ts <<'EOF'
const file = process.env.CLAUDE_FILE ?? "";
EOF
    put dot_claude/scripts/executable_fmt.mjs <<'EOF'
#!/usr/bin/env node
const file = process.env["CLAUDE_FILE"];
EOF
    put dot_claude/plugins/local/hooks/hooks.json <<'EOF'
{"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"gofmt -w \"${CLAUDE_FILE}\""}]}]}}
EOF
    { strict_header && printf 'FILE="$CLAUDE_FILE"\n'; } | put .claude/hooks/format.sh
    run scan
    assert_failure
    assert_output --partial 'dot_claude/settings.json.tmpl:1: [claude-file-env]'
    assert_output --partial 'dot_claude/scripts/executable_fmt-hook.ts:1: [claude-file-env]'
    assert_output --partial 'dot_claude/scripts/executable_fmt.mjs:2: [claude-file-env]'
    assert_output --partial 'dot_claude/plugins/local/hooks/hooks.json:1: [claude-file-env]'
    assert_output --partial '.claude/hooks/format.sh:3: [claude-file-env]'
}

@test "renovate-adjacency: インラインテーブル・引用符付きのキー・urls・同じ url の 2 つ目・サブディレクトリ・.chezmoiexternals/・.tmpl も見る" {
    renovate_json
    put .chezmoiexternal.toml <<'EOF'
".inline" = { type = "archive", url = "https://github.com/o/a/archive/refs/heads/main.tar.gz" }
[".quoted"]
  type = "archive"
  "url" = "https://github.com/o/b/archive/refs/heads/main.tar.gz"
[".urls"]
  type = "archive"
  urls = ["https://github.com/o/c/archive/refs/heads/main.tar.gz"]
[".same-1"]
  type = "archive"
  url = "https://github.com/o/g/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  # renovate: branch=main
[".same-2"]
  type = "archive"
  url = "https://github.com/o/g/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  stripComponents = 1
  # renovate: branch=main
EOF
    put dot_config/.chezmoiexternal.toml <<'EOF'
[".subdir"]
  type = "archive"
  url = "https://github.com/o/d/archive/refs/heads/main.tar.gz"
EOF
    put .chezmoiexternals/extra.toml <<'EOF'
[".dir"]
  type = "archive"
  url = "https://github.com/o/e/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  # renovate: branch=main
EOF
    put dot_local/.chezmoiexternal.toml.tmpl <<'EOF'
[".tmpl"]
  type = "archive"
  url = "https://github.com/o/f/archive/0123456789abcdef0123456789abcdef01234567.tar.gz"
  # renovate: branch=main
EOF
    run scan
    assert_failure
    assert_line --regexp '^\.chezmoiexternal\.toml:1: \[renovate-adjacency\]'
    assert_line --regexp '^\.chezmoiexternal\.toml:4: \[renovate-adjacency\]'
    assert_line --regexp '^\.chezmoiexternal\.toml:7: \[renovate-adjacency\]'
    assert_line --regexp '^\.chezmoiexternal\.toml:14: \[renovate-adjacency\]'
    refute_line --regexp '^\.chezmoiexternal\.toml:10:'
    assert_line --regexp '^dot_config/\.chezmoiexternal\.toml:3: \[renovate-adjacency\]'
    assert_line --regexp '^\.chezmoiexternals/extra\.toml:1: \[renovate-adjacency\] Renovate が読まない'
    assert_line --regexp '^dot_local/\.chezmoiexternal\.toml\.tmpl:1: \[renovate-adjacency\] Renovate が読まない'
}

@test "bash-strict-mode: shebang の無い .sh・テンプレートの後の shebang・別パスや env -S の bash も見て、先頭で走る set だけを数える" {
    printf 'echo "$UNDEFINED"\n' | put scripts/no-shebang.sh
    printf '{{ if eq .chezmoi.os "darwin" -}}\n{{/* 説明 */ -}}\n#!/usr/bin/env bash\necho hi\n{{ end -}}\n' | put .chezmoiscripts/run_onchange_x.sh.tmpl
    printf '#!/opt/homebrew/bin/bash\necho hi\n' | put scripts/brew.sh
    printf '#!/usr/bin/env -S bash -e\necho hi\n' | put scripts/env-s.sh
    printf '#! /usr/bin/env bash\necho hi\n' | put scripts/space.sh
    printf '#!/usr/bin/bash\necho hi\n' | put dot_local/bin/executable_usr-bin-bash
    printf '#!/usr/bin/env bash\ncat <<EOF\nset -euo pipefail\nEOF\n' | put scripts/heredoc.sh
    printf '#!/usr/bin/env bash\necho hi\nset -euo pipefail\n' | put scripts/late.sh
    printf '#!/usr/bin/env bash\nset -euo pipefail\nset +eu +o pipefail\n' | put scripts/off.sh
    printf '#!/usr/bin/env bash\nf() {\n    set -euo pipefail\n}\nf\n' | put scripts/in-func.sh
    run scan
    assert_failure
    for f in scripts/no-shebang.sh .chezmoiscripts/run_onchange_x.sh.tmpl scripts/brew.sh scripts/env-s.sh scripts/space.sh \
        dot_local/bin/executable_usr-bin-bash scripts/heredoc.sh scripts/late.sh scripts/off.sh scripts/in-func.sh; do
        assert_output --partial "$f:1: [bash-strict-mode]"
    done
}

@test "bash32-var-non-ascii: heredoc の本文の # で始まる行も見る(heredoc の本文はコメントではない)" {
    put scripts/report.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
TITLE=週次
cat <<MD
# $TITLE報告
MD
EOF
    run scan
    assert_failure
    assert_output --partial 'scripts/report.sh:5: [bash32-var-non-ascii] $TITLE'
}

@test "run-script-chezmoi-add: フラグを挟む・パスや変数や引用符で呼ぶ・re-add・バッククォート・行継続・テンプレート・helper 経由でも落ちる" {
    put .chezmoiscripts/run_after_sync.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
chezmoi --config "$HOME/chezmoi.toml" add ~/.a
chezmoi -v add ~/.b
chezmoi re-add ~/.c
"chezmoi" add ~/.d
/opt/homebrew/bin/chezmoi add ~/.e
"$CHEZMOI_EXECUTABLE" add ~/.f
x=`chezmoi add ~/.g`
chezmoi \
    add ~/.h
bash "$CHEZMOI_SOURCE_DIR/scripts/sync-back.sh"
EOF
    put scripts/sync-back.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
chezmoi add ~/.i
EOF
    put .chezmoiscripts/run_after_tmpl.sh.tmpl <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{{ .chezmoi.executable }} add ~/.j
EOF
    run scan
    assert_failure
    for line in 3 4 5 6 7 8 9 10; do
        assert_output --partial ".chezmoiscripts/run_after_sync.sh:$line: [run-script-chezmoi-add]"
    done
    assert_output --partial 'scripts/sync-back.sh:3: [run-script-chezmoi-add]'
    assert_output --partial '.chezmoiscripts/run_after_tmpl.sh.tmpl:3: [run-script-chezmoi-add]'
}

@test "printf-newline-substitution: バッククォート・echo・printf -- ・別の書式など、改行だけを出すコマンド置換で落ちる" {
    put scripts/p.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
nl1=`printf '\n'`
nl2="$(echo)"
nl3="$(printf '%s\n' '')"
nl4="$(printf '\n\n')"
nl5="$(printf -- '\n')"
nl6="$(printf \\n)"
EOF
    run scan
    assert_failure
    for line in 3 4 5 6 7 8; do
        assert_output --partial "scripts/p.sh:$line: [printf-newline-substitution]"
    done
}

@test "lib-no-set: 関数の中や条件付きの set でも落ち、set -- では落ちない。.sh を source すると落ちる" {
    put lib/a.bash <<'EOF'
#!/usr/bin/env bash
# source 専用。set は呼び出し側に従う
lib_init() {
    set +e
}
[[ -n ${DEBUG:-} ]] && set -x
set -- "$@"
EOF
    put lib/b.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
b() { :; }
EOF
    put scripts/caller.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/b.sh"
EOF
    run scan
    assert_failure
    assert_output --partial 'lib/a.bash:4: [lib-no-set]'
    assert_output --partial 'lib/a.bash:6: [lib-no-set]'
    refute_output --partial 'lib/a.bash:7:'
    assert_output --partial 'scripts/caller.sh:3: [lib-extension]'
}

@test "node-pnpm-version-pin: flow 形式の with・引用符付きの uses とキー・uses より前の with・node-version-file の無い setup-node で落ちる" {
    put .github/actions/setup/action.yml <<'EOF'
runs:
  using: composite
  steps:
    - uses: actions/setup-node@abc
      with: { node-version: 22 }
    - uses: 'pnpm/action-setup@abc'
      with:
        version: 9
    - with:
        version: 10
      uses: pnpm/action-setup@abc
    - uses: actions/setup-node@abc
      with:
        "node-version": 22
    - uses: actions/setup-node@abc
EOF
    run scan
    assert_failure
    assert_output --partial '.github/actions/setup/action.yml:5: [node-pnpm-version-pin] node'
    assert_output --partial '.github/actions/setup/action.yml:8: [node-pnpm-version-pin] pnpm'
    assert_output --partial '.github/actions/setup/action.yml:10: [node-pnpm-version-pin] pnpm'
    assert_output --partial '.github/actions/setup/action.yml:14: [node-pnpm-version-pin] node'
    assert_output --partial '.github/actions/setup/action.yml:15: [node-pnpm-version-pin] actions/setup-node に node-version-file が無い'
}

@test "非 ASCII のパス: 日本語の名前のスクリプトとルート直下の run_ も検査する" {
    { strict_header && printf 'mapfile -t a </dev/null\n'; } | put 'scripts/検証.sh'
    { strict_header && printf 'echo ok\n'; } | put 'run_onchange_初期化.sh'
    run scan
    assert_failure
    assert_output --partial 'scripts/検証.sh:3: [bash4-syntax] mapfile'
    assert_output --partial 'run_onchange_初期化.sh:1: [run-script-location]'
}

@test "bash4-syntax: 配列要素や位置引数の変換・負の添字・@ 変換・declare -n と -g・[[ -v ]]・|&・&>>・;&・coproc で落ちる" {
    put scripts/b.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
arr=(a b)
echo "${arr[0]^^}" "${1,,}"
echo "${arr[-1]}"
echo "${arr@Q}"
declare -n ref=arr
declare -g -A cache
f() { local -r -A table=([a]=1); }
readonly -A RO=([a]=1)
[[ -v arr ]] && echo set
echo hi |& cat
echo x &>>/dev/null
case $1 in a) echo a ;& b) echo b ;;& *) : ;; esac
coproc cat
EOF
    run scan
    assert_failure
    assert_output --partial 'scripts/b.sh:4: [bash4-syntax] ${var^^}'
    assert_output --partial 'scripts/b.sh:5: [bash4-syntax] 負の添字'
    assert_output --partial 'scripts/b.sh:6: [bash4-syntax] ${var@Q}'
    assert_output --partial 'scripts/b.sh:7: [bash4-syntax] declare -n'
    assert_output --partial 'scripts/b.sh:8: [bash4-syntax] declare -g'
    assert_output --partial 'scripts/b.sh:8: [bash4-syntax] 連想配列'
    assert_output --partial 'scripts/b.sh:9: [bash4-syntax] 連想配列'
    assert_output --partial 'scripts/b.sh:10: [bash4-syntax] 連想配列'
    assert_output --partial 'scripts/b.sh:11: [bash4-syntax] [[ -v ]]'
    assert_output --partial 'scripts/b.sh:12: [bash4-syntax] |&'
    assert_output --partial 'scripts/b.sh:13: [bash4-syntax] &>>'
    assert_output --partial 'scripts/b.sh:14: [bash4-syntax] case の ;&'
    assert_output --partial 'scripts/b.sh:15: [bash4-syntax] coproc'
}

@test "lib-header: source 専用の lib のヘッダコメントに「set は呼び出し側に従う」が無いと落ちる" {
    printf '#!/usr/bin/env bash\n# 何かの lib\nfoo() { :; }\n' | put lib/a.bash
    run scan
    assert_failure
    assert_output --partial 'lib/a.bash:1: [lib-header]'

    printf '#!/usr/bin/env bash\n# 何かの lib。source 専用。set は呼び出し側に従う\nfoo() { :; }\n' | put lib/a.bash
    run scan
    assert_success
}

@test "bats-locale: 非 ASCII の @test 名を持つ .bats を LC_ALL=C なしで走らせる justfile の行で落ちる" {
    printf '#!/usr/bin/env bats\n@test "日本語の名前" {\n    true\n}\n' | put test/ja.bats
    printf '#!/usr/bin/env bats\n@test "ascii name" {\n    true\n}\n' | put test/en.bats
    printf 'test-ja:\n    pnpm exec bats test/ja.bats\n\ntest-en:\n    pnpm exec bats test/en.bats\n\ntest-ja-c:\n    LC_ALL=C pnpm exec bats test/ja.bats\n' | put justfile
    run scan
    assert_failure
    assert_output --partial 'justfile:2: [bats-locale]'
    refute_output --partial 'justfile:5:'
    refute_output --partial 'justfile:8:'
}

@test "bash-strict-mode: set -eu -o pipefail・長い名前・2 行に分けた set・set -eou pipefail は通る" {
    printf '#!/usr/bin/env bash\nset -eu -o pipefail\n' | put scripts/a.sh
    printf '#!/usr/bin/env bash\nset -o errexit -o nounset -o pipefail\n' | put scripts/b.sh
    printf '#!/usr/bin/env bash\nset -eu\nset -o pipefail\n' | put scripts/c.sh
    printf '#!/usr/bin/env bash\nset -eou pipefail\n' | put scripts/d.sh
    run scan
    assert_success
}

@test "展開もされずコマンドでもない文字列(単一引用符・<<'EOF'・メッセージ・行末コメント・別の意味のキー)では落ちない" {
    put scripts/msg.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
lines=() # mapfile は bash 3.2 に無いので read で読む
echo '$HOME配下に置く'
cat <<'TXT'
$PATH、$HOME はそのまま出す
TXT
echo "error: this script avoids mapfile on purpose" >&2
EOF
    put .chezmoiscripts/run_after_hint.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "取り込むには手で chezmoi add ~/.config/foo を実行する" >&2
EOF
    put dot_claude/scripts/executable_hook.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "file_path が無い(CLAUDE_FILE という環境変数は渡らない)" >&2
EOF
    put .github/workflows/manual.yml <<'EOF'
on:
  workflow_dispatch:
    inputs:
      schedule:
        description: どの周期の集計を出すか
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
EOF
    put .github/actions/foo/action.yml <<'EOF'
name: foo
inputs:
  node-version:
    description: 使っていない input
runs:
  using: composite
  steps:
    - shell: bash
      run: echo hi
EOF
    run scan
    assert_success
}

@test "run-script-location: .chezmoiignore 済みの場所の run_ は chezmoi が実行しないので落ちず、無視されない場所の run_ は落ちる" {
    strict_header | put scripts/run_bench.sh
    strict_header | put harness/bin/run_probe.sh
    strict_header | put dot_config/run_x.sh
    printf 'scripts\nharness\n' | put .chezmoiignore
    run scan
    assert_failure
    assert_output --partial 'dot_config/run_x.sh:1: [run-script-location]'
    refute_output --partial 'scripts/run_bench.sh'
    refute_output --partial 'harness/bin/run_probe.sh'
}

@test "対象のファイル: 未追跡のファイルも検査し、PERL_UNICODE・PERL5OPT に結果が左右されない" {
    strict_header | put scripts/ok.sh
    { strict_header && printf 'mapfile -t l\n'; } >"$REPO/scripts/new.sh"
    run scan
    assert_failure
    assert_output --partial 'scripts/new.sh:3: [bash4-syntax] mapfile'

    rm "$REPO/scripts/new.sh"
    { strict_header && printf 'echo "対象は $COUNT件"\n'; } | put scripts/a.sh
    PERL_UNICODE=SD PERL5OPT=-CSD run scan
    assert_failure
    assert_output --partial 'scripts/a.sh:3: [bash32-var-non-ascii]'
}

@test "同じ行にある同じ違反は 1 件として出す" {
    { strict_header && printf 'case "$CLAUDE_FILE" in *.go) gofmt -w "$CLAUDE_FILE" ;; esac\n'; } | put dot_claude/scripts/executable_fmt.sh
    run scan
    assert_failure
    assert_equal "$(grep -c 'executable_fmt.sh:3: \[claude-file-env\]' <<<"$output")" 1
    assert_output --partial '1 件の規約違反'
}

@test "chezmoiremove-glob: .chezmoiremove の末尾の /*・/**・/**/* で落ち、ディレクトリ名だけの行・途中の glob・コメントでは落ちない" {
    printf '# 旧 `.claude/x/**` の撤去\n.claude/a/**\n.claude/b/*\n.claude/c/**/*\n.claude/d/** # 旧スキル\n.claude/d\n' | put .chezmoiremove
    run scan
    assert_failure
    local n
    for n in 2 3 4 5; do assert_output --partial ".chezmoiremove:$n: [chezmoiremove-glob]"; done
    assert_output --partial '4 件の規約違反'

    printf '# 旧 `.claude/x/**` の撤去\n.claude/skills/old\n.claude/logs/*.log\n.claude/e # 旧 x/**\n' | put .chezmoiremove
    run scan
    assert_success
}

@test "repo-only-ignored: .chezmoiignore に無い、ホーム直下に . 無しで配置されるファイルとディレクトリで落ちる" {
    printf 'README.md\ntools/\n*.txt\n' | put .chezmoiignore
    echo x | put README.md
    echo x | put notes.txt
    echo x | put tools/a.md
    echo x | put dot_vimrc
    echo x | put private_dot_netrc
    echo x | put private_Library/LaunchAgents/a.plist
    run scan
    assert_success

    echo x | put NOTES.md
    echo x | put private_extra/a.md
    ln -s README.md "$REPO/GEMINI.md"
    run scan
    assert_failure
    assert_output --partial 'GEMINI.md:1: [repo-only-ignored]'
    assert_output --partial 'NOTES.md:1: [repo-only-ignored]'
    assert_output --partial 'private_extra:1: [repo-only-ignored]'
    assert_output --partial '3 件の規約違反'
}

@test "modify-errexit: 先頭の set に -e の無い modify_ スクリプトで落ち、set -euo pipefail と set -o errexit で通る" {
    printf '#!/usr/bin/env bash\nset -uo pipefail\ncat\n' | put dot_config/modify_a.json
    printf '#!/bin/sh\ncat\n' | put dot_config/modify_private_b.json
    run scan
    assert_failure
    assert_output --partial 'dot_config/modify_a.json:1: [modify-errexit]'
    assert_output --partial 'dot_config/modify_private_b.json:1: [modify-errexit]'

    { strict_header && printf 'cat\n'; } | put dot_config/modify_a.json
    printf '#!/bin/sh\nset -o errexit\ncat\n' | put dot_config/modify_private_b.json
    run scan
    assert_success
}

@test "modify-os-guard: modify_ テンプレートの OS の分岐で落ち、OS を見ない分岐と modify_ でないテンプレートでは落ちない" {
    { printf '{{- if eq .chezmoi.os "darwin" -}}\n' && strict_header && printf 'cat\n{{ end -}}\n'; } | put dot_config/modify_a.json.tmpl
    { strict_header && printf '{{ if ne "linux" .chezmoi.os }}\ncat\n{{ end }}\n'; } | put dot_config/modify_b.json.tmpl
    printf '{{- /* chezmoi:modify-template */ -}}\n{{ if eq .chezmoi.os "darwin" }}{}{{ end }}\n' | put dot_config/modify_c.json
    run scan
    assert_failure
    assert_output --partial 'dot_config/modify_c.json:2: [modify-os-guard]'
    assert_output --partial 'dot_config/modify_a.json.tmpl:1: [modify-os-guard]'
    assert_output --partial 'dot_config/modify_b.json.tmpl:3: [modify-os-guard]'

    { strict_header && printf '{{ if eq .profile "work" }}\necho\n{{ end }}\ncat\n'; } | put dot_config/modify_a.json.tmpl
    git -C "$REPO" rm -q -f dot_config/modify_b.json.tmpl dot_config/modify_c.json
    { printf '{{ if eq .chezmoi.os "darwin" -}}\n' && strict_header && printf '{{ end -}}\n'; } | put .chezmoiscripts/run_x.sh.tmpl
    run scan
    assert_success
}
