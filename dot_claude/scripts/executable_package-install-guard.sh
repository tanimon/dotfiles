#!/usr/bin/env bash
# PreToolUse hook: ロックファイルどおりの復元だと示せない npm ci / pnpm install に ask を返す。
#
# 新しいコードの取り込みは人が承認する。`permissions` は前方一致なので、`pnpm install` のうち
# `--frozen-lockfile` を付けた復元だけを通すことができない。そこで `Bash(npm ci:*)` と `Bash(pnpm install:*)` は
# permissions.ask に置かず、このフックが引数を読んで判定する(ADR 0027)。
# `npm install` / `pnpm add` などの依存を足すサブコマンドは permissions.ask が受け持ち、このフックは見ない。
#
# 通す(無出力にする)のは、次のすべてを満たすものだけ。フラグは許可リストで、知らない token は ask にする。
# - `npm ci` か `pnpm ci`、または `--frozen-lockfile` を付けた `pnpm install`(別名を含む)。
#   ロックファイルと package.json が食い違えば、どれもインストールせずに失敗する。
# - パッケージ名などの位置引数、許可リストに無いフラグ、変数・置換・展開が無い。
# - 隔離の境界の内側で走る(command_guard_isolation_enforced)。復元でも依存のスクリプトは動きうるので、
#   サンドボックスの外での実行は確認する。
#
# Decision contract (docs: PreToolUse hookSpecificOutput):
#   ask         — 上の条件を示せない復元・インストール、または reader が読み切れない部分が字面の床に一致したとき
#   deny        — ask の理由が最初の heredoc 演算子より後ろにだけあるとき。本文をファイルに書く形への書き直しを求める
#   (no output) — 条件を満たす復元か、npm / pnpm の他のサブコマンド。permissions か classifier が判定する
#   このフックは allow を返さない。
#
# フックが未配置・クラッシュのときは、permissions.allow の `Bash(npm:*)` / `Bash(pnpm:*)` に当たってそのまま通る。
# 残存(受容): ロックファイル自体を書き換えた後の復元、`bash -c "pnpm install"` の内側、`$PM install` や
# `pnpm $SUB` のように名前かサブコマンドを変数で運ぶ綴り、起動時の環境や読み込んだファイルが設定した npm_config_*。
#
# classify_segment は shell_reader_each_segment が名前で間接的に呼ぶ。
# 新しい shellcheck は SC2329、CI の ubuntu に入っている古い版は同じ指摘を SC2317 で出すので両方を抑制する。
# shellcheck disable=SC2317,SC2329
set -euo pipefail

# 起動の自前の部分。起動 module(lib/command-guard.bash)が無い・壊れているときも ask を返すため、各 guard が持つ。
# 手順と理由は module のヘッダ。動詞を含まない入力は module を読まずに終わる。
COMMAND_GUARD_STDIN_FAILED=0
COMMAND_GUARD_STDIN=$(cat) || COMMAND_GUARD_STDIN_FAILED=1
# 動詞。`pnpm` も含む。`pn""pm` / `pn\pm` も Claude Code が pnpm として allow に当てるので、文字の間に引用符・backslash・
# 行継続が挟まった形も含める(`n` は、JSON の中で行継続の改行が `\n` になるため)。glob の `*` を重ねると長い入力で
# 二乗になるので ERE で照合する。`*npm*` を先に見るのは、不正な UTF-8 で ERE の照合が失敗しても普通の綴りを落とさないため。
SPLIT_VERB_RE=$'n["\'\\\\n\n]*p["\'\\\\n\n]*m'
mentions_npm() {
    [[ "$1" == *npm* || "$1" =~ $SPLIT_VERB_RE ]]
}
# JSON は文字を \uXXXX でも書けるので、`\u` を含む入力も module に渡す。
[[ $COMMAND_GUARD_STDIN_FAILED -eq 1 || "$COMMAND_GUARD_STDIN" == *\\u* ]] || mentions_npm "$COMMAND_GUARD_STDIN" || exit 0
command_guard_dir=${BASH_SOURCE[0]%/*}
[[ "$command_guard_dir" != "${BASH_SOURCE[0]}" ]] || command_guard_dir=.
# shellcheck source-path=SCRIPTDIR source=lib/command-guard.bash
if [[ ! -r "$command_guard_dir/lib/command-guard.bash" ]] || ! "$BASH" -n "$command_guard_dir/lib/command-guard.bash" ||
    ! source "$command_guard_dir/lib/command-guard.bash" || ! declare -F command_guard_start command_guard_emit >/dev/null; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"package-install-guard: フックの部品を読めないため承認が必要です(起動 module を読めない)"}}'
    exit 0
fi

# 動詞は mentions_npm が照合するので、module の照合(glob)には何でも通す。
command_guard_start --name package-install-guard --verb '*' --on-unreadable ask \
    --lib shell-reader.bash \
    --require 'command_guard_isolation_enforced shell_reader_read shell_reader_each_segment shell_reader_token_has_mark shell_reader_segment_follows shell_reader_command_word shell_reader_text_floor_matches'
# stdin の動詞が cwd などにあっただけなら、読むものは無い。
mentions_npm "$COMMAND" || exit 0

# --- 語彙 --------------------------------------------------------------------
# サブコマンド。token の判定と字面の床(INSTALL_TEXT_RE)の両方がここから引く。
# LOCKED は常にロックファイルどおりに入れるもの、PNPM_INSTALL は --frozen-lockfile を付けたときだけそうなるもの。
LOCKED_SUBCOMMANDS='ci|clean-install|ic|install-clean|isntall-clean'
PNPM_INSTALL_SUBCOMMANDS='install|i|install-test|it'
# manager の手前にあってよい語。ほかの前置詞(sudo・xargs・env など)と代入(npm_config_registry=… など)は、
# 引数や取得元を変えうるので ask にする。
PLAIN_LEAD_RE='^(if|then|elif|else|while|until|do|!|time|timeout|nohup|[0-9]+[smhd]?|CI=[A-Za-z0-9]*)$'
# コマンドの語の直前がキーワードか代入なら、その語がコマンドそのもの(前置詞の引数ではない)。
KEYWORD_OR_ASSIGNMENT_RE='^(if|then|elif|else|fi|while|until|do|done|!|[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=.*)$'
# 字面の床。行の中でコマンドの位置にある install だけを見る。散文の「`pnpm install` を実行する」を拾わないよう、
# バッククォートはコマンドの位置に数えない。
# install の手前に並びうる語(何語でも)。reader の前置詞の表の語・キーワード・代入・`timeout 300` の数字・`flock <パス>`。
LEAD_WORDS_RE='((if|then|elif|else|while|until|do|!|[{]|[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|[0-9]+([.][0-9]+)?[smhd]?|/[^[:space:]]+'
LEAD_WORDS_RE+='|([^[:space:]]*/)?(time|nohup|command|builtin|eval|env|exec|sudo|doas|nice|timeout|xargs|parallel|stdbuf|ionice|caffeinate'
LEAD_WORDS_RE+='|noglob|nocorrect|setsid|watch|script|flock|strace|taskset|chrt|corepack|mise|x)'
LEAD_WORDS_RE+='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*)[[:space:]]+)*'
INSTALL_WORDS_RE='([^[:space:]]*/)?(npm([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+('"$LOCKED_SUBCOMMANDS"')'
INSTALL_WORDS_RE+='|pnpm([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+('"$LOCKED_SUBCOMMANDS|$PNPM_INSTALL_SUBCOMMANDS"'))'
INSTALL_WORDS_RE+='([[:space:];&|)`]|$)'
INSTALL_TEXT_RE="(^|[;&|(])[[:space:]]*([a-z]+[[:space:]]+)?${LEAD_WORDS_RE}${INSTALL_WORDS_RE}"
# INSTALL_TEXT_RE に一致する行が必ず一致する安い正規表現。床は行ごとに正規表現をコンパイルするので、先に当てないと
# 行の多い heredoc で timeout を越える。
NPM_WORD_RE='npm[[:space:]](.*[[:space:]])?[ci]'
# 実行されるバッククォートの直後の install。`\` でエスケープしたものは文字。
BACKTICK_INSTALL_RE="(^|[^\\])\`[[:space:]]*${LEAD_WORDS_RE}${INSTALL_WORDS_RE}"

NEEDS_ASK=0
# ask の理由のどれかが最初の heredoc 演算子より前にあるか。後ろにしか無ければ、本文か実際のコマンドかを
# reader が見分けられないので、書き直しを求める deny にする(git-push-guard と同じ)。
ASK_OUTSIDE_HEREDOC=0

need_ask() {
    NEEDS_ASK=1
    shell_reader_segment_follows heredoc || ASK_OUTSIDE_HEREDOC=1
}

# is_install_subcommand MANAGER WORD: WORD がこのフックの見るサブコマンドか。
is_install_subcommand() {
    [[ "$2" =~ ^($LOCKED_SUBCOMMANDS)$ ]] || [[ "$1" == pnpm && "$2" =~ ^($PNPM_INSTALL_SUBCOMMANDS)$ ]]
}

# 1 つの segment を見て、install なら通してよい復元かを判定する。
classify_segment() {
    local tokens=("$@")
    set --
    local count=${#tokens[@]} index position token name search=0 manager='' subcommand='' frozen=0 readable=1
    shell_reader_command_word
    index=$SHELL_READER_COMMAND_INDEX

    # manager はコマンドの語にある。前置詞のオプションや引数(`timeout 60`・`sudo -u x`)・リダイレクト・
    # 別の launcher(`corepack pnpm`・`mise exec -- pnpm`)が前にあるときだけ、その後ろも探す。
    # 任意の引数を探すと `echo pnpm install` のような散文まで拾う。
    name=${SHELL_READER_COMMAND_NAME%\`}
    # `function f { pnpm install; }` は reader が `{` で segment を分けないので、本体が同じ segment の後ろに来る。
    case "${name##*/}" in corepack | mise | function) search=1 ;; esac
    shell_reader_token_has_mark "$index" operator && search=1
    [[ $index -gt 0 ]] && ! [[ "${tokens[$((index - 1))]#\`}" =~ $KEYWORD_OR_ASSIGNMENT_RE ]] && search=1
    position=$index
    while [[ $position -lt $count ]]; do
        name=${tokens[$position]#\`}
        name=${name#=}
        name=${name%\`}
        case "${name##*/}" in
        npm | pnpm)
            manager=${name##*/}
            break
            ;;
        esac
        [[ $search -eq 1 ]] || return 0
        position=$((position + 1))
    done
    [[ -n "$manager" ]] || return 0

    index=0
    while [[ $index -lt $position ]]; do
        [[ "${tokens[$index]#\`}" =~ $PLAIN_LEAD_RE ]] || readable=0
        index=$((index + 1))
    done

    index=$((position + 1))
    while [[ $index -lt $count ]]; do
        token=${tokens[$index]%\`}
        if shell_reader_token_has_mark "$index" operator; then
            # 対象を取る演算子なら対象を飛ばす。対象の中の置換は reader が `$` で切り、後ろの引数が別の segment に
            # 移るので、読み切れないとする。素の変数(`>"$LOG"`)は引数を運べない。
            case "$token" in
            *[\<\>\|\&])
                index=$((index + 1))
                case "${tokens[$index]:-}" in *\$ | *\$\(* | *\`*) readable=0 ;; esac
                ;;
            esac
            index=$((index + 1))
            continue
        fi
        shell_reader_token_has_mark "$index" brace glob expansion && readable=0
        case "$token" in
        -C | --dir | --prefix | -F | --filter | --reporter | --loglevel)
            index=$((index + 1))
            [[ $index -lt $count ]] && shell_reader_token_has_mark "$index" brace glob expansion operator && readable=0
            ;;
        --dir=* | --prefix=* | --filter=* | --reporter=* | --loglevel=*) ;;
        --frozen-lockfile) frozen=1 ;;
        --offline | --prefer-offline | --ignore-scripts | --no-audit | --no-fund | --silent | -s) ;;
        # npm の --force は npm 自身の保護を外す。pnpm の --force はロックファイルにある物の入れ直し。
        --force) [[ "$manager" == pnpm ]] || readable=0 ;;
        -r | --recursive | -w | --workspace-root) [[ "$manager" == pnpm ]] || readable=0 ;;
        -*) readable=0 ;;
        *)
            if [[ -n "$subcommand" ]]; then
                readable=0
            elif is_install_subcommand "$manager" "$token"; then
                subcommand=$token
            elif [[ $readable -eq 1 || "$token" == run || "$token" == run-script || "$token" == exec ]]; then
                # 別のサブコマンド。知らないフラグが前にあるときは、その値をサブコマンドと取り違えうるので探し続ける。
                return 0
            fi
            ;;
        esac
        index=$((index + 1))
    done
    [[ -n "$subcommand" ]] || return 0

    [[ "$subcommand" =~ ^($LOCKED_SUBCOMMANDS)$ ]] && frozen=1
    # 番兵の byte とプロセス置換があると、後ろの引数が別の segment に見える。
    [[ $SHELL_READER_SEP_IN_INPUT -eq 1 || $SHELL_READER_PROCESS_SUBSTITUTION -eq 1 ]] && readable=0
    # 同じコマンドの中の `export npm_config_registry=…` は、手前の代入と同じく取得元を変える。
    [[ "$COMMAND" == *[Nn][Pp][Mm]_[Cc][Oo][Nn][Ff][Ii][Gg]_* ]] && readable=0
    if [[ $frozen -eq 0 || $readable -eq 0 ]] || ! command_guard_isolation_enforced; then
        need_ask
    fi
    return 0
}

shell_reader_read "$COMMAND"
shell_reader_each_segment classify_segment

# reader が読み切れない部分(引用符の中の置換、heredoc に飲み込まれた行、長さ超過のコマンド全体)。
if [[ $ASK_OUTSIDE_HEREDOC -eq 0 ]] && shell_reader_text_floor_matches "$NPM_WORD_RE" "$INSTALL_TEXT_RE"; then
    NEEDS_ASK=1
    if shell_reader_text_floor_matches --before-heredoc "$NPM_WORD_RE" "$INSTALL_TEXT_RE"; then
        ASK_OUTSIDE_HEREDOC=1
    fi
fi

# 文の途中のバッククォート(`gh pr edit --body "… `pnpm install x` …"`)。シェルは実行するが、segment の判定はコマンドの語しか
# 見ず、字面の床はバッククォートをコマンドの位置に数えない。引用された heredoc の本文(PR 本文の Markdown)は
# 実行されないので、取り除いて読み直す。残りは heredoc の本文でも展開で実行されるので、書き直しの deny ではなく ask にする。
# reader の global を書き換えるので、ほかの判定がすべて終わった後に置く。

# COMMAND から、区切りの語を引用した heredoc の本文を除いて出す。終端の行が無ければ heredoc とみなさない。
without_quoted_heredoc_bodies() {
    printf '%s\n' "$COMMAND" | awk '
        # 終端になりうる最後の行番号。終端の無い heredoc のたびに残りを走査すると二乗になる。
        { line[NR] = $0; last[$0] = NR; bare = $0; if (sub(/^\t+/, "", bare)) last[bare] = NR }
        END {
            for (i = 1; i <= NR; i++) {
                print line[i]
                rest = line[i]
                gsub(/<<</, " ", rest)
                while (match(rest, /<<-?[ \t]*("[^"]+"|\047[^\047]+\047|\\[A-Za-z0-9_]+)/)) {
                    word = substr(rest, RSTART, RLENGTH)
                    rest = substr(rest, RSTART + RLENGTH)
                    tabs = (word ~ /^<<-/)
                    sub(/^<<-?[ \t]*/, "", word)
                    gsub(/["\047\\]/, "", word)
                    for (j = i + 1; j <= last[word]; j++) {
                        candidate = line[j]
                        if (tabs) sub(/^\t+/, "", candidate)
                        if (candidate == word) { i = j; break }
                    }
                }
            }
        }'
}

# shell_reader_each_segment の callback。実行されうるバッククォートを残した segment の文字列を BACKTICK_TEXT に足す。
BACKTICK_TEXT=''
collect_backtick_text() {
    local tokens=("$@") index=0 token
    set --
    while [[ $index -lt ${#tokens[@]} ]]; do
        token=${tokens[$index]}
        # 単引用符の中か `\` の後ろのバッククォートは文字。
        [[ "$token" != *\`* ]] || shell_reader_token_has_mark "$index" expansion || token=''
        BACKTICK_TEXT+="$token "
        index=$((index + 1))
    done
    BACKTICK_TEXT+=$'\n'
}

if [[ "$COMMAND" == *\`* && ($NEEDS_ASK -eq 0 || $ASK_OUTSIDE_HEREDOC -eq 0) ]]; then
    EXECUTED_TEXT=$COMMAND
    if [[ "$COMMAND" == *'<<'* ]]; then
        EXECUTED_TEXT=$(without_quoted_heredoc_bodies) || EXECUTED_TEXT=$COMMAND
        shell_reader_read "$EXECUTED_TEXT"
    fi
    if [[ $SHELL_READER_TOO_LONG -eq 1 ]]; then
        BACKTICK_TEXT=$EXECUTED_TEXT
    else
        shell_reader_each_segment collect_backtick_text
    fi
    # reader は二重引用符の中の `\\` を `\` 1 つにするので、`\\` の後ろの(実行される)バッククォートがエスケープに見える。
    # その並びがあれば backslash も落とし、どのバッククォートも実行されるとみなす。
    QUOTE_CHARACTERS="\"'"
    [[ "$EXECUTED_TEXT" != *'\\`'* ]] || QUOTE_CHARACTERS+="\\\\"
    BACKTICK_TEXT=$(printf '%s' "$BACKTICK_TEXT" | tr -d "$QUOTE_CHARACTERS") || need_ask
    if [[ "$BACKTICK_TEXT" =~ $BACKTICK_INSTALL_RE ]]; then
        NEEDS_ASK=1
        ASK_OUTSIDE_HEREDOC=1
    fi
fi

if [[ $NEEDS_ASK -eq 1 && $ASK_OUTSIDE_HEREDOC -eq 1 ]]; then
    command_guard_emit ask "package-install-guard: ロックファイルどおりの復元だと示せないインストールなので確認が必要です。確認なしで通るのは、サンドボックスの内側での \`pnpm install --frozen-lockfile\` / \`pnpm ci\` / \`npm ci\` だけです(パッケージ名・変数・許可リストに無いフラグを付けない)。無人の実行(claude -p)では承認する人がいないため、この確認は拒否として返ります。"
elif [[ $NEEDS_ASK -eq 1 ]]; then
    command_guard_emit deny "package-install-guard: 書き直しを求めます(このコマンドを禁じる方針ではありません)。確認が要るインストールの行が heredoc(\`<<\`)の本文か、その後ろにだけあります。このフックは heredoc の本文がどこで終わるかを読めないので、本文を Write ツールでファイルに書いてそのファイルを渡し、後ろに続けていたインストールは別の呼び出しにしてください。"
fi
