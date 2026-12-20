#!/usr/bin/env bash
# このリポジトリの規約のうち、行の照合で判定できるものを検査する。
# 違反ごとに `<file>:<line>: [<規約>] <壊れ方> — <代わりに書くもの>` を出し、1 件でもあれば exit 1。
# 規約の理由はこのファイルの各 check_* の前のコメントが正本で、指示ファイルには写さない。
#
# 対象は git 管理下のファイル(git ls-files)。fixture のリポジトリでも動くよう、cwd のリポジトリを見る。
set -euo pipefail
export LC_ALL=C

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

violations=0

report() {
    printf '%s\n' "$1"
    violations=$((violations + 1))
}

# 照合の出力(1 行 1 違反)を report に流す。空なら何もしない
report_lines() {
    local line
    [[ -n $1 ]] || return 0
    while IFS= read -r line; do
        report "$line"
    done <<<"$1"
}

tracked=$(git ls-files) || {
    echo "error: git ls-files に失敗した" >&2
    exit 2
}

# シェルスクリプト: 拡張子 .sh / .sh.tmpl / .bash、または先頭 2 行に sh か bash の shebang があるファイル
# (.sh.tmpl は 1 行目がテンプレートの分岐のことがあるので 2 行目まで見る)。bats のテストは対象外
shell_files=()
bash_files=()
lib_files=()
while IFS= read -r f; do
    [[ -f $f ]] || continue
    case $f in
    *.bats | *.md | *.json | *.yml | *.yaml | *.toml | *.txt | *.js | *.mjs | *.ts | *.mts | *.zsh) continue ;;
    esac
    head2=$(head -n 2 -- "$f" 2>/dev/null | tr -d '\0') || head2=''
    is_shell=0
    case $f in
    *.sh | *.sh.tmpl | *.bash) is_shell=1 ;;
    esac
    [[ $head2 =~ (^|$'\n')'#!'[^$'\n']*(/|[[:space:]])(ba)?sh([[:space:]]|$'\n'|$) ]] && is_shell=1
    ((is_shell)) || continue
    shell_files+=("$f")
    case $f in
    *.bash) lib_files+=("$f") ;;
    *) [[ $head2 =~ (^|$'\n')'#!'(/usr/bin/env[[:space:]]+bash|/bin/bash)([[:space:]]|$'\n'|$) ]] && bash_files+=("$f") ;;
    esac
done <<<"$tracked"

# bash 3.2(macOS の /bin/bash)は `$VAR件` の非 ASCII バイトを変数名に吸い込み、別の変数への参照にする。
# set -u なら unbound variable で止まり、そうでなければ空文字に展開される。bash 5 では再現しないので CI では気づけない
check_var_followed_by_non_ascii() {
    ((${#shell_files[@]})) || return 0
    report_lines "$(perl -ne '
        next if /^\s*#/;
        while (/\$([A-Za-z_][A-Za-z0-9_]*)(?=[\x80-\xff])/g) {
            print "$ARGV:$.: [bash32-var-non-ascii] \$$1 の直後が非 ASCII 文字(bash 3.2 は変数名に吸い込む) — \${$1} と書く\n";
        }
        close ARGV if eof;
    ' -- "${shell_files[@]}")"
}

# macOS の /bin/bash 3.2 に無い構文。開発機でだけ落ちる
check_bash4_syntax() {
    ((${#shell_files[@]})) || return 0
    report_lines "$(perl -ne '
        next if /^\s*#/;
        print "$ARGV:$.: [bash4-syntax] mapfile・readarray は bash 3.2 に無い — while IFS= read -r のループで読む\n"
            if /(^|[\s;&|(])(mapfile|readarray)(\s|$)/;
        print "$ARGV:$.: [bash4-syntax] 連想配列は bash 3.2 に無い — case か、キーと値の 2 本の配列で書く\n"
            if /(^|[\s;&|(])(declare|local|typeset)\s+-[A-Za-z]*A/;
        print "$ARGV:$.: [bash4-syntax] \x24{var^^}・\x24{var,,} は bash 3.2 に無い — tr で変換する\n"
            if /\$\{[A-Za-z_][A-Za-z0-9_]*(\^\^?|,,?)\}/;
        close ARGV if eof;
    ' -- "${shell_files[@]}")"
}

# コマンド置換は末尾の改行を落とすので "$(printf '\n')" は空文字になる。case のパターンに埋めると `*""*` = `*` に潰れ、
# 「改行を含む値を拒否する」つもりのガードが全件を拒否する
check_printf_newline_substitution() {
    ((${#shell_files[@]})) || return 0
    report_lines "$(perl -ne '
        next if /^\s*#/;
        print "$ARGV:$.: [printf-newline-substitution] \$(printf \x27\\n\x27) は末尾の改行を落として空文字になる — \$\x27\\n\x27 と書く\n"
            if /\$\(\s*printf\s+(\x27\\n\x27|"\\n")\s*\)/;
        close ARGV if eof;
    ' -- "${shell_files[@]}")"
}

# 実行するスクリプトは未定義の変数とパイプの途中の失敗を止める。-e は任意: 終了コードに契約を持つスクリプト
# (PreToolUse のガードなど)は、予期しない失敗が 1 で抜けて契約の外に出ないよう -e を外して自前で判定する
check_bash_strict_mode() {
    local f
    for f in "${bash_files[@]+"${bash_files[@]}"}"; do
        grep -qE '^set -[A-Za-z]*u[A-Za-z]*o pipefail([[:space:]]|$)' -- "$f" && continue
        report "$f:1: [bash-strict-mode] set -u と pipefail が無い — shebang の後に set -euo pipefail(終了コードに契約があるなら set -uo pipefail)を書く"
    done
}

# source 専用の lib(*.bash)が set すると、source した側のシェルオプションを書き換える。set は呼び出し側に従う
check_lib_does_not_set() {
    ((${#lib_files[@]})) || return 0
    report_lines "$(perl -ne '
        print "$ARGV:$.: [lib-no-set] source 専用の lib が set して呼び出し側のシェルオプションを書き換える — set を消し、呼び出し側に従う\n"
            if /^set\s+[-+]/;
        close ARGV if eof;
    ' -- "${lib_files[@]}")"
}

# chezmoi は run_ スクリプトを source のどこに置いても実行する。.chezmoiscripts/ の外に置くと、配置されるファイルと
# 見分けがつかない
check_run_script_location() {
    local f
    while IFS= read -r f; do
        case ${f##*/} in run_*) ;; *) continue ;; esac
        case $f in .chezmoiscripts/* | test/* | docs/*) continue ;; esac
        report "$f:1: [run-script-location] chezmoi の run_ スクリプトが .chezmoiscripts/ の外にある — .chezmoiscripts/ に移す"
    done <<<"$tracked"
}

# apply の途中で chezmoi add を呼ぶと source が書き換わり、次の apply でまた走って再帰する
check_run_script_chezmoi_add() {
    local scripts=() f
    while IFS= read -r f; do
        case ${f##*/} in run_*) [[ -f $f ]] && scripts+=("$f") ;; esac
    done <<<"$tracked"
    ((${#scripts[@]})) || return 0
    report_lines "$(perl -ne '
        next if /^\s*#/;
        print "$ARGV:$.: [run-script-chezmoi-add] run_ スクリプトの chezmoi add は source を書き換えて再帰する — cp と sed で source に直接書く\n"
            if /(^|[\s;&|(])chezmoi\s+add(\s|$)/;
        close ARGV if eof;
    ' -- "${scripts[@]}")"
}

# Claude Code のフックに CLAUDE_FILE という環境変数は渡らない。読むと空文字のまま静かに no-op になる
check_claude_file_env() {
    local hooks=() f
    for f in "${shell_files[@]+"${shell_files[@]}"}"; do
        case $f in dot_claude/*) hooks+=("$f") ;; esac
    done
    ((${#hooks[@]})) || return 0
    report_lines "$(perl -ne '
        next if /^\s*#/;
        print "$ARGV:$.: [claude-file-env] CLAUDE_FILE という環境変数はフックに渡らない — stdin の JSON の .tool_input.file_path を読む\n"
            if /\bCLAUDE_FILE\b/;
        close ARGV if eof;
    ' -- "${hooks[@]}")"
}

# .chezmoiexternal.toml の各 url は、renovate.json の regex manager の matchStrings に当たらないと
# Renovate が黙って更新しなくなる。regex は renovate.json から読み、ここに写さない
check_renovate_adjacency() {
    local external=.chezmoiexternal.toml regexes
    grep -qxF "$external" <<<"$tracked" || return 0
    if [[ ! -f renovate.json ]]; then
        report "$external:1: [renovate-adjacency] renovate.json が無い — .chezmoiexternal.toml を見る regex manager を renovate.json に置く"
        return 0
    fi
    regexes=$(jq -r '[.customManagers[]? | select(any(.managerFilePatterns[]?; test("chezmoiexternal"))) | .matchStrings[]] | .[]' renovate.json) || {
        echo "error: renovate.json を jq で読めない" >&2
        exit 2
    }
    if [[ -z $regexes ]]; then
        report "renovate.json:1: [renovate-adjacency] .chezmoiexternal.toml を見る regex manager が無い — customManagers に足す"
        return 0
    fi
    report_lines "$(RENOVATE_REGEXES="$regexes" perl -0777 -ne '
        my @res = map { qr/\G$_/ } split /\n/, $ENV{RENOVATE_REGEXES};
        my $text = $_;
        while ($text =~ /^[ \t]*(?=url[ \t]*=)/mg) {
            my $start = pos($text);
            my $line = 1 + (substr($text, 0, $start) =~ tr/\n//);
            my $ok = 0;
            for my $re (@res) { pos($text) = $start; if ($text =~ $re) { $ok = 1; last } }
            pos($text) = $start + 1;
            print "$ARGV:$line: [renovate-adjacency] url が renovate.json の matchStrings に当たらない(Renovate が更新しなくなる) — url を https://github.com/<owner>/<repo>/archive/<40 桁の SHA>.tar.gz にし、直後の行に # renovate: branch=<branch> を置く\n"
                unless $ok;
        }
    ' -- "$external")"
}

# 定期実行の workflow は、失敗しても誰も見ていない。失敗を issue にする step が無いと黙って壊れ続ける
check_scheduled_workflow_alert() {
    local f
    while IFS= read -r f; do
        case $f in .github/workflows/*.yml | .github/workflows/*.yaml) ;; *) continue ;; esac
        [[ -f $f ]] || continue
        grep -qE '^[[:space:]]*schedule:' -- "$f" || continue
        grep -qE 'uses:[[:space:]]*\./\.github/actions/harness-issue-alert' -- "$f" ||
            report "$f:1: [scheduled-workflow-alert] 定期実行の失敗を知らせる step が無い — 最後の step に if: failure() で ./.github/actions/harness-issue-alert を呼ぶ"
        grep -qE '^[[:space:]]*issues:[[:space:]]*write' -- "$f" ||
            report "$f:1: [scheduled-workflow-alert] issues: write が無い(失敗を issue にできない) — permissions に issues: write を足す"
    done <<<"$tracked"
}

# node と pnpm の版は .node-version と package.json の packageManager が正本。CI に直接書くと手元とずれる
check_node_pnpm_version_pin() {
    local files=() f
    while IFS= read -r f; do
        case $f in .github/*.yml | .github/*.yaml) [[ -f $f ]] && files+=("$f") ;; esac
    done <<<"$tracked"
    ((${#files[@]})) || return 0
    report_lines "$(perl -ne '
        if (/^(\s*)(-\s+)?uses:\s*pnpm\/action-setup\b/) { $step = length($1) + length($2 // ""); }
        elsif (defined $step && /^(\s*)(-\s|\S)/ && length($1) < $step + (substr($2, 0, 1) eq "-" ? 1 : 0)) { undef $step; }
        if (defined $step && /^\s+version:/) {
            print "$ARGV:$.: [node-pnpm-version-pin] pnpm の版を CI に書いている — version を消し、package.json の packageManager から読ませる\n";
        }
        print "$ARGV:$.: [node-pnpm-version-pin] node の版を CI に書いている — node-version-file: \x27.node-version\x27 にする\n"
            if /^\s*node-version:/;
        if (eof) { undef $step; close ARGV; }
    ' -- "${files[@]}")"
}

check_var_followed_by_non_ascii
check_bash4_syntax
check_printf_newline_substitution
check_bash_strict_mode
check_lib_does_not_set
check_run_script_location
check_run_script_chezmoi_add
check_claude_file_env
check_renovate_adjacency
check_scheduled_workflow_alert
check_node_pnpm_version_pin

if ((violations > 0)); then
    printf '%d 件の規約違反(規約の理由は scripts/check-conventions.sh の各 check_* のコメント)\n' "$violations" >&2
    exit 1
fi
printf 'check-conventions: OK(シェルスクリプト %d 本を検査)\n' "${#shell_files[@]}"
