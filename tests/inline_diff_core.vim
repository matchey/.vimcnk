vim9script
# Unit tests for the pure inline diff core.
#   vim -Nu NONE -i NONE -n -es -S tests/inline_diff_core.vim

import '../scripts/inline_diff/core.vim' as core

# --- ParseUnifiedDiff ---

def TestParseChange()
  const hunks = core.ParseUnifiedDiff([
    'diff --git a/x b/x',
    '--- a/x',
    '+++ b/x',
    '@@ -2,2 +2,3 @@ context',
    '-old two',
    '-old three',
    '+new two',
    '+new three',
    '+new four',
  ])
  assert_equal([{
    old_start: 2, old_count: 2, new_start: 2, new_count: 3,
    removed: ['old two', 'old three'],
    added: ['new two', 'new three', 'new four'],
  }], hunks)
enddef

def TestParseOmittedCountsAndMultipleHunks()
  const hunks = core.ParseUnifiedDiff([
    '@@ -1 +1 @@',
    '-a',
    '+b',
    '@@ -5,0 +6 @@',
    '+added',
    '@@ -9,2 +9,0 @@',
    '-gone1',
    '-gone2',
  ])
  assert_equal(3, len(hunks))
  assert_equal([1, 1, 1, 1], [hunks[0].old_start, hunks[0].old_count,
    hunks[0].new_start, hunks[0].new_count])
  assert_equal([[], ['added']], [hunks[1].removed, hunks[1].added])
  assert_equal([0, 9], [hunks[2].new_count, hunks[2].new_start])
  assert_equal(['gone1', 'gone2'], hunks[2].removed)
enddef

def TestParseContentLooksLikeHeader()
  # Lines are consumed by hunk counts, so content starting with '--' or '++'
  # is not mistaken for a file header.
  const hunks = core.ParseUnifiedDiff([
    '@@ -1 +1 @@',
    '--- x',
    '+++ y',
  ])
  assert_equal(['-- x'], hunks[0].removed)
  assert_equal(['++ y'], hunks[0].added)
enddef

def TestParseNoNewlineMarker()
  const hunks = core.ParseUnifiedDiff([
    '@@ -3 +3 @@',
    '-last',
    '\ No newline at end of file',
    '+last!',
  ])
  assert_equal(['last'], hunks[0].removed)
  assert_equal(['last!'], hunks[0].added)
enddef

def TestParseEmpty()
  assert_equal([], core.ParseUnifiedDiff([]))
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
    core.WordDiff('foo(a, b)', 'foo(a, c)', 100))
enddef

def TestWordDiffInsertMergesAdjacentTokens()
  assert_equal({old: [], new: [{col: 4, len: 4}]},
    core.WordDiff('a b', 'a b c d', 100))
enddef

def TestWordDiffDelete()
  assert_equal({old: [{col: 2, len: 2}], new: []},
    core.WordDiff('a b', 'a', 100))
enddef

def TestWordDiffIdentical()
  assert_equal({old: [], new: []}, core.WordDiff('same', 'same', 100))
enddef

def TestWordDiffMultibyteByteColumns()
  # '日' is 3 bytes; the changed char starts at byte col 4.
  assert_equal({old: [{col: 4, len: 3}], new: [{col: 4, len: 3}]},
    core.WordDiff('日本', '日米', 100))
enddef

def TestWordDiffOverLimit()
  assert_equal({}, core.WordDiff('a b c', 'a b d', 3))
enddef

# --- BuildView ---

const opts = {tabstop: 8, max_tokens: 100}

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

def TestBuildViewChangeOverLimitHasNoWords()
  const view = core.BuildView([{
    old_start: 1, old_count: 1, new_start: 1, new_count: 1,
    removed: ['a b c'], added: ['a b d'],
  }], {tabstop: 8, max_tokens: 2})
  assert_equal([], view.words)
  assert_equal([{lnum: 1, kind: 'change'}], view.signs)
enddef

def TestBuildViewAllAdded()
  const view = core.BuildView(core.AllAddedHunks(['x', 'y']), opts)
  assert_equal([{lnum: 1, kind: 'add'}, {lnum: 2, kind: 'add'}], view.signs)
  assert_equal([1], view.hunk_starts)
  assert_equal([], core.AllAddedHunks([]))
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

TestParseChange()
TestParseOmittedCountsAndMultipleHunks()
TestParseContentLooksLikeHeader()
TestParseNoNewlineMarker()
TestParseEmpty()
TestTokenize()
TestWordDiffReplace()
TestWordDiffInsertMergesAdjacentTokens()
TestWordDiffDelete()
TestWordDiffIdentical()
TestWordDiffMultibyteByteColumns()
TestWordDiffOverLimit()
TestBuildViewChange()
TestBuildViewAdd()
TestBuildViewDeleteAtTop()
TestBuildViewDeleteBelow()
TestBuildViewChangeOverLimitHasNoWords()
TestBuildViewAllAdded()
TestExpandTabsUsesDisplayColumns()
TestNextHunk()
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
