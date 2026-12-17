" Filetype plugin for Solidify (.sld)
if exists('b:did_ftplugin')
  finish
endif
let b:did_ftplugin = 1

setlocal commentstring=#\ %s
setlocal tabstop=4
setlocal softtabstop=4
setlocal shiftwidth=4
setlocal expandtab

compiler sld

let b:undo_ftplugin = 'setlocal commentstring< tabstop< softtabstop< shiftwidth< expandtab<'
