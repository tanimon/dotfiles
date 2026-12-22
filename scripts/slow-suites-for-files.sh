#!/usr/bin/env bash
# 渡されたファイルを検査する Slow Suite(justfile の [group('slow')] のレシピ)だけを走らせる。
# `just lint-fast` は Slow Suite を飛ばすので、その対象を変えた push は CI で初めて落ちる。pre-push フックが
# push に含まれるファイルを渡して呼び、手元で落とす。
#
# 使い方: slow-suites-for-files.sh [--list] <ファイル>…
#   --list は走らせずに、対象のレシピの名前を 1 行ずつ出す。
#
# 対応表は持たない。レシピが走らせる .bats の本文にそのファイルの名前が出るか、.bats そのものなら対象とみなす。
# source 専用の lib(*.bash)は .bats に名前が出ないことがあるので、lib の名前を書いているスクリプトも変わったとみなす。
# それより遠い依存は見つけられないので、最後の関門は全件を走らせる CI(lint.yml)。
# 終了コード: 0 = 対象が無いか、すべて通った。1 = 落ちたレシピがある。2 = 判定できない。
set -euo pipefail

die() {
    printf 'slow-suites: %s\n' "$1" >&2
    exit 2
}

list_only=0
if [[ ${1:-} == --list ]]; then
    list_only=1
    shift
fi

# git はフックに GIT_DIR などを渡す。残すと、テストが使い捨てのリポジトリに打つ git がこのリポジトリに当たる
root=$(git rev-parse --show-toplevel) || die "git のリポジトリの中で実行する"
git_vars=$(git rev-parse --local-env-vars) || die "git の環境変数の一覧を取れない"
while IFS= read -r var; do unset "$var"; done <<<"$git_vars"
cd "$root"

dump=$(just --dump --dump-format json) || die "justfile を読めない"
# 1 行に「レシピ名 .bats .bats …」
suites=$(jq -r '.recipes[] | select([.attributes[]? | objects | .group?] | index("slow"))
    | "\(.name) \([.body[][] | strings | scan("test/[^ ]+[.]bats")] | join(" "))"' <<<"$dump") || die "justfile を読めない"
[[ -n $suites ]] || die "slow の印を持つレシピが無い"

# .bats の本文で探す名前。配置先の綴り(executable_ や .tmpl の無い名前)で書かれるので、source の印を外す。
# .md は同じ名前(SKILL.md・CLAUDE.md)が多いので親ディレクトリまで、helpers は拡張子の無い load の綴りで見る
search_name() {
    local file=$1 name=${1##*/} parent
    parent=${file%/*}
    parent=${parent##*/}
    case $file in
    test/helpers/*) printf 'helpers/%s\n' "${name%.*}" && return ;;
    test/fixtures/*/*)
        name=${file#test/fixtures/}
        printf 'fixtures/%s\n' "${name%%/*}" && return
        ;;
    *.md) printf '%s/%s\n' "$parent" "$name" && return ;;
    esac
    name=${name%.tmpl}
    name=${name#private_}
    name=${name#executable_}
    printf '%s\n' "${name#dot_}"
}

names=
for file in "$@"; do
    names+=$(search_name "$file")$'\n'
    case $file in test/*) ;; *.bash)
        users=$(git grep -lF -e "/${file##*/}" -- '*.sh' '*.bash' ":(exclude)$file") || users=
        while IFS= read -r user; do [[ -z $user ]] || names+=$(search_name "$user")$'\n'; done <<<"$users"
        ;;
    esac
done
[[ -n $names ]] || exit 0
names=${names%$'\n'}

selected=()
while read -r recipe bats_files; do
    read -r -a bats <<<"$bats_files"
    ((${#bats[@]})) || die "${recipe} が走らせる .bats を読めない"
    hit=0
    for file in "$@"; do
        case " $bats_files " in *" $file "*) hit=1 ;; esac
    done
    if ((! hit)); then
        if grep -qF -e "$names" -- "${bats[@]}"; then hit=1; else
            rc=$?
            ((rc == 1)) || die "${recipe} の .bats を読めない"
        fi
    fi
    if ((hit)); then selected+=("$recipe"); fi
done <<<"$suites"

((${#selected[@]})) || exit 0
if ((list_only)); then
    printf '%s\n' "${selected[@]}"
    exit 0
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/slow-suites.XXXXXX") || die "一時ディレクトリを作れない"
trap 'rm -rf "$work"' EXIT
pids=()
for recipe in "${selected[@]}"; do
    printf 'slow-suites: just %s を走らせる(この push が検査の対象を変えている)\n' "$recipe" >&2
    just "$recipe" >"$work/$recipe" 2>&1 &
    pids+=($!)
done
failed=0
i=0
for recipe in "${selected[@]}"; do
    if ! wait "${pids[i]}"; then
        failed=1
        printf 'slow-suites: just %s が落ちた:\n' "$recipe" >&2
        grep -vE '^(ok |1\.\.)' "$work/$recipe" >&2 || true
    fi
    i=$((i + 1))
done
exit "$failed"
