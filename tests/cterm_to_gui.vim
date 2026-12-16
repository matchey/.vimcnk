vim9script
# Tests for mirroring cterm highlights into gui ones.
#   vim -Nu NONE -i NONE -n -es -S tests/cterm_to_gui.vim

import '../scripts/cterm_to_gui.vim' as c2g

def TestCtermToHex()
  assert_equal('#000000', c2g.CtermToHex('0'))
  assert_equal('#ffffff', c2g.CtermToHex('15'))
  assert_equal('#000000', c2g.CtermToHex('16'))
  assert_equal('#5f5f5f', c2g.CtermToHex('59'))
  assert_equal('#afaf87', c2g.CtermToHex('144'))
  assert_equal('#ffffff', c2g.CtermToHex('231'))
  assert_equal('#080808', c2g.CtermToHex('232'))
  assert_equal('#eeeeee', c2g.CtermToHex('255'))
  # Special values are valid gui values as they are.
  assert_equal('bg', c2g.CtermToHex('bg'))
enddef

def TestGuiFromCtermCopiesColoursAndClearsTheRest()
  assert_equal(
    {name: 'String', guifg: '#afaf87', guibg: 'NONE', guisp: 'NONE', gui: {}},
    c2g.GuiFromCterm({name: 'String', ctermfg: '144', guifg: '#E6DB74', gui: {italic: true}}))
enddef

def TestGuiFromCtermCopiesAttributesAndUnderlineColour()
  assert_equal(
    {name: 'CursorLine', guifg: 'NONE', guibg: '#262626', guisp: '#5fd7ff',
      gui: {underline: true}},
    c2g.GuiFromCterm({name: 'CursorLine', ctermbg: '235', ctermul: '81',
      cterm: {underline: true}, guibg: 'Grey90'}))
enddef

def TestGuiFromCtermLeavesGroupsWithoutCterm()
  assert_equal({}, c2g.GuiFromCterm({name: 'iCursor', guifg: '#000000', guibg: '#F8F8F0'}))
  assert_equal({}, c2g.GuiFromCterm({name: 'Link', linksto: 'String'}))
  assert_equal({}, c2g.GuiFromCterm({name: 'Gone', cleared: true}))
enddef

def TestGuiFromCtermSkipsGroupsDesignedForTruecolour()
  assert_equal({}, c2g.GuiFromCterm({name: 'InlineDiffAdd', ctermbg: '22', guibg: '#3a4630'}))
enddef

def TestSyncOnlyWithTermguicolors()
  highlight C2gTest ctermfg=144 guifg=#E6DB74
  set notermguicolors
  c2g.Sync()
  assert_equal('#E6DB74', hlget('C2gTest')[0].guifg)
  set termguicolors
  c2g.Sync()
  assert_equal('#afaf87', hlget('C2gTest')[0].guifg)
  set notermguicolors
enddef

def TestColorSchemeResyncs()
  set termguicolors
  highlight C2gTest ctermfg=59 guifg=#7E8E91
  doautocmd ColorScheme
  assert_equal('#5f5f5f', hlget('C2gTest')[0].guifg)
  set notermguicolors
enddef

TestCtermToHex()
TestGuiFromCtermCopiesColoursAndClearsTheRest()
TestGuiFromCtermCopiesAttributesAndUnderlineColour()
TestGuiFromCtermLeavesGroupsWithoutCterm()
TestGuiFromCtermSkipsGroupsDesignedForTruecolour()
TestSyncOnlyWithTermguicolors()
TestColorSchemeResyncs()
if !empty(v:errors)
  for e in v:errors
    echomsg e
  endfor
  cquit
endif
qa!
