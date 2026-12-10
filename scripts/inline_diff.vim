vim9script
# Inline (unified-style) diff view of the current buffer against a git
# revision: deleted lines as virtual text, changed lines and words highlighted,
# and optional markers in the sign column. Display only.
#
#   :InlineDiff [rev]  toggle (rev given: enable or switch base; default HEAD,
#                      ':0' is the index)
#   :InlineDiffOff     disable

if exists('g:loaded_inline_diff')
  finish
endif
g:loaded_inline_diff = 1
# Requires the builtin diff() (Vim 9.1.0071+).
if !exists('*diff')
  finish
endif

import './inline_diff/core.vim' as core

g:inline_diff_debounce = get(g:, 'inline_diff_debounce', 200)
g:inline_diff_sign_priority = get(g:, 'inline_diff_sign_priority', 10)
g:inline_diff_signs = get(g:, 'inline_diff_signs', 0)

const PROP_DELETE = 'inline_diff_delete'
const PROP_TEXT = 'inline_diff_text'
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

# Resolve the buffer to {root, spec} for `git cat-file`, or {error}.
def Resolve(bufnr: number, rev: string): dict<any>
  if getbufvar(bufnr, '&buftype') != '' || bufname(bufnr) == ''
    return {error: 'not a file buffer'}
  endif
  const file = resolve(fnamemodify(bufname(bufnr), ':p'))
  const top = Git(fnamemodify(file, ':h'), 'rev-parse --show-toplevel')
  if !top.ok
    return {error: 'not in a git work tree'}
  endif
  const root = resolve(trim(top.out))
  if stridx(file, root .. '/') != 0
    return {error: 'not in a git work tree'}
  endif
  const path = file[strlen(root) + 1 :]
  if rev =~ INDEX_REV
    return {root: root, spec: ':0:' .. path}
  endif
  if !Git(root, 'rev-parse --verify --quiet ' .. shellescape(rev .. '^{commit}')).ok
    return {error: 'unknown revision: ' .. rev}
  endif
  return {root: root, spec: rev .. ':' .. path}
enddef

# Lines of the file at the target revision ([] when absent there), or an
# error message.
def ReadBase(target: dict<any>, bufnr: number): any
  if !Git(target.root, 'cat-file -e ' .. shellescape(target.spec)).ok
    return []
  endif
  const lines = systemlist('git -C ' .. shellescape(target.root) .. ' cat-file -p '
    .. shellescape(target.spec))
  if v:shell_error != 0
    return 'cannot read ' .. target.spec
  endif
  # Buffer lines of a 'dos' file have no CR; match them.
  return getbufvar(bufnr, '&fileformat') == 'dos'
    ? lines->mapnew((_, l) => substitute(l, '\r$', '', ''))
    : lines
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
  for v in view.virt
    prop_add(v.lnum, 0, {type: PROP_DELETE, bufnr: bufnr, text: v.text, text_align: v.align})
  endfor
  for w in view.words
    prop_add(w.lnum, w.col, {type: PROP_TEXT, bufnr: bufnr, length: w.len})
  endfor
  sign_placelist(view.signs->copy()->filter((_, s) => ShowsSign(s.kind))->map((_, s) => ({
    buffer: bufnr, group: SIGN_GROUP, lnum: s.lnum, name: SIGN_NAMES[s.kind],
    priority: g:inline_diff_sign_priority,
  })))
  state.hunk_starts = view.hunk_starts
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
  const lnum = core.NextHunk(state.hunk_starts, line('.'), dir, count)
  if lnum > 0
    execute 'normal! ' .. lnum .. 'G'
  endif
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
  const base = ReadBase(target, bufnr)
  if type(base) == v:t_string
    Error(base)
    return
  endif
  DefineTypes()
  var state = {
    bufnr: bufnr, rev: rev, base: base, timer: 0, hunk_starts: [], saved_maps: {},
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

augroup InlineDiff
  autocmd!
  autocmd ColorScheme * DefineHighlights()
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
