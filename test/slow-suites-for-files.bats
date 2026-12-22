#!/usr/bin/env bats

setup() {
    load 'helpers/setup'
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/slow-suites-for-files.sh"
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO/test" "$REPO/lib"
    git -C "$REPO" init -q
    cat >"$REPO/justfile" <<'EOF'
[group('slow')]
suite-a:
    @echo ran-a >>ran; echo 'ok 1 fine'; echo 'not ok 2 broken'; exit {{ env('A_STATUS', '0') }}

[group('slow')]
suite-b:
    @echo "ran-b GIT_DIR=${GIT_DIR-unset}" >>ran

quick:
    @echo quick >>ran
EOF
    # レシピの本文が走らせる .bats を読むので、fixture の本文にも書く
    sed -i.bak -e "s|@echo ran-a|@: test/a.bats; echo ran-a|" -e "s|@echo \"ran-b|@: test/b.bats; echo \"ran-b|" "$REPO/justfile"
    printf 'run guard.sh\nload helpers/setup\n' >"$REPO/test/a.bats"
    printf 'run other.sh\ncat skills/x/SKILL.md\n' >"$REPO/test/b.bats"
    printf 'source lib/shared.bash\n' >"$REPO/executable_guard.sh"
    git -C "$REPO" add -A
}

slow() {
    (cd "$REPO" && bash "$SCRIPT" "$@")
}

@test "変えたファイルの名前が .bats に出る Slow Suite だけを選ぶ" {
    run slow --list executable_guard.sh README.md
    assert_success
    assert_output 'suite-a'
}

@test ".bats 自身・テンプレート・helpers・親ディレクトリの同じ SKILL.md を選び、別の skill の SKILL.md は選ばない" {
    run slow --list test/b.bats
    assert_output 'suite-b'
    run slow --list private_executable_other.sh.tmpl
    assert_output 'suite-b'
    run slow --list test/helpers/setup.bash
    assert_output 'suite-a'
    run slow --list skills/x/SKILL.md
    assert_output 'suite-b'
    run slow --list skills/y/SKILL.md
    assert_success
    assert_output ''
}

@test "lib は、それを読むスクリプトの Slow Suite を選ぶ" {
    run slow --list lib/shared.bash
    assert_success
    assert_output 'suite-a'
}

@test "対象が無ければ何も走らせず、対象があればそのレシピだけを走らせる" {
    run slow README.md
    assert_success
    [[ ! -e $REPO/ran ]]
    run slow executable_guard.sh
    assert_success
    assert_equal "$(cat "$REPO/ran")" ran-a
}

@test "レシピが落ちたら 1 で終わり、落ちた行を出して通った行は出さない" {
    A_STATUS=1 run slow executable_guard.sh
    assert_failure 1
    assert_output --partial 'just suite-a が落ちた'
    assert_output --partial 'not ok 2 broken'
    refute_output --partial 'ok 1 fine'
}

@test "git がフックに渡す GIT_DIR を、走らせるレシピに渡さない" {
    GIT_DIR="$REPO/.git" run slow test/b.bats
    assert_success
    assert_equal "$(cat "$REPO/ran")" 'ran-b GIT_DIR=unset'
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
    assert_output 'test-scripts'
    run slow --list dot_claude/scripts/executable_harness-weekly.sh
    assert_output 'test-harness-scripts'
    run slow --list dot_claude/scripts/lib/command-guard.bash
    assert_output 'test-scripts'
}
