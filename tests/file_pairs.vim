vim9script
# Tests for scripts/file_pairs.vim.
#   vim -Nu NONE -i NONE -n -es -S tests/file_pairs.vim

set nocompatible hidden

import '../scripts/file_pairs.vim' as pairs

# Headers pair with sources of the same name across directories, header first,
# at the position of the first of the two.
def TestPairsHeaderAndSourceByName()
  assert_equal([['inc/a.h', 'src/a.cpp'], ['b.txt']],
    pairs.Group(['src/a.cpp', 'b.txt', 'inc/a.h'], false))
  assert_equal([['a.hpp', 'a.cc'], ['b.h', 'b.c']],
    pairs.Group(['a.hpp', 'b.c', 'a.cc', 'b.h'], false))
enddef

# Ambiguous or one-sided names are not paired.
def TestUnpairedNamesStayAlone()
  assert_equal([['x/a.h'], ['y/a.h'], ['a.cpp'], ['b.h'], ['c.cpp'], ['c.cc']],
    pairs.Group(['x/a.h', 'y/a.h', 'a.cpp', 'b.h', 'c.cpp', 'c.cc'], false))
  assert_equal([], pairs.Group([], false))
enddef

# With pair_rest, the other files pair in order; an odd one stays alone.
def TestPairRestByPosition()
  assert_equal([['a.txt', 'b.txt'], ['m.h', 'm.cpp'], ['c.txt']],
    pairs.Group(['a.txt', 'm.cpp', 'b.txt', 'm.h', 'c.txt'], true))
enddef

def TabLayout(): list<list<string>>
  return range(1, tabpagenr('$'))
    ->mapnew((_, t) => tabpagebuflist(t)->mapnew((_, b) => fnamemodify(bufname(b), ':t')))
enddef

def TestTabPairsOpensArgumentGroups()
  const dir = tempname()
  mkdir(dir, 'p')
  execute 'cd ' .. fnameescape(dir)
  execute 'args a.txt m.cpp b.txt m.h c.txt'
  TabPairs
  assert_equal([['a.txt', 'b.txt'], ['m.h', 'm.cpp'], ['c.txt']], TabLayout())
  assert_equal([1, 1], [tabpagenr(), winnr()])
  cd /
  delete(dir, 'rf')
enddef

TestPairsHeaderAndSourceByName()
TestUnpairedNamesStayAlone()
TestPairRestByPosition()
TestTabPairsOpensArgumentGroups()

if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
