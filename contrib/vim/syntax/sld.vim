" Vim syntax file for Solidify (.sld)
" Maintainer: Solidify contributors
" Latest Revision: 2026-12-17

if exists('b:current_syntax')
  finish
endif

let s:cpo_save = &cpo
set cpo&vim

syn keyword sldKeyword
      \ export extern func let mut const static type class enum interface impl
      \ errors macro quote unquote use as and or not for in if else while do
      \ loop match otherwise break continue return after after_err raise rescue
      \ self true false none any void

syn keyword sldType
      \ int uint u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize
      \ f32 f64 bool byte char str

syn match sldIntrinsic '\$\a\w*'
syn match sldCallable '\<[A-Z][A-Za-z0-9_]*\ze\s*('
syn match sldFunctionCall '\<[A-Za-z_][A-Za-z0-9_]*\ze\s*('
syn match sldFuncDef '\<func\s\+\zs[A-Za-z_][A-Za-z0-9_]*'
syn match sldTypeName '\<[A-Z][A-Za-z0-9_]*\>'

syn match sldNumber '\<0[xX][0-9a-fA-F_]\+\>'
syn match sldNumber '\<0[bB][01_]\+\>'
syn match sldNumber '\<0[oO][0-7_]\+\>'
syn match sldNumber '\<\d[\d_]*\>'
syn match sldFloat '\<\d[\d_]*\.\d[\d_]*\([eE][+-]\?\d[\d_]*\)\?\>'
syn match sldFloat '\<\d[\d_]*[eE][+-]\?\d[\d_]*\>'
syn match sldFloat '\<0[xX][0-9a-fA-F_]*\.[0-9a-fA-F_]*\([pP][+-]\?\d[\d_]*\)\?\>'
syn match sldFloat '\<0[xX][0-9a-fA-F_]*[pP][+-]\?\d[\d_]*\>'

syn region sldString start=+"+ skip=+\\"+ end=+"+ contains=sldEscape
syn region sldChar start=+'+ skip=+\\'+ end=+'+ contains=sldEscape
syn match sldEscape '\\.' contained

syn match sldComment '#.*$'
syn region sldBlockComment start='/\*' end='\*/' contains=sldBlockComment

syn match sldOperator '->'
syn match sldOperator '=>'
syn match sldOperator '=='
syn match sldOperator '!='
syn match sldOperator '<='
syn match sldOperator '>='
syn match sldOperator '&&'
syn match sldOperator '||'
syn match sldOperator '<<'
syn match sldOperator '>>'
syn match sldOperator '<<='
syn match sldOperator '>>='
syn match sldOperator '+='
syn match sldOperator '-='
syn match sldOperator '\*='
syn match sldOperator '/='
syn match sldOperator '%='
syn match sldOperator '&='
syn match sldOperator '|='
syn match sldOperator '^='
syn match sldOperator '!!'
syn match sldOperator '?:'
syn match sldOperator '\.\.'
syn match sldOperator '[+\-*/%<>=!&|^~?]'

hi def link sldKeyword Keyword
hi def link sldType Type
hi def link sldIntrinsic Special
hi def link sldCallable Function
hi def link sldFunctionCall Function
hi def link sldFuncDef Structure
hi def link sldTypeName Type
hi def link sldNumber Number
hi def link sldFloat Float
hi def link sldString String
hi def link sldChar Character
hi def link sldEscape SpecialChar
hi def link sldComment Comment
hi def link sldBlockComment Comment
hi def link sldOperator Operator

let b:current_syntax = 'sld'

let &cpo = s:cpo_save
unlet s:cpo_save
