#!/usr/bin/env bats

setup() {
    load 'helpers/setup'
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/slow-suites-for-files.sh"
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO/test" "$REPO/lib"
    git -C "$REPO" init -q
    unset PRE_COMMIT_FROM_REF PRE_COMMIT_TO_REF
    cat >"$REPO/justfile" <<'EOF'
[group('slow')]
suite-a:
    pnpm exec bats test/a.bats test/c.bats

[group('slow')]
suite-b:
    pnpm exec bats test/b.bats

quick:
    pnpm exec bats test/quick.bats
EOF
    # 走らせる .bats と環境を記録し、STATUS で落とせる偽の pnpm
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat >"$BATS_TEST_TMPDIR/bin/pnpm" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do case $arg in *.bats) echo "$arg GIT_DIR=${GIT_DIR-unset} LC_ALL=$LC_ALL" >>ran ;; esac; done
echo 'ok 1 fine'
[[ ${STATUS:-0} -eq 0 ]] || echo 'not ok 2 broken'
exit "${STATUS:-0}"
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/pnpm"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    printf 'run unrelated.sh\n' >"$REPO/test/c.bats"
    printf 'run guard.sh\n' >"$REPO/test/quick.bats"
    printf 'run guard.sh\nload helpers/setup\n' >"$REPO/test/a.bats"
    printf 'run other.sh\ncat skills/x/SKILL.md\n' >"$REPO/test/b.bats"
    printf 'source lib/shared.bash\n' >"$REPO/executable_guard.sh"
    git -C "$REPO" add -A
}

slow() {
    (cd "$REPO" && bash "$SCRIPT" "$@")
}

@test "変えたファイルの名前が出る Slow Suite の .bats だけを選び、同じレシピのほかの .bats は選ばない" {
    run slow --list executable_guard.sh README.md
    assert_success
    assert_output 'test/a.bats'
}

@test ".bats 自身・テンプレート・helpers・親ディレクトリの同じ SKILL.md を選び、別の skill の SKILL.md は選ばない" {
    run slow --list test/b.bats
    assert_output 'test/b.bats'
    run slow --list private_executable_other.sh.tmpl
    assert_output 'test/b.bats'
    run slow --list test/helpers/setup.bash
    assert_output 'test/a.bats'
    run slow --list skills/x/SKILL.md
    assert_output 'test/b.bats'
    run slow --list skills/y/SKILL.md
    assert_success
    assert_output ''
}

@test "拡張子の無い設定ファイルは親ディレクトリまで見て、同じ語が出るだけの .bats は選ばない" {
    printf 'git config user.name t\n' >"$REPO/test/a.bats"
    printf 'cat dot_config/tool/config\n' >"$REPO/test/b.bats"
    run slow --list dot_config/other/config
    assert_success
    assert_output ''
    run slow --list dot_config/tool/private_config.tmpl
    assert_success
    assert_output 'test/b.bats'
}

@test "lib は、それを読むスクリプトの .bats を選ぶ" {
    run slow --list lib/shared.bash
    assert_success
    assert_output 'test/a.bats'
}

@test "lib をディレクトリの付かない名前だけで渡すスクリプトの .bats も選び、名前の一部が同じ別の lib では選ばない" {
    printf 'load_guard --lib reader.bash\n' >"$REPO/executable_guard.sh"
    git -C "$REPO" add -A
    run slow --list lib/reader.bash
    assert_success
    assert_output 'test/a.bats'
    run slow --list lib/der.bash
    assert_success
    assert_output ''
}

commit() {
    git -C "$REPO" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm "$1"
}

@test "push の範囲で消えたファイルと改名前の名前も、渡されなくても変わったとみなす" {
    printf 'f() { :; }\n' >"$REPO/lib/shared.bash"
    git -C "$REPO" add -A
    commit base
    git -C "$REPO" mv executable_guard.sh executable_renamed.sh
    commit rename
    # prek は、フックに実在するファイルだけを引数で渡し、push の範囲を環境変数で渡す
    PRE_COMMIT_FROM_REF=HEAD^ PRE_COMMIT_TO_REF=HEAD run slow --list executable_renamed.sh
    assert_success
    assert_output 'test/a.bats'

    git -C "$REPO" rm -q lib/shared.bash
    printf 'source lib/shared.bash\n' >"$REPO/executable_other.sh"
    git -C "$REPO" add -A
    commit delete
    PRE_COMMIT_FROM_REF=HEAD^ PRE_COMMIT_TO_REF=HEAD run slow --list
    assert_success
    assert_output 'test/b.bats'
}

@test "push の範囲を読めなければ、消えたファイルが無いとはせず 2 で終わる" {
    commit base
    PRE_COMMIT_FROM_REF=no-such-rev PRE_COMMIT_TO_REF=HEAD run slow --list
    assert_failure 2
}

@test "pre-push のフックは、ファイルを消すだけの push でも走る" {
    run yq '.repos[].hooks[] | select(.id == "slow-suites") | .always_run' "$BATS_TEST_DIRNAME/../.pre-commit-config.yaml"
    assert_output 'true'
}

@test "対象が無ければ何も走らせず、対象があればその .bats だけを走らせる" {
    run slow README.md
    assert_success
    [[ ! -e $REPO/ran ]]
    run slow executable_guard.sh
    assert_success
    assert_equal "$(cat "$REPO/ran")" 'test/a.bats GIT_DIR=unset LC_ALL=C'
}

@test "テストが落ちたら 1 で終わり、落ちた行を出して通った行は出さない" {
    STATUS=1 run slow executable_guard.sh
    assert_failure 1
    assert_output --partial 'not ok 2 broken'
    refute_output --partial 'ok 1 fine'
}

@test "git がフックに渡す GIT_DIR を、走らせるテストに渡さない" {
    GIT_DIR="$REPO/.git" run slow test/b.bats
    assert_success
    assert_equal "$(cat "$REPO/ran")" 'test/b.bats GIT_DIR=unset LC_ALL=C'
}

@test "Slow Suite が 1 つも読めなければ、対象なしとせず 2 で終わる" {
    printf 'quick:\n    @true\n' >"$REPO/justfile"
    run slow executable_guard.sh
    assert_failure 2
}

@test "リポジトリの Slow Suite: CI で初めて落ちた変更を選ぶ" {
    REPO="$BATS_TEST_DIRNAME/.."
    # lint-fast を通して push し、CI の Slow Suite で落ちた 2 件(#676・#700)が変えたファイル
    run slow --list dot_claude/scripts/executable_curl-localhost-guard.sh
    assert_line 'test/curl-localhost-guard.bats'
    run slow --list dot_claude/scripts/executable_harness-weekly.sh
    assert_line 'test/harness-weekly.bats'
    run slow --list dot_claude/scripts/lib/command-guard.bash
    assert_line 'test/git-push-guard.bats'
    # ガードは起動 module に `--lib shell-reader.bash` と渡して読ませる
    run slow --list dot_claude/scripts/lib/shell-reader.bash
    assert_line 'test/git-push-guard.bats'
    assert_line 'test/issue-linkage-guard.bats'
}
