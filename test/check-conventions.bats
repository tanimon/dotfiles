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
    assert_output --partial '.github/workflows/w.yml:1: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い'
    assert_output --partial '.github/workflows/w.yml:1: [scheduled-workflow-alert] issues: write が無い'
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
