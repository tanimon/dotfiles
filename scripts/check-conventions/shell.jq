# check-conventions.sh のシェルの規約を、shfmt -ln bash --to-json の構文木で判定する。
# 入力: 1 ファイル 1 つの構文木。入力ファイルの名前 <n>.json の n が、$meta の n 番目のファイルを指す。
# $meta: NUL 区切りの「パス, フラグ」の並び。フラグは空白区切りの語で、lib(source 専用の *.bash)・
#   strict(実行する bash スクリプト)・claude(dot_claude/ か .claude/ の下)・modify(modify_ スクリプト)・run(chezmoi が run_ スクリプトとして扱う)。
# 出力: 違反 1 件につき `<file>:<line>: [<規約>] <壊れ方> — <代わりに書くもの>` の 1 行。
#
# 行ではなく構文木で見るのは、引用符・heredoc・コメント・関数の中・綴りの揺れを、bash が読むとおりに区別するため。
# 単一引用符と <<'EOF' の本文は SglQuoted か Lit になり、展開(ParamExp)にもコマンド(CallExpr)にもならない。

include "words";

def msg($path; $line; $rule; $text): "\($path):\($line): [\($rule)] \($text)";

# --- bash32-var-non-ascii
# bash 3.2(macOS の /bin/bash)は `$VAR件` の非 ASCII バイトを変数名に吸い込み、別の変数への参照にする。
# set -u なら unbound variable で止まり、そうでなければ空文字に展開される。bash 5 では再現しないので CI では気づけない
def check_var_followed_by_non_ascii($path; $nodes):
    $nodes[] | select((.Parts? | type) == "array") | .Parts as $p
    | range(0; ($p | length) - 1) as $i
    | select($p[$i].Type == "ParamExp" and $p[$i].Short == true
        and ($p[$i].Param.Value | test("^[A-Za-z_][A-Za-z0-9_]*$"))
        and $p[$i + 1].Type == "Lit" and (($p[$i + 1].Value | explode | .[0] // 0) > 127))
    | $p[$i].Param.Value as $v
    | msg($path; $p[$i].Pos.Line; "bash32-var-non-ascii"; "$\($v) の直後が非 ASCII 文字(bash 3.2 は変数名に吸い込む) — ${\($v)} と書く");

# --- bash4-syntax
# macOS の /bin/bash 3.2 に無い構文。開発機でだけ落ちる
def check_bash4_syntax($path; $nodes):
    def r($line; $text): msg($path; $line; "bash4-syntax"; $text);
    ($nodes[] | select(.Type == "CallExpr" and (call_name | . == "mapfile" or . == "readarray"))
        | r(.Pos.Line; "mapfile・readarray は bash 3.2 に無い — while IFS= read -r のループで読む")),
    ($nodes[] | select(.Type == "DeclClause" and (.Variant.Value | IN("declare", "local", "typeset", "readonly")))
        | .Pos.Line as $line
        | [(.Args // [])[] | select(.Naked == true and .Value != null) | .Value | word_value
            | select(. != null and test("^-[A-Za-z]+$")) | .[1:] | split("")[]] as $flags
        | (if any($flags[]; . == "A") then r($line; "連想配列は bash 3.2 に無い — case か、キーと値の 2 本の配列で書く") else empty end),
          (if any($flags[]; . == "n") then r($line; "declare -n(nameref)は bash 3.2 に無い — 変数名を受け取り printf -v で代入する") else empty end),
          (if any($flags[]; . == "g") then r($line; "declare -g は bash 3.2 に無い — 関数の外で宣言する") else empty end),
          (if any($flags[]; . == "l" or . == "u") then r($line; "declare -l・-u は bash 3.2 に無い — tr で変換する") else empty end)),
    ($nodes[] | select(.Type == "ParamExp" and (.Exp.Op? | IN("^", "^^", ",", ",,")))
        | r(.Pos.Line; "${var^^}・${var,,} は bash 3.2 に無い — tr で変換する")),
    ($nodes[] | select(.Type == "ParamExp" and .Exp.Op? == "@")
        | r(.Pos.Line; "${var@Q} などの @ 変換は bash 3.2 に無い — printf %q で書く")),
    ($nodes[] | select((.Index? | type) == "object" and .Index.Type == "UnaryArithm" and .Index.Op == "-")
        | r(.Pos.Line; "負の添字は bash 3.2 に無い — ${a[${#a[@]}-1]} と書く")),
    ($nodes[] | select(.Type == "UnaryTest" and .Op == "-v")
        | r(.Pos.Line; "[[ -v ]] は bash 3.2 に無い — [[ -n ${var+set} ]] と書く")),
    ($nodes[] | select(.Type == "BinaryCmd" and .Op == "|&")
        | r(.Pos.Line; "|& は bash 3.2 に無い — 2>&1 | と書く")),
    ($nodes[] | select(.Type == null and .Op? == "&>>")
        | r(.Pos.Line; "&>> は bash 3.2 に無い — >>file 2>&1 と書く")),
    ($nodes[] | select(.Type == null and has("Patterns") and (.Op? | IN(";&", ";;&")))
        | r(.Pos.Line; "case の ;& と ;;& は bash 3.2 に無い — パターンを分けて書く")),
    ($nodes[] | select(.Type == "CoprocClause")
        | r(.Pos.Line; "coproc は bash 3.2 に無い — バックグラウンドのプロセスと一時ファイルで書く"));

# --- printf-newline-substitution
# コマンド置換は末尾の改行を落とすので "$(printf '\n')" は空文字になる。case のパターンに埋めると `*""*` = `*` に潰れ、
# 「改行を含む値を拒否する」つもりのガードが全件を拒否する。printf・echo のどの綴りでも、出力が改行だけなら同じ
def prints_only_newlines:
    if .[0] == "printf" then
        (.[1:] | if .[0] == "--" then .[1:] else . end) as $rest
        | ($rest | length) > 0
            and ($rest[0] | test("^(?:\\\\n|\n|%s)*$") and test("\\\\n|\n"))
            and all($rest[1:][]; . == "")
    elif .[0] == "echo" then all(.[1:][]; . == "")
    else false end;
def check_printf_newline_substitution($path; $nodes):
    $nodes[] | select(.Type == "CmdSubst" and ((.Stmts // []) | length) == 1)
    | select(.Stmts[0].Cmd.Type == "CallExpr" and ((.Stmts[0].Cmd.Args // []) | length) > 0)
    | select([.Stmts[0].Cmd.Args[] | word_value] | all(.[]; . != null) and prints_only_newlines)
    | msg($path; .Pos.Line; "printf-newline-substitution"; "$(printf '\\n') は末尾の改行を落として空文字になる — $'\\n' と書く");

# --- pipefail-early-exit
# pipefail の下で、入力を読み切る前に終わるコマンドをパイプの右側に置くと、上流が SIGPIPE(rc=141)で死に、それが
# パイプライン全体の終了コードになる。条件の中なら黙って誤った分岐に進み、外なら set -e がメッセージなしで止める。
# 上流の出力が小さいうちはまれにしか起きないので、小さな fixture のテストでは気づけない。
# 終了コードが捨てられる位置(discarded)のパイプは、上流が途中で死んでも結果が変わらないので当てない
#
# 語の並びの先頭を、実際に走るコマンドの名前にする。command・exec・env とそのオプション、パスのディレクトリを外す
def drop_env_options:
    if length == 0 then .
    elif .[0].text | IN("-u", "--unset", "-C", "--chdir") then .[2:] | drop_env_options
    elif .[0].text | test("^(-|[A-Za-z_][A-Za-z0-9_]*=)") then .[1:] | drop_env_options
    else . end;
def unwrap_command:
    (.[0].value // "" | split("/") | last // "") as $name
    | if $name == "env" then .[1:] | drop_env_options | unwrap_command
      elif $name == "command" or $name == "exec" then .[1:] | until(length == 0 or (.[0].text | startswith("-") | not); .[1:]) | unwrap_command
      else [$name] + [.[1:][].text] end;
def reader_words: [(.Args // [])[] | {value: word_value, text: word_text}] | unwrap_command;
# awk の引数のうちプログラムの語。-f で読むプログラムは見えないので空にする
def awk_program:
    if length == 0 then ""
    elif .[0] | IN("--", "-e", "--source") then .[1] // ""
    elif .[0] | IN("-v", "-F", "--assign", "--field-separator") then .[2:] | awk_program
    elif .[0] | test("^(-f|--file)") then ""
    elif .[0] | test("^-.") then .[1:] | awk_program
    else .[0] end;
# awk の文字列・正規表現・コメントを空の文字列に置き換える。/ は、式の始まりに置かれたときだけ正規表現と読む
def awk_code:
    gsub("(?<before>(?:^|[(,!~&|{};\\n])[ \\t]*)/(?:\\\\.|\\[\\^?\\]?[^\\]\\n]*\\]|[^/\\\\\\n])+/|\"(?:\\\\.|[^\"\\\\])*\"|#[^\\n]*";
        "\(.before // "")\"\"");
def reads_partially:
    .[0] as $name
    | .[1:] as $words
    | if $name | IN("grep", "egrep", "fgrep") then
          # -e や -f のように値を取る文字の後ろは、同じ語の残りも次の語も値なので、フラグとして読まない
          any(range(0; ($words | index("--")) // ($words | length)) as $i
              | select($i == 0 or ($words[$i - 1] | test("^-[^-]*[efABCdD]$") | not)) | $words[$i];
              . == "--quiet" or . == "--silent" or startswith("--max-count") or test("^-[^-efABCdD]*[qm]"))
          # -f - は標準入力をパターンとして末尾まで読む
          and (any(range(0; $words | length) as $i | $words[$i:$i + 2];
              (.[0] | test("^-[^-efABCdD]*f-$|^--file=-$")) or ((.[0] | test("^-[^-efABCdD]*f$|^--file$")) and .[1] == "-")) | not)
      # head -n -5 と head -c -5 は末尾まで読む
      elif $name == "head" then ($words | join(" ") | test("(^| )(-[nc] ?|--(lines|bytes)[= ])-[0-9]") | not)
      elif $name == "sed" then any($words[]; test("(^|[;{0-9$/!\\s])[qQ]\\s*[0-9]*\\s*($|[;}\\n])"))
      # END の中の exit は、入力を読み切った後に走る
      elif $name == "awk" then
          $words | awk_program | awk_code | sub("(^|[^A-Za-z_])END\\s*\\{[\\s\\S]*"; "") | test("(^|[^A-Za-z0-9_$])exit($|[^A-Za-z0-9_])")
      else false end;
def pipe_chain: select(.Type? == "BinaryCmd" and .Op == "|") | ., (.X.Cmd | pipe_chain), (.Y.Cmd | pipe_chain);
# パイプの右側で標準入力を読むコマンド。右に入れ子のパイプと && と || では左側が読む。{ } と ( ) は、
# 後ろに続くのが標準入力を読まない文だけのとき、先頭の文が読む
def reader:
    if .Type? == "BinaryCmd" then .X.Cmd | reader
    elif .Type? == "Block" or .Type? == "Subshell" then
        (.Stmts // []) as $stmts
        | select(($stmts | length) > 0 and all($stmts[1:][].Cmd;
            .Type? == "CallExpr" and (call_name | IN("echo", "printf", "true", ":", "exit", "return"))))
        | $stmts[0].Cmd | reader
    elif .Type? == "CallExpr" then .
    else empty end;
# 終了コードが捨てられるコマンド(入力)の中で、同じように捨てられるパイプ。&& と || の左側は、終了コードで分岐するので
# 捨てられない。$all は、set -e が効かず { } の途中の文の終了コードも捨てられるか
def discarded($all):
    if .Type? == "BinaryCmd" then (if .Op == "|" then pipe_chain | .OpPos.Offset else .Y.Cmd | discarded($all) end)
    elif .Type? == "Block" or .Type? == "Subshell" then
        (.Stmts // []) | (if $all then . else .[-1:] end)[].Cmd | discarded($all)
    # x=$(…) の終了コードは、$(…) の最後の文の終了コード
    elif .Type? == "CallExpr" and ((.Args // []) | length) == 0 then
        (.Assigns // [])[].Value | select(. != null) | flat_parts | .[].p | select(.Type == "CmdSubst")
        | (.Stmts // []) | (if $all then . else .[-1:] end)[].Cmd | discarded($all)
    else empty end;
def check_pipefail_early_exit($path; $nodes):
    [($nodes[] | select(.Type == "BinaryCmd" and .Op == "||" and .Y.Cmd.Type? == "CallExpr" and (.Y.Cmd | call_name | IN("true", ":")))
        | .X.Cmd | discarded(true)),
     # <(…) の終了コードは誰も見ない
     ($nodes[] | select(.Type == "ProcSubst") | (.Stmts // [])[-1:][].Cmd | discarded(false))] as $ignored
    | $nodes[] | select(.Type == "BinaryCmd" and .Op == "|") | select(.OpPos.Offset | IN($ignored[]) | not)
    | .Y.Cmd | reader | .Pos.Line as $line
    | reader_words | select(reads_partially)
    | msg($path; $line; "pipefail-early-exit"; "パイプの右側の \(.[0]) が入力を読み切らずに終わる(上流が SIGPIPE で死に、pipefail がそれを終了コードにする) — 出力を変数に取り、\(.[0]) … <<<\"$var\" か ${var%%$'\\n'*} で読む");

# --- bash-strict-mode
# 実行するスクリプトは未定義の変数とパイプの途中の失敗を止める。-e は任意: 終了コードに契約を持つスクリプト
# (PreToolUse のガードなど)は、予期しない失敗が 1 で抜けて契約の外に出ないよう -e を外して自前で判定する。
# 効くのは先頭で走る set だけ: 後ろや heredoc の本文や関数の中の set は、それより前のコマンドを守らない
def apply_set($args; $i):
    if $i >= ($args | length) then .
    else $args[$i] as $a
    | if $a == null or $a == "--" or $a == "-" then .
      elif ($a | test("^[-+][A-Za-z]+$")) then
          ($a[0:1] == "-") as $on
          | ($a[1:] | split("")) as $letters
          | ([$letters[] | select(. == "o")] | length) as $names
          | (if any($letters[]; . == "u") then .nounset = $on else . end)
          | (if any($letters[]; . == "e") then .errexit = $on else . end)
          | reduce range(0; $names) as $k (.;
              $args[$i + 1 + $k] as $name
              | if $name == "nounset" then .nounset = $on elif $name == "errexit" then .errexit = $on elif $name == "pipefail" then .pipefail = $on else . end)
          | apply_set($args; $i + 1 + $names)
      else . end
    end;
def is_set_stmt: .Cmd.Type == "CallExpr" and (.Cmd | call_name) == "set" and (.Negated | not) and (.Background | not);
def leading_set_options($ast):
    ($ast.Stmts // []) as $stmts
    | ([range(0; $stmts | length) | select($stmts[.] | is_set_stmt | not)] | first // ($stmts | length)) as $n
    | reduce $stmts[:$n][] as $s ({errexit: false, nounset: false, pipefail: false}; apply_set([$s.Cmd.Args[1:][] | word_value]; 0));
def check_bash_strict_mode($path; $ast):
    leading_set_options($ast)
    | if .nounset and .pipefail then empty
      else msg($path; 1; "bash-strict-mode"; "先頭の set で set -u と pipefail が有効になっていない — shebang の直後に set -euo pipefail(終了コードに契約があるなら set -uo pipefail)を書く")
      end;

# --- modify-errexit
# chezmoi は modify_ スクリプトの stdout をそのまま配置先の内容にし、stdout が空なら配置先を消す。途中の失敗で止まらないと、
# 欠けた出力か空の出力で配置先を上書きする。bash-strict-mode と違い -e は任意ではなく、/bin/sh のスクリプトも対象にする
def check_modify_errexit($path; $ast):
    leading_set_options($ast)
    | if .errexit then empty
      else msg($path; 1; "modify-errexit"; "modify_ スクリプトの先頭の set で -e が有効になっていない(失敗した出力で配置先を上書きする) — shebang の直後に set -euo pipefail(sh なら set -eu)を書く")
      end;
# --- lib-no-set
# source 専用の lib(*.bash)が set すると、source した側のシェルオプションを書き換える。関数の中や条件付きの set も、
# 呼ばれた時点で同じことが起きる。set は呼び出し側に従う。set -- は位置パラメータを置くだけなので当てない
def check_lib_does_not_set($path; $nodes):
    $nodes[] | select(.Type == "CallExpr" and call_name == "set" and ((.Args | length) > 1) and ((.Args[1] | word_value) != "--"))
    | msg($path; .Pos.Line; "lib-no-set"; "source 専用の lib が set して呼び出し側のシェルオプションを書き換える — set を消し、呼び出し側に従う");

# --- claude-file-env
# Claude Code のフックに CLAUDE_FILE という環境変数は渡らない。読むと空文字のまま静かに no-op になる
def check_claude_file_env($path; $nodes):
    $nodes[] | select(.Type == "ParamExp" and .Param.Value == "CLAUDE_FILE")
    | msg($path; .Pos.Line; "claude-file-env"; "CLAUDE_FILE という環境変数はフックに渡らない — stdin の JSON の .tool_input.file_path を読む");

# --- run-script-chezmoi-add の材料
# apply の途中で chezmoi add・re-add を呼ぶと source が書き換わり、次の apply でまた走って再帰する。
# chezmoi のグローバルフラグ(値を取るものはその値も)を飛ばした最初の語をサブコマンドとして読む
def chezmoi_value_flags: ["-S", "--source", "-D", "--destination", "-c", "--config", "--config-format", "--cache",
    "-o", "--output", "--persistent-state", "--mode", "-W", "--working-tree", "--color", "--override-data", "--override-data-file"];
def is_chezmoi_word:
    word_value as $v
    | if $v != null then ($v == "chezmoi" or ($v | endswith("/chezmoi")))
      else (flat_parts | length == 1 and .[0].p.Type == "ParamExp" and (.[0].p.Param.Value | startswith("CHEZMOI")))
      end;
def subcommand($i):
    if $i >= length then null
    else (.[$i] | word_value) as $v
    | if $v == null then subcommand($i + 1)
      elif ($v | startswith("-")) then (if ($v | IN(chezmoi_value_flags[])) then subcommand($i + 2) else subcommand($i + 1) end)
      else $v end
    end;
def chezmoi_add_lines($nodes):
    [$nodes[] | select(.Type == "CallExpr" and ((.Args // []) | length) > 1 and (.Args[0] | is_chezmoi_word))
        | select(.Args[1:] | subcommand(0) | . == "add" or . == "re-add") | .Pos.Line];
# 語の中の $CHEZMOI_SOURCE_DIR/<path>(テンプレートの {{ .chezmoi.sourceDir }} は前処理で ${CHEZMOI_SOURCE_DIR} になる)
def source_dir_refs($nodes):
    [$nodes[] | select(has("Parts") and (.Type == null or .Type == "Word")) | flat_parts as $f
        | range(0; $f | length) as $i
        | select($f[$i].p.Type == "ParamExp" and $f[$i].p.Param.Value == "CHEZMOI_SOURCE_DIR")
        | [$f[$i + 1:][] | part_value] | (map(. == null) | index(true)) as $k
        | (if $k == null then . else .[:$k] end) | join("") | ltrimstr("/") | select(. != "")] | unique;

# --- lib-extension の材料
# source・. の引数の末尾のパス
def source_refs($nodes):
    [$nodes[] | select(.Type == "CallExpr" and (call_name | . == "source" or . == ".") and ((.Args | length) > 1))
        | {line: .Pos.Line, suffix: (.Args[1] | literal_tail | path_suffix)} | select(.suffix != "")];

def per_file($meta):
    (input_filename | capture("(?<n>[0-9]+)\\.json$").n | tonumber) as $n
    | $meta[2 * $n] as $path
    | ($meta[2 * $n + 1] | split(" ")) as $flags
    | . as $ast
    | [.. | objects] as $nodes
    | {
        path: $path,
        run: any($flags[]; . == "run"),
        violations: [
            check_var_followed_by_non_ascii($path; $nodes),
            check_bash4_syntax($path; $nodes),
            check_printf_newline_substitution($path; $nodes),
            (if any($flags[]; . == "strict") then check_bash_strict_mode($path; $ast) else empty end),
            (if any($flags[]; . == "modify") then check_modify_errexit($path; $ast) else empty end),
            (if any($flags[]; . == "strict" or . == "lib") then check_pipefail_early_exit($path; $nodes) else empty end),
            (if any($flags[]; . == "lib") then check_lib_does_not_set($path; $nodes) else empty end),
            (if any($flags[]; . == "claude") then check_claude_file_env($path; $nodes) else empty end)
        ],
        chezmoi_add: chezmoi_add_lines($nodes),
        source_dir_refs: source_dir_refs($nodes),
        source_refs: source_refs($nodes)
    };

($meta | split("\u0000")) as $m
| [inputs | per_file($m)] as $files
| ($files[] | .violations[]),
  # run_ スクリプトと、run_ スクリプトが $CHEZMOI_SOURCE_DIR から呼ぶ追跡済みのスクリプトの chezmoi add
  ($files[] | select(.run) | .path as $p | .chezmoi_add[]
    | msg($p; .; "run-script-chezmoi-add"; "run_ スクリプトの chezmoi add は source を書き換えて再帰する — cp と sed で source に直接書く")),
  ($files[] | select(.run) | .path as $caller | .source_dir_refs[] as $ref
    | $files[] | select(.path == $ref and (.run | not)) | .path as $p | .chezmoi_add[]
    | msg($p; .; "run-script-chezmoi-add"; "run_ スクリプト(\($caller))から呼ばれるスクリプトの chezmoi add は source を書き換えて再帰する — cp と sed で source に直接書く")),
  # source 専用の lib は *.bash に置く。*.sh は実行するスクリプトとして strict mode を求められ、lib-no-set の対象から外れる
  ($files[] | .path as $p | .source_refs[] as $s
    | [$files[].path | select(. == $s.suffix or endswith("/" + $s.suffix))]
    | select(length == 1 and (.[0] | endswith(".sh")))
    | msg($p; $s.line; "lib-extension"; "source する \(.[0]) の拡張子が .sh — source 専用の lib は .bash にする"))
