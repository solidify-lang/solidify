" Filetype detection for Solidify sources.
augroup SolidifyDetect
  autocmd!
  autocmd BufNewFile,BufRead *.sld setlocal filetype=sld
augroup END
