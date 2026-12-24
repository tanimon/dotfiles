# Cursor 固有のルール(dotfiles リポジトリ)

このリポジトリの共通指示は**このファイルには入っていない**。Cursor は project root の `AGENTS.md` をネイティブに読むので、アーキテクチャ・コマンド・Known Pitfalls はすべてそちらにある。**まず `AGENTS.md` を読むこと。**

ここに共通指示を複製しないのは意図的で、複製すると Cursor だけが同じ内容を `AGENTS.md` とこのルールの 2 経路からロードすることになるため(`docs/adr/0004-cursor-project-instructions-via-agents-md.md`)。

## Cursor 固有の制約

- MCP サーバはこの rule では設定しない。このリポジトリの MCP 宣言(`dot_apm/apm.yml` の `dependencies.mcp`)は Claude Code と Codex に配布され、Cursor は配布先に含まれない(`docs/adr/0006-apm-owns-only-the-mcp-servers-table-of-codex-config.md`)。
- User Rules(Customize → Rules)はこのリポジトリからは一切触らない。非公開のストレージを書き換える手段しか無いため、意図的に対象外にしている(ADR 0001。ADR 0005 でも有効のまま)。
