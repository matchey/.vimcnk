vim9script
# Group files for side-by-side tabs: a C/C++ header and the source of the same
# name pair up wherever they live (as hcpp finds them in include/ and src/).
#
#   :TabPairs  open the argument list, one group per tab, split vertically
#              (other files pair in order, as `vim -O2` per two files)

const HEADER_EXTS = ['h', 'hpp']
const SOURCE_EXTS = ['c', 'cc', 'cpp']

def Kind(path: string): string
  const ext = fnamemodify(path, ':e')
  return index(HEADER_EXTS, ext) >= 0 ? 'header'
    : index(SOURCE_EXTS, ext) >= 0 ? 'source' : ''
enddef

def Stem(path: string): string
  return fnamemodify(path, ':t:r')
enddef

# Name -> [header, source] for names with exactly one of each.
def NamePairs(paths: list<string>): dict<list<string>>
  var sides: dict<dict<list<string>>> = {}
  for p in paths->copy()->filter((_, p) => Kind(p) != '')
    var s = sides->get(Stem(p), {header: [], source: []})
    s[Kind(p)]->add(p)
    sides[Stem(p)] = s
  endfor
  return sides->filter((_, s) => len(s.header) == 1 && len(s.source) == 1)
    ->mapnew((_, s) => s.header + s.source)
enddef

# Groups in order of their first file: header/source pairs, and the other
# files alone or, with pair_rest, two at a time in order.
export def Group(paths: list<string>, pair_rest: bool): list<list<string>>
  const named = NamePairs(paths)
  var groups: list<list<string>> = []
  var emitted: dict<bool> = {}
  # Index of the group still waiting for its second file.
  var open = -1
  for p in paths
    if Kind(p) != '' && has_key(named, Stem(p))
      if !has_key(emitted, Stem(p))
        groups->add(named[Stem(p)])
        emitted[Stem(p)] = true
      endif
    elseif open >= 0
      groups[open]->add(p)
      open = -1
    else
      groups->add([p])
      open = pair_rest ? len(groups) - 1 : -1
    endif
  endfor
  return groups
enddef

def OpenArgPairs()
  for [i, group] in items(Group(argv(), true))
    execute (i == 0 ? 'edit ' : 'tabedit ') .. fnameescape(group[0])
    for f in group[1 :]
      execute 'rightbelow vsplit ' .. fnameescape(f)
    endfor
  endfor
  tabfirst
  wincmd t
enddef

command! -bar TabPairs OpenArgPairs()
