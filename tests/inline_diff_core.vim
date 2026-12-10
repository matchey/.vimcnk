vim9script
# Unit tests for the pure inline diff core.
#   vim -Nu NONE -i NONE -n -es -S tests/inline_diff_core.vim

import '../scripts/inline_diff/core.vim' as core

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
TestNextHunk()
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
