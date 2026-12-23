#!/usr/bin/env bash
# このリポジトリの規約のうち、構文木と構造で判定できるものを検査する。シェルは shfmt の構文木、
# workflow と composite action は yq で読んだ YAML、chezmoi の external は yq で読んだ TOML と原文で見る。
# 違反ごとに `<file>:<line>: [<規約>] <壊れ方> — <代わりに書くもの>` を出し、1 件でもあれば exit 1。
# 検査に使う道具(git・jq・yq・shfmt・chezmoi)が無いか失敗したら、違反の有無にかかわらず exit 2。
# 規約の理由は各 check の前のコメントが正本(シェルは scripts/check-conventions/shell.jq、GitHub Actions は
# scripts/check-conventions/workflow.jq、Renovate は scripts/check-conventions/renovate.jq)で、指示ファイルには写さない。
#
# 対象は cwd のリポジトリの git 管理下のファイルと、まだ git add していない未追跡のファイル(.gitignore 済みは除く)。
# 未追跡のファイルも見るのは、手元で作ったばかりのスクリプトが commit の後の CI で初めて落ちないようにするため
set -euo pipefail
export LC_ALL=C

# 判定を最後まで終えたときだけ status を 0 か 1 にする。set -e や set -u で途中で止まったときは 2 のまま抜ける。
# bash 3.2 は EXIT trap があると set -u の中断の $? を 0 にするので、$? ではなくこの変数で終了コードを決める
status=2
WORK=
cleanup() {
    if [[ -n $WORK ]]; then rm -rf "$WORK"; fi
    exit "$status"
}
trap cleanup EXIT

die() {
    printf 'check-conventions: %s\n' "$1" >&2
    exit 2
}

PROGRAMS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-conventions"

for tool in git jq yq shfmt chezmoi; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool が見つからない(検査できない)"
done

ROOT=$(git rev-parse --show-toplevel) || die "git のリポジトリの中で実行する"
cd "$ROOT"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/check-conventions.XXXXXX") || die "一時ディレクトリを作れない"

violations=0

report() {
    printf '%s\n' "$1"
    violations=$((violations + 1))
}

# 判定の道具が書いた出力(1 行 1 違反)を report に流す。同じ行にある同じ違反(1 行で 2 回読む $CLAUDE_FILE など)は 1 件にする
report_file() {
    local line
    awk '!seen[$0]++' "$1" >"$1.unique" || die "awk が失敗した"
    while IFS= read -r line || [[ -n $line ]]; do
        report "$line"
    done <"$1.unique"
}

# NUL 区切りで読むのは、非 ASCII や空白や改行を含むパスを、git の引用(core.quotePath)を通さずに読むため
git ls-files -z --cached --others --exclude-standard --deduplicate >"$WORK/files" || die "git ls-files に失敗した"
files=()
top_level_names=
while IFS= read -r -d '' f; do
    # chezmoi は symlink も配置するので、ルートの名前は symlink を除く前に集める
    if [[ -e $f || -L $f ]]; then
        case $'\n'"$top_level_names" in *$'\n'"${f%%/*}"$'\n'*) ;; *) top_level_names+=${f%%/*}$'\n' ;; esac
    fi
    [[ -f $f && ! -L $f ]] || continue
    [[ -r $f ]] || die "読めないファイルがある: $f"
    files+=("$f")
done <"$WORK/files"

# 先頭の行が #! なら、インタプリタ(env とそのオプションを飛ばした語)の basename を interp に入れる。
# テンプレート(*.tmpl)では、テンプレートのアクションだけの行と空行を飛ばした最初の行を見る
TEMPLATE_LINE_RE='^[[:space:]]*([{][{].*[}][}][[:space:]]*)*$'
read_interpreter() {
    local f=$1 line='' i=0
    local -a words=()
    interp=
    while IFS= read -r line || [[ -n $line ]]; do
        case $f in *.tmpl) [[ $line =~ $TEMPLATE_LINE_RE ]] && continue ;; esac
        break
    done <"$f"
    [[ $line == '#!'* ]] || return 0
    read -r -a words <<<"${line#'#!'}" || true
    ((${#words[@]})) || return 0
    if [[ ${words[0]##*/} == env ]]; then
        i=1
        while ((i < ${#words[@]})); do
            case ${words[i]} in -* | *=*) i=$((i + 1)) ;; *) break ;; esac
        done
    fi
    interp=${words[i]:-}
    interp=${interp##*/}
}

# ファイルを規約の対象ごとに振り分ける。シェルの判定は拡張子に依らない: .sh・.sh.tmpl・.bash か、
# sh か bash の shebang があるファイル(modify_*.json のような chezmoi のスクリプトを含む)
shell_files=()
shell_flags=()
yaml_files=()
yaml_kinds=()
external_files=()
claude_text_files=()
lib_files=()
bats_files=()
remove_files=()
modify_files=()
run_candidates=0
for f in "${files[@]+"${files[@]}"}"; do
    base=${f##*/}
    case $base in run_*) run_candidates=1 ;; esac
    case $base in *.bats) bats_files+=("$f") ;; esac
    case $base in .chezmoiremove | .chezmoiremove.tmpl) remove_files+=("$f") ;; esac
    case $base in modify_*) modify_files+=("$f") ;; esac
    case $f in
    .github/workflows/*/*) ;;
    .github/workflows/*.yml | .github/workflows/*.yaml)
        yaml_files+=("$f")
        yaml_kinds+=(workflow)
        ;;
    .github/actions/*/action.yml | .github/actions/*/action.yaml)
        yaml_files+=("$f")
        yaml_kinds+=(action)
        ;;
    esac
    case /$f in
    */.chezmoiexternal.* | */.chezmoiexternals/*) external_files+=("$f") ;;
    esac

    read_interpreter "$f"
    is_shell=0
    case $f in *.sh | *.sh.tmpl | *.bash) is_shell=1 ;; esac
    case $interp in bash | sh) is_shell=1 ;; esac
    if ((! is_shell)); then
        case $f in
        dot_claude/*.json | dot_claude/*.json.tmpl | dot_claude/*.js | dot_claude/*.mjs | dot_claude/*.cjs | dot_claude/*.ts | \
            .claude/*.json | .claude/*.json.tmpl | .claude/*.js | .claude/*.mjs | .claude/*.cjs | .claude/*.ts)
            claude_text_files+=("$f")
            ;;
        esac
        continue
    fi
    flags=
    case $f in
    *.bash)
        flags=lib
        lib_files+=("$f")
        ;;
    *)
        # 実行する bash スクリプト。shebang の無い .sh は bash で引数に渡して走らせるので対象に入れる
        if [[ $interp == bash ]] || [[ -z $interp && ($f == *.sh || $f == *.sh.tmpl) ]]; then flags=strict; fi
        ;;
    esac
    case $f in dot_claude/* | .claude/*) flags="$flags claude" ;; esac
    case $base in modify_*) flags="$flags modify" ;; esac
    shell_files+=("$f")
    shell_flags+=("$flags")
done

# chezmoi が run_ スクリプトとして扱うファイル(source 相対のパス)を run_scripts に入れる。
# .chezmoiignore で外した場所の run_ を chezmoi は実行しないので、名前ではなく chezmoi に聞く。本物の source で聞くと
# .chezmoiexternal.toml の archive を取りに行くので、run_ の空ファイルと .chezmoiignore・.chezmoidata などだけを写した
# 骨組みの source に聞く
run_scripts=
list_run_scripts() {
    local f kind skeleton=$WORK/skeleton
    mkdir -p "$skeleton" "$WORK/destination" "$WORK/cache"
    : >"$WORK/chezmoi.toml"
    for f in "${files[@]}"; do
        case ${f##*/} in
        run_*) kind=empty ;;
        .chezmoiignore* | .chezmoidata* | .chezmoiroot | .chezmoiversion) kind=copy ;;
        *) case /$f in */.chezmoidata/* | */.chezmoitemplates/*) kind=copy ;; *) continue ;; esac ;;
        esac
        case $f in */*) mkdir -p "$skeleton/${f%/*}" ;; esac
        if [[ $kind == empty ]]; then
            : >"$skeleton/$f"
        else
            cp "$f" "$skeleton/$f" || die "骨組みの source に写せない: $f"
        fi
    done
    chezmoi managed --source "$skeleton" --destination "$WORK/destination" --cache "$WORK/cache" \
        --config "$WORK/chezmoi.toml" --persistent-state "$WORK/chezmoi-state.boltdb" \
        --include scripts --path-style source-relative >"$WORK/run-scripts" || die "chezmoi managed に失敗した"
    run_scripts=$(<"$WORK/run-scripts")
}
if ((run_candidates)); then list_run_scripts; fi

is_run_script() {
    case $'\n'"$run_scripts"$'\n' in *$'\n'"$1"$'\n'*) return 0 ;; esac
    return 1
}

# chezmoi は run_ スクリプトを source のどこに置いても実行する。.chezmoiscripts/ の外に置くと、配置されるファイルと
# 見分けがつかない
check_run_script_location() {
    local f
    [[ -n $run_scripts ]] || return 0
    while IFS= read -r f; do
        case $f in .chezmoiscripts/*) ;; *) report "$f:1: [run-script-location] chezmoi の run_ スクリプトが .chezmoiscripts/ の外にある — .chezmoiscripts/ に移す" ;; esac
    done <<<"$run_scripts"
}

# シェルの規約(理由は shell.jq)。テンプレートは template.jq で前処理してから shfmt に渡す
check_shell() {
    local i=0 n=0 f src flags rc message line
    ((${#shell_files[@]})) || return 0
    mkdir -p "$WORK/ast"
    : >"$WORK/shell-meta"
    while ((i < ${#shell_files[@]})); do
        f=${shell_files[i]}
        flags=${shell_flags[i]}
        i=$((i + 1))
        if is_run_script "$f"; then flags="$flags run"; fi
        src=$f
        if [[ $f == *.tmpl ]]; then
            jq -R -r -s -f "$PROGRAMS/template.jq" <"$f" >"$WORK/preprocessed" || die "jq(template.jq)が失敗した: $f"
            src=$WORK/preprocessed
        fi
        if shfmt -ln bash --to-json <"$src" >"$WORK/ast/$n.json" 2>"$WORK/shfmt.err"; then
            printf '%s\0%s\0' "$f" "$flags" >>"$WORK/shell-meta"
            n=$((n + 1))
            continue
        else
            rc=$?
        fi
        # shfmt は読めない構文を exit 1 と `<行>:<列>: <理由>` で返す。それ以外の失敗は道具の失敗
        ((rc == 1)) || die "shfmt が失敗した(exit ${rc}): $f"
        message=$(head -n 1 "$WORK/shfmt.err") || die "shfmt の出力を読めない"
        line=${message%%:*}
        [[ $line =~ ^[0-9]+$ ]] || line=1
        report "$f:$line: [shell-parse] shfmt が構文を読めない(${message}) — 構文を直す(テンプレートのアクションは 1 行に収める)"
    done
    ((n)) || return 0
    jq -n -r --rawfile meta "$WORK/shell-meta" -L "$PROGRAMS" -f "$PROGRAMS/shell.jq" "$WORK"/ast/*.json >"$WORK/shell.out" ||
        die "jq(shell.jq)が失敗した"
    report_file "$WORK/shell.out"
}

# source 専用の lib は、set を呼び出し側に任せることをヘッダのコメント(先頭から続くコメント行。shebang は飛ばす)に書く。
# 読み手が lib の中に set を足さないようにするため
check_lib_header() {
    local f line header first
    for f in "${lib_files[@]+"${lib_files[@]}"}"; do
        header=
        first=1
        while IFS= read -r line || [[ -n $line ]]; do
            if ((first)); then
                first=0
                [[ $line == '#!'* ]] && continue
            fi
            [[ $line == '#'* ]] || break
            header+=$line$'\n'
        done <"$f"
        [[ $header == *'set は呼び出し側に従う'* ]] ||
            report "$f:1: [lib-header] source 専用の lib のヘッダコメントに「set は呼び出し側に従う」が無い — shebang の直後のコメントに書く"
    done
}

# Claude Code のフックに CLAUDE_FILE という環境変数は渡らない。読むと空文字のまま静かに no-op になる。
# シェル以外のフック(settings.json のインラインのコマンド・hooks.json・node のスクリプト)は、環境変数として読む形
# ($CLAUDE_FILE・${CLAUDE_FILE・env.CLAUDE_FILE・env["CLAUDE_FILE"])だけを見て、説明文の語には当てない
CLAUDE_FILE_RE='([$][{]?|env[.])CLAUDE_FILE([^A-Za-z0-9_]|$)|env[[]["'"'"']CLAUDE_FILE["'"'"'][]]'
check_claude_file_env_text() {
    local f rc line
    for f in "${claude_text_files[@]+"${claude_text_files[@]}"}"; do
        if grep -n -E -- "$CLAUDE_FILE_RE" "$f" >"$WORK/grep.out"; then
            while IFS= read -r line; do
                report "$f:${line%%:*}: [claude-file-env] CLAUDE_FILE という環境変数はフックに渡らない — stdin の JSON の .tool_input.file_path を読む"
            done <"$WORK/grep.out"
        else
            rc=$?
            ((rc == 1)) || die "grep が失敗した(exit ${rc}): $f"
        fi
    done
}

# GitHub Actions の規約(理由は workflow.jq)
check_workflows() {
    local i=0
    ((${#yaml_files[@]})) || return 0
    mkdir -p "$WORK/yaml"
    : >"$WORK/yaml-meta"
    while ((i < ${#yaml_files[@]})); do
        yq -o json -I 0 --from-file "$PROGRAMS/workflow.yq" "${yaml_files[i]}" >"$WORK/yaml/$i.json" ||
            die "yq(workflow.yq)が失敗した: ${yaml_files[i]}"
        printf '%s\0%s\0' "${yaml_files[i]}" "${yaml_kinds[i]}" >>"$WORK/yaml-meta"
        i=$((i + 1))
    done
    jq -n -r --rawfile meta "$WORK/yaml-meta" -f "$PROGRAMS/workflow.jq" "$WORK"/yaml/*.json >"$WORK/workflow.out" ||
        die "jq(workflow.jq)が失敗した"
    report_file "$WORK/workflow.out"
}

# Renovate の規約(理由は renovate.jq)
check_renovate_adjacency() {
    local f format
    ((${#external_files[@]})) || return 0
    if [[ ! -f renovate.json ]]; then
        report "${external_files[0]}:1: [renovate-adjacency] renovate.json が無い — chezmoi の external を見る regex manager を renovate.json に置く"
        return 0
    fi
    for f in "${external_files[@]}"; do
        case $f in
        *.tmpl) format= ;;
        *.toml) format=toml ;;
        *.yaml | *.yml) format=yaml ;;
        *.json) format=json ;;
        *) format= ;;
        esac
        if [[ -n $format ]]; then
            yq -p "$format" -o json -I 0 . "$f" >"$WORK/external.json" || die "yq が external を読めない: $f"
        else
            echo null >"$WORK/external.json"
        fi
        jq -n -r --arg path "$f" --rawfile text "$f" --slurpfile renovate renovate.json \
            --slurpfile data "$WORK/external.json" -f "$PROGRAMS/renovate.jq" >"$WORK/renovate.out" ||
            die "jq(renovate.jq)が失敗した(renovate.json の matchStrings が読めない正規表現かもしれない): $f"
        report_file "$WORK/renovate.out"
    done
}

# bats-core は LC_ALL=C でないロケールで、非 ASCII の @test 名を持つテストの一部しか実行しない(実行した数の警告だけを出す)。
# justfile で bats を呼ぶ行が、そういう .bats(行に書いたパスか glob)を走らせるなら LC_ALL=C を付ける
NON_ASCII_TEST_RE='^[[:space:]]*@test[[:space:]].*[^[:print:][:space:]]'
BATS_COMMAND_RE='(^|[[:space:]])bats([[:space:]]|$)'
BATS_PATH_RE='([^[:space:]"'"'"']+[.]bats)(.*)$'
check_bats_locale() {
    local f rc line n=0 rest token b non_ascii=()
    [[ -f justfile ]] || return 0
    for f in "${bats_files[@]+"${bats_files[@]}"}"; do
        if grep -q -E -- "$NON_ASCII_TEST_RE" "$f"; then
            non_ascii+=("$f")
        else
            rc=$?
            ((rc == 1)) || die "grep が失敗した(exit ${rc}): $f"
        fi
    done
    ((${#non_ascii[@]})) || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        [[ $line =~ $BATS_COMMAND_RE ]] || continue
        [[ $line == *LC_ALL=C* ]] && continue
        rest=$line
        while [[ $rest =~ $BATS_PATH_RE ]]; do
            token=${BASH_REMATCH[1]}
            rest=${BASH_REMATCH[2]}
            for b in "${non_ascii[@]}"; do
                # shellcheck disable=SC2053 # token は glob として当てる
                if [[ $b == $token ]]; then
                    report "justfile:$n: [bats-locale] 非 ASCII の @test 名を持つ $b を LC_ALL=C なしで走らせる(bats が一部のテストしか実行しない) — 行頭に LC_ALL=C を付ける"
                    break
                fi
            done
        done
    done <justfile
}

# 末尾が /*・/**・/**/* の行は中身を 1 つずつ対象にするので、chezmoi が扱えない種類のファイル(Unix socket や fifo)が
# 残っていると、status か apply の全体が `unsupported file type` の exit 1 で落ちる(どちらが落ちるかは glob の形と
# ファイルの深さで変わる)。ディレクトリ名だけの行は中身ごと消し、どちらも落ちない
CHEZMOIREMOVE_GLOB_RE='^[[:space:]]*[^#[:space:]].*/[*][*]?[[:space:]]*$'
check_chezmoiremove_glob() {
    local f line n
    for f in "${remove_files[@]+"${remove_files[@]}"}"; do
        n=0
        while IFS= read -r line || [[ -n $line ]]; do
            n=$((n + 1))
            # chezmoi は行末のコメントを外してから読む
            [[ ${line%%[[:space:]]#*} =~ $CHEZMOIREMOVE_GLOB_RE ]] || continue
            report "$f:$n: [chezmoiremove-glob] 末尾の /* や /** は、中に socket が残っていると chezmoi の status か apply を落とす — ディレクトリ名だけの行にする"
        done <"$f"
    done
}

# source のルートに置いたファイルは、.chezmoiignore に書かないとホーム直下に配置される。ホーム直下に置く本物の dotfile は
# . で始まるので、. で始まらない target は repo-only のファイルの書き忘れとみなす。例外は macOS の ~/Library だけ。
# .chezmoiignore の解釈は chezmoi に任せる(list_run_scripts と同じ理由で、骨組みの source に聞く)
check_repo_only_ignored() {
    local name bare f skeleton=$WORK/top-skeleton found=0
    [[ -f .chezmoiignore || -f .chezmoiignore.tmpl ]] || return 0
    mkdir -p "$skeleton" "$WORK/destination" "$WORK/cache"
    : >"$WORK/chezmoi.toml"
    while IFS= read -r name; do
        case $name in
        '' | run_*) continue ;;
        .chezmoiignore*) cp "$name" "$skeleton/$name" || die "骨組みの source に写せない: $name" && continue ;;
        .chezmoidata* | .chezmoitemplates) cp -R "$name" "$skeleton/$name" || die "骨組みの source に写せない: $name" && continue ;;
        .*) continue ;;
        esac
        # 配置先の名前を決める属性の接頭辞を外す
        bare=$name
        while :; do
            case $bare in
            private_* | readonly_* | exact_* | empty_* | encrypted_* | executable_* | create_* | modify_* | remove_* | external_* | symlink_*) bare=${bare#*_} ;;
            *) break ;;
            esac
        done
        case $bare in dot_* | Library) continue ;; esac
        found=1
        if [[ -d $name ]]; then mkdir "$skeleton/$name"; else : >"$skeleton/$name"; fi
    done <<<"$top_level_names"
    ((found)) || return 0
    chezmoi managed --source "$skeleton" --destination "$WORK/destination" --cache "$WORK/cache" \
        --config "$WORK/chezmoi.toml" --persistent-state "$WORK/chezmoi-state.boltdb" \
        --include files,dirs,symlinks,remove --path-style source-relative >"$WORK/top-managed" || die "chezmoi managed に失敗した"
    while IFS= read -r f; do
        report "$f:1: [repo-only-ignored] ホーム直下に配置される — repo-only なら .chezmoiignore に足し、dotfile なら dot_ を付ける"
    done <"$WORK/top-managed"
}

# modify_ のテンプレート(.tmpl と、chezmoi:modify-template の行を持つファイル)の OS の分岐は、当たらない OS で stdout を空にしやすく、空なら chezmoi が配置先を消す。
# else で両方の OS を埋めた分岐は安全だが、行の正規表現では見分けられないので一律に止める。値の切り替えはシェルの側で書ける。
# シェルの `uname` による早期 exit も同じ消え方をするが、ここでは見ない
MODIFY_OS_GUARD_RE='[{][{]-?[[:space:]]*(else[[:space:]]+)?if[[:space:]][^}]*[.]chezmoi[.]os([^A-Za-z]|$)'
check_modify_os_guard() {
    local f line n
    for f in "${modify_files[@]+"${modify_files[@]}"}"; do
        n=0
        while IFS= read -r line || [[ -n $line ]]; do
            n=$((n + 1))
            [[ $line =~ $MODIFY_OS_GUARD_RE ]] || continue
            report "$f:$n: [modify-os-guard] OS の分岐は、当たらない OS で出力が空になると配置先を消す — 分岐を外し、対象外の OS は .chezmoiignore で外す(値の切り替えは command -v などシェルの側で書く)"
        done <"$f"
    done
}

# 検査の道具が無いときに飛ばして成功する分岐(判定と理由は tool-skip.jq)。justfile のレシピの本文と pre-commit の
# entry を、行番号を保ったままシェルのプログラムとして 1 つずつ取り出して見る
extract_recipes() { # <justfile> <出力先のディレクトリ>
    # 本文は字下げされた行。{{ … }} は語に置き換え、1 行ずつ走るレシピでは行頭の @ と - を外す。
    # shebang が sh か bash でないレシピは見ない
    awk -v dir="$2" '
        function finish() {
            if (body == "") return
            printf "%s", body >(dir "/" start ".sh")
            close(dir "/" start ".sh")
            body = ""
        }
        /^[^ \t#]/ { finish(); in_recipe = 0 }
        /^[@_A-Za-z]/ && /:/ && !/^[^:]*:=/ { in_recipe = 1; start = NR; indent = ""; skip = 0; shebang = 0; next }
        !in_recipe { next }
        {
            line = $0
            if (body == "" && !skip && line ~ /[^ \t]/) {
                match(line, /^[ \t]*/)
                indent = substr(line, 1, RLENGTH)
                for (i = 1; i < NR; i++) body = body "\n"
                shebang = line ~ /^[ \t]*#!/
                if (shebang && line !~ /(\/|[ \t])(ba)?sh([ \t]|$)/) { skip = 1; body = "" }
            }
            if (skip || body == "") next
            if (index(line, indent) == 1) line = substr(line, length(indent) + 1)
            if (!shebang) sub(/^[@-]+/, "", line)
            gsub(/[{][{][^}]*[}][}]/, "JUST_EXPR", line)
            body = body line "\n"
        }
        END { finish() }' "$1"
}

check_lint_tool_skip() {
    local dir=$WORK/tool-skip f program line hook entry script skipped
    mkdir -p "$dir/recipes" "$dir/hooks"
    if [[ -f justfile ]]; then
        extract_recipes justfile "$dir/recipes" || die "justfile のレシピを取り出せない"
        for program in "$dir"/recipes/*.sh; do
            [[ -e $program ]] || continue
            shfmt -ln bash --to-json <"$program" >"$program.json" 2>"$WORK/shfmt.err" ||
                die "justfile のレシピを読めない: $(<"$WORK/shfmt.err")"
        done
        tool_skips justfile "$dir"/recipes/*.json
    fi
    f=.pre-commit-config.yaml
    [[ -f $f ]] || return 0
    # yq の line は、ファイルの先頭に続くコメントと空行を数えない
    skipped=$(awk '!/^[ \t]*(#|$)/ { exit } { n++ } END { print n + 0 }' "$f") || die "awk が失敗した: $f"
    skipped=$skipped yq -o json -I 0 '[.. | select(tag == "!!map" and has("entry")) | {"line": ((.entry | line) + env(skipped)), "entry": .entry, "args": (.args // [])}]' \
        "$f" >"$dir/hooks.json" || die "yq が失敗した: $f"
    # 道具を探す語が無い hook は当たらないので、構文木にする前に外す
    jq -c '.[] | select([.entry, .args[]] | join(" ") | test("\\b(command|which|type|hash)\\b"))' \
        "$dir/hooks.json" >"$dir/hooks.jsonl" || die "jq が失敗した: $f"
    while IFS= read -r hook; do
        line=$(jq -r '.line' <<<"$hook") || die "jq が失敗した: $f"
        entry=$(jq -r '.entry' <<<"$hook") || die "jq が失敗した: $f"
        # entry はコマンドとは限らない(pygrep の正規表現など)。シェルとして読めないものは見ない
        shfmt -ln bash --to-json <<<"$entry" >"$dir/hooks/$line.json" 2>/dev/null || continue
        # bash -c に渡すスクリプト。引用符の中なので、取り出して読み直す
        script=$(jq -r --argjson hook "$hook" -L "$PROGRAMS" 'include "words";
            ([(.Stmts // [])[0].Cmd.Args[]? | word_value] + $hook.args) as $words
            | select(any($words[]; . != null and test("(^|/)(ba|z)?sh$")))
            | ([$words[] | . != null and test("^-[A-Za-z]*c$")] | index(true)) as $c
            | select($c != null) | $words[$c + 1] // empty' "$dir/hooks/$line.json") || die "jq が失敗した: $f"
        [[ -n $script ]] || continue
        awk -v n="$line" 'BEGIN { while (n-- > 1) print "" }' >"$dir/hooks/$line.sh" || die "awk が失敗した"
        printf '%s\n' "$script" >>"$dir/hooks/$line.sh"
        shfmt -ln bash --to-json <"$dir/hooks/$line.sh" >"$dir/hooks/$line.json" 2>"$WORK/shfmt.err" ||
            die "$f:$line の bash -c のスクリプトを読めない: $(<"$WORK/shfmt.err")"
        tool_skips "$f" "$dir/hooks/$line.json"
    done <"$dir/hooks.jsonl"
}

tool_skips() { # <報告に書くパス> <構文木>…
    local path=$1
    shift
    # レシピが 1 本も無ければ、glob が展開されずに残る
    [[ -e $1 ]] || return 0
    jq -n -r --arg path "$path" -L "$PROGRAMS" -f "$PROGRAMS/tool-skip.jq" "$@" >"$WORK/tool-skip.out" ||
        die "jq(tool-skip.jq)が失敗した: $path"
    report_file "$WORK/tool-skip.out"
}

check_run_script_location
check_chezmoiremove_glob
check_repo_only_ignored
check_modify_os_guard
check_shell
check_lint_tool_skip
check_lib_header
check_claude_file_env_text
check_workflows
check_renovate_adjacency
check_bats_locale

if ((violations > 0)); then
    printf '%d 件の規約違反(規約の理由は scripts/check-conventions.sh と scripts/check-conventions/ の各 check のコメント)\n' "$violations" >&2
    status=1
else
    printf 'check-conventions: OK(シェルスクリプト %d 本を検査)\n' "${#shell_files[@]}"
    status=0
fi
