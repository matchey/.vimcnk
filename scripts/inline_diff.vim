vim9script
# Inline (unified-style) diff view of the current buffer against a git
# revision: deleted lines as virtual text, changed lines and words highlighted,
# and markers in the sign column. Display only.
#
#   :InlineDiff [rev]  toggle (rev given: enable or switch base; default HEAD,
#                      ':0' is the index)
#   :InlineDiffOff     disable

if exists('g:loaded_inline_diff')
  finish
endif
g:loaded_inline_diff = 1

import './inline_diff/core.vim' as core

g:inline_diff_debounce = get(g:, 'inline_diff_debounce', 200)
g:inline_diff_max_tokens = get(g:, 'inline_diff_max_tokens', 200)
g:inline_diff_sign_priority = get(g:, 'inline_diff_sign_priority', 10)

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

def DefineHighlights()
  highlight default link InlineDiffAdd DiffAdd
  highlight default link InlineDiffChange DiffChange
  highlight default link InlineDiffText DiffText
  highlight default link InlineDiffDelete DiffDelete
enddef

def DefineTypes()
  DefineHighlights()
  if empty(prop_type_get(PROP_DELETE))
    prop_type_add(PROP_DELETE, {highlight: 'InlineDiffDelete'})
  endif
  if empty(prop_type_get(PROP_TEXT))
    prop_type_add(PROP_TEXT, {highlight: 'InlineDiffText'})
  endif
  sign_define([
    {name: SIGN_NAMES.add, text: '+', texthl: 'InlineDiffAdd', linehl: 'InlineDiffAdd'},
    {name: SIGN_NAMES.change, text: '~', texthl: 'InlineDiffChange', linehl: 'InlineDiffChange'},
    {name: SIGN_NAMES.delete, text: '_', texthl: 'InlineDiffDelete'},
    {name: SIGN_NAMES.delete_top, text: '‾', texthl: 'InlineDiffDelete'},
  ])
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
  sign_placelist(view.signs->mapnew((_, s) => ({
    buffer: bufnr, group: SIGN_GROUP, lnum: s.lnum, name: SIGN_NAMES[s.kind],
    priority: g:inline_diff_sign_priority,
  })))
  state.hunk_starts = view.hunk_starts
enddef

def ViewOptions(bufnr: number): dict<any>
  return {tabstop: getbufvar(bufnr, '&tabstop'), max_tokens: g:inline_diff_max_tokens}
enddef

def Finish(state: dict<any>, tick: number, out: list<string>, code: number)
  if get(states, string(state.bufnr), {}) isnot state || !bufloaded(state.bufnr)
    return
  endif
  # A newer edit has scheduled another refresh; line numbers may be stale.
  if getbufvar(state.bufnr, 'changedtick') != tick
    return
  endif
  # git diff --no-index exits 1 when the files differ.
  if code > 1
    Error('git diff failed: ' .. join(out, ' '))
    return
  endif
  Apply(state, core.BuildView(core.ParseUnifiedDiff(out), ViewOptions(state.bufnr)))
enddef

def StopJob(state: dict<any>)
  if job_status(state.job) == 'run'
    job_stop(state.job)
  endif
  state.job = null_job
  # Invalidate callbacks of the stopped job.
  state.job_id += 1
enddef

def Refresh(state: dict<any>)
  state.timer = 0
  const bufnr = state.bufnr
  if !bufloaded(bufnr)
    return
  endif
  const lines = getbufline(bufnr, 1, '$')
  if !state.base_exists
    Apply(state, core.BuildView(core.AllAddedHunks(lines), ViewOptions(bufnr)))
    return
  endif
  const no_eol = !getbufvar(bufnr, '&endofline') && !getbufvar(bufnr, '&fixendofline')
  writefile(lines, state.cur, no_eol ? 'b' : '')
  StopJob(state)
  const tick = getbufvar(bufnr, 'changedtick')
  const job_id = state.job_id
  var out: list<string> = []
  var closed = false
  var code = -1
  # Output is complete only after both the channel is closed and the job has
  # exited; either callback may come first.
  const Done = () => {
    if !closed || code < 0 || state.job_id != job_id
      return
    endif
    state.job = null_job
    Finish(state, tick, out, code)
  }
  state.job = job_start([
    'git', 'diff', '--no-index', '--no-color', '--no-ext-diff', '--no-textconv',
    '--ignore-cr-at-eol', '-U0', '--', state.base, state.cur,
  ], {
    in_io: 'null',
    err_io: 'out',
    out_cb: (_, msg) => {
      out->add(msg)
    },
    close_cb: (_) => {
      closed = true
      Done()
    },
    exit_cb: (_, status) => {
      code = status
      Done()
    },
  })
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
  StopJob(state)
  ClearMarks(bufnr)
  delete(state.base)
  delete(state.cur)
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
  DefineTypes()
  const base = tempname()
  const exists = Git(target.root, 'cat-file -e ' .. shellescape(target.spec)).ok
  if exists
    const show = Git(target.root, 'cat-file -p ' .. shellescape(target.spec)
      .. ' > ' .. shellescape(base))
    if !show.ok
      delete(base)
      Error('cannot read ' .. target.spec .. ': ' .. trim(show.out))
      return
    endif
  endif
  var state = {
    bufnr: bufnr, rev: rev, base: base, cur: tempname(), base_exists: exists,
    timer: 0, job: null_job, job_id: 0, hunk_starts: [], saved_maps: {},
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
  return !empty(state) && (state.timer != 0 || state.job != null_job)
enddef

# [base, current] temp file paths, for tests.
export def TempFiles(bufnr: number): list<string>
  const state = get(states, string(bufnr), {})
  return empty(state) ? [] : [state.base, state.cur]
enddef

augroup InlineDiff
  autocmd!
  autocmd ColorScheme * DefineHighlights()
  autocmd VimLeavePre * keys(states)->map((_, k) => Disable(str2nr(k)))
augroup END

command! -nargs=? InlineDiff Toggle(<q-args>)
command! -bar InlineDiffOff Disable(bufnr('%'))
