vim9script
# Integration tests for :InlineDiff using a temporary git repository.
# Requires Vim 9.1+ (builtin diff()).
#   vim -Nu NONE -i NONE -n -es -S tests/inline_diff.vim

set nocompatible hidden
g:inline_diff_debounce = 0

import '../scripts/inline_diff.vim' as inline_diff

const repo = tempname()

def Sh(cmd: string): string
  const out = system(cmd)
  assert_equal(0, v:shell_error, cmd .. ': ' .. out)
  return out
enddef

def Git(args: string): string
  return Sh('git -C ' .. shellescape(repo) .. ' ' .. args)
enddef

def SetUpRepo()
  mkdir(repo, 'p')
  Git('init -q')
  Git('config user.name test')
  Git('config user.email test@example.com')
  Git('config commit.gpgsign false')
  writefile(['one', 'two', 'three', 'four', 'five'], repo .. '/a.txt')
  Git('add a.txt')
  Git('commit -q -m first')
  writefile(['one', 'TWO', 'three', 'four', 'five'], repo .. '/a.txt')
  Git('commit -q -am second')
enddef

def Wait(buf: number)
  for _ in range(500)
    if !inline_diff.IsPending(buf)
      return
    endif
    sleep 10m
  endfor
  assert_report('timed out waiting for inline diff')
enddef

def Open(name: string): number
  execute 'edit! ' .. fnameescape(repo .. '/' .. name)
  return bufnr('%')
enddef

def Signs(buf: number): list<list<any>>
  return sign_getplaced(buf, {group: 'inline_diff'})[0].signs
    ->mapnew((_, s) => [s.lnum, s.name])
enddef

# prop_list() does not return virtual text in display order (Vim shows it in
# insertion order, which the core tests cover), so compare sorted entries.
# The padding to the window width is stripped; TestDeletedLinesFillWindow
# covers it.
def Virt(buf: number): list<list<any>>
  var result: list<list<any>> = []
  for lnum in range(1, getbufinfo(buf)[0].linecount)
    for p in prop_list(lnum, {bufnr: buf, types: ['inline_diff_delete']})
      result->add([lnum, p.text_align, substitute(p.text, ' \+$', '', '')])
    endfor
  endfor
  return sort(result)
enddef

def Words(buf: number): list<list<number>>
  var result: list<list<number>> = []
  for lnum in range(1, getbufinfo(buf)[0].linecount)
    for p in prop_list(lnum, {bufnr: buf, types: ['inline_diff_text']})
      result->add([lnum, p.col, p.length])
    endfor
  endfor
  return result
enddef

def Messages(): string
  return execute('messages')
enddef

def TestShowsChangesAgainstHead()
  const buf = Open('a.txt')
  setline(3, 'THREE x')
  :4delete
  InlineDiff
  Wait(buf)
  assert_true(inline_diff.IsEnabled(buf))
  # git merges the change and the following deletion into one hunk.
  assert_equal([[3, 'InlineDiffChange']], Signs(buf))
  assert_equal(sort([[3, 'above', '-three'], [3, 'above', '-four']]), Virt(buf))
  assert_equal([[3, 1, 7]], Words(buf))
  InlineDiffOff
enddef

def TestDeletionOnlyIsShownBelow()
  g:inline_diff_signs = 1
  const buf = Open('a.txt')
  :4delete
  :1delete
  InlineDiff
  Wait(buf)
  assert_equal([[1, 'InlineDiffDeleteTop'], [2, 'InlineDiffDelete']],
    Signs(buf))
  assert_equal([[1, 'above', '-one'], [2, 'below', '-four']], Virt(buf))
  InlineDiffOff
  g:inline_diff_signs = 0
enddef

def VirtWidths(buf: number): list<number>
  var result: list<number> = []
  for lnum in range(1, getbufinfo(buf)[0].linecount)
    for p in prop_list(lnum, {bufnr: buf, types: ['inline_diff_delete']})
      result->add(strdisplaywidth(p.text))
    endfor
  endfor
  return result
enddef

def TextWidth(): number
  return winwidth(0) - getwininfo(win_getid())[0].textoff
enddef

def TestDeletedLinesFillWindow()
  const buf = Open('a.txt')
  setline(3, 'THREE')
  :4delete
  setlocal number
  InlineDiff
  Wait(buf)
  # Measured after the add sign opened the sign column.
  assert_equal([TextWidth(), TextWidth()], VirtWidths(buf))
  # The narrowest window showing the buffer decides; others would wrap.
  vsplit
  vertical resize 30
  doautocmd WinResized
  assert_equal([30 - getwininfo(win_getid())[0].textoff, 30 - getwininfo(win_getid())[0].textoff],
    VirtWidths(buf))
  close
  doautocmd WinResized
  assert_equal([TextWidth(), TextWidth()], VirtWidths(buf))
  setlocal nonumber
  # OptionSet is not triggered while Vim starts, which includes this script.
  doautocmd OptionSet number
  assert_equal([TextWidth(), TextWidth()], VirtWidths(buf))
  InlineDiffOff
enddef

def TestSignTextIsOptional()
  const buf = Open('a.txt')
  setline(2, 'two')
  :4delete
  InlineDiff
  Wait(buf)
  # Line backgrounds stay; text-only delete markers are not placed.
  assert_equal([[2, 'InlineDiffChange']], Signs(buf))
  const def = sign_getdefined('InlineDiffChange')[0]
  assert_false(has_key(def, 'text'))
  assert_equal('InlineDiffAdd', def.linehl)
  InlineDiffOff
  g:inline_diff_signs = 1
  InlineDiff
  Wait(buf)
  assert_equal([[2, 'InlineDiffChange'], [3, 'InlineDiffDelete']], Signs(buf))
  assert_equal('~', trim(sign_getdefined('InlineDiffChange')[0].text))
  InlineDiffOff
  g:inline_diff_signs = 0
enddef

def TestHighlightsAreBackgroundOnly()
  const buf = Open('a.txt')
  InlineDiff
  for name in ['InlineDiffAdd', 'InlineDiffAddText', 'InlineDiffDelete', 'InlineDiffDeleteText']
    const hl = hlget(name, true)[0]
    assert_true(has_key(hl, 'guibg') && has_key(hl, 'ctermbg'), name)
    assert_false(has_key(hl, 'guifg') || has_key(hl, 'ctermfg') || has_key(hl, 'linksto'), name)
  endfor
  # The sign's linehl would otherwise hide the changed-word background.
  assert_equal(1, prop_type_get('inline_diff_text').override)
  highlight clear
  doautocmd ColorScheme
  assert_equal('#3a4630', hlget('InlineDiffAdd', true)[0].guibg)
  InlineDiffOff
enddef

def TestFollowsBufferEdits()
  const buf = Open('a.txt')
  InlineDiff
  Wait(buf)
  assert_equal([], Signs(buf))
  append(5, 'six')
  doautocmd TextChanged
  Wait(buf)
  assert_equal([[6, 'InlineDiffAdd']], Signs(buf))
  InlineDiffOff
enddef

def TestExplicitRevisionAndSwitching()
  const buf = Open('a.txt')
  InlineDiff HEAD~1
  Wait(buf)
  assert_equal([[2, 'above', '-two']], Virt(buf))
  InlineDiff HEAD
  Wait(buf)
  assert_true(inline_diff.IsEnabled(buf))
  assert_equal([], Virt(buf))
  InlineDiffOff
enddef

def TestIndexRevision()
  const buf = Open('a.txt')
  writefile(['one', 'TWO', 'staged', 'four', 'five'], repo .. '/a.txt')
  Git('add a.txt')
  edit!
  setline(5, 'unstaged')
  InlineDiff :0
  Wait(buf)
  assert_equal([[5, 'InlineDiffChange']], Signs(buf))
  InlineDiffOff
  Git('reset -q --hard')
  edit!
enddef

def TestFileMissingInRevisionIsAllAdded()
  writefile(['x', 'y'], repo .. '/new.txt')
  const buf = Open('new.txt')
  InlineDiff
  Wait(buf)
  assert_equal([[1, 'InlineDiffAdd'], [2, 'InlineDiffAdd']], Signs(buf))
  InlineDiffOff
  delete(repo .. '/new.txt')
enddef

def TestInvalidRevisionIsRejected()
  const buf = Open('a.txt')
  messages clear
  InlineDiff no-such-rev
  assert_false(inline_diff.IsEnabled(buf))
  assert_match('unknown revision', Messages())
enddef

def TestOutsideGitIsRejected()
  const dir = tempname()
  mkdir(dir, 'p')
  execute 'edit! ' .. fnameescape(dir .. '/plain.txt')
  messages clear
  InlineDiff
  assert_false(inline_diff.IsEnabled(bufnr('%')))
  assert_match('not in a git work tree', Messages())
  delete(dir, 'rf')
enddef

def TestToggleOffCleansUp()
  const buf = Open('a.txt')
  setline(1, 'ONE')
  InlineDiff
  Wait(buf)
  InlineDiff
  assert_false(inline_diff.IsEnabled(buf))
  assert_equal([], Signs(buf))
  assert_equal([], Virt(buf))
  assert_equal('', maparg(']c', 'n'))
  # Disabling again is a no-op.
  InlineDiffOff
  assert_false(inline_diff.IsEnabled(buf))
  edit!
enddef

def TestReloadKeepsView()
  const buf = Open('a.txt')
  InlineDiff HEAD~1
  Wait(buf)
  edit!
  Wait(buf)
  assert_true(inline_diff.IsEnabled(buf))
  assert_equal([[2, 'InlineDiffChange']], Signs(buf))
  InlineDiffOff
enddef

def TestHunkJump()
  const buf = Open('a.txt')
  setline(2, 'b')
  setline(5, 'e')
  InlineDiff
  Wait(buf)
  cursor(1, 1)
  normal ]c
  assert_equal(2, line('.'))
  normal ]c
  assert_equal(5, line('.'))
  # At the last hunk the cursor stays and the position is still shown.
  assert_match('\[2/2\]', execute('normal ]c'))
  assert_equal(5, line('.'))
  normal 2[c
  assert_equal(2, line('.'))
  InlineDiffOff
  edit!
enddef

def TestCompletesRevisions()
  Git('branch feature/x')
  Git('tag v1')
  Open('a.txt')
  assert_equal(['feature/x'], getcompletion('InlineDiff fe', 'cmdline'))
  const all = getcompletion('InlineDiff ', 'cmdline')
  for rev in ['HEAD', 'HEAD~', ':0', 'feature/x', 'v1']
    assert_true(index(all, rev) >= 0, rev .. ' in ' .. string(all))
  endfor
enddef

def TestWipeoutDisables()
  const buf = Open('a.txt')
  InlineDiff
  Wait(buf)
  enew
  execute 'bwipeout! ' .. buf
  assert_false(inline_diff.IsEnabled(buf))
enddef

SetUpRepo()
TestShowsChangesAgainstHead()
TestDeletionOnlyIsShownBelow()
TestDeletedLinesFillWindow()
TestFollowsBufferEdits()
TestExplicitRevisionAndSwitching()
TestIndexRevision()
TestFileMissingInRevisionIsAllAdded()
TestInvalidRevisionIsRejected()
TestOutsideGitIsRejected()
TestToggleOffCleansUp()
TestReloadKeepsView()
TestHunkJump()
TestCompletesRevisions()
TestSignTextIsOptional()
TestHighlightsAreBackgroundOnly()
TestWipeoutDisables()

delete(repo, 'rf')
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
