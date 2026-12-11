vim9script
# Integration tests for :InlineDiffView using a temporary git repository.
#   vim -Nu NONE -i NONE -n -es -S tests/inline_diff_view.vim

set nocompatible hidden
filetype on
syntax on

import '../scripts/inline_diff.vim'

# Fugitive opens revision sides read-only.
execute 'set runtimepath+=' .. fnameescape(fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
  .. '/rc/plugins/repos/github.com/tpope/vim-fugitive')
runtime plugin/fugitive.vim

const repo = resolve(tempname())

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
  writefile(['import os', 'x = 1'], repo .. '/a.py')
  writefile(['b'], repo .. '/b.txt')
  writefile(['gone'], repo .. '/gone.txt')
  Git('add .')
  Git('commit -q -m first')
  writefile(['import os', 'x = 1', 'y = 2'], repo .. '/a.py')
  Git('commit -q -am second')
  writefile(['x = 10', 'y = 2', 'z = 3'], repo .. '/a.py')
  writefile(['B'], repo .. '/b.txt')
  delete(repo .. '/gone.txt')
  writefile(['n1', 'n2'], repo .. '/new.txt')
  execute 'cd ' .. fnameescape(repo)
enddef

def Reset()
  silent! tabonly!
  silent! only!
  enew!
  silent! :%bwipeout!
enddef

def Gutter(): list<string>
  var result: list<string> = []
  for lnum in range(1, line('$'))
    result->extend(prop_list(lnum)->filter((_, p) => has_key(p, 'text'))
      ->map((_, p) => p.text))
  endfor
  return result
enddef

def LineBg(): list<list<any>>
  return sign_getplaced(bufnr('%'), {group: 'inline_diff_view'})[0].signs
    ->mapnew((_, s) => [s.lnum, s.name])
enddef

def TabNames(): list<string>
  return range(1, tabpagenr('$'))->mapnew((_, t) => bufname(tabpagebuflist(t)[0]))
enddef

def TestOpensOneTabPerPath()
  Reset()
  InlineDiffView a.py b.txt
  # The empty start window is reused for the first path.
  assert_equal(['inlinediff://HEAD/a.py', 'inlinediff://HEAD/b.txt'], TabNames())
  tabfirst
  assert_equal(['import os', 'x = 1', 'x = 10', 'y = 2', 'z = 3'], getline(1, '$'))
  assert_equal(['nofile', false, '', ''], [&buftype, &modifiable, &syntax, &filetype])
  assert_equal(['1   - ', '2   - ', '  1 + ', '3 2   ', '  3 + '], Gutter())
  assert_equal([[1, 'InlineDiffViewDelete'], [2, 'InlineDiffViewDelete'],
    [3, 'InlineDiffViewAdd'], [5, 'InlineDiffViewAdd']], LineBg())
  assert_equal([1, 1], ['inline_diff_text', 'inline_diff_delete_text']
    ->map((_, t) => prop_type_get(t).override))
  # Changed words: the first removed line pairs with the first added line.
  const Words = (lnum: number) => prop_list(lnum)
    ->filter((_, p) => !has_key(p, 'text') && p.type !~ '^inline_diff_syn_')
    ->map((_, p) => p.type)->uniq()
  assert_equal([['inline_diff_delete_text'], [], ['inline_diff_text']],
    [Words(1), Words(2), Words(3)])
enddef

def Syn(lnum: number, col: number): list<string>
  return prop_list(lnum)
    ->filter((_, p) => p.type =~ '^inline_diff_syn_' && p.col <= col && col < p.col + p.length)
    ->map((_, p) => p.type)
enddef

# Each side is highlighted from its own file: an unterminated string on a
# deleted line must not leak into the following lines.
def TestSyntaxFromEachSide()
  Reset()
  writefile(['s = """', 'n = 2', '"""'], repo .. '/syn.py')
  Git('add syn.py')
  writefile(['s = 1', 'n = 2'], repo .. '/syn.py')
  InlineDiffView :0 syn.py
  assert_equal(['s = """', 's = 1', 'n = 2', '"""'], getline(1, '$'))
  assert_equal(['inline_diff_syn_pythonTripleQuotes'], Syn(1, 5))
  assert_equal(['inline_diff_syn_pythonNumber'], Syn(2, 5))
  assert_equal(['inline_diff_syn_pythonNumber'], Syn(3, 5))
  Git('rm -qf syn.py')
enddef

def TestHunkJumpAndOpen()
  Reset()
  InlineDiffView a.py
  cursor(1, 1)
  assert_match('\[2/2\]', execute('normal ]c'))
  assert_equal(5, line('.'))
  assert_match('\[1/2\]', execute('normal [c'))
  assert_equal(1, line('.'))
  # A deleted row opens the source at the next new line.
  cursor(2, 1)
  execute "normal \<CR>"
  assert_equal([repo .. '/a.py', 1], [expand('%:p'), line('.')])
  Reset()
  InlineDiffView a.py
  cursor(4, 1)
  execute "normal \<CR>"
  assert_equal(2, line('.'))
enddef

def TestCloseWithQ()
  Reset()
  InlineDiffView a.py b.txt
  normal q
  assert_equal(1, tabpagenr('$'))
enddef

def TestMissingSides()
  Reset()
  silent! InlineDiffView gone.txt new.txt none.txt
  assert_equal(['inlinediff://HEAD/gone.txt', 'inlinediff://HEAD/new.txt'], TabNames())
  tabfirst
  assert_equal(['1   - '], Gutter())
  tabnext
  assert_equal(['  1 + ', '  2 + '], Gutter())
enddef

def TestEmptyLinesHoldASpace()
  Reset()
  writefile(['a', '', 'b'], repo .. '/blank.txt')
  InlineDiffView blank.txt
  assert_equal(['a', ' ', 'b'], getline(1, '$'))
  delete(repo .. '/blank.txt')
enddef

def Pads(): list<list<any>>
  return getmatches()->filter((_, m) => has_key(m, 'pos1'))->map((_, m) => [m.group, m.pos1])->sort()
enddef

# Padding spaces are hidden from trailing-space highlights only while the
# view is in the window; real trailing spaces stay visible.
def TestPaddingHiddenFromTrailingSpaceMatch()
  Reset()
  writefile(['a', '', 'b'], repo .. '/pad.txt')
  Git('add pad.txt')
  writefile(['a', '', 'b', '', 'c '], repo .. '/pad.txt')
  InlineDiffView :0 -- pad.txt
  assert_equal([['InlineDiffAdd', [4, 1, 1]], ['InlineDiffViewPad', [2, 1, 1]]], Pads())
  execute "normal \<CR>"
  assert_equal([], Pads())
  execute "normal \<C-^>"
  assert_equal(2, len(Pads()))
  Git('rm -qf --cached pad.txt')
  delete(repo .. '/pad.txt')
enddef

# <CR> keeps the cursor's screen row; <C-^> returns to the same view.
def TestOpenKeepsScreenRow()
  Reset()
  set lines=30
  writefile(range(1, 200)->mapnew((_, n) => string(n)), repo .. '/long.txt')
  Git('add long.txt')
  writefile(range(1, 200)->filter((_, n) => n < 100 || n > 104)
    ->mapnew((_, n) => string(n)), repo .. '/long.txt')
  InlineDiffView :0 -- long.txt
  normal! 120Gzt
  cursor(135, 1)
  const Row = () => line('.') - line('w0')
  const before = [Row(), winsaveview()]
  execute "normal \<CR>"
  assert_equal([130, before[0]], [line('.'), Row()])
  execute "normal \<C-^>"
  assert_equal(before[1], winsaveview())
  Git('rm -qf --cached long.txt')
  delete(repo .. '/long.txt')
enddef

# Wrapped rows start under the text, not under the gutter; the source opened
# with <CR> in the same window gets the global wrap settings back.
def TestWrapIndentedPastGutter()
  Reset()
  InlineDiffView a.py
  const Wrap = () => [&l:breakindent, &l:breakindentopt]
  assert_equal([true, 'shift:6'], Wrap())
  execute "normal \<CR>"
  assert_equal([&g:breakindent, &g:breakindentopt], Wrap())
  execute "normal \<C-^>"
  assert_equal([true, 'shift:6'], Wrap())
enddef

# A header and a source of the same name share a tab, header on the left;
# other files keep their own tab and q closes the whole pair.
def TestPairsHeaderAndSource()
  Reset()
  mkdir(repo .. '/inc', 'p')
  writefile(['h'], repo .. '/inc/m.h')
  writefile(['c'], repo .. '/m.cpp')
  InlineDiffView m.cpp b.txt inc/m.h
  assert_equal(['inlinediff://HEAD/inc/m.h', 'inlinediff://HEAD/m.cpp'],
    tabpagebuflist(1)->mapnew((_, b) => bufname(b)))
  assert_equal(['inlinediff://HEAD/b.txt'], tabpagebuflist(2)->mapnew((_, b) => bufname(b)))
  assert_equal([1, 1], [tabpagenr(), winnr()])
  normal q
  assert_equal(['inlinediff://HEAD/b.txt'], TabNames())
  delete(repo .. '/inc', 'rf')
  delete(repo .. '/m.cpp')
enddef

def TestRevisionSeparatorAndRefresh()
  Reset()
  InlineDiffView HEAD~ -- a.py
  assert_equal(['inlinediff://HEAD~/a.py'], TabNames())
  assert_equal(['import os', 'x = 1', 'x = 10', 'y = 2', 'z = 3'], getline(1, '$'))
  writefile(['import os', 'x = 1'], repo .. '/a.py')
  tabnew
  InlineDiffView HEAD~ -- a.py
  assert_equal(['import os', 'x = 1'], getline(1, '$'))
  assert_equal(1, len(getbufinfo()->filter((_, b) => b.name =~ 'inlinediff://HEAD\~/a.py')))
  writefile(['x = 10', 'y = 2', 'z = 3'], repo .. '/a.py')
enddef

def TestRevisionRanges()
  Reset()
  const committed = ['import os', 'x = 1', 'y = 2']
  for [args, name] in [['HEAD~ HEAD', 'HEAD~..HEAD'], ['HEAD~..HEAD', 'HEAD~..HEAD'],
      ['HEAD^!', 'HEAD^..HEAD'], ['HEAD~...HEAD', 'HEAD~...HEAD']]
    Reset()
    execute 'InlineDiffView ' .. args .. ' -- a.py'
    assert_equal(['inlinediff://' .. name .. '/a.py'], TabNames(), args)
    assert_equal(committed, getline(1, '$'), args)
    assert_equal(['1 1   ', '2 2   ', '  3 + '], Gutter(), args)
  endfor
  # Neither revision has the file.
  Reset()
  silent! InlineDiffView HEAD~ HEAD -- new.txt
  assert_equal([''], TabNames())
enddef

def Fugitive(spec: string): string
  return g:FugitiveFind(spec, g:FugitiveExtractGitDir(repo))
enddef

# A revision side opens read-only through fugitive. (Fugitive drops a line
# when reading under -es, so the cursor line is checked interactively.)
def TestOpenRevisionSide()
  Reset()
  InlineDiffView HEAD~ HEAD -- a.py
  cursor(3, 1)
  execute "normal \<CR>"
  assert_equal([Fugitive('HEAD:a.py'), false], [bufname(), &modifiable])
  execute "normal \<C-o>"
  assert_equal('inlinediff://HEAD~..HEAD/a.py', bufname())
  Reset()
  Git('add b.txt')
  InlineDiffView --cached b.txt
  assert_equal(['inlinediff://HEAD..:0/b.txt'], TabNames())
  assert_equal(['b', 'B'], getline(1, '$'))
  execute "normal \<CR>"
  assert_equal([Fugitive(':0:b.txt'), false], [bufname(), &modifiable])
  Git('reset -q b.txt')
enddef

def TestArgumentErrorsOpenNothing()
  Reset()
  silent! InlineDiffView HEAD
  silent! InlineDiffView nosuchrev HEAD -- a.py
  assert_equal([''], TabNames())
  set tabpagemax=1
  silent! InlineDiffView a.py b.txt
  set tabpagemax&
  assert_equal([''], TabNames())
enddef

# The old side follows git's rename detection. Runs last: it commits.
def TestFollowsRenames()
  Reset()
  writefile(['r1', 'r2', 'r3', 'r4', 'r5'], repo .. '/ren.txt')
  Git('add ren.txt')
  Git('commit -q -m ren')
  Git('mv ren.txt moved.txt')
  writefile(['r1', 'r2', 'r3', 'r4', 'R5'], repo .. '/moved.txt')
  Git('add moved.txt')
  for args in ['HEAD -- moved.txt', '--cached moved.txt']
    Reset()
    execute 'InlineDiffView ' .. args
    assert_equal(['r1', 'r2', 'r3', 'r4', 'r5', 'R5'], getline(1, '$'), args)
  endfor
  Git('commit -q -m moved')
  Reset()
  InlineDiffView HEAD^! moved.txt
  assert_equal(['r1', 'r2', 'r3', 'r4', 'r5', 'R5'], getline(1, '$'))
enddef

def TestCompletesRevisionsAndFiles()
  const all = getcompletion('InlineDiffView ', 'cmdline')
  assert_true(index(all, 'HEAD') >= 0 && index(all, 'a.py') >= 0, string(all))
  assert_equal(['a.py'], getcompletion('InlineDiffView HEAD -- a.', 'cmdline'))
enddef

SetUpRepo()
TestOpensOneTabPerPath()
TestSyntaxFromEachSide()
TestHunkJumpAndOpen()
TestCloseWithQ()
TestMissingSides()
TestEmptyLinesHoldASpace()
TestPaddingHiddenFromTrailingSpaceMatch()
TestPairsHeaderAndSource()
TestWrapIndentedPastGutter()
TestOpenKeepsScreenRow()
TestRevisionSeparatorAndRefresh()
TestRevisionRanges()
TestOpenRevisionSide()
TestArgumentErrorsOpenNothing()
TestCompletesRevisionsAndFiles()
TestFollowsRenames()

cd /
delete(repo, 'rf')
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
