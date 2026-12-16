# .vimcnk

1. Run below script.
    ```
    ~$ cd ~/.vimcnk/rc/plugins
    ~$ sh ./installer.sh .
    ```
    Note: If you use Vim 7.4, please use dein.vim ver.1.5 instead.  
    ```
    ~$ cd ~/.vimcnk/rc/plugins/repos/github.com/Shougo/dein.vim
    ~$ git checkout 1.5
    ```
    <!-- 1. Make undo directory for perpetuation undo -->
    <!-- 	``` -->
    <!-- 	~$ mkdir ~/.vimcnk/.vimundo -->
    <!-- 	``` -->
1. Edit your .vimrc
    ```
    ~$ sed -i '1isource ~/.vimcnk/vimrc' ~/.vimrc
    ```
	or (if [ ! -e ~/.vimrc ]; then)
    ```
    ~$ echo "source ~/.vimcnk/vimrc" > ~/.vimrc
    ```
1. Open vim and install dein
    ```vim
    :call dein#install()
    ```

## Commit message completion

Opening `COMMIT_EDITMSG` appends staged changes and commit guidelines as
comments, then requests explicit completions through `copilot.vim`, using the
same endpoint as `:Copilot panel` without opening a panel window. The first
candidate is inserted automatically only while the message buffer is still
empty and unchanged. Existing messages and edits made while waiting are
preserved.

Completion uses a hidden, memory-only Markdown buffer. Git comment prefixes
are removed from the copied context, and the guidelines and diff precede an
explicit message output section. Only the returned message is inserted at the
top of the original buffer; its comment layout is unchanged. The temporary
buffer is discarded on completion, error, timeout, or cancellation.

This does not run Copilot CLI or fall back to it. Under GitHub's current billing
policy, code completions do not consume AI Credits. A completion may
return no candidate; errors and timeouts are reported without inserting text.
Copilot must be authenticated and enabled for `gitcommit`.

`g:commit_msg_auto_complete` controls automatic completion (default: `1`);
set it to `0` to keep only the appended context. It replaces the old
CLI-specific `g:commit_msg_auto_generate` setting.
`g:commit_msg_completion_timeout` controls the timeout in milliseconds
(default: `30000`).

`:GenerateCommitMsg` requests a completion for the current empty commit
message, and `:CancelCommitMsg` cancels its pending request. Both use only
`copilot.vim`. The integration depends on the plugin's
`copilot#Request()` API and `textDocument/copilotPanelCompletion` response format.
The inline-suggestion endpoint is not used: it can return no candidates for a
commit prompt even when the explicit-completion endpoint returns candidates.

The offline regression tests use Vim's built-in assertions and a fake
completion provider; they do not call Copilot:

```sh
vim -Nu NONE -i NONE -n -es -S tests/commit_msg.vim
```

## Inline diff view

`:InlineDiff [rev]` shows the current buffer's changes against a git revision
in place, similar to a unified diff: deleted lines appear as virtual text,
and added and changed lines are highlighted with changed words emphasized.
The view follows edits as you type.
It is display only.

- `:InlineDiff` toggles the view against `HEAD`.
- `:InlineDiff {rev}` enables it or switches the base; `:0` is the index.
  `<Tab>` completes branches, tags, `HEAD`, `HEAD~`, and `:0`.
- `:InlineDiffOff` disables it.
- `]c` / `[c` jump between hunks while enabled and show the position, such as
  `[2/5]` (built-in behavior in diff mode).
  `<C-j>` / `<C-k>` do the same here, in `:InlineDiffView`, and in diff mode.

The base revision is read when the view is enabled; run `:InlineDiff {rev}`
again after committing or staging. A file absent from the revision is shown
as entirely added. Deleted lines cannot be selected or yanked and have no
syntax highlighting; use `:InlineDiffView` for that.
Deleted lines are padded with spaces to the narrowest window showing the
buffer, so their colour spans the row; wider windows show the next line's
colour after the padding.

`:InlineDiffView [rev] [--] path...` opens a read-only unified diff of each
file in its own tab (arguments as in `git diff`; `rev` defaults to `HEAD`).
A C/C++ header and source of the same name share a tab side by side, as with
`:TabPairs` below.
Instead of the work tree, the new side can be a revision (`A B`, `A..B`,
`A...B` from the merge base, `C^!` for a commit's own changes) or the index
(`--cached [rev]`).
Old and new lines are syntax highlighted from their own version of the file,
so an edit such as an unclosed string on one side does not affect the other.
Old/new line numbers are shown in front of each line. `]c` / `[c` jump between
hunks (showing the position, such as `[2/5]`), `<CR>` edits the file at that
line, at the same screen row (a revision or the index opens read-only through
vim-fugitive; `<C-^>` returns to the same view), and `q` closes the tab.
A renamed file is compared with its old path (git's rename detection), and a
file missing from one side is shown as entirely added or deleted. Opening
more tabs than `'tabpagemax'` is refused.

`:TabPairs` opens the argument list two files per tab, split vertically, with
a C/C++ header and source of the same name (`.h`/`.hpp` and `.c`/`.cc`/`.cpp`,
in any directory) sharing a tab (used by `vimv` in `~/.mcnk`).

Added and changed lines get a full-line background (through a sign, so the
sign column opens while there are changes); changed words are emphasized.
Colours are background only, so syntax colours stay visible. Override the
groups `InlineDiffAdd`, `InlineDiffAddText`, `InlineDiffDelete`, and
`InlineDiffDeleteText`; the muted defaults need `termguicolors` (with
256 colours, approximate `ctermbg` values are used).

`termguicolors` is enabled on terminals that set `COLORTERM=truecolor`.
Other highlight groups then get their gui colours and attributes copied from
the cterm ones, so molokai and the rc overrides look as with 256 colours
(colours 0-15 use xterm's defaults). `InlineDiff*` groups keep their own gui
colours. Test: `vim -Nu NONE -i NONE -n -es -S tests/cterm_to_gui.vim`.

Options: `g:inline_diff_debounce` (ms, default `200`), `g:inline_diff_signs`
(show `+` `~` `_` sign text, default `0`), and `g:inline_diff_sign_priority`
(default `10`).

Requires Vim 9.1 or later (builtin `diff()`) with `+textprop`; the commands
are not defined on older Vim. Tests:

```sh
vim -Nu NONE -i NONE -n -es -S tests/inline_diff_core.vim
vim -Nu NONE -i NONE -n -es -S tests/inline_diff.vim
vim -Nu NONE -i NONE -n -es -S tests/inline_diff_view.vim
```
