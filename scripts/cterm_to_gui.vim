vim9script
# With 'termguicolors', Vim draws the gui colours, which differ from the
# 256-colour palette this setup was tuned for (molokai keeps two separate
# palettes, and the rc overrides set only cterm). Mirror every group's cterm
# colours and attributes into its gui ones so the screen looks as before, while
# groups designed for 24-bit colour keep their own gui values.

if exists('g:loaded_cterm_to_gui')
  finish
endif
g:loaded_cterm_to_gui = 1

# Groups whose gui values are the point of enabling 'termguicolors'.
const KEEP_GUI = '^InlineDiff'

# xterm's defaults; the actual 0-15 depend on the terminal's palette.
const ANSI = ['#000000', '#cd0000', '#00cd00', '#cdcd00', '#0000ee', '#cd00cd',
  '#00cdcd', '#e5e5e5', '#7f7f7f', '#ff0000', '#00ff00', '#ffff00', '#5c5cff',
  '#ff00ff', '#00ffff', '#ffffff']
const CUBE = [0, 95, 135, 175, 215, 255]

# The gui colour for a cterm colour; non-numeric values (fg, bg, names) are
# valid gui values as they are.
export def CtermToHex(cterm: string): string
  if cterm !~ '^\d\+$'
    return cterm
  endif
  const n = str2nr(cterm)
  if n < 16
    return ANSI[n]
  endif
  if n >= 232
    const grey = 8 + (n - 232) * 10
    return printf('#%02x%02x%02x', grey, grey, grey)
  endif
  const i = n - 16
  return printf('#%02x%02x%02x', CUBE[i / 36], CUBE[(i / 6) % 6], CUBE[i % 6])
enddef

def GuiColour(hl: dict<any>, key: string): string
  return has_key(hl, key) ? CtermToHex(hl[key]) : 'NONE'
enddef

# The hlset() entry that makes an hlget() group look in gui as it does in
# cterm, or {} to leave the group alone.
export def GuiFromCterm(hl: dict<any>): dict<any>
  const has_cterm = ['ctermfg', 'ctermbg', 'ctermul', 'cterm']->indexof((_, k) => has_key(hl, k)) >= 0
  if !has_cterm || has_key(hl, 'linksto') || hl.name =~ KEEP_GUI
    return {}
  endif
  return {
    name: hl.name,
    guifg: GuiColour(hl, 'ctermfg'),
    guibg: GuiColour(hl, 'ctermbg'),
    guisp: GuiColour(hl, 'ctermul'),
    gui: copy(hl->get('cterm', {})),
  }
enddef

export def Sync()
  if !&termguicolors || has('gui_running')
    return
  endif
  hlset(hlget()->mapnew((_, hl) => GuiFromCterm(hl))->filter((_, e) => !empty(e)))
enddef

augroup cterm_to_gui
  autocmd!
  autocmd VimEnter,ColorScheme * Sync()
  # Coc defines its highlights once its service starts, after VimEnter.
  autocmd User CocNvimInit Sync()
  autocmd OptionSet termguicolors Sync()
augroup END
# Also now, so the first screen drawn before VimEnter matches.
Sync()
