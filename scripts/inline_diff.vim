vim9script
# Inline (unified-style) diff view of the current buffer against a git
# revision: deleted lines as virtual text, changed lines and words highlighted,
# and optional markers in the sign column. Display only.
#
#   :InlineDiff [rev]  toggle (rev given: enable or switch base; default HEAD,
#                      ':0' is the index)
#   :InlineDiffOff     disable
#
# :InlineDiffView [rev] [--] path... opens a read-only unified diff of each
# file in its own tab (a C/C++ header and source of the same name side by
# side), with syntax highlighting on both sides.

if exists('g:loaded_inline_diff')
  finish
endif
g:loaded_inline_diff = 1
# Requires the builtin diff() (Vim 9.1.0071+).
if !exists('*diff')
  finish
endif

import './inline_diff/core.vim' as core
import './file_pairs.vim' as pairs

g:inline_diff_debounce = get(g:, 'inline_diff_debounce', 200)
g:inline_diff_sign_priority = get(g:, 'inline_diff_sign_priority', 10)
g:inline_diff_signs = get(g:, 'inline_diff_signs', 0)

const PROP_DELETE = 'inline_diff_delete'
const PROP_TEXT = 'inline_diff_text'
const PROP_DELETE_TEXT = 'inline_diff_delete_text'
const PROP_GUTTER = {
  same: 'inline_diff_gutter_same',
  add: 'inline_diff_gutter_add',
  delete: 'inline_diff_gutter_delete',
}
const VIEW_SIGN_GROUP = 'inline_diff_view'
const VIEW_SIGN_NAMES = {add: 'InlineDiffViewAdd', delete: 'InlineDiffViewDelete'}
# Padding spaces keep their row's colour, above trailing-space :match
# highlights (priority 10) so that only real trailing spaces stand out.
const PAD_GROUPS = {same: 'InlineDiffViewPad', add: 'InlineDiffAdd', delete: 'InlineDiffDelete'}
const PAD_PRIORITY = 11
const SIGN_GROUP = 'inline_diff'
const SIGN_NAMES = {
  add: 'InlineDiffAdd',
  change: 'InlineDiffChange',
  delete: 'InlineDiffDelete',
  delete_top: 'InlineDiffDeleteTop',
}
const INDEX_REV = '^:0\=$'

# Per-buffer state keyed by string(bufnr).
var states: dict<dict<any>> = {}

# Background only, so syntax colours stay visible on real lines.
def DefineHighlights()
  highlight default InlineDiffAdd guibg=#3a4630 ctermbg=22
  highlight default InlineDiffAddText guibg=#4f6b3a ctermbg=28
  highlight default InlineDiffDelete guibg=#4a3535 ctermbg=52
  highlight default InlineDiffDeleteText guibg=#6b3f3f ctermbg=88
  # No colours; nocombine still masks lower highlights, unlike an empty group.
  highlight default InlineDiffViewPad term=nocombine cterm=nocombine gui=nocombine
enddef

def DefineTypes()
  DefineHighlights()
  if empty(prop_type_get(PROP_DELETE))
    prop_type_add(PROP_DELETE, {highlight: 'InlineDiffDelete'})
  endif
  if empty(prop_type_get(PROP_TEXT))
    # Override, as the sign's linehl would hide the background otherwise.
    prop_type_add(PROP_TEXT, {highlight: 'InlineDiffAddText', override: true})
  endif
  # Changed lines use the Add colour; the old text is shown above them.
  const defs = [
    {name: SIGN_NAMES.add, text: '+', texthl: 'InlineDiffAdd', linehl: 'InlineDiffAdd'},
    {name: SIGN_NAMES.change, text: '~', texthl: 'InlineDiffAdd', linehl: 'InlineDiffAdd'},
    {name: SIGN_NAMES.delete, text: '_', texthl: 'InlineDiffDelete'},
    {name: SIGN_NAMES.delete_top, text: '‾', texthl: 'InlineDiffDelete'},
  ]
  # Redefine so a changed g:inline_diff_signs takes effect.
  sign_undefine(values(SIGN_NAMES)->filter((_, n) => !empty(sign_getdefined(n))))
  sign_define(g:inline_diff_signs ? defs
    : defs->mapnew((_, d) => d->copy()->filter((k, _) => k != 'text')))
enddef

# Without sign text, delete markers would only open an empty sign column.
def ShowsSign(kind: string): bool
  return g:inline_diff_signs || kind == 'add' || kind == 'change'
enddef

def Error(msg: string)
  echohl ErrorMsg
  echomsg 'InlineDiff: ' .. msg
  echohl None
enddef

def Git(dir: string, args: string): dict<any>
  const out = system('git -C ' .. shellescape(dir) .. ' ' .. args)
  return {ok: v:shell_error == 0, out: out}
enddef

# Resolve the buffer to {root, path, spec} for `git cat-file`, or {error}.
def Resolve(bufnr: number, rev: string): dict<any>
  if getbufvar(bufnr, '&buftype') != '' || bufname(bufnr) == ''
    return {error: 'not a file buffer'}
  endif
  return ResolvePath(resolve(fnamemodify(bufname(bufnr), ':p')), rev)
enddef

# Like Resolve() for an absolute file name, which may no longer exist.
def ResolvePath(file: string, rev: string): dict<any>
  var dir = fnamemodify(file, ':h')
  while !isdirectory(dir) && dir != '/'
    dir = fnamemodify(dir, ':h')
  endwhile
  const top = Git(dir, 'rev-parse --show-toplevel')
  if !top.ok
    return {error: 'not in a git work tree'}
  endif
  const root = resolve(trim(top.out))
  if stridx(file, root .. '/') != 0
    return {error: 'not in a git work tree'}
  endif
  const path = file[strlen(root) + 1 :]
  if rev =~ INDEX_REV
    return {root: root, path: path, spec: ':0:' .. path}
  endif
  if !IsRev(root, rev)
    return {error: 'unknown revision: ' .. rev}
  endif
  return {root: root, path: path, spec: rev .. ':' .. path}
enddef

def IsRev(dir: string, rev: string): bool
  return rev =~ INDEX_REV
    || Git(dir, 'rev-parse --verify --quiet ' .. shellescape(rev .. '^{commit}')).ok
enddef

def InRev(target: dict<any>): bool
  return HasBlob(target.root, target.spec)
enddef

def HasBlob(root: string, spec: string): bool
  return Git(root, 'cat-file -e ' .. shellescape(spec)).ok
enddef

# Lines of the file at the target revision ([] when absent there), or an
# error message.
def ReadBase(target: dict<any>): any
  return ReadBlob(target.root, target.spec)
enddef

def ReadBlob(root: string, spec: string): any
  if !HasBlob(root, spec)
    return []
  endif
  const lines = systemlist('git -C ' .. shellescape(root) .. ' cat-file -p '
    .. shellescape(spec))
  return v:shell_error == 0 ? lines : 'cannot read ' .. spec
enddef

def StripCR(lines: list<string>): list<string>
  return lines->mapnew((_, l) => substitute(l, '\r$', '', ''))
enddef

def ClearMarks(bufnr: number)
  if !bufloaded(bufnr)
    return
  endif
  prop_remove({types: [PROP_DELETE, PROP_TEXT], bufnr: bufnr, all: true})
  sign_unplace(SIGN_GROUP, {buffer: bufnr})
enddef

def Apply(state: dict<any>, view: dict<any>)
  const bufnr = state.bufnr
  ClearMarks(bufnr)
  for w in view.words
    prop_add(w.lnum, w.col, {type: PROP_TEXT, bufnr: bufnr, length: w.len})
  endfor
  sign_placelist(view.signs->copy()->filter((_, s) => ShowsSign(s.kind))->map((_, s) => ({
    buffer: bufnr, group: SIGN_GROUP, lnum: s.lnum, name: SIGN_NAMES[s.kind],
    priority: g:inline_diff_sign_priority,
  })))
  state.hunk_starts = view.hunk_starts
  state.view = view
  # After the signs, which can open the sign column.
  AddVirt(state)
enddef

# Text width of the narrowest window showing the buffer, 0 when hidden.
def TextWidth(bufnr: number): number
  const widths = win_findbuf(bufnr)->mapnew((_, w) => winwidth(w) - getwininfo(w)[0].textoff)
  return empty(widths) ? 0 : min(widths)
enddef

def AddVirt(state: dict<any>)
  const width = TextWidth(state.bufnr)
  for v in core.PadVirt(state.view.virt, width)
    prop_add(v.lnum, 0, {type: PROP_DELETE, bufnr: state.bufnr, text: v.text, text_align: v.align})
  endfor
  state.pad_width = width
enddef

# Re-pad deleted lines whose window width changed.
def Repad()
  for state in values(states)
    if bufloaded(state.bufnr) && TextWidth(state.bufnr) != state.pad_width
      prop_remove({type: PROP_DELETE, bufnr: state.bufnr, all: true})
      AddVirt(state)
    endif
  endfor
enddef

def ViewOptions(bufnr: number): dict<any>
  return {tabstop: getbufvar(bufnr, '&tabstop')}
enddef

def Refresh(state: dict<any>)
  state.timer = 0
  const bufnr = state.bufnr
  if !bufloaded(bufnr)
    return
  endif
  const lines = getbufline(bufnr, 1, '$')
  const hunks = core.HunksFromIndices(state.base, lines,
    diff(state.base, lines, {output: 'indices'}))
  Apply(state, core.BuildView(hunks, ViewOptions(bufnr)))
enddef

def Schedule(bufnr: number)
  const state = get(states, string(bufnr), {})
  if empty(state)
    return
  endif
  if state.timer != 0
    timer_stop(state.timer)
  endif
  state.timer = timer_start(g:inline_diff_debounce, (_) => Refresh(state))
enddef

def JumpHunk(dir: number, count: number)
  const state = get(states, string(bufnr('%')), {})
  if &diff || empty(state)
    execute 'normal! ' .. count .. (dir > 0 ? ']c' : '[c')
    return
  endif
  GotoHunk(state.hunk_starts, dir, count)
enddef

def GotoHunk(starts: list<number>, dir: number, count: number)
  const lnum = core.NextHunk(starts, line('.'), dir, count)
  if lnum > 0
    execute 'normal! ' .. lnum .. 'G'
  endif
  echo core.HunkPosition(starts, line('.'))
enddef

def SetMaps(state: dict<any>)
  state.saved_maps = {}
  for [lhs, dir] in [[']c', 1], ['[c', -1]]
    state.saved_maps[lhs] = maparg(lhs, 'n', false, true)
    execute 'nnoremap <buffer> <silent> ' .. lhs
      .. ' <ScriptCmd>JumpHunk(' .. dir .. ', v:count1)<CR>'
  endfor
enddef

# Buffer-local maps can only be changed from the buffer itself; maps left
# elsewhere fall back to the builtin motion in JumpHunk.
def RestoreMaps(state: dict<any>)
  if bufnr('%') != state.bufnr
    return
  endif
  for [lhs, saved] in items(state.saved_maps)
    if maparg(lhs, 'n') !~ 'JumpHunk'
      continue
    endif
    if !empty(saved) && saved.buffer
      mapset('n', false, saved)
    else
      execute 'silent! nunmap <buffer> ' .. lhs
    endif
  endfor
enddef

export def Disable(bufnr: number)
  const key = string(bufnr)
  if !has_key(states, key)
    return
  endif
  var state = remove(states, key)
  if state.timer != 0
    timer_stop(state.timer)
  endif
  ClearMarks(bufnr)
  execute 'autocmd! InlineDiffBuffer * <buffer=' .. bufnr .. '>'
  RestoreMaps(state)
enddef

def Enable(bufnr: number, rev: string)
  Disable(bufnr)
  const target = Resolve(bufnr, rev)
  if has_key(target, 'error')
    Error(target.error)
    return
  endif
  const read = ReadBase(target)
  if type(read) == v:t_string
    Error(read)
    return
  endif
  # Buffer lines of a 'dos' file have no CR; match them.
  const base = getbufvar(bufnr, '&fileformat') == 'dos' ? StripCR(read) : read
  DefineTypes()
  var state = {
    bufnr: bufnr, rev: rev, base: base, timer: 0, hunk_starts: [], saved_maps: {},
    view: {virt: []}, pad_width: 0,
  }
  states[string(bufnr)] = state
  augroup InlineDiffBuffer
    execute 'autocmd TextChanged,TextChangedI,BufReadPost <buffer=' .. bufnr
      .. '> Schedule(' .. bufnr .. ')'
    # Not BufUnload: reloading with :edit! unloads the buffer, and
    # BufReadPost above restores the view.
    execute 'autocmd BufWipeout <buffer=' .. bufnr .. '> Disable(' .. bufnr .. ')'
  augroup END
  SetMaps(state)
  Refresh(state)
enddef

def Toggle(rev: string)
  const bufnr = bufnr('%')
  if rev == '' && has_key(states, string(bufnr))
    Disable(bufnr)
  else
    Enable(bufnr, rev == '' ? 'HEAD' : rev)
  endif
enddef

export def IsEnabled(bufnr: number): bool
  return has_key(states, string(bufnr))
enddef

export def IsPending(bufnr: number): bool
  const state = get(states, string(bufnr), {})
  return !empty(state) && state.timer != 0
enddef

# --- :InlineDiffView ---

def DefineViewTypes()
  DefineHighlights()
  # Changed words override the linehl background, as in DefineTypes().
  const types = {
    [PROP_DELETE_TEXT]: {highlight: 'InlineDiffDeleteText', override: true},
    [PROP_TEXT]: {highlight: 'InlineDiffAddText', override: true},
    [PROP_GUTTER.same]: {highlight: 'LineNr'},
    [PROP_GUTTER.add]: {highlight: 'InlineDiffAdd'},
    [PROP_GUTTER.delete]: {highlight: 'InlineDiffDelete'},
  }
  for [name, props] in items(types)
    if empty(prop_type_get(name))
      prop_type_add(name, props)
    endif
  endfor
  sign_define([
    {name: VIEW_SIGN_NAMES.add, linehl: 'InlineDiffAdd'},
    {name: VIEW_SIGN_NAMES.delete, linehl: 'InlineDiffDelete'},
  ])
enddef

# Filetype the path would get, detected without firing FileType, so that
# ftplugins, LSP clients, and other FileType hooks do not attach to the view.
def DetectFiletype(path: string): string
  if !exists('#filetypedetect')
    return ''
  endif
  const save_ei = &eventignore
  var ft = ''
  set eventignore+=FileType
  try
    execute 'silent doautocmd filetypedetect BufRead ' .. fnameescape(path)
    ft = &l:filetype
  finally
    setlocal filetype=
    &eventignore = save_ei
  endtry
  return ft
enddef

# Syntax runs {col, len, group} for the wanted lines of a file, highlighted
# in a temporary buffer so that only that file's own lines affect its state.
def SideSyntax(lines: list<string>, syntax: string, lnums: list<number>): dict<list<dict<any>>>
  var result: dict<list<dict<any>>> = {}
  if syntax == '' || empty(lnums)
    return result
  endif
  const view = bufnr('%')
  const tmp = bufadd('')
  bufload(tmp)
  setbufvar(tmp, '&buftype', 'nofile')
  setbufvar(tmp, '&swapfile', false)
  setbufline(tmp, 1, lines)
  noautocmd execute 'silent keepalt keepjumps buffer ' .. tmp
  try
    &l:syntax = syntax
    for l in lnums
      const ids = range(1, strlen(lines[l - 1]))->map((_, c) => synID(l, c, true))
      result[string(l)] = core.SyntaxRuns(ids)
        ->mapnew((_, r) => ({col: r.col, len: r.len, group: synIDattr(r.id, 'name')}))
    endfor
  finally
    noautocmd execute 'silent keepalt keepjumps buffer ' .. view
    execute 'silent bwipeout! ' .. tmp
  endtry
  return result
enddef

def SyntaxType(group: string): string
  const name = 'inline_diff_syn_' .. group
  if empty(prop_type_get(name))
    # Below the changed-word props, which add only a background.
    prop_type_add(name, {highlight: group, priority: -1})
  endif
  return name
enddef

def GutterDigits(rows: list<dict<any>>): number
  return len(string(max([1] + rows->mapnew((_, r) => max([r.old_lnum, r.new_lnum])))))
enddef

def GutterText(row: dict<any>, width: number): string
  const Num = (n: number) => printf('%*s', width, n == 0 ? '' : string(n))
  const mark = {same: ' ', add: '+', delete: '-'}[row.kind]
  return Num(row.old_lnum) .. ' ' .. Num(row.new_lnum) .. ' ' .. mark .. ' '
enddef

def DecorateView(u: dict<any>, old: list<string>, new: list<string>, syntax: string)
  const bufnr = bufnr('%')
  const old_syn = SideSyntax(old, syntax, u.rows->copy()
    ->filter((_, r) => r.kind == 'delete')->map((_, r) => r.old_lnum))
  const new_syn = SideSyntax(new, syntax, u.rows->copy()
    ->filter((_, r) => r.kind != 'delete')->map((_, r) => r.new_lnum))
  for lnum in range(1, len(u.rows))
    const row = u.rows[lnum - 1]
    const runs = row.kind == 'delete'
      ? get(old_syn, string(row.old_lnum), [])
      : get(new_syn, string(row.new_lnum), [])
    for r in runs
      prop_add(lnum, r.col, {type: SyntaxType(r.group), length: r.len})
    endfor
  endfor
  const width = GutterDigits(u.rows)
  for lnum in range(1, len(u.rows))
    const row = u.rows[lnum - 1]
    prop_add(lnum, 1, {type: PROP_GUTTER[row.kind], text: GutterText(row, width)})
  endfor
  for w in u.words
    prop_add(w.lnum, w.col, {type: w.side == 'old' ? PROP_DELETE_TEXT : PROP_TEXT, length: w.len})
  endfor
  sign_placelist(range(1, len(u.rows))
    ->filter((_, l) => u.rows[l - 1].kind != 'same')
    ->map((_, l) => ({buffer: bufnr, group: VIEW_SIGN_GROUP, lnum: l,
      name: VIEW_SIGN_NAMES[u.rows[l - 1].kind], priority: g:inline_diff_sign_priority})))
enddef

def ReusableWindow(): bool
  return winnr('$') == 1 && bufname('%') == '' && &buftype == '' && !&modified
    && line('$') == 1 && getline(1) == ''
enddef

# Lines of the new side ([] when absent) or an error message: the work tree
# file, or the blob at range.new.
def ReadNew(range: dict<any>, target: dict<any>, abs: string): any
  if !empty(range.new)
    return ReadBlob(target.root, core.BlobSpec(range.new, target.path))
  endif
  return filereadable(abs) ? readfile(abs) : []
enddef

def HasNew(range: dict<any>, target: dict<any>, abs: string): bool
  return empty(range.new) ? filereadable(abs) == 1
    : HasBlob(target.root, core.BlobSpec(range.new, target.path))
enddef

# New path -> old path for the range's renames in the repository at root,
# memoized in cache (one `git diff` per repository and command).
def Renames(range: dict<any>, root: string, cache: dict<dict<string>>): dict<string>
  if !has_key(cache, root)
    const args = core.RenameArgs(range)
    cache[root] = empty(args) ? {} : core.ParseRenames(systemlist('git -C '
      .. shellescape(root) .. ' -c core.quotePath=false ' .. args[0]
      .. ' -M --name-status --no-color --no-ext-diff '
      .. args[1 :]->mapnew((_, a) => shellescape(a))->join(' ')))
  endif
  return cache[root]
enddef

# Open the unified diff of one file in a new tab, or with split beside the
# current window; returns success. ctx: {range, label, renames (cache)}.
def OpenView(ctx: dict<any>, file: string, split: bool): bool
  const range = ctx.range
  const label = ctx.label
  const abs = resolve(fnamemodify(file, ':p'))
  if isdirectory(abs)
    Error('not a file: ' .. file)
    return false
  endif
  const target = ResolvePath(abs, range.old)
  if has_key(target, 'error')
    Error(target.error .. ': ' .. file)
    return false
  endif
  const base = target->extendnew({spec: core.BlobSpec(range.old,
    get(Renames(range, target.root, ctx.renames), target.path, target.path))})
  if !HasNew(range, target, abs) && !InRev(base)
    Error('not found in ' .. label .. ': ' .. file)
    return false
  endif
  const read = [ReadBase(base), ReadNew(range, target, abs)]
  const failed = read->copy()->filter((_, r) => type(r) == v:t_string)
  if !empty(failed)
    Error(failed[0])
    return false
  endif
  const old = StripCR(read[0])
  const new = StripCR(read[1])
  const u = core.BuildUnified(old, new,
    core.HunksFromIndices(old, new, diff(old, new, {output: 'indices'})))

  const name = 'inlinediff://' .. label .. '/' .. target.path
  if bufexists(name)
    execute 'silent bwipeout! ' .. bufnr(name)
  endif
  if split
    rightbelow vnew
  elseif ReusableWindow()
    enew
  else
    tabnew
  endif
  setlocal buftype=nofile bufhidden=hide noswapfile nonumber norelativenumber
  # The gutter is virtual text; linehl signs still colour lines without the column.
  setlocal signcolumn=no
  execute 'silent file ' .. fnameescape(name)
  setline(1, core.DisplayLines(u.lines))
  setlocal nomodifiable nomodified
  DecorateView(u, old, new, DetectFiletype(abs))
  b:inline_diff_view = {path: abs, root: target.root, rel: target.path, new: range.new,
    rows: u.rows, hunk_starts: u.hunk_starts, pads: core.PadLines(u.lines, u.rows),
    gutter: strdisplaywidth(GutterText({kind: 'same', old_lnum: 0, new_lnum: 0},
      GutterDigits(u.rows)))}
  ApplyWindow()
  for [lhs, rhs] in [[']c', 'ViewJump(1, v:count1)'], ['[c', 'ViewJump(-1, v:count1)'],
      ['<CR>', 'ViewOpen()'], ['q', 'ViewClose()']]
    execute 'nnoremap <buffer> <silent> ' .. lhs .. ' <ScriptCmd>' .. rhs .. '<CR>'
  endfor
  return true
enddef

# Window matches and options outlive buffer switches, so they are reset for
# whichever buffer the window shows.
def ApplyWindow()
  ApplyPads()
  ApplyWrapIndent()
  RestoreReturnView()
enddef

def RestoreReturnView()
  const ret = get(w:, 'inline_diff_return', {})
  if !empty(ret) && ret.bufnr == bufnr()
    winrestview(ret.view)
    unlet w:inline_diff_return
  endif
enddef

def ApplyPads()
  for id in get(w:, 'inline_diff_pads', [])
    silent! matchdelete(id)
  endfor
  const pads = exists('b:inline_diff_view') ? b:inline_diff_view.pads : {}
  w:inline_diff_pads = items(pads)->mapnew((_, kv) => matchaddpos(PAD_GROUPS[kv[0]],
    kv[1]->mapnew((_, l) => [l, 1]), PAD_PRIORITY))
enddef

# Wrapped rows start under the text instead of under the gutter.
def ApplyWrapIndent()
  if exists('b:inline_diff_view')
    &l:breakindent = true
    &l:breakindentopt = 'shift:' .. b:inline_diff_view.gutter
    w:inline_diff_wrap = true
  elseif get(w:, 'inline_diff_wrap', false)
    &l:breakindent = &g:breakindent
    &l:breakindentopt = &g:breakindentopt
    unlet w:inline_diff_wrap
  endif
enddef

def ViewJump(dir: number, count: number)
  GotoHunk(b:inline_diff_view.hunk_starts, dir, count)
enddef

# Edit the new side at the cursor row's new line; deleted rows use the next
# remaining line (or the previous one at the end). A revision side opens
# read-only through fugitive.
def ViewOpen()
  const view = b:inline_diff_view
  const file = OpenTarget(view)
  if empty(file)
    return
  endif
  var nums = view.rows->mapnew((_, r) => r.new_lnum)
  const cur = line('.') - 1
  const after = nums[cur :]->filter((_, n) => n > 0)
  const before = nums->slice(0, cur)->filter((_, n) => n > 0)
  const lnum = !empty(after) ? after[0] : !empty(before) ? before[-1] : 1
  # Vim centres the cursor after a buffer switch; keep its screen row instead
  # and let <C-^> return to this exact view.
  const row = line('.') - line('w0')
  w:inline_diff_return = {bufnr: bufnr(), view: winsaveview()}
  execute 'edit +' .. lnum .. ' ' .. fnameescape(file)
  winrestview({topline: max([1, lnum - row])})
  if !empty(view.new)
    # Fugitive's index buffers are writable and would stage on :write.
    setlocal nomodifiable
  endif
enddef

# File name to edit for the view's new side, or '' after reporting an error.
def OpenTarget(view: dict<any>): string
  if empty(view.new)
    if !filereadable(view.path)
      Error('file does not exist: ' .. view.path)
      return ''
    endif
    return view.path
  endif
  const spec = core.BlobSpec(view.new, view.rel)
  if !HasBlob(view.root, spec)
    Error('file does not exist: ' .. spec)
    return ''
  endif
  if !exists('*g:FugitiveFind')
    Error('vim-fugitive is required to open ' .. spec)
    return ''
  endif
  return g:FugitiveFind(spec, g:FugitiveExtractGitDir(view.root))
enddef

# Close the tab, header/source pairs together.
def ViewClose()
  const others = tabpagebuflist()
    ->filter((_, b) => empty(getbufvar(b, 'inline_diff_view', {})))
  if tabpagenr('$') > 1
    tabclose
  elseif empty(others)
    quitall
  else
    quit
  endif
enddef

def View(args: list<string>)
  const parsed = core.ParseArgs(args, (s) => IsRev(getcwd(), s),
    (s) => !empty(glob(s, true, true)))
  if has_key(parsed, 'error')
    Error(parsed.error)
    return
  endif
  const groups = pairs.Group(parsed.paths, false)
  if len(groups) > &tabpagemax
    Error(printf('%d tabs exceed ''tabpagemax'' (%d)', len(groups), &tabpagemax))
    return
  endif
  DefineViewTypes()
  var range = parsed
  if parsed.merge_base
    const base = Git(getcwd(), 'merge-base ' .. shellescape(parsed.old) .. ' '
      .. shellescape(parsed.new))
    if !base.ok
      Error('no merge base: ' .. core.RangeLabel(parsed))
      return
    endif
    range = parsed->extendnew({old: trim(base.out)})
  endif
  final ctx = {range: range, label: core.RangeLabel(parsed), renames: {}}
  var first = 0
  for group in groups
    var opened = false
    for path in group
      opened = OpenView(ctx, path, opened) || opened
    endfor
    if opened
      wincmd t
      first = first == 0 ? tabpagenr() : first
    endif
  endfor
  if first > 0
    execute 'tabnext ' .. first
  endif
enddef

def CompleteView(lead: string, line: string, pos: number): list<string>
  const files = getcompletion(lead, 'file')
  return line =~ '\s--\s' ? files : CompleteRev(lead, line, pos) + files
enddef

augroup InlineDiff
  autocmd!
  autocmd ColorScheme * DefineHighlights()
  autocmd WinResized,VimResized,BufWinEnter * Repad()
  autocmd BufWinEnter * ApplyWindow()
  autocmd OptionSet number,relativenumber,numberwidth,signcolumn,foldcolumn Repad()
  autocmd VimLeavePre * keys(states)->map((_, k) => Disable(str2nr(k)))
augroup END

# Revisions for completion: common specials plus branches and tags of the
# current file's repository (or the cwd when the buffer has no file).
def CompleteRev(lead: string, _line: string, _pos: number): list<string>
  const file = expand('%:p')
  const dir = empty(file) ? getcwd() : fnamemodify(file, ':h')
  const refs = systemlist('git -C ' .. shellescape(dir)
    .. ' for-each-ref --format=''%(refname:short)'' refs/heads refs/remotes refs/tags')
  const names = ['HEAD', 'HEAD~', ':0'] + (v:shell_error == 0 ? refs : [])
  return names->copy()->filter((_, n) => stridx(n, lead) == 0)
enddef

command! -nargs=? -complete=customlist,CompleteRev InlineDiff Toggle(<q-args>)
command! -bar InlineDiffOff Disable(bufnr('%'))
command! -nargs=+ -complete=customlist,CompleteView InlineDiffView View([<f-args>])
