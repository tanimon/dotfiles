#!/usr/bin/env bats

setup() {
    load 'helpers/setup'
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/check-guarded-paths.sh"
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO"
    git -C "$REPO" init -q -b main
    git -C "$REPO" config user.email t@example.com
    git -C "$REPO" config user.name t
    git -C "$REPO" config commit.gpgsign false
    put scripts/guarded-paths.txt $'# コメント行\n\nscripts/guarded-paths.txt\nevaluator/\nrules/fixed.md'
    put evaluator/detector.sh 'echo detect'
    put rules/fixed.md 'fixed'
    put rules/other.md 'other'
    commit base
    BASE="$(git -C "$REPO" rev-parse HEAD)"
    unset GITHUB_HEAD_REF
}

put() {
    mkdir -p "$REPO/$(dirname "$1")"
    printf '%s\n' "$2" >"$REPO/$1"
    git -C "$REPO" add -- "$1"
}

commit() {
    git -C "$REPO" commit -q -m "$1"
}

guard() {
    (cd "$REPO" && bash "$SCRIPT" "$@")
}

@test "ループの PR が Guarded Path のファイルに触れたら落ち、触れたパスを表示する" {
    put evaluator/detector.sh 'echo changed'
    commit change
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'evaluator/detector.sh'
}

@test "一覧に完全一致で載ったファイルも Guarded Path として扱う" {
    put rules/fixed.md 'changed'
    commit change
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'rules/fixed.md'
}

@test "ループの PR は追加だけ許すディレクトリに新しいファイルを足せる" {
    put scripts/guarded-paths.txt $'scripts/guarded-paths.txt\n+ledger/'
    put ledger/a.json '{"a":1}'
    commit base-ledger
    base="$(git -C "$REPO" rev-parse HEAD)"
    put ledger/b.json '{"b":1}'
    put ledger/sub/c.json '{"c":1}'
    commit add
    run guard harness/review-2026-10-04 "$base"
    assert_success
}

@test "ループの PR が追加だけ許すディレクトリの既存のファイルを変えたら落ちる" {
    put scripts/guarded-paths.txt $'scripts/guarded-paths.txt\n+ledger/'
    put ledger/a.json '{"a":1}'
    commit base-ledger
    base="$(git -C "$REPO" rev-parse HEAD)"
    put ledger/a.json '{"a":2}'
    put ledger/b.json '{"b":1}'
    commit change
    run guard harness/review-2026-10-04 "$base"
    assert_failure 1
    assert_output --partial 'ledger/a.json'
    refute_output --partial 'ledger/b.json'
}

@test "ループの PR が追加だけ許すディレクトリのファイルを消すか移したら落ちる" {
    put scripts/guarded-paths.txt $'scripts/guarded-paths.txt\n+ledger/'
    put ledger/a.json '{"a":1}'
    put ledger/b.json '{"b":1}'
    commit base-ledger
    base="$(git -C "$REPO" rev-parse HEAD)"
    git -C "$REPO" rm -q ledger/a.json
    git -C "$REPO" mv ledger/b.json ledger/renamed.json
    commit remove
    run guard harness/review-2026-10-04 "$base"
    assert_failure 1
    assert_output --partial 'ledger/a.json'
    assert_output --partial 'ledger/b.json'
}

@test "人の PR は追加だけ許すディレクトリの既存のファイルを変えても通る" {
    put scripts/guarded-paths.txt $'scripts/guarded-paths.txt\n+ledger/'
    put ledger/a.json '{"a":1}'
    commit base-ledger
    base="$(git -C "$REPO" rev-parse HEAD)"
    put ledger/a.json '{"a":2}'
    commit change
    run guard feature-x "$base"
    assert_success
}

@test "人の PR は Guarded Path に触れても通る" {
    put evaluator/detector.sh 'echo changed'
    commit change
    run guard feature-x "$BASE"
    assert_success
}

@test "ループの PR でも Guarded Path に触れなければ通る" {
    put rules/other.md 'changed'
    put rules/fixed.md.bak 'prefix は完全一致の行に効かない'
    commit change
    run guard harness/review-2026-10-04 "$BASE"
    assert_success
}

@test "ループの PR が一覧から自分の行を消しても、base の一覧で判定して落ちる" {
    put scripts/guarded-paths.txt 'rules/fixed.md'
    put evaluator/detector.sh 'echo changed'
    commit shrink
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'scripts/guarded-paths.txt'
    assert_output --partial 'evaluator/detector.sh'
}

@test "ループの PR が Guarded Path のファイルを外へ移しても、元のパスで落ちる" {
    git -C "$REPO" mv evaluator/detector.sh rules/detector.sh
    commit move
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'evaluator/detector.sh'
}

@test "ループの PR で base に一覧が無ければ落ちる" {
    git -C "$REPO" rm -q scripts/guarded-paths.txt
    commit no-list
    NOLIST="$(git -C "$REPO" rev-parse HEAD)"
    put rules/other.md 'changed'
    commit change
    run guard harness/review-2026-10-04 "$NOLIST"
    assert_failure 2
    assert_output --partial 'scripts/guarded-paths.txt'
}

@test "ループの PR で base を解決できなければ落ちる" {
    run guard harness/review-2026-10-04 no-such-rev
    assert_failure 2
    assert_output --partial 'no-such-rev'
}

@test "GITHUB_HEAD_REF が無いループのブランチでは origin/main との merge-base で判定する" {
    git -C "$REPO" update-ref refs/remotes/origin/main "$BASE"
    git -C "$REPO" switch -q -c harness/review-2026-10-04
    put evaluator/detector.sh 'echo changed'
    commit change
    run guard
    assert_failure 1
    assert_output --partial 'evaluator/detector.sh'
}

@test "GITHUB_HEAD_REF が無いループのブランチで origin/main が無ければ落ちる" {
    git -C "$REPO" switch -q -c harness/review-2026-10-04
    run guard
    assert_failure 2
    assert_output --partial 'origin/main'
}

@test "引数を省くと GITHUB_HEAD_REF と merge commit の第1親で判定する" {
    git -C "$REPO" switch -q -c harness/review-2026-10-04
    put evaluator/detector.sh 'echo changed'
    commit change
    git -C "$REPO" switch -q main
    git -C "$REPO" merge -q --no-ff -m merge harness/review-2026-10-04
    GITHUB_HEAD_REF=harness/review-2026-10-04 run guard
    assert_failure 1
    assert_output --partial 'evaluator/detector.sh'
}

@test "GITHUB_HEAD_REF が無ければ現在のブランチ名で判定する" {
    git -C "$REPO" switch -q -c feature-x
    put evaluator/detector.sh 'echo changed'
    commit change
    run guard
    assert_success
}

@test "日本語を含む Guarded Path も捕まえる" {
    put evaluator/失敗の類型.md 'changed'
    commit change
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'evaluator/失敗の類型.md'
}

@test "引用符やタブを含む Guarded Path も捕まえる" {
    put 'evaluator/a"b.md' 'changed'
    put $'evaluator/t\tab.md' 'changed'
    commit change
    run guard harness/review-2026-10-04 "$BASE"
    assert_failure 1
    assert_output --partial 'evaluator/a"b.md'
    assert_output --partial $'evaluator/t\tab.md'
}

# 一覧は完全一致・前方一致で照合し、行を正規化しない。書き損じた行は何にも一致せず
# 警告も出ないので、リポジトリの一覧の各行が実在するパスを指すことをここで確かめる
@test "リポジトリの一覧の各行は実在するファイルか、末尾 / 付きのディレクトリを指す" {
    local root="$BATS_TEST_DIRNAME/.." entry tracked bad=()
    while IFS= read -r entry; do
        [[ -z $entry || $entry == \#* ]] && continue
        if [[ $entry == +* ]]; then
            entry=${entry#+}
            [[ $entry == */ ]] || bad+=("+$entry (追加だけ許す行はディレクトリを末尾 / 付きで指す)")
        fi
        if [[ $entry != "${entry#[[:space:]]}" || $entry != "${entry%[[:space:]]}" || $entry == ./* || $entry == /* ]]; then
            bad+=("$entry (前後の空白か先頭の ./ や /)")
            continue
        fi
        tracked="$(git -C "$root" -c core.quotePath=false ls-files -- ":(literal)$entry")"
        if [[ $entry == */ ]]; then
            [[ -n $tracked ]] || bad+=("$entry (追跡されたファイルを含むディレクトリではない)")
        else
            [[ $tracked == "$entry" ]] || bad+=("$entry (追跡されたファイルではない。ディレクトリなら末尾に / を付ける)")
        fi
    done <"$root/scripts/guarded-paths.txt"
    run printf '%s\n' "${bad[@]}"
    assert_output ''
}

# リポジトリの一覧が改善ループ自身を覆うことを、ループの PR の振る舞いで確かめる(ADR 0011)
@test "リポジトリの一覧では、ループの PR が reflect トリガーや ADR 0011 に触れたら落ちる" {
    local adr='docs/adr/0011-self-improvement-gated-by-a-fixed-evaluator.md'
    local trigger='dot_claude/scripts/executable_harness-reflect-trigger.sh'
    put scripts/guarded-paths.txt "$(cat "$BATS_TEST_DIRNAME/../scripts/guarded-paths.txt")"
    put "$adr" 'adr'
    put "$trigger" 'trigger'
    commit base-real-list
    base="$(git -C "$REPO" rev-parse HEAD)"
    put "$adr" 'changed'
    put "$trigger" 'changed'
    commit change
    run guard harness/review-2026-10-09 "$base"
    assert_failure 1
    assert_output --partial "$adr"
    assert_output --partial "$trigger"
}

# 問い合わせのモード。「覆われている」の定義と出力・終了コードは check-guarded-paths.sh の --uncovered の分岐のコメント
uncovered() {
    bash "$SCRIPT" --uncovered "$@"
}

# リポジトリのシェルスクリプト(*.sh・*.bash・*.sh.tmpl・sh か bash の shebang があるファイル)と .bats。
# git に聞くのは、.gitignore 済みの場所にある worktree の写しや node_modules を数えないため
shell_sources() { # <リポジトリ>
    local file first
    while IFS= read -r file; do
        [[ -f $1/$file ]] || continue
        case $file in *.sh | *.bash | *.sh.tmpl | *.bats) printf '%s\n' "$file" && continue ;; esac
        first=
        IFS= read -r first 2>/dev/null <"$1/$file" || true
        if [[ $first =~ ^#!.*[/\ ](ba)?sh([[:space:]]|$) ]]; then printf '%s\n' "$file"; fi
    done < <(git -C "$1" -c core.quotePath=false ls-files --cached --others --exclude-standard --deduplicate) 2>/dev/null
}

# 本文でそのスクリプトを指す綴り。配置先の名前(executable_ や .tmpl の無い名前)で、helper は load の綴りで書かれる
reference_name() { # <使う側> <スクリプト>
    local name=${2##*/}
    case $1:$2 in *.bats:test/helpers/*) printf 'helpers/%s\n' "${name%.*}" && return ;; esac
    name=${name%.tmpl}
    name=${name#private_}
    name=${name#executable_}
    printf '%s\n' "${name#dot_}"
}

# スクリプトの名前を変数で組み立てる綴り("$dir/$lib.bash")と、スクリプトを glob で集める for・配列・source
DYNAMIC_NAME_RE='([$][A-Za-z_][A-Za-z0-9_]*|[}])[^/;&|()[:space:]]*[.](ba)?sh([^A-Za-z0-9_]|$)'
GLOB_NAME_RE='([[:space:]]in[[:space:]]|=[(]|(^|[[:space:];])(source|[.])[[:space:]]).*[*?][^/;&|()[:space:]]*[.](ba)?sh([^A-Za-z0-9_]|$)'

# Guarded Path のシェルスクリプトが使うスクリプトと、それぞれのテスト、守られた .bats が load する helper のうち、
# <一覧のファイル> に覆われないものを `<使う側> -> <足し忘れ>` で出す。守られたスクリプトの依存が一覧の外にあると、
# ループの PR がその依存を書き換えて守られた側の振る舞いを変えられる。依存は手で並べず、コメントを除いた本文に出る
# 名前から導く。名前を本文から読めない依存は、見逃さないよう、それ自体を足し忘れとして出す。
# .bats がほかに触れるスクリプトは求めない(テストの対象はループが改善してよいものを含む)。
# テストは test/<名前>.bats があれば求める
unguarded_dependencies() { # <リポジトリ> <一覧のファイル>
    local root=$1 list=$2 script other name body line guarded=() scripts=() found=() missing
    while IFS= read -r script; do scripts+=("$script"); done < <(shell_sources "$root")
    [[ ${#scripts[@]} -gt 0 ]] || { echo 'スクリプトが 1 本も見つからない'; return 1; }
    missing=$(uncovered "$list" "${scripts[@]}") || [[ $? -eq 1 ]] || return 2
    for script in "${scripts[@]}"; do
        [[ $'\n'$missing$'\n' == *$'\n'"$script"$'\n'* ]] || guarded+=("$script")
    done
    [[ " ${guarded[*]} " =~ [.](ba)?sh([.]tmpl)?\  ]] || { echo '一覧に覆われたスクリプトが 1 本も無い'; return 1; }
    for script in "${guarded[@]}"; do
        body=$'\n'$(grep -vE '^[[:space:]]*#' "$root/$script")$'\n'
        if [[ $script != *.bats ]]; then
            name=$(reference_name "$script" "$script")
            other="test/${name%.*}.bats"
            if [[ -f $root/$other && $'\n'$missing$'\n' == *$'\n'"$other"$'\n'* ]]; then found+=("$script -> $other"); fi
            while IFS= read -r line; do
                [[ -z $line ]] || found+=("$script -> 名前を本文から読めないスクリプト: ${line#"${line%%[![:space:]]*}"}")
            done < <(grep -E -e "$DYNAMIC_NAME_RE" -e "$GLOB_NAME_RE" <<<"$body")
        fi
        [[ -n $missing ]] || continue
        while IFS= read -r other; do
            case $script:$other in *:*.bats) continue ;; *.bats:test/helpers/*) ;; *.bats:*) continue ;; esac
            name=$(reference_name "$script" "$other")
            # リポジトリの中のパスで呼ぶスクリプトは、source の名前(executable_ 付き)で書かれる
            case $body in
            *[!A-Za-z0-9_.-]"$name"[!A-Za-z0-9_-]* | *[!A-Za-z0-9_.-]"${other##*/}"[!A-Za-z0-9_-]*) found+=("$script -> $other") ;;
            esac
        done <<<"$missing"
    done
    [[ ${#found[@]} -eq 0 ]] || { printf '%s\n' "${found[@]}"; return 1; }
}

@test "Guarded Path のスクリプトが使うスクリプトとそのテストは、すべて Guarded Path に載っている" {
    local root="$BATS_TEST_DIRNAME/.."
    run unguarded_dependencies "$root" "$root/scripts/guarded-paths.txt"
    assert_success
    assert_output ''
}

@test "一覧から lib・描画の依存・テストの行が抜けていれば、使う側と一緒に見つける" {
    local root="$BATS_TEST_DIRNAME/.."
    grep -vxF -e 'dot_claude/scripts/lib/harness-pr-body.bash' -e 'scripts/chezmoi-source-snapshot.sh' \
        -e 'test/harness-health.bats' "$root/scripts/guarded-paths.txt" >"$BATS_TEST_TMPDIR/list.txt"
    run unguarded_dependencies "$root" "$BATS_TEST_TMPDIR/list.txt"
    assert_failure 1
    assert_line 'dot_claude/scripts/lib/harness-loop-pr.bash -> dot_claude/scripts/lib/harness-pr-body.bash'
    assert_line 'scripts/chezmoi-render.bash -> scripts/chezmoi-source-snapshot.sh'
    assert_line 'dot_claude/scripts/lib/harness-health.bash -> test/harness-health.bats'
}

@test "守られたスクリプトが新しい lib を source すると、一覧に足すまで落ちる。コメントでの言及は数えない" {
    put evaluator/run.sh $'# lib/mentioned.bash は使わない\nsource "$(dirname "$0")/../lib/new.bash"'
    put lib/new.bash 'f() { :; }'
    put lib/mentioned.bash 'g() { :; }'
    run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
    assert_failure 1
    assert_output 'evaluator/run.sh -> lib/new.bash'
}

@test "守られた .bats が load する helper も、一覧に足すまで落ちる" {
    put scripts/guarded-paths.txt $'scripts/guarded-paths.txt\nevaluator/\ntest/detector.bats'
    put test/detector.bats $'setup() {\n    load \'helpers/fake\'\n}\n# load \'helpers/mentioned\''
    put test/helpers/fake.bash 'f() { :; }'
    put test/helpers/mentioned.bash 'g() { :; }'
    run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
    assert_failure 1
    assert_output 'test/detector.bats -> test/helpers/fake.bash'
}

@test "変数に入れた名前・拡張子の無いスクリプト・.sh.tmpl への依存も見つける" {
    put lib/new.bash 'f() { :; }'
    put bin/executable_tool $'#!/usr/bin/env bash\necho tool'
    put bin/executable_by-path $'#!/usr/bin/env bash\necho by-path'
    put bin/data $'tool\nnew'
    put lib/render.sh.tmpl 'echo {{ .x }}'
    put evaluator/run.sh $'LIB=new.bash\nsource "$D/$LIB"\nlibs=(render.sh)\n"$BIN/tool" --flag\nbash bin/executable_by-path\ncat "$BIN/data"'
    run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
    assert_failure 1
    assert_line 'evaluator/run.sh -> lib/new.bash'
    assert_line 'evaluator/run.sh -> lib/render.sh.tmpl'
    assert_line 'evaluator/run.sh -> bin/executable_tool'
    assert_line 'evaluator/run.sh -> bin/executable_by-path'
    assert_equal "${#lines[@]}" 4
}

@test "依存の名前を変数や glob で組み立てていて本文から読めなければ落ちる" {
    local body
    put lib/new.bash 'f() { :; }'
    for body in 'for l in new; do source "$D/$l.bash"; done' 'for f in "$D"/*.bash; do source "$f"; done' \
        'libs=("$D"/lib-*.bash)' 'LIB="$D/${name}.bash"'; do
        put evaluator/run.sh "$body"
        run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
        assert_failure 1
        assert_output "evaluator/run.sh -> 名前を本文から読めないスクリプト: $body"
    done
    put evaluator/run.sh $'cp "${D}/data.txt" "$out"\n# source "$D/$l.bash"'
    run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
    assert_success
}

@test ".gitignore 済みの場所にある worktree の写しは、依存として数えない" {
    put .gitignore '.claude/worktrees/'
    put evaluator/lib.bash 'f() { :; }'
    put evaluator/run.sh 'source "$D/lib.bash"'
    mkdir -p "$REPO/.claude/worktrees/w/evaluator"
    cp "$REPO/evaluator/lib.bash" "$REPO/evaluator/run.sh" "$REPO/.claude/worktrees/w/evaluator/"
    run unguarded_dependencies "$REPO" "$REPO/scripts/guarded-paths.txt"
    assert_success
    assert_output ''
}

@test "依存の検査は、覆われたスクリプトが 1 本も無ければ空振りとして落ちる" {
    printf 'rules/fixed.md\n' >"$BATS_TEST_TMPDIR/list.txt"
    run unguarded_dependencies "$REPO" "$BATS_TEST_TMPDIR/list.txt"
    assert_failure 1
    assert_output '一覧に覆われたスクリプトが 1 本も無い'
}

write_list() {
    LIST="$BATS_TEST_TMPDIR/list.txt"
    printf '%s\n' '# コメント行' '' 'rules/fixed.md' 'evaluator/' '+ledger/' >"$LIST"
}

@test "問い合わせのモードは、完全一致の行・ディレクトリ行の配下・+ の行の配下を覆われているとして何も出さない" {
    write_list
    run uncovered "$LIST" rules/fixed.md evaluator/detector.sh evaluator/sub/x.sh ledger/a.json
    assert_success
    assert_output ''
}

@test "問い合わせのモードは、コメント行で何も覆わない" {
    LIST="$BATS_TEST_TMPDIR/list.txt"
    printf '%s\n' '#rules/fixed.md' 'evaluator/' >"$LIST"
    run uncovered "$LIST" '#rules/fixed.md' rules/fixed.md
    assert_failure 1
    assert_output $'#rules/fixed.md\nrules/fixed.md'
}

@test "問い合わせのモードは、一覧に無いパスとディレクトリ行の名前の前方一致だけのパスを出す" {
    write_list
    run uncovered "$LIST" rules/other.md evaluator-other/x.sh ledger-other/a.json rules/fixed.md.bak
    assert_failure 1
    assert_output $'rules/other.md\nevaluator-other/x.sh\nledger-other/a.json\nrules/fixed.md.bak'
}

@test "問い合わせのモードは、覆われているパスと覆われていないパスを混ぜると覆われていないものだけを出す" {
    write_list
    run uncovered "$LIST" rules/fixed.md rules/other.md evaluator/detector.sh docs/x.md
    assert_failure 1
    assert_output $'rules/other.md\ndocs/x.md'
}

@test "問い合わせのモードは、パスが 0 個なら判定せずに 2 で終わる" {
    write_list
    run uncovered "$LIST"
    assert_failure 2
    run uncovered
    assert_failure 2
}

@test "問い合わせのモードは、空のパスを 2 で拒む" {
    write_list
    run uncovered "$LIST" rules/fixed.md ''
    assert_failure 2
}

@test "問い合わせのモードは、一覧のファイルが無ければ 2 で終わる" {
    run uncovered "$BATS_TEST_TMPDIR/no-such-list.txt" rules/fixed.md
    assert_failure 2
    assert_output --partial 'no-such-list.txt'
}

@test "判定のモードは、- で始まる 1 つ目の引数を、ループの PR の prefix を含んでいても 2 で拒む" {
    put evaluator/detector.sh 'echo changed'
    commit change
    run guard --unknown harness/review-2026-10-04 "$BASE"
    assert_failure 2
    run guard -harness/review-2026-10-04 "$BASE"
    assert_failure 2
}
