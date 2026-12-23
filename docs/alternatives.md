# Alternatives

Vim and Neovim have many good search plugins, and Brook borrows ideas from several of them. This page groups them by where the results go, which is the main difference between them.

Brook runs ripgrep, streams every search into the quickfix list, and leaves the rest to Vim's own commands. Choose another plugin if you want a different results view, live search, or replacement built in.

## Quickfix list

These are the closest to Brook: a search command that fills the quickfix list.

- **[ack.vim](https://github.com/mileszs/ack.vim)**: a small wrapper that works with almost any search tool, and the model for Brook's design. Background search needs [vim-dispatch](https://github.com/tpope/vim-dispatch).

- **[vim-grepper](https://github.com/mhinz/vim-grepper)**: asynchronous search with a choice of grep tools, a prompt to switch between them, an operator for motions and selections, and an optional side window that shows matches in context.

- **[Ferret](https://github.com/wincent/ferret)**: asynchronous search with multi-file replace, location list variants, and searches limited to open buffers or current results.

**Choose one if** you use a search tool other than ripgrep (ack.vim, vim-grepper), or want dedicated commands for the whole search-and-replace workflow (Ferret).

## Dedicated results window

These show matches in a window of their own. All except agrep let you edit the results in place to change many files at once.

- **[CtrlSF](https://github.com/dyng/ctrlsf.vim)**: matches with their surrounding context, as in Sublime Text, and a compact view similar to the quickfix window.

- **[grug-far.nvim](https://github.com/MagicDuck/grug-far.nvim)**: find and replace with ripgrep or ast-grep, with a live preview and multiline replacements.

- **[vim-esearch](https://github.com/eugen0329/vim-esearch)**: live results, previews, syntax highlighting, and search through git history.

- **[agrep](https://github.com/ramele/agrep)**: streams grep's results into a window designed for reading and moving through matches.

**Choose one if** you want to see matches in context, or to review a replacement before applying it.

## Interactive search

These narrow the results as you type, and can send them to the quickfix list on request.

- **[fzf.vim](https://github.com/junegunn/fzf.vim)**, **[fzf-lua](https://github.com/ibhagwan/fzf-lua)**, **[telescope.nvim](https://github.com/nvim-telescope/telescope.nvim)** and **[snacks.nvim](https://github.com/folke/snacks.nvim)**: general pickers for files, buffers, text and more, with both fuzzy filtering and live text search.

- **[flygrep.nvim](https://github.com/wsdjeg/flygrep.nvim)**: live text search only, in a floating window with a preview. It succeeds [FlyGrep.vim](https://github.com/wsdjeg/FlyGrep.vim), which also runs in Vim.

**Choose one if** you usually want to find one match and jump to it. They can sit alongside Brook, which suits working through every match.

## Why Brook

- **Pattern translation**: your ripgrep pattern becomes a Vim pattern, so `n` and `N` move between the same matches, and `:cfdo %s//replacement/` needs no retyping.

- **Streaming**: results arrive in batches sized to keep Neovim responsive (see [Quickfix optimisations](quickfix_optimisations.md)).

- **No shell**: ripgrep is started directly, so characters such as `$` and `*` need no shell escaping.

- **Persistent results**: each search creates a new quickfix list, so earlier results stay available through `:colder`.

<!-- vim: set tw=0 ft=markdown: -->
