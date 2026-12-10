vim9script
# Pure computation for the inline diff view: diff parsing, word-level diff,
# and building the display model. No buffer, option, or process access.

# Identifier runs, whitespace runs, or any other single character
# (each multibyte character is its own token).
const TOKEN = '[[:alnum:]_]\+\|\s\+\|.'

# Convert diff(old, new, {output: 'indices'}) to hunks with 1-based line
# numbers in unified-diff convention: a side with count 0 starts at the line
# the change follows (0 = before the first line).
export def HunksFromIndices(old: list<string>, new: list<string>,
    indices: list<dict<number>>): list<dict<any>>
  return indices->mapnew((_, d) => ({
    old_start: d.from_count == 0 ? d.from_idx : d.from_idx + 1,
    old_count: d.from_count,
    new_start: d.to_count == 0 ? d.to_idx : d.to_idx + 1,
    new_count: d.to_count,
    # slice() rather than [i : j], where [0 : -1] would be the whole list.
    removed: old->slice(d.from_idx, d.from_idx + d.from_count),
    added: new->slice(d.to_idx, d.to_idx + d.to_count),
  }))
enddef

export def Tokenize(s: string): list<string>
  var tokens: list<string> = []
  var pos = 0
  while pos < strlen(s)
    const [tok, _, end] = matchstrpos(s, TOKEN, pos)
    tokens->add(tok)
    pos = end
  endwhile
  return tokens
enddef

# 1-based byte column of each token, plus one past the end.
def Columns(tokens: list<string>): list<number>
  var cols = [1]
  for t in tokens
    cols->add(cols[-1] + strlen(t))
  endfor
  return cols
enddef

# Token-level diff. Returns {old: ranges, new: ranges}, where a range is
# {col, len} in bytes (col 1-based) covering consecutive changed tokens.
export def WordDiff(old: string, new: string): dict<list<dict<number>>>
  const a = Tokenize(old)
  const b = Tokenize(new)
  const ca = Columns(a)
  const cb = Columns(b)
  var result = {old: [], new: []}
  for d in diff(a, b, {output: 'indices'})
    if d.from_count > 0
      result.old->add({col: ca[d.from_idx], len: ca[d.from_idx + d.from_count] - ca[d.from_idx]})
    endif
    if d.to_count > 0
      result.new->add({col: cb[d.to_idx], len: cb[d.to_idx + d.to_count] - cb[d.to_idx]})
    endif
  endfor
  return result
enddef

# Expand tabs by display column, as virtual text shows tabs literally.
export def ExpandTabs(s: string, tabstop: number): string
  var result = ''
  const parts = split(s, "\t", true)
  for k in range(len(parts))
    if k > 0
      const width = strdisplaywidth(result)
      result ..= repeat(' ', tabstop - width % tabstop)
    endif
    result ..= parts[k]
  endfor
  return result
enddef

def DeletedText(line: string, tabstop: number): string
  return '-' .. ExpandTabs(substitute(line, '\r$', '', ''), tabstop)
enddef

def Virt(lnum: number, align: string, lines: list<string>, tabstop: number): list<dict<any>>
  return lines->mapnew((_, l) => ({lnum: lnum, align: align, text: DeletedText(l, tabstop)}))
enddef

def DeleteView(h: dict<any>, tabstop: number): dict<any>
  # Removed lines follow new line `new_start`; 0 means before the first line.
  const at_top = h.new_start == 0
  const lnum = at_top ? 1 : h.new_start
  return {
    virt: Virt(lnum, at_top ? 'above' : 'below', h.removed, tabstop),
    signs: [{lnum: lnum, kind: at_top ? 'delete_top' : 'delete'}],
    words: [],
    start: lnum,
  }
enddef

def AddChangeView(h: dict<any>, opts: dict<any>): dict<any>
  const kind = empty(h.removed) ? 'add' : 'change'
  var words: list<dict<number>> = []
  for k in range(min([len(h.removed), len(h.added)]))
    words->extend(WordDiff(h.removed[k], h.added[k]).new->mapnew((_, r) => ({lnum: h.new_start + k, col: r.col, len: r.len})))
  endfor
  return {
    virt: Virt(h.new_start, 'above', h.removed, opts.tabstop),
    signs: range(h.new_count)->map((_, k) => ({lnum: h.new_start + k, kind: kind})),
    words: words,
    start: h.new_start,
  }
enddef

# Display model for hunks:
#   virt:        deleted lines as virtual text {lnum, align, text}
#   signs:       per-line markers {lnum, kind}, kind in add/change/delete/delete_top
#   words:       changed byte ranges on new lines {lnum, col, len}
#   hunk_starts: first line of each hunk, ascending
# opts: {tabstop}
export def BuildView(hunks: list<dict<any>>, opts: dict<any>): dict<any>
  var view = {virt: [], signs: [], words: [], hunk_starts: []}
  for h in hunks
    const part = h.new_count == 0 ? DeleteView(h, opts.tabstop) : AddChangeView(h, opts)
    view.virt->extend(part.virt)
    view.signs->extend(part.signs)
    view.words->extend(part.words)
    view.hunk_starts->add(part.start)
  endfor
  return view
enddef

# Line of the count-th hunk start after (dir > 0) or before (dir < 0) lnum.
# Stops at the last available hunk; returns 0 when there is none.
export def NextHunk(starts: list<number>, lnum: number, dir: number, count: number): number
  const candidates = dir > 0
    ? starts->copy()->filter((_, s) => s > lnum)
    : starts->copy()->filter((_, s) => s < lnum)->reverse()
  if empty(candidates)
    return 0
  endif
  return candidates[min([count, len(candidates)]) - 1]
enddef
