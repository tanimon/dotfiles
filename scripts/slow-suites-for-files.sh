#!/usr/bin/env bash
# Slow Suite(justfile の [group('slow')] のレシピ)の .bats のうち、渡されたファイルを検査するものだけを走らせる。
# `just lint-fast` は Slow Suite を飛ばすので、その対象を変えた push は CI で初めて落ちる。pre-push フックが
# push に含まれるファイルを渡して呼び、手元で落とす。
#
# 使い方: slow-suites-for-files.sh [--list] <ファイル>…
#   --list は走らせずに、対象の .bats を 1 行ずつ出す。
#
# レシピを丸ごと走らせると数分かかり、push が待たされるので .bats の単位で選ぶ。
# 対応表は持たない。.bats の本文にそのファイルの名前が出るか、.bats そのものなら対象とみなす。
# source 専用の lib(*.bash)は .bats に名前が出ないことがあるので、lib の名前を書いているスクリプトも変わったとみなす。
# lib の名前はパスの一部とは限らない(ガードは `--lib <名前>` で起動 module に渡す)ので、前に / があるかは見ない。
# それより遠い依存は見つけられないので、最後の関門は全件を走らせる CI(lint.yml)。
# 終了コード: 0 = 対象が無いか、すべて通った。1 = 落ちたテストがある。2 = 判定できない。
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
# .md は同じ名前(SKILL.md・CLAUDE.md)が多いので親ディレクトリまで、helpers は拡張子の無い load の綴りで見る。
# 拡張子の無い設定ファイル(ghostty/config)は、名前がただの単語で無関係な .bats にも出るので、親ディレクトリまで見る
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
    case $file:$name in
    *:*.* | *:executable_* | *:dot_*) ;;
    */*:*)
        parent=${parent#private_}
        printf '%s/%s\n' "${parent#dot_}" "$name" && return
        ;;
    esac
    name=${name#executable_}
    printf '%s\n' "${name#dot_}"
}

# prek は消えたファイルと改名前の名前を渡さないので、prek が環境変数で渡す push の範囲から足す。
# 手で呼んだときと、リモートに共通の履歴が無い初回の push(全ファイルが渡される)では範囲が無い
if [[ -n ${PRE_COMMIT_FROM_REF:-} && -n ${PRE_COMMIT_TO_REF:-} ]]; then
    gone=$(git -c core.quotePath=false diff --name-only --no-renames --diff-filter=D \
        "$PRE_COMMIT_FROM_REF...$PRE_COMMIT_TO_REF" --) || die "push の範囲で消えたファイルを調べられない"
    while IFS= read -r file; do [[ -z $file ]] || set -- "$@" "$file"; done <<<"$gone"
fi

names=
for file in "$@"; do
    names+=$(search_name "$file")$'\n'
    case $file in test/*) ;; *.bash)
        users=$(git grep -lwF -e "${file##*/}" -- '*.sh' '*.bash' ":(exclude)$file") || users=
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
    for suite in "${bats[@]}"; do
        hit=0
        for file in "$@"; do
            if [[ $file == "$suite" ]]; then hit=1; fi
        done
        if ((! hit)); then
            if grep -qF -e "$names" -- "$suite"; then hit=1; else
                rc=$?
                ((rc == 1)) || die "${suite} を読めない"
            fi
        fi
        if ((hit)); then selected+=("$suite"); fi
    done
done <<<"$suites"

((${#selected[@]})) || exit 0
if ((list_only)); then
    printf '%s\n' "${selected[@]}"
    exit 0
fi

jobs=()
if command -v parallel >/dev/null 2>&1; then jobs=(--jobs "$(getconf _NPROCESSORS_ONLN)"); fi
log=$(mktemp "${TMPDIR:-/tmp}/slow-suites.XXXXXX") || die "一時ファイルを作れない"
trap 'rm -f "$log"' EXIT
printf 'slow-suites: この push が変えたファイルを検査する %d 本を走らせる: %s\n' "${#selected[@]}" "${selected[*]}" >&2
# LC_ALL=C は bats-core のロケールのバグを避けるため(理由は check-conventions の bats-locale)
if LC_ALL=C pnpm exec bats ${jobs[@]+"${jobs[@]}"} "${selected[@]}" >"$log" 2>&1; then exit 0; fi
grep -vE '^(ok |1\.\.)' "$log" >&2 || true
exit 1
