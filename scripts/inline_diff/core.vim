vim9script
# Pure computation for the inline diff view: diff parsing, word-level diff,
# and building the display model. No buffer, option, or process access.

const HUNK_HEADER = '^@@ -\(\d\+\)\%(,\(\d\+\)\)\= +\(\d\+\)\%(,\(\d\+\)\)\= @@'
# Identifier runs, whitespace runs, or any other single character
# (each multibyte character is its own token).
const TOKEN = '[[:alnum:]_]\+\|\s\+\|.'

def Count(s: string): number
  return s == '' ? 1 : str2nr(s)
enddef

# Parse `git diff -U0` output into hunks. Body lines are consumed by the
# header counts so that content such as '--- x' is not taken for a header.
export def ParseUnifiedDiff(lines: list<string>): list<dict<any>>
  var hunks: list<dict<any>> = []
  var old_left = 0
  var new_left = 0
  for line in lines
    const m = matchlist(line, HUNK_HEADER)
    if !empty(m)
      hunks->add({
        old_start: str2nr(m[1]), old_count: Count(m[2]),
        new_start: str2nr(m[3]), new_count: Count(m[4]),
        removed: [], added: [],
      })
      old_left = hunks[-1].old_count
      new_left = hunks[-1].new_count
    elseif line[0] == '-' && old_left > 0
      hunks[-1].removed->add(line[1 :])
      old_left -= 1
    elseif line[0] == '+' && new_left > 0
      hunks[-1].added->add(line[1 :])
      new_left -= 1
    endif
  endfor
  return hunks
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

# Byte ranges ({col, len}, col is 1-based) covering tokens flagged as changed;
# adjacent changed tokens are merged.
def Ranges(tokens: list<string>, changed: list<bool>): list<dict<number>>
  var ranges: list<dict<number>> = []
  var col = 1
  var prev = false
  for i in range(len(tokens))
    const n = strlen(tokens[i])
    if changed[i]
      if prev
        ranges[-1].len += n
      else
        ranges->add({col: col, len: n})
      endif
    endif
    prev = changed[i]
    col += n
  endfor
  return ranges
enddef

# Token-level LCS diff. Returns {old: ranges, new: ranges}, or {} when either
# side has more than max_tokens tokens (quadratic cost guard).
export def WordDiff(old: string, new: string, max_tokens: number): dict<any>
  const a = Tokenize(old)
  const b = Tokenize(new)
  if len(a) > max_tokens || len(b) > max_tokens
    return {}
  endif
  const n = len(a)
  const m = len(b)
  # lcs[i][j]: LCS length of a[i :] and b[j :]
  var lcs = range(n + 1)->map((_, _) => repeat([0], m + 1))
  for i in reverse(range(n))
    for j in reverse(range(m))
      lcs[i][j] = a[i] ==# b[j] ? lcs[i + 1][j + 1] + 1
        : max([lcs[i + 1][j], lcs[i][j + 1]])
    endfor
  endfor
  var a_changed = repeat([true], n)
  var b_changed = repeat([true], m)
  var i = 0
  var j = 0
  while i < n && j < m
    if a[i] ==# b[j]
      a_changed[i] = false
      b_changed[j] = false
      i += 1
      j += 1
    elseif lcs[i + 1][j] >= lcs[i][j + 1]
      i += 1
    else
      j += 1
    endif
  endwhile
  return {old: Ranges(a, a_changed), new: Ranges(b, b_changed)}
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
    const diff = WordDiff(h.removed[k], h.added[k], opts.max_tokens)
    if empty(diff)
      continue
    endif
    words->extend(diff.new->mapnew((_, r) => ({lnum: h.new_start + k, col: r.col, len: r.len})))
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
# opts: {tabstop, max_tokens}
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

# Hunks for a file absent from the base revision: every line is added.
export def AllAddedHunks(lines: list<string>): list<dict<any>>
  if empty(lines)
    return []
  endif
  return [{old_start: 0, old_count: 0, new_start: 1, new_count: len(lines),
    removed: [], added: copy(lines)}]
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
