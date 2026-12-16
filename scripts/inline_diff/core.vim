vim9script
# Pure computation for the inline diff views: hunks, word-level diff,
# display models, and argument parsing. No buffer, option, or process access.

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

# Pad deleted lines to `width` display cells. Virtual text is coloured only
# as far as its text reaches, and the rest of the row would take the next
# line's colour. Longer lines and width 0 (unknown) are left as they are.
export def PadVirt(virt: list<dict<any>>, width: number): list<dict<any>>
  return virt->mapnew((_, v) => extend(copy(v),
    {text: v.text .. repeat(' ', width - strdisplaywidth(v.text))}))
enddef

# View buffer text: Vim draws the cursor on an empty line before
# start-of-line virtual text (the gutter), so empty lines hold one space.
export def DisplayLines(lines: list<string>): list<string>
  return lines->mapnew((_, l) => l == '' ? ' ' : l)
enddef

# Line numbers of the padded (originally empty) lines, grouped by row kind.
export def PadLines(lines: list<string>, rows: list<dict<any>>): dict<list<number>>
  var pads: dict<list<number>> = {}
  for i in range(len(lines))->filter((_, i) => lines[i] == '')
    pads->extend({[rows[i].kind]: get(pads, rows[i].kind, []) + [i + 1]})
  endfor
  return pads
enddef

# 0-based index of the first line a hunk side covers.
def FirstIndex(start: number, count: number): number
  return count == 0 ? start : start - 1
enddef

# Whole-file unified model for the view-only buffer:
#   lines:       old and new text, removed lines before their replacement
#   rows:        per line {kind: same/add/delete, old_lnum, new_lnum} (0 = none)
#   words:       changed byte ranges {lnum, col, len, side: old/new}
#   hunk_starts: first row of each hunk, ascending
export def BuildUnified(old: list<string>, new: list<string>,
    hunks: list<dict<any>>): dict<any>
  var u = {lines: [], rows: [], words: [], hunk_starts: []}
  var oi = 0
  var ni = 0
  for h in hunks + [{old_start: len(old) + 1, old_count: 1, removed: [], added: []}]
    const until = FirstIndex(h.old_start, h.old_count)
    while oi < until
      u.lines->add(old[oi])
      u.rows->add({kind: 'same', old_lnum: oi + 1, new_lnum: ni + 1})
      oi += 1
      ni += 1
    endwhile
    if empty(h.removed) && empty(h.added)
      break
    endif
    u.hunk_starts->add(len(u.rows) + 1)
    const first_removed = len(u.rows) + 1
    for line in h.removed
      u.lines->add(line)
      oi += 1
      u.rows->add({kind: 'delete', old_lnum: oi, new_lnum: 0})
    endfor
    const first_added = len(u.rows) + 1
    for line in h.added
      u.lines->add(line)
      ni += 1
      u.rows->add({kind: 'add', old_lnum: 0, new_lnum: ni})
    endfor
    for k in range(min([len(h.removed), len(h.added)]))
      const w = WordDiff(h.removed[k], h.added[k])
      u.words->extend(w.old->mapnew((_, r) => ({lnum: first_removed + k, col: r.col, len: r.len, side: 'old'})))
      u.words->extend(w.new->mapnew((_, r) => ({lnum: first_added + k, col: r.col, len: r.len, side: 'new'})))
    endfor
  endfor
  return u
enddef

# Merge per-byte syntax IDs into runs {col, len, id}; ID 0 (none) is skipped.
export def SyntaxRuns(ids: list<number>): list<dict<number>>
  var runs: list<dict<number>> = []
  for k in range(len(ids))
    if ids[k] == 0
      continue
    endif
    if !empty(runs) && runs[-1].id == ids[k] && runs[-1].col + runs[-1].len == k + 1
      runs[-1].len += 1
    else
      runs->add({col: k + 1, len: 1, id: ids[k]})
    endif
  endfor
  return runs
enddef

const CACHED_FLAG = '^--\%(cached\|staged\)$'

# Parse `[--cached] [REV [REV] | A..B | A...B | C^!] [--] path...` like git
# diff. Without `--`, leading arguments are revisions while is_rev() accepts
# them; is_path() detects ambiguity. Returns {old, new, merge_base, paths}
# (new '' is the work tree, ':0' the index) or {error}.
export def ParseArgs(args: list<string>, Is_rev: func(string): bool,
    Is_path: func(string): bool): dict<any>
  const sep = index(args, '--')
  const head = sep >= 0 ? args->slice(0, sep) : args
  const cached = head->copy()->filter((_, a) => a =~ CACHED_FLAG)
  var words = head->copy()->filter((_, a) => a !~ CACHED_FLAG)
  var revs: list<dict<any>> = []
  var paths: list<string>
  if sep >= 0
    for word in words
      const parsed = ParseRev(word, Is_rev)
      if has_key(parsed, 'error')
        return parsed
      endif
      revs->add(parsed)
    endfor
    paths = args->slice(sep + 1)
  else
    # Like git, leading arguments are revisions while they parse as one.
    while !empty(words) && len(revs) < 2
      const parsed = ParseRev(words[0], Is_rev)
      if has_key(parsed, 'error')
        break
      endif
      if Is_path(words[0])
        return {error: 'ambiguous argument ' .. words[0] .. ': use -- to separate paths'}
      endif
      revs->add(parsed)
      words = words->slice(1)
    endwhile
    paths = words
  endif
  const range = Combine(revs, !empty(cached))
  if has_key(range, 'error')
    return range
  endif
  if empty(paths)
    return {error: 'no path given'}
  endif
  return range->extendnew({paths: paths})
enddef

# One revision argument: {old, new, merge_base} for a range form (`A..B`,
# `A...B`, `C^!`), {old} for a single revision, or {error}.
def ParseRev(word: string, Is_rev: func(string): bool): dict<any>
  var rev: dict<any>
  const m = matchlist(word, '^\(.\{-}\)\(\.\.\.\=\)\(.*\)$')
  if word =~ '\^!$'
    rev = {old: word[: -3] .. '^', new: word[: -3], merge_base: false}
  elseif !empty(m) && word !~ '^:'
    rev = {old: empty(m[1]) ? 'HEAD' : m[1], new: empty(m[3]) ? 'HEAD' : m[3],
      merge_base: m[2] == '...'}
  else
    rev = {old: word}
  endif
  for name in [rev.old] + (has_key(rev, 'new') ? [rev.new] : [])
    if !Is_rev(name)
      return {error: 'unknown revision: ' .. name}
    endif
  endfor
  return rev
enddef

def Combine(revs: list<dict<any>>, cached: bool): dict<any>
  const too_many = {error: 'too many revisions'}
  if empty(revs)
    return {old: 'HEAD', new: cached ? ':0' : '', merge_base: false}
  elseif len(revs) == 1 && has_key(revs[0], 'new')
    return cached ? too_many : revs[0]
  elseif len(revs) == 1
    return {old: revs[0].old, new: cached ? ':0' : '', merge_base: false}
  elseif len(revs) == 2 && !cached && !has_key(revs[0], 'new') && !has_key(revs[1], 'new')
    return {old: revs[0].old, new: revs[1].old, merge_base: false}
  endif
  return too_many
enddef

# Name of a parsed range for buffer names: the old revision alone when the new
# side is the work tree.
export def RangeLabel(range: dict<any>): string
  return empty(range.new) ? range.old
    : range.old .. (range.merge_base ? '...' : '..') .. range.new
enddef

# Object name of path at rev for `git cat-file` (':0' is the index).
export def BlobSpec(rev: string, path: string): string
  return rev == ':0' ? ':0:' .. path : rev .. ':' .. path
enddef

# `git diff` arguments listing the changes of a parsed range, for rename
# detection; [] when git has no such form (index against a revision).
export def RenameArgs(range: dict<any>): list<string>
  if range.old == ':0'
    return empty(range.new) ? ['diff'] : []
  elseif range.new == ':0'
    return ['diff', '--cached', range.old]
  endif
  return ['diff', range.old] + (empty(range.new) ? [] : [range.new])
enddef

# New path -> old path for the renames in `git diff --name-status` lines
# (core.quotePath off). Quoted names are skipped.
export def ParseRenames(lines: list<string>): dict<string>
  var renames: dict<string> = {}
  for fields in lines->mapnew((_, l) => split(l, "\t", true))
    if len(fields) == 3 && fields[0] =~ '^R' && fields[1] !~ '^"' && fields[2] !~ '^"'
      renames[fields[2]] = fields[1]
    endif
  endfor
  return renames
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

# "[x/n]" where x counts the hunks starting at or above lnum, like the
# search count; empty when there are no hunks.
export def HunkPosition(starts: list<number>, lnum: number): string
  if empty(starts)
    return ''
  endif
  const x = starts->copy()->filter((_, s) => s <= lnum)->len()
  return printf('[%d/%d]', x, len(starts))
enddef
