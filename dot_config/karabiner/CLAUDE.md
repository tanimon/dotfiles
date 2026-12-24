# dot_config/karabiner/ — Karabiner partial ownership

このファイルは Claude Code が `dot_config/karabiner/` 配下で作業するときだけ読み込まれる repo-only の文脈ファイル(`.chezmoiignore` の `.config/karabiner/CLAUDE.md` で除外。同じディレクトリの `modify_karabiner.json` は `~/.config/karabiner/karabiner.json` を管理する)。「`modify_*` を拡張子で判断しない」という落とし穴はルート `CLAUDE.md` の Known Pitfalls に残っている。

## `dot_config/karabiner/modify_karabiner.json`

**`dot_config/karabiner/modify_karabiner.json`** — Partial management of `~/.config/karabiner/karabiner.json` with a jq-based `modify_` script. Owns `profiles[*].complex_modifications.rules` only; preserves Karabiner's runtime state (`machine_specific` UUID, profile metadata, `virtual_hid_keyboard`, sibling `complex_modifications.parameters`, etc.) verbatim. The rules array lives at `dot_config/karabiner/complex_modifications.json` and is applied to *every* profile (理由は「不採用にした案」). Empty stdin (new-machine bootstrap before Karabiner has been launched) seeds a minimal profile shape with no fabricated `machine_specific`. First apply normalizes the file mode from Karabiner's `0600` to `0644`; Karabiner restores `0600` on next save. Smoke-tested by `just test-modify`.

### 不採用にした案

- **`~/.config/karabiner/assets/complex_modifications/` にルールを置く** — ここは取り込み候補の置き場で、マシンごとに Settings の「Add predefined rule」で有効にするまでルールが効かない。`chezmoi apply` だけでは反映されない。
- **選択中の profile だけにルールを入れる** — profile を切り替えたときにルールが黙って消える。profile ごとに分けたくなったら、スクリプトの対象を `.selected == true` などで絞る。
