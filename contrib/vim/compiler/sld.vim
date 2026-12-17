" Compiler plugin for Solidify: :make compiles the current file to a
" native Mach-O binary with our own C toolchain (tools/build-native.sh).
" Diagnostics carry file:line:col and land in the quickfix list.
if exists('current_compiler')
  finish
endif
let current_compiler = 'sld'

if exists(':CompilerSet') != 2
  command -nargs=* CompilerSet setlocal <args>
endif

CompilerSet makeprg=sh\ tools/build-native.sh\ %\ -o\ %:r.out
CompilerSet errorformat=turboQS:\ %f:%l:%c:\ %m,vm:\ %f:%l:%c:\ %m,%f:%l:%c:\ %m,%f:%l:\ %m,%-G%.%#

let b:undo_ftplugin = 'setlocal makeprg< errorformat<'
