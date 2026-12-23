# check-conventions.sh の lint-tool-skip を、shfmt -ln bash --to-json の構文木で判定する。
# 検査の道具が無いときに飛ばして成功すると、検査していないことが緑に紛れる。
# 入力: justfile のレシピか pre-commit の entry の構文木。$path はそのファイルのパス。
# 出力: 違反 1 件につき `<file>:<line>: [lint-tool-skip] …` の 1 行。
#
# 綴りではなく分岐の意味で見る。道具の有無で分かれる箇所を探し、道具が無いときに通る側が次のどちらかなら当てる:
#   - exit 0 で終わる
#   - 失敗せず、代わりの仕事もしない(道具があるときの側だけがコマンドを走らせる)
# 失敗で終わる分岐、代わりの道具を走らせる分岐、変数を決めるだけの分岐(parallel があれば --jobs を付ける)は当てない。
# 見つけた有無を変数に入れて後で使う形と、レシピが呼ぶスクリプトの中は見ない。
include "words";

def words: [(.Args // [])[] | word_value];

# 道具を探すコマンド: command -v x・which x・type x・hash x
def is_lookup:
    .Type? == "CallExpr" and (words | length > 1
        and (.[0] == "which"
            or (.[0] == "command" and (.[1] // "" | test("^-[vV]$")))
            or ((.[0] | IN("type", "hash")) and .[1] != "-r")));
# 語の中の $(command -v x)
def has_lookup: any(.. | objects | select(.Type? == "CmdSubst") | (.Stmts // [])[].Cmd; is_lookup);

# 条件が真になるのが、道具があるとき(present)か無いとき(absent)か。どちらとも言えなければ null
def flip: if . == "present" then "absent" elif . == "absent" then "present" else null end;
# [ … ] の引数と [[ … ]] の式
def bracket:
    if length == 0 then null
    elif (.[0] | word_value) == "!" then .[1:] | bracket | flip
    elif length == 1 then (if .[0] | has_lookup then "present" else null end)
    elif length == 2 and (.[1] | has_lookup) then (if (.[0] | word_value) == "-z" then "absent" else "present" end)
    else null end;
def test_expr:
    if .Type == "ParenTest" then .X | test_expr
    elif .Type == "UnaryTest" and .Op == "!" then .X | test_expr | flip
    elif .Type == "UnaryTest" and has_lookup then (if .Op == "-z" then "absent" else "present" end)
    elif .Type == "Word" and has_lookup then "present"
    else null end;
def presence:
    (.Cmd | if . == null then null
        elif is_lookup then "present"
        elif .Type == "CallExpr" and ((.Args // []) | length) == 0 then (if has_lookup then "present" else null end)
        elif .Type == "CallExpr" and words[0] == "[" then .Args[1:-1] | bracket
        elif .Type == "CallExpr" and words[0] == "test" then .Args[1:] | bracket
        elif .Type == "TestClause" then .X | test_expr
        elif .Type == "BinaryCmd" and (.Op == "&&" or .Op == "||") then
            [.X, .Y | presence] as $sides
            | (if .Op == "&&" then "present" else "absent" end) as $either
            | if any($sides[]; . == $either) then $either
              elif all($sides[]; . == ($either | flip)) then $either | flip
              else null end
        elif (.Type == "Block" or .Type == "Subshell") and ((.Stmts // []) | length) == 1 then .Stmts[0] | presence
        else null end);
def branch_on: (.Negated // false) as $negated | presence | if $negated then flip else . end;

# { … } と ( … ) を外に開いた文の並び
def flat: [.[] | if .Cmd.Type? == "Block" or .Cmd.Type? == "Subshell" then (.Cmd.Stmts // []) | flat[] else . end];
# 文が走らせるコマンド。変数に入れるだけの $( … ) の中は数えない
def commands:
    (.Cmd // empty)
    | if .Type == "CallExpr" then .
      elif .Type == "BinaryCmd" then .X, .Y | commands
      elif .Type == "Block" or .Type == "Subshell" then (.Stmts // [])[] | commands
      elif .Type == "IfClause" then recurse(.Else // empty) | ((.Cond // []) + (.Then // []))[] | commands
      elif .Type == "ForClause" or .Type == "WhileClause" then (.Do // [])[] | commands
      elif .Type == "CaseClause" then (.Items // [])[] | (.Stmts // [])[] | commands
      else empty end;
def works:
    any(.[] | commands | select(((.Args // []) | length) > 0 and (is_lookup | not));
        words[0] | IN("echo", "printf", "true", ":", "false", "exit", "return", "test", "[") | not);

# 道具が無いときに通る文の並び(入力)が、検査を飛ばして成功するか。$present は道具があるときに通る文の並び。
# 引数の無い exit は直前の終了コードを引き継ぐので、`command -v x || exit` の形($after_failure)なら失敗する
def skips($present; $after_failure):
    flat as $stmts
    | ([range(0; $stmts | length) | select($stmts[.].Cmd.Type? == "CallExpr"
        and ($stmts[.].Cmd | words[0] | . == "exit" or . == "return"))] | first) as $i
    | if $i != null then
          ($stmts[$i].Cmd | words) as $exit
          | if ($exit | length) == 1 then ($after_failure and $i == 0) | not else $exit[1] == "0" end
      elif ($stmts | length) > 0 and ($stmts[-1].Cmd | .Type? == "CallExpr" and words[0] == "false") then false
      else ($present | works) and ($stmts | works | not) end;

def else_branch:
    if .Else == null then []
    elif .Else.Cond != null then [{Cmd: (.Else + {Type: "IfClause"})}]
    else .Else.Then end;

[inputs]
| .[] | .. | objects
| if (.Cond? | type) == "array" and has("Then") then
      (.Cond | last | branch_on) as $on
      | if $on == "present" then . as $if | select(else_branch | skips($if.Then; false))
        elif $on == "absent" then else_branch as $present | select(.Then | skips($present; false))
        else empty end
  elif .Type? == "BinaryCmd" and .Op == "||" then
      (.X | branch_on) as $on
      # command -v x && x . || echo skip の x . は、道具があるときの側
      | (if .X.Cmd.Type? == "BinaryCmd" and .X.Cmd.Op == "&&" then [.X.Cmd.Y] else [] end) as $present
      | if $on == "present" then select([.Y] | skips($present; true))
        elif $on == "absent" then . as $or | select([] | skips([$or.Y]; false))
        else empty end
  elif .Type? == "BinaryCmd" and .Op == "&&" then
      select((.X | branch_on) == "absent") | select([.Y] | skips([]; false))
  else empty end
| "\($path):\((.Pos // .Position).Line): [lint-tool-skip] 道具が無いと検査を飛ばして成功する — justfile は (_require \"<tool>\") に依存し、pre-commit の entry は道具を直接呼ぶ"
