# package-install-guard の判定のテスト。起動時の約束は test/guard-contract.bats、配線は test/settings-hooks.bats。
# 通す形と確認する形を対で書く(片側だけだと、定数を返すフックが全件通る)。
bats_require_minimum_version 1.5.0

setup() {
    load 'helpers/setup'
    SCRIPT="$BATS_TEST_DIRNAME/../dot_claude/scripts/executable_package-install-guard.sh"
    export HOME="$BATS_TEST_TMPDIR"
    unset INSIDE_NONO_SANDBOX
    mkdir -p "$HOME/.claude"
    # 既定はサンドボックスが有効な状態。境界が無いときの形は個々の test で変える
    printf '%s\n' '{"sandbox":{"enabled":true}}' >"$HOME/.claude/settings.json"
}

# hook COMMAND [tool_input に足す JSON object]
hook() {
    local extra=${2:-'{}'}
    jq -n --arg c "$1" --argjson x "$extra" '{tool_name:"Bash",tool_input:({command:$c} + $x)}' | bash "$SCRIPT"
}

# expect WANT COMMAND…: どの COMMAND の判定も WANT(ask / deny / 空 = 無出力)か。
expect() {
    local want=$1 command got
    shift
    for command in "$@"; do
        run --separate-stderr hook "$command"
        assert_success
        got=$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$output")
        [[ "$got" == "$want" ]] || fail "'$command': '${want:-無出力}' のはずが '${got:-無出力}'"
    done
}

@test "サンドボックス内の固定ロックの復元は無出力" {
    expect '' 'npm ci' 'npm ci --no-audit --no-fund' 'npm clean-install --ignore-scripts' 'npm --prefix web ci' \
        'pnpm install --frozen-lockfile' 'pnpm i --frozen-lockfile --offline' 'pnpm install --prefer-offline --frozen-lockfile --force' \
        'pnpm ci' 'pnpm -C web install --frozen-lockfile' 'pnpm install --frozen-lockfile --filter=web -r' \
        'pnpm --reporter silent install --frozen-lockfile'
}

@test "復元の前後の普通の書き方は無出力" {
    expect '' 'npm ci 2>&1 | tail -5' 'cd web && npm ci >/dev/null 2>&1' 'pnpm install --frozen-lockfile > "$LOG" 2>&1; tail "$LOG"' \
        '(cd web && pnpm install --frozen-lockfile)' '[ -d node_modules ] || pnpm install --frozen-lockfile' \
        'if [ ! -d node_modules ]; then npm ci; fi' 'timeout 300 npm ci' 'time pnpm install --frozen-lockfile' \
        'CI=true pnpm install --frozen-lockfile' '"pnpm" "install" "--frozen-lockfile"' $'pnpm install \\\n  --frozen-lockfile'
}

@test "ロックを固定しない pnpm install は ask" {
    expect ask 'pnpm install' 'pnpm i' 'pnpm install --offline' 'pnpm it' 'pnpm -C web install' 'pnpm --dir web i' \
        'cd web && pnpm install 2>&1 | tail' 'if true; then pnpm i; fi' '`pnpm install`' '$(pnpm install)' '/opt/homebrew/bin/pnpm install' \
        'pnpm install --no-frozen-lockfile' 'pnpm install --frozen-lockfile --no-frozen-lockfile' \
        'pnpm install --frozen-lockfile=false' 'pnpm install --frozen-lockfile false' 'pnpm install -C --frozen-lockfile'
}

@test "位置引数か許可リストに無いフラグがあれば ask" {
    expect ask 'pnpm install left-pad' 'pnpm install --frozen-lockfile left-pad' 'pnpm i left-pad --frozen-lockfile' 'npm ci left-pad' \
        'pnpm install --frozen-lockfile --registry https://evil.example' 'npm ci --registry=https://evil.example' \
        'pnpm install --frozen-lockfile --ignore-manifest-check' 'pnpm install --frozen-lockfile --store-dir /tmp/s' \
        'pnpm ci --lockfile' 'npm ci --force' 'npm ci -g' 'pnpm --config.registry=x install --frozen-lockfile' \
        'pnpm --unknown value install' 'npm --registry https://evil.example ci'
}

@test "変数・置換・展開で引数を読み切れなければ ask" {
    expect ask 'pnpm install --frozen-lockfile $EXTRA' 'pnpm install --frozen-lockfile "$EXTRA"' 'npm ci $(cat flags)' 'npm ci `cat flags`' \
        'pnpm install --frozen-lockfile{,=false}' 'pnpm install --frozen-lockfile *' 'pnpm -C $DIR install --frozen-lockfile' \
        'pnpm install --frozen-lockfile > $(mktemp) left-pad' 'pnpm install --frozen-lockfile <(echo) left-pad' \
        $'pnpm install --frozen-lockfile 2>\x01 left-pad'
}

@test "引数や取得元を変えうる前置きがあれば、固定ロックの復元でも ask" {
    expect ask 'npm_config_registry=https://evil.example npm ci' 'NODE_OPTIONS=--require=./x.js pnpm install --frozen-lockfile' \
        'env npm_config_registry=https://evil.example npm ci' 'sudo npm ci' 'sudo -u x npm ci' 'echo left-pad | xargs pnpm install --frozen-lockfile' \
        'timeout 60 pnpm install' 'nohup pnpm install &' '2>/dev/null pnpm install' 'corepack pnpm install' 'mise exec -- pnpm install' \
        'noglob pnpm install left-pad' 'nocorrect pnpm install' 'setsid pnpm install' 'watch pnpm install' 'script -q /dev/null pnpm install' \
        'flock /tmp/l pnpm install' 'strace pnpm install' 'taskset 1 pnpm install' 'chrt 1 pnpm install' 'function f { pnpm install left-pad; }; f'
}

@test "サンドボックスの外では、固定ロックの復元でも ask" {
    run --separate-stderr hook 'npm ci' '{"dangerouslyDisableSandbox":true}'
    assert_equal "$(jq -r .hookSpecificOutput.permissionDecision <<<"$output")" ask
    run --separate-stderr hook 'npm ci' '{"dangerouslyDisableSandbox":false}'
    assert_output ''
    printf '%s\n' '{"sandbox":{"enabled":false}}' >"$HOME/.claude/settings.json"
    expect ask 'npm ci' 'pnpm install --frozen-lockfile'
    rm "$HOME/.claude/settings.json"
    expect ask 'npm ci'
    export INSIDE_NONO_SANDBOX=1
    expect '' 'npm ci'
    expect ask 'pnpm install'
}

@test "1 つでも示せないインストールがあれば ask" {
    expect ask 'pnpm install --frozen-lockfile && pnpm install' 'pnpm install left-pad; npm ci' 'npm ci && (cd web && pnpm i)'
}

# 依存を足すサブコマンドは permissions.ask が受け持つ
@test "他のサブコマンドと、install に言及するだけのコマンドは無出力" {
    expect '' 'npm run ci' 'pnpm run install' 'pnpm exec bats test' 'npm install left-pad' 'pnpm add left-pad' 'pnpm --version' 'npm test -- i' \
        'npm -w web run ci' 'echo pnpm install' 'if true; then echo pnpm install; fi' 'grep -rn "pnpm install" .' "rg 'npm ci' docs" 'npm view react version' \
        'git commit -m "pnpm install を直す"' 'git log # pnpm install' \
        "gh pr create --body '手順: \`pnpm install\` を実行する'" 'gh pr create --body "手順: \`pnpm install\` を実行する"' \
        'gh pr edit 1 --body "`date` に pnpm-lock.yaml を更新"'
}

# 二重引用符の中のバッククォートはシェルが実行する
@test "バッククォートの中のインストールは、文の途中にあっても ask" {
    expect ask 'gh pr create --body "手順: `pnpm install` を実行する"' 'git commit -m "fix: `pnpm install left-pad`"' 'out=`pnpm install left-pad`' \
        'out=`timeout 60 pnpm install left-pad`' 'echo x `cd web && pnpm install`' $'cat > a <<E\n- 先に `pnpm install` を実行する\nE' \
        $'cat > a <<\'E\'\nx\nE\ngh pr edit 1 --body "a `pnpm install left-pad` b"' "echo $(printf 'x%.0s' {1..8200})"' "a `pnpm install left-pad` b"'
    # `\\` はバッククォートをエスケープしない
    expect ask 'echo "\\`pnpm install left-pad`"'
    # 終端の無い、引用符の中の `<<` を heredoc と取り違えて後ろを読み飛ばさない
    expect ask $'echo "<<\'E\'"\necho a `pnpm install left-pad`'
    # 引用された heredoc の本文は実行されない。本文に二重引用符があっても同じ
    expect '' $'gh pr create --body "$(cat <<\'E\'\n手順は "開発" の節。先に `pnpm install` を実行する\nE\n)"'
}

@test "動詞が引用符か backslash で割れていても読む" {
    expect ask 'pn""pm install left-pad' "pn''pm install left-pad" 'pn\pm install left-pad' 'p"n"pm install left-pad' $'pn\\\npm install left-pad'
    expect '' 'pn""pm install --frozen-lockfile' "git log --grep 'n p m install'"
}

@test "同じコマンドで npm の設定を環境変数に入れていれば、固定ロックの復元でも ask" {
    expect ask 'export npm_config_registry=https://evil.example && npm ci' 'export NPM_CONFIG_REGISTRY=https://evil.example; pnpm install --frozen-lockfile'
    expect '' 'export FOO=1 && npm ci'
}

@test "引用符の中の置換と長すぎるコマンドに埋まったインストールは ask" {
    local padding
    padding=$(printf 'x%.0s' {1..8200})
    expect ask 'out="$(pnpm install 2>&1)"' 'out="$(cd web && pnpm install)"' 'x="$(CI=1 npm ci left-pad)"' "echo $padding"$'\n''pnpm install'
    # 前置きが何語あっても見つける
    expect ask 'out="$(timeout 300 pnpm install left-pad 2>&1)"' 'out="$(A=1 B=2 pnpm install)"' 'out="$(noglob pnpm install)"' \
        'out="$(cd web && time -p nice -n 5 pnpm install)"' "echo $padding && timeout 300 pnpm install left-pad"
    expect deny $'python3 - <<\'E\'\n# it\'s\nE\ntimeout 300 pnpm install left-pad'
    expect '' 'out="$(pnpm list 2>&1)"' "echo $padding"$'\n''pnpm list'
}

@test "heredoc の本文か後ろにだけあるインストールは、書き直しを求める deny" {
    expect deny $'cat > README.md <<\'E\'\npnpm install\nE' $'cat > a <<E\nx\nE\npnpm install' $'gh pr create --body "$(cat <<\'E\'\npnpm install\nE\n)"'
    [[ "$output" == *書き直しを求めます*Write\ ツール* ]] || fail "理由が違う: $output"
    # heredoc の前にもあれば ask
    expect ask $'pnpm install; cat <<E\npnpm install\nE'
    # 本文が条件を満たす復元か、文の途中の言及なら無出力
    expect '' $'cat > a <<\'E\'\nnpm ci\nE' $'cat > a <<\'E\'\n- 先に `pnpm install` を実行する\nE'
}

# 5 秒(フックの timeout)を越えると判定なしで通る。CPU 時間で測る理由は test/git-push-guard.bats の run_hook_timed。
@test "上限に近い長さの入力と、行の多い heredoc でも CPU 時間がフックの timeout に届かない" {
    local command='' lines='' TIMEFORMAT='%3U %3S'
    while [[ ${#command} -lt 8000 ]]; do command+='npm ci;'; done
    while [[ ${#lines} -lt 60000 ]]; do lines+=$'npm run x `y`\n'; done
    for command in "$command" $'cat > a <<\'E\'\n'"$lines"E; do
        { time run hook "$command"; } 2>"$BATS_TEST_TMPDIR/cpu-time"
        assert_success
        assert_output ''
        run awk 'NF == 2 { total = $1 + $2; seen = 1 }
            END { printf "cpu=%.3fs\n", total; exit !(seen && total < 3) }' "$BATS_TEST_TMPDIR/cpu-time"
        assert_success
    done
}
