vim9script
# Unit tests for the pure inline diff core.
#   vim -Nu NONE -i NONE -n -es -S tests/inline_diff_core.vim

import '../scripts/inline_diff/core.vim' as core

# --- PadVirt ---

def TestPadVirt()
  const virt = [
    {lnum: 1, align: 'above', text: '-ab'},
    {lnum: 1, align: 'above', text: "-\u3042"},
    {lnum: 2, align: 'below', text: '-abcdef'},
  ]
  assert_equal([
    {lnum: 1, align: 'above', text: '-ab   '},
    {lnum: 1, align: 'above', text: "-\u3042   "},
    {lnum: 2, align: 'below', text: '-abcdef'},
  ], core.PadVirt(virt, 6))
  # Unknown width (buffer not in a window): unchanged.
  assert_equal(virt, core.PadVirt(virt, 0))
enddef

# --- HunksFromIndices ---

def Hunks(old: list<string>, new: list<string>): list<dict<any>>
  return core.HunksFromIndices(old, new, diff(old, new, {output: 'indices'}))
enddef

def Ranges(hunks: list<dict<any>>): list<list<number>>
  return hunks->mapnew((_, h) => [h.old_start, h.old_count, h.new_start, h.new_count])
enddef

def TestHunksChange()
  assert_equal([{
    old_start: 2, old_count: 2, new_start: 2, new_count: 3,
    removed: ['two', 'three'], added: ['TWO', 'THREE', 'FOUR'],
  }], Hunks(['one', 'two', 'three', 'five'], ['one', 'TWO', 'THREE', 'FOUR', 'five']))
enddef

def TestHunksAnchors()
  # Pure insertion: old_start is the old line it follows.
  assert_equal([[1, 0, 2, 1]], Ranges(Hunks(['a', 'c'], ['a', 'b', 'c'])))
  # Pure deletion: new_start is the new line it follows.
  assert_equal([[2, 1, 1, 0]], Ranges(Hunks(['a', 'b', 'c'], ['a', 'c'])))
  # Deletion at the top: new_start 0.
  assert_equal([[1, 1, 0, 0]], Ranges(Hunks(['x', 'a'], ['a'])))
enddef

def TestHunksAtTopHaveEmptyOtherSide()
  assert_equal([{old_start: 0, old_count: 0, new_start: 1, new_count: 1,
    removed: [], added: ['x']}], Hunks(['a'], ['x', 'a']))
  assert_equal([{old_start: 1, old_count: 1, new_start: 0, new_count: 0,
    removed: ['x'], added: []}], Hunks(['x', 'a'], ['a']))
enddef

def TestHunksMissingBaseIsAllAdded()
  assert_equal([{old_start: 0, old_count: 0, new_start: 1, new_count: 2,
    removed: [], added: ['x', 'y']}], Hunks([], ['x', 'y']))
enddef

# The cursor on an empty line is drawn before start-of-line virtual text.
def TestDisplayLinesFillEmptyLines()
TestPadLinesByKind()
  assert_equal(['a', ' ', '  ', ' '], core.DisplayLines(['a', '', '  ', '']))
enddef

def TestPadLinesByKind()
  const rows = ['same', 'same', 'add', 'delete', 'add']->mapnew((_, k) => ({kind: k}))
  assert_equal({same: [2], delete: [4]}, core.PadLines(['a', '', 'b', '', 'c'], rows))
  assert_equal({}, core.PadLines(['a'], [{kind: 'same'}]))
enddef

def TestHunksIdentical()
  assert_equal([], Hunks(['a'], ['a']))
enddef

# --- Tokenize / WordDiff ---

def TestTokenize()
  assert_equal(['foo_1', '(', 'a', ',', '  ', 'b', ')'],
    core.Tokenize('foo_1(a,  b)'))
  assert_equal(['日', '本', ' ', 'x'], core.Tokenize('日本 x'))
  assert_equal([], core.Tokenize(''))
enddef

def TestWordDiffReplace()
  # 'foo(a, b)' -> 'foo(a, c)': only 'c' (byte col 8) changes.
  assert_equal({old: [{col: 8, len: 1}], new: [{col: 8, len: 1}]},
    core.WordDiff('foo(a, b)', 'foo(a, c)'))
enddef

def TestWordDiffInsertMergesAdjacentTokens()
  assert_equal({old: [], new: [{col: 4, len: 4}]},
    core.WordDiff('a b', 'a b c d'))
enddef

def TestWordDiffDelete()
  assert_equal({old: [{col: 2, len: 2}], new: []},
    core.WordDiff('a b', 'a'))
enddef

def TestWordDiffIdentical()
  assert_equal({old: [], new: []}, core.WordDiff('same', 'same'))
enddef

def TestWordDiffMultibyteByteColumns()
  # '日' is 3 bytes; the changed char starts at byte col 4.
  assert_equal({old: [{col: 4, len: 3}], new: [{col: 4, len: 3}]},
    core.WordDiff('日本', '日米'))
enddef

# --- BuildView ---

const opts = {tabstop: 8}

def TestBuildViewChange()
  const view = core.BuildView([{
    old_start: 2, old_count: 1, new_start: 2, new_count: 2,
    removed: ["\tx = 1"], added: ["\tx = 2", 'y'],
  }], opts)
  assert_equal([{lnum: 2, align: 'above', text: '-        x = 1'}], view.virt)
  assert_equal([{lnum: 2, kind: 'change'}, {lnum: 3, kind: 'change'}],
    view.signs)
  assert_equal([{lnum: 2, col: 6, len: 1}], view.words)
  assert_equal([2], view.hunk_starts)
enddef

def TestBuildViewAdd()
  const view = core.BuildView([{
    old_start: 0, old_count: 0, new_start: 1, new_count: 1,
    removed: [], added: ['new'],
  }], opts)
  assert_equal([], view.virt)
  assert_equal([{lnum: 1, kind: 'add'}], view.signs)
  assert_equal([], view.words)
enddef

def TestBuildViewDeleteAtTop()
  const view = core.BuildView([{
    old_start: 1, old_count: 2, new_start: 0, new_count: 0,
    removed: ['a', 'b'], added: [],
  }], opts)
  assert_equal([{lnum: 1, align: 'above', text: '-a'},
    {lnum: 1, align: 'above', text: '-b'}], view.virt)
  assert_equal([{lnum: 1, kind: 'delete_top'}], view.signs)
  assert_equal([1], view.hunk_starts)
enddef

def TestBuildViewDeleteBelow()
  const view = core.BuildView([{
    old_start: 5, old_count: 1, new_start: 4, new_count: 0,
    removed: ["gone\r"], added: [],
  }], opts)
  assert_equal([{lnum: 4, align: 'below', text: '-gone'}], view.virt)
  assert_equal([{lnum: 4, kind: 'delete'}], view.signs)
  assert_equal([4], view.hunk_starts)
enddef

def TestExpandTabsUsesDisplayColumns()
  assert_equal('ab      c', core.ExpandTabs("ab\tc", 8))
  assert_equal('日  x', core.ExpandTabs("日\tx", 4))
enddef

# --- BuildUnified ---

def Unified(old: list<string>, new: list<string>): dict<any>
  return core.BuildUnified(old, new, Hunks(old, new))
enddef

def RowList(u: dict<any>): list<list<any>>
  return u.rows->mapnew((_, r) => [r.kind, r.old_lnum, r.new_lnum])
enddef

def TestUnifiedChangeShowsOldThenNew()
  const u = Unified(['a', 'b x', 'c'], ['a', 'b y', 'c'])
  assert_equal(['a', 'b x', 'b y', 'c'], u.lines)
  assert_equal([['same', 1, 1], ['delete', 2, 0], ['add', 0, 2], ['same', 3, 3]],
    RowList(u))
  assert_equal([{lnum: 2, col: 3, len: 1, side: 'old'},
    {lnum: 3, col: 3, len: 1, side: 'new'}], u.words)
  assert_equal([2], u.hunk_starts)
enddef

def TestUnifiedInsertAndDelete()
  const u = Unified(['x', 'a', 'c'], ['a', 'b', 'c', 'd'])
  assert_equal(['x', 'a', 'b', 'c', 'd'], u.lines)
  assert_equal([['delete', 1, 0], ['same', 2, 1], ['add', 0, 2], ['same', 3, 3],
    ['add', 0, 4]], RowList(u))
  assert_equal([], u.words)
  assert_equal([1, 3, 5], u.hunk_starts)
enddef

def TestUnifiedMissingSides()
  assert_equal([['add', 0, 1], ['add', 0, 2]], RowList(Unified([], ['p', 'q'])))
  assert_equal([['delete', 1, 0]], RowList(Unified(['p'], [])))
  assert_equal([['same', 1, 1]], RowList(Unified(['p'], ['p'])))
enddef

def TestSyntaxRuns()
  assert_equal([{col: 1, len: 2, id: 7}, {col: 4, len: 1, id: 9}],
    core.SyntaxRuns([7, 7, 0, 9]))
  assert_equal([], core.SyntaxRuns([0, 0]))
  assert_equal([], core.SyntaxRuns([]))
enddef

# --- ParseArgs ---

def Parse(args: list<string>): dict<any>
  const revs = ['HEAD', 'main', 'both', 'main^', ':0']
  const paths = ['a.txt', 'dir', 'both']
  return core.ParseArgs(args, (s) => index(revs, s) >= 0, (s) => index(paths, s) >= 0)
enddef

def Range(old: string, new: string, paths: list<string>, merge_base = false): dict<any>
  return {old: old, new: new, merge_base: merge_base, paths: paths}
enddef

def TestParseArgs()
  assert_equal(Range('HEAD', '', ['a.txt', 'gone.txt']), Parse(['a.txt', 'gone.txt']))
  assert_equal(Range('main', '', ['a.txt']), Parse(['main', 'a.txt']))
  assert_equal(Range('main', '', ['main']), Parse(['main', '--', 'main']))
  assert_equal(Range('HEAD', '', ['both']), Parse(['--', 'both']))
  # A deleted file that is not a revision is still a path.
  assert_equal(Range('HEAD', '', ['gone.txt']), Parse(['gone.txt']))
  assert_equal(Range(':0', '', ['a.txt']), Parse([':0', 'a.txt']))
enddef

# The forms of `git diff` that compare two revisions; '' is the work tree.
def TestParseArgsRanges()
  assert_equal(Range('main', 'HEAD', ['a.txt']), Parse(['main', 'HEAD', 'a.txt']))
  assert_equal(Range('main', 'HEAD', ['a.txt']), Parse(['main..HEAD', '--', 'a.txt']))
  assert_equal(Range('main', 'HEAD', ['a.txt']), Parse(['main..', 'a.txt']))
  assert_equal(Range('HEAD', 'main', ['a.txt']), Parse(['..main', 'a.txt']))
  assert_equal(Range('main', 'HEAD', ['a.txt'], true), Parse(['main...', 'a.txt']))
  assert_equal(Range('main^', 'main', ['a.txt']), Parse(['main^!', 'a.txt']))
  assert_equal(Range('HEAD', ':0', ['a.txt']), Parse(['--cached', 'a.txt']))
  assert_equal(Range('main', ':0', ['a.txt']), Parse(['--staged', 'main', '--', 'a.txt']))
enddef

def TestParseArgsErrors()
  assert_match('ambiguous', Parse(['both', 'a.txt']).error)
  assert_match('no path', Parse(['main']).error)
  assert_match('no path', Parse([]).error)
  assert_match('no path', Parse(['main', '--']).error)
  assert_match('too many revisions', Parse(['main', 'HEAD', 'main', '--', 'a.txt']).error)
  assert_match('too many revisions', Parse(['main..HEAD', 'main', '--', 'a.txt']).error)
  assert_match('too many revisions', Parse(['--cached', 'main', 'HEAD', '--', 'a.txt']).error)
  assert_match('unknown revision: nosuch', Parse(['nosuch', '--', 'a.txt']).error)
  assert_match('unknown revision: nosuch', Parse(['main..nosuch', '--', 'a.txt']).error)
enddef

def TestRangeLabel()
  assert_equal('HEAD', core.RangeLabel(Range('HEAD', '', [])))
  assert_equal('main..HEAD', core.RangeLabel(Range('main', 'HEAD', [])))
  assert_equal('main...HEAD', core.RangeLabel(Range('main', 'HEAD', [], true)))
enddef

def TestBlobSpec()
  assert_equal('main:d/a.txt', core.BlobSpec('main', 'd/a.txt'))
  assert_equal(':0:d/a.txt', core.BlobSpec(':0', 'd/a.txt'))
enddef

# --- Renames ---

# `git diff` arguments listing the range's changes; [] when git cannot.
def TestRenameArgs()
  const R = (old: string, new: string) => core.RenameArgs(Range(old, new, []))
  assert_equal(['diff', 'HEAD'], R('HEAD', ''))
  assert_equal(['diff'], R(':0', ''))
  assert_equal(['diff', '--cached', 'main'], R('main', ':0'))
  assert_equal(['diff', 'main', 'HEAD'], R('main', 'HEAD'))
  assert_equal([], R(':0', 'HEAD'))
enddef

# Quoted names (special characters) are not followed.
def TestParseRenames()
  assert_equal({'d/new.txt': 'old.txt', 'b': 'a'}, core.ParseRenames([
    "M\tkept.txt", "R087\told.txt\td/new.txt", "R100\ta\tb", "D\tgone.txt",
    "R090\t\"q\\tx\"\tplain"]))
enddef

# --- NextHunk ---

def TestNextHunk()
  const starts = [3, 10, 20]
  assert_equal(10, core.NextHunk(starts, 3, 1, 1))
  assert_equal(20, core.NextHunk(starts, 3, 1, 2))
  assert_equal(20, core.NextHunk(starts, 3, 1, 5))
  assert_equal(0, core.NextHunk(starts, 20, 1, 1))
  assert_equal(10, core.NextHunk(starts, 15, -1, 1))
  assert_equal(3, core.NextHunk(starts, 15, -1, 9))
  assert_equal(0, core.NextHunk(starts, 3, -1, 1))
  assert_equal(0, core.NextHunk([], 1, 1, 1))
enddef

def TestHunkPosition()
  const starts = [3, 10, 20]
  assert_equal('', core.HunkPosition([], 1))
  assert_equal('[0/3]', core.HunkPosition(starts, 2))
  assert_equal('[1/3]', core.HunkPosition(starts, 3))
  assert_equal('[2/3]', core.HunkPosition(starts, 19))
  assert_equal('[3/3]', core.HunkPosition(starts, 99))
enddef

TestHunksChange()
TestHunksAnchors()
TestHunksAtTopHaveEmptyOtherSide()
TestHunksMissingBaseIsAllAdded()
TestHunksIdentical()
TestTokenize()
TestWordDiffReplace()
TestWordDiffInsertMergesAdjacentTokens()
TestWordDiffDelete()
TestWordDiffIdentical()
TestWordDiffMultibyteByteColumns()
TestBuildViewChange()
TestBuildViewAdd()
TestBuildViewDeleteAtTop()
TestBuildViewDeleteBelow()
TestExpandTabsUsesDisplayColumns()
TestUnifiedChangeShowsOldThenNew()
TestUnifiedInsertAndDelete()
TestUnifiedMissingSides()
TestSyntaxRuns()
TestPadVirt()
TestDisplayLinesFillEmptyLines()
TestParseArgs()
TestParseArgsRanges()
TestParseArgsErrors()
TestRangeLabel()
TestBlobSpec()
TestRenameArgs()
TestParseRenames()
TestNextHunk()
TestHunkPosition()
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
