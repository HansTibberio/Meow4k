; =====================================================================
; MIT License
; Copyright (c) 2026 HansTibberio
; =====================================================================

bits 64
default rel
org 0x400000

FRAME   equ 4096            ; one search ply / game ply
MATE    equ 30000
INF     equ 32000
TTBITS  equ 22              ; 4M entries * 16 bytes = 64 MB
TTMASK  equ ((1<<TTBITS)-1)<<4

; piece codes: + us, - them
PAWN    equ 1
KING    equ 6

; ---- per frame layout (rbx points at the 0x88 board) ----
; state, copied by make (64 bytes)
S_CASTLE equ -64            ; 1 us-K, 2 us-Q, 4 them-K, 8 them-Q
S_EP     equ -63            ; ep target square (stm relative) or 0
S_KUS    equ -62            ; our king square
S_KTHEM  equ -61            ; their king square
S_HALF   equ -60            ; halfmove clock
S_COLOR  equ -59            ; 0 white to move, 1 black
; locals, not copied (64 bytes)
L_HASH   equ -128
L_EVAL   equ -120
L_NPM    equ -116
L_INCHK  equ -115
L_PRUNE  equ -114
L_QUIET  equ -113
L_KILLER equ -112
L_ALPHA  equ -108
L_BETA   equ -104
L_DEPTH  equ -100
L_BEST   equ -96
L_BMOVE  equ -92
L_TTMOVE equ -88
L_LEGAL  equ -84
L_CUR    equ -80
L_END    equ -76
L_PLY    equ -72
L_MOVE   equ -68
; move list (qwords: score<<32 | move) starts at rbx+128

; ---- globals (rbp) ----
G_NODES  equ 0
G_ITER   equ 4
G_BEST   equ 8
G_SCORE  equ 12
G_HARD   equ 16
G_SOFT   equ 24
G_RSP    equ 32
G_ROOT   equ 40

; =====================================================================
; ELF header
; =====================================================================
; strings live in header fields the kernel ignores
ehdr:
    db 0x7F, "ELF", 2, 1, 1, 0
pstr:   db "pnbrqk", 0, 0               ; e_ident padding
    dw 2, 0x3E
    dd 1
    dq _start
    dq phdr - $$
s_ready: db "readyok", 10, 0            ; e_shoff, e_flags, e_ehsize
kqstr:  db "KQkq", 0
    dw 56, 1
k_time: db "wtime", 0                   ; e_shentsize, e_shnum, e_shstrndx
phdr:
    dd 1, 7
    dq 0, $$
k_inc:  db "winc", 0, 0, 0, 0           ; p_paddr
    dq fend - $$
    dq bss_end - $$
    dq 0x1000

; =====================================================================
; entry
; =====================================================================
_start:
    mov ebp, G
    mov r15d, FRAME
    ; zobrist keys
    mov edi, zob
    mov ecx, 2048
.z: rdrand rax
    jnc .z
    stosq
    loop .z
    ; piece-square tables: pst[(p&15)*128 + sq] packed (eg<<16)+mg
    mov edi, 1
.pt:
    xor edx, edx
.ps:
    mov eax, edx
    shr eax, 4
    mov ecx, edx
    and ecx, 7
    mov esi, edi
    shl esi, 5
    add esi, pdata-32
    movsx r8d, byte [rsi+rax]
    movsx r9d, byte [rsi+rcx+16]
    add r8d, r9d
    movsx r9d, byte [rsi+rax+8]
    movsx r10d, byte [rsi+rcx+24]
    add r9d, r10d
    shl r9d, 16
    add r8d, r9d
    add r8d, r8d
    add r8d, [mat+rdi*4-4]
    mov eax, edi
    shl eax, 7
    add eax, edx
    mov [pst+rax*4], r8d
    neg r8d
    mov eax, edi
    neg eax
    and eax, 15
    shl eax, 7
    mov ecx, edx
    xor ecx, 0x70
    add eax, ecx
    mov [pst+rax*4], r8d
    inc dl
    jns .ps
    inc edi
    cmp edi, 8
    jb .pt
    mov esi, startfen
    call newgame

; =====================================================================
; UCI loop
; =====================================================================
main:
    mov esi, buf
.rd:
    xor eax, eax
    xor edi, edi
    push 1
    pop rdx
    syscall
    test eax, eax
    jle quit
    lodsb
    cmp al, 10
    jne .rd
    mov ax, [abs buf]
    cmp al, 'q'
    je quit
    cmp al, 'i'
    jne .u
    mov esi, s_ready
    jmp .out
.u: cmp al, 'u'
    jne .p
    cmp byte [abs buf+3], 10
    jne main
    mov esi, s_uciok
.out:
    mov edi, outbuf
    call cpy
    call flush
    jmp main
.p: cmp ax, 'po'
    je position
%ifdef DEBUG
    cmp al, 't'
    je perftcmd
    cmp al, 'd'
    je divcmd
    cmp al, 'e'
    jne .ne
    mov rbx, [rbp+G_ROOT]
    mov eax, [rbx+L_EVAL]
    mov edi, outbuf
    call itoa
    call flushnl
    jmp main
.ne:
%endif
    cmp ax, 'go'
    jne main

; ---------------------------------------------------------------------
go:
    call now
    mov r12, rax
    mov rbx, [rbp+G_ROOT]
    mov al, 'w'
    cmp byte [rbx+S_COLOR], 0
    je .w
    mov al, 'b'
.w: mov [k_time], al
    mov [k_inc], al
%ifdef DEBUG
    mov edi, k_mt
    call findnum
    mov ecx, eax
    test eax, eax
    jnz .mt
%endif
    mov edi, k_inc
    call findnum
    shr eax, 1
    push rax
    mov edi, k_time
    call findnum
    pop rcx
    shr eax, 3                  ; t/8
    lea edx, [rax+rcx]
    add rdx, r12
    mov [rbp+G_HARD], rdx
    xor edx, edx
    mov esi, 5
    div esi                     ; t/40
    add ecx, eax
    lea rax, [rcx+r12]
    jmp .st
%ifdef DEBUG
.mt:
    lea rax, [rcx+r12]
    mov [rbp+G_HARD], rax
%endif
.st:
    mov [rbp+G_SOFT], rax
    ; clear history
    mov edi, hist
    mov ecx, 32768
    xor eax, eax
    rep stosd
    mov [rbp+G_RSP], rsp
    mov [rbp+G_ITER], eax
.it:
    inc dword [rbp+G_ITER]
    mov rbx, [rbp+G_ROOT]
    mov edx, [rbp+G_ITER]
    mov eax, [rbp+G_SCORE]
    lea edi, [rax-50]
    lea esi, [rax+50]
    cmp edx, 4
    jae .as
.fw:
    mov edi, -INF
    mov esi, INF
.as:
    push rdi
    push rsi
    call search
    pop rsi
    pop rdi
    cmp eax, edi
    jle .rs
    cmp eax, esi
    jl .ok
.rs:
    mov edx, [rbp+G_ITER]
    jmp .fw
.ok:
    mov [rbp+G_SCORE], eax
    push rax
    mov edi, outbuf
    mov esi, s_info
    call cpy
    mov eax, [rbp+G_ITER]
    call itoa
    call cpy
    pop rax
    sar eax, 1
    call itoa
    call cpy
    mov eax, [rbp+G_BEST]
    call mstr
%ifdef DEBUG
    mov al, ' '
    stosb
    mov eax, [rbp+G_NODES]
    call itoa
%endif
    call flushnl
    call now
    cmp rax, [rbp+G_SOFT]
    jae go_done
    cmp dword [rbp+G_ITER], 64
    jb .it
go_done:
    mov rbx, [rbp+G_ROOT]
    mov edi, outbuf
    mov esi, s_bm
    call cpy
    mov eax, [rbp+G_BEST]
    call mstr
    call flushnl
    jmp main

; ---------------------------------------------------------------------
position:
    mov esi, startfen
    cmp byte [abs buf+9], 's'
    je .s
    mov esi, buf+13
.s: call newgame
    mov esi, buf
.f: cmp byte [rsi], 10
    je .pd
    cmp dword [rsi], 'move'
    je .fm
    inc rsi
    jmp .f
.fm:
    add rsi, 5
.mv:
    lodsb
    cmp al, ' '
    jne .pd
    call psq
    push rax
    call psq
    pop rdx
    mov dh, al
    xor ecx, ecx
    cmp byte [rsi], 'a'
    jb .np
    lodsb
    call ptype
.np:
    shl ecx, 16
    mov cx, dx
    cmp byte [rbx+S_COLOR], 0
    je .w
    xor ecx, 0x7070
.w: push rsi
    call make
    pop rsi
    jmp .mv
.pd:
    mov [rbp+G_ROOT], rbx
    jmp main

quit:
    mov eax, 60
    xor edi, edi
    syscall

%ifdef DEBUG
perftcmd:
    mov esi, buf+2
    call num
    mov rbx, [rbp+G_ROOT]
    call perft
    mov edi, outbuf
    call itoa
    call flushnl
    jmp main
divcmd:
    mov rbx, [rbp+G_ROOT]
    call gen
    lea rsi, [rbx+128]
.l: cmp rsi, rdi
    jae main
    push rsi
    push rdi
    mov ecx, [rsi]
    call make
    jc .il
    sub rbx, r15
    jmp .ok
.il:
    mov rsi, [rsp+8]
    mov eax, [rsi]
    mov edi, outbuf
    call mstr
    call flushnl
.ok:
    pop rdi
    pop rsi
    add rsi, 8
    jmp .l
perft:
    test eax, eax
    jnz .g
    inc eax
    ret
.g: push rax
    push 0
    call gen
    lea rsi, [rbx+128]
.l: cmp rsi, rdi
    jae .d
    push rsi
    push rdi
    mov ecx, [rsi]
    call make
    jc .il
    mov eax, [rsp+24]
    dec eax
    call perft
    add [rsp+16], rax
    sub rbx, r15
.il:
    pop rdi
    pop rsi
    add rsi, 8
    jmp .l
.d: pop rax
    pop rcx
    ret
%endif

; ---------------------------------------------------------------------
; newgame: set up root frame from FEN at rsi
newgame:
    mov ebx, frames + 128*FRAME + 128
setfen:
    vpxord zmm0, zmm0, zmm0
    vmovdqa64 [rbx-64], zmm0
    vmovdqa64 [rbx], zmm0
    vmovdqa64 [rbx+64], zmm0
    mov edx, 0x70
.pl:
    lodsb
    cmp al, ' '
    je .side
    cmp al, '/'
    jne .nd
    sub edx, 0x18
    jmp .pl
.nd:
    cmp al, '9'
    ja .pc
    sub al, '0'
    add dl, al
    jmp .pl
.pc:
    mov r8d, eax
    or al, 0x20
    call ptype
    test r8b, 0x20
    jz .wp
    neg ecx
.wp:
    mov [rbx+rdx], cl
    cmp cl, KING
    jne .k1
    mov [rbx+S_KUS], dl
.k1:
    cmp cl, -KING
    jne .k2
    mov [rbx+S_KTHEM], dl
.k2:
    inc edx
    jmp .pl
.side:
    lodsb
    mov r9d, eax
    lodsb
.cs:
    lodsb
    cmp al, ' '
    je .ep
    mov edi, kqstr
    mov ecx, 4
    repne scasb
    jne .cs
    xor ecx, 3
    bts dword [rbx+S_CASTLE], ecx
    jmp .cs
.ep:
    lodsb
    cmp al, '-'
    je .h
    add al, 0x50 - 'a'
    mov [rbx+S_EP], al
    lodsb
.h:
    lodsb
    call num
    mov [rbx+S_HALF], al
    cmp r9b, 'b'
    je rotate
    jmp scan

; =====================================================================
; small helpers
; =====================================================================
; ptype: al = lowercase piece letter -> ecx = type 1..6
ptype:
    push rdi
    mov edi, pstr
    mov ecx, 6
    repne scasb
    neg ecx
    add ecx, 6
    pop rdi
    ret

; psq: parse square "e2" at rsi -> al (0x88)
psq:
    lodsb
    sub al, 'a'
    mov cl, al
    lodsb
    sub al, '1'
    shl al, 4
    or al, cl
    ret

; num: parse decimal at rsi -> eax
num:
    xor eax, eax
.l: movzx ecx, byte [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja .r
    imul eax, eax, 10
    add eax, ecx
    inc rsi
    jmp .l
.r: ret

; findnum: find key (rdi, 0-terminated) in buf, parse following number
findnum:
    mov esi, buf
.o: xor ecx, ecx
.c: mov al, [rdi+rcx]
    test al, al
    jz .m
    cmp al, [rsi+rcx]
    jne .a
    inc ecx
    jmp .c
.a: cmp byte [rsi], 10
    je .n
    inc rsi
    jmp .o
.m: lea rsi, [rsi+rcx+1]
    jmp num
.n: xor eax, eax
    ret

; cpy: copy 0-terminated string rsi -> rdi
cpy:
    lodsb
    test al, al
    jz .r
    stosb
    jmp cpy
.r: ret

; itoa: signed eax -> rdi
itoa:
    test eax, eax
    jns .p
    neg eax
    mov byte [rdi], '-'
    inc rdi
.p: push 10
    pop rcx
    push rcx
.d: xor edx, edx
    div ecx
    push rdx
    test eax, eax
    jnz .d
.o: pop rax
    cmp al, 10
    je .r
    add al, '0'
    stosb
    jmp .o
.r: ret

; mstr: move eax -> text at rdi (uses rbx colour)
mstr:
    mov edx, eax
    cmp byte [rbx+S_COLOR], 0
    je .n
    xor edx, 0x7070
.n: call .sq
    call .sq
    test dl, dl
    jz .r
    mov al, [pstr+rdx-1]
    stosb
.r: ret
.sq:
    mov al, dl
    and al, 7
    add al, 'a'
    stosb
    mov al, dl
    shr al, 4
    add al, '1'
    stosb
    shr edx, 8
    ret

; flush output buffer (outbuf..rdi), optionally with newline
flushnl:
    mov al, 10
    stosb
flush:
    mov edx, edi
    mov esi, outbuf
    sub edx, esi
    mov eax, 1
    mov edi, eax
    syscall
    ret

; now: monotonic milliseconds -> rax
now:
    sub rsp, 16
    mov eax, 228
    mov edi, 1
    mov rsi, rsp
    syscall
    imul rcx, [rsp], 1000
    mov eax, [rsp+8]
    shr eax, 20
    add rax, rcx
    add rsp, 16
    ret

; hgrav: history gravity, h -= h*d^2/16384 (ecx index, edx = d^2)
hgrav:
    mov eax, [hist+rcx*4]
    imul eax, edx
    sar eax, 14
    sub [hist+rcx*4], eax
    ret

; mateadj: eax score, edx delta -> adjust mate scores
mateadj:
    cmp eax, MATE-1000
    jg .a
    cmp eax, -(MATE-1000)
    jge .r
    neg edx
.a: add eax, edx
.r: ret

; =====================================================================
; attacked: is square edx attacked by "them" (negative pieces)?  CF=1 yes
; clobbers eax, ecx, esi, r10, r11
; =====================================================================
attacked:
    xor ecx, ecx
.d: movsx r10d, byte [dirs+rcx]
    movzx eax, word [amask+rcx*2]
    mov esi, edx
.s: add esi, r10d
    test esi, 0x88
    jnz .n
    movsx r11d, byte [rbx+rsi]
    test r11d, r11d
    jz .e
    jns .n
    neg r11d
    bt eax, r11d
    jc .r
    jmp .n
.e: mov al, ah
    test al, al
    jnz .s
.n: inc ecx
    cmp ecx, 16
    jb .d
.r: ret

; =====================================================================
; gen: pseudo-legal moves of "us" -> [rbx+128 ..), rdi = end
; =====================================================================
gen:
    lea rdi, [rbx+128]
    xor edx, edx
.sq:
    test dl, 0x88
    jnz .nx
    movsx eax, byte [rbx+rdx]
    dec eax
    js .nx
    jnz .pc
    ; pawn
    lea esi, [rdx+16]
    cmp byte [rbx+rsi], 0
    jne .cap
    call addpawn
    cmp dl, 0x20
    jae .cap
    add esi, 16
    cmp byte [rbx+rsi], 0
    jne .cap
    call addpawn
.cap:
    lea esi, [rdx+15]
    call .pcap
    lea esi, [rdx+17]
    call .pcap
    jmp .nx
.pcap:
    test esi, 0x88
    jnz .r
    cmp byte [rbx+rsi], 0
    jl addpawn
    cmp sil, [rbx+S_EP]
    je addpawn
.r: ret
.pc:
    mov r11d, eax
    movzx ecx, byte [ptab+rax-1]
    mov r8d, ecx
    shr r8d, 4
    and ecx, 15
    add r8d, ecx
.dir:
    movsx r9d, byte [dirs+rcx]
    mov esi, edx
.ray:
    add esi, r9d
    test esi, 0x88
    jnz .nd
    movsx r10d, byte [rbx+rsi]
    test r10d, r10d
    jg .nd
    call addm0
    test r10d, r10d
    jnz .nd
    lea eax, [r11-2]
    cmp eax, 2
    jbe .ray
.nd:
    inc ecx
    cmp ecx, r8d
    jb .dir
.nx:
    inc dl
    jns .sq
    ; castling
    test byte [rbx+S_CASTLE], 3
    jz .r
    mov edx, 4
    call attacked
    jc .r
    test byte [rbx+S_CASTLE], 1
    jz .cq
    cmp dword [rbx+4], 0x04000006
    jne .cq
    mov dl, 5
    call attacked
    jc .cq
    mov esi, 6
    call .add4
.cq:
    test byte [rbx+S_CASTLE], 2
    jz .r
    cmp dword [rbx], 4
    jne .r
    mov edx, 3
    call attacked
    jc .r
    mov esi, 2
.add4:
    mov edx, 4
    jmp addm0

; addpawn: from edx to esi, with promotions on last rank
addpawn:
    xor ecx, ecx
    cmp esi, 0x70
    jb .last
    mov cl, 5
.lp:
    mov eax, ecx
    call addm
    dec ecx
    cmp cl, 2
    ja .lp
.last:
    mov eax, ecx
    jmp addm
addm0:
    xor eax, eax
addm:
    shl eax, 8
    or eax, esi
    shl eax, 8
    or eax, edx
    stosq
    ret

; =====================================================================
; make: rbx = parent, ecx = move.  On success rbx = child frame, CF=0.
; If our king is left in check: rbx unchanged, CF=1.
; Move 0x0808 = null move.
; =====================================================================
make:
    vmovdqa64 zmm0, [rbx-64]
    vmovdqa64 zmm1, [rbx]
    vmovdqa64 zmm2, [rbx+64]
    add rbx, r15
    vmovdqa64 [rbx-64], zmm0
    vmovdqa64 [rbx], zmm1
    vmovdqa64 [rbx+64], zmm2
    movzx edx, cl
    movzx esi, ch
    shr ecx, 16
    movsx eax, byte [rbx+rdx]
    mov byte [rbx+rdx], 0
    inc byte [rbx+S_HALF]
    cmp byte [rbx+rsi], 0
    je .nc
    mov byte [rbx+S_HALF], 0
.nc:
    test ecx, ecx
    cmovz ecx, eax
    mov [rbx+rsi], cl
    movzx r8d, byte [rbx+S_EP]
    mov byte [rbx+S_EP], 0
    dec eax
    jnz .np
    mov byte [rbx+S_HALF], 0
    cmp esi, r8d
    jne .ne
    mov byte [rbx+rsi-16], 0
.ne:
    lea ecx, [rdx+32]
    cmp ecx, esi
    jne .np
    lea ecx, [rdx+0x40]
    mov [rbx+S_EP], cl
.np:
    cmp eax, KING-1
    jne .cr
    mov [rbx+S_KUS], sil
    cmp edx, 4
    jne .cr
    cmp esi, 6
    jne .q
    mov dword [rbx+4], 0x00060400
.q: cmp esi, 2
    jne .cr
    mov dword [rbx], 0x04060000
.cr:
    mov ecx, 5
.cl:
    mov al, [csq+rcx-1]
    cmp al, dl
    je .cc
    cmp al, sil
    jne .cn
.cc:
    mov al, [cmk+rcx-1]
    and [rbx+S_CASTLE], al
.cn:
    loop .cl
    movzx edx, byte [rbx+S_KUS]
    call attacked
    jnc rotate
    sub rbx, r15
    stc
    ret

; rotate: mirror board, negate colours, swap side-relative state
rotate:
    vpxord zmm0, zmm0, zmm0
    vmovdqa64 zmm1, [rbx]
    vmovdqa64 zmm2, [rbx+64]
    vshufi64x2 zmm2, zmm2, zmm2, 0x1B
    vpsubb zmm2, zmm0, zmm2
    vshufi64x2 zmm1, zmm1, zmm1, 0x1B
    vpsubb zmm1, zmm0, zmm1
    vmovdqa64 [rbx], zmm2
    vmovdqa64 [rbx+64], zmm1
    movzx eax, byte [rbx+S_CASTLE]
    imul eax, eax, 0x11
    shr eax, 2
    and al, 15
    mov [rbx+S_CASTLE], al
    rol word [rbx+S_KUS], 8
    xor word [rbx+S_KUS], 0x7070
    xor byte [rbx+S_COLOR], 1

; scan: compute hash, eval (stm relative), our non-pawn material
scan:
    xor r8d, r8d
    xor r9d, r9d
    xor r10d, r10d
    xor r11d, r11d
    xor edi, edi
.h: vmovdqa64 zmm1, [rbx+rdi]
    vptestmb k1, zmm1, zmm1
    kmovq rax, k1
.b: tzcnt rcx, rax
    jc .nh
    blsr rax, rax
    add ecx, edi
    movsx edx, byte [rbx+rcx]
    mov esi, edx
    and esi, 15
    movzx r12d, byte [phtab+rsi]
    add r9d, r12d
    cmp esi, 7
    jae .o
    add r11d, r12d
.o: shl esi, 7
    add esi, ecx
    xor r10, [zob+rsi*8]
    add r8d, [pst+rsi*4]
    ; ---- extra terms, r12d = bonus for the piece owner ----
    xor r12d, r12d
    mov r13d, edx
    neg r13d
    cmovs r13d, edx
    dec r13d
    jnz .mob
    ; pawn: doubled / passed
    mov r13d, edx
    neg r13d
    mov r14d, edx
    shl r14d, 4
    mov esi, ecx
.pl:
    add esi, r14d
    test esi, 0x88
    jnz .pas
    cmp [rbx+rsi], dl
    je .dbl
    cmp [rbx+rsi-1], r13b
    je .fin
    cmp [rbx+rsi], r13b
    je .fin
    cmp [rbx+rsi+1], r13b
    je .fin
    jmp .pl
.dbl:
    add r12d, [doubled]
    jmp .fin
.pas:
    mov esi, edx
    and esi, 15
    xor esi, 6
    shl esi, 7
    add esi, ecx
    add r8d, [pst+rsi*4]
    jmp .fin
.mob:
    cmp r13d, 4
    ja .fin
    push rax
    push rdi
    push r13
    movzx eax, byte [ptab+r13-1]
    mov edi, eax
    shr edi, 4
    and eax, 15
    add edi, eax
.md:
    movsx r14d, byte [dirs+rax]
    mov esi, ecx
.mr:
    add esi, r14d
    test esi, 0x88
    jnz .mn
    movsx r13d, byte [rbx+rsi]
    test r13d, r13d
    jz .me
    xor r13d, edx
    jns .mn
    inc r12d
    jmp .mn
.me:
    inc r12d
    cmp byte [rsp], 2
    jae .mr
.mn:
    inc eax
    cmp eax, edi
    jb .md
    pop r13
    imul r12d, [mobw+r13*4-4]
    pop rdi
    pop rax
.fin:
    test edx, edx
    jns .pp
    neg r12d
.pp:
    add r8d, r12d
    jmp .b
.nh:
    add edi, 64
    cmp edi, 128
    jb .h
    add r8d, [tempo]
    movzx eax, byte [rbx+S_CASTLE]
    xor r10, [zob+rax*8+64]
    movzx eax, byte [rbx+S_EP]
    xor r10, [zob+rax*8]
    mov [rbx+L_HASH], r10
    mov [rbx+L_NPM], r11b
    movsx eax, r8w
    add r8d, 0x8000
    sar r8d, 16
    mov ecx, 24
    cmp r9d, ecx
    cmova r9d, ecx
    imul eax, r9d
    sub ecx, r9d
    imul r8d, ecx
    add eax, r8d
    cdq
    mov ecx, 24
    idiv ecx
    mov [rbx+L_EVAL], eax
    clc
    ret

; =====================================================================
; descend: make ecx, search child with (edi, esi, edx), eax = -score
; CF=1 if move illegal
; =====================================================================
descend:
    push rdi
    push rsi
    push rdx
    call make
    pop rdx
    pop rsi
    pop rdi
    jc .r
    call search
    neg eax
    sub rbx, r15
.r: ret

; =====================================================================
; search: rbx frame, edi alpha, esi beta, edx depth -> eax score
; =====================================================================
search:
    mov [rbx+L_ALPHA], edi
    mov [rbx+L_BETA], esi
    mov [rbx+L_DEPTH], edx
    xor eax, eax
    mov [rbx+L_BMOVE], eax
    mov [rbx+L_TTMOVE], eax
    mov [rbx+L_LEGAL], eax
    mov [rbx+L_PRUNE], ax
    inc dword [rbp+G_NODES]
    test word [rbp+G_NODES], 1023
    jnz .t
    call now
    cmp rax, [rbp+G_HARD]
    jb .t
    cmp dword [rbp+G_ITER], 1
    jbe .t
    mov rsp, [rbp+G_RSP]
    jmp go_done
.t:
    mov rax, rbx
    sub rax, [rbp+G_ROOT]
    shr eax, 12
    mov [rbx+L_PLY], eax
    jz .chk
    cmp eax, 100
    jae .ev
    movzx ecx, byte [rbx+S_HALF]
    cmp ecx, 100
    jae .draw
    mov rax, [rbx+L_HASH]
    mov rdi, rbx
.rep:
    sub ecx, 2
    jb .chk
    sub rdi, r15
    sub rdi, r15
    cmp rax, [rdi+L_HASH]
    jne .rep
.draw:
    xor eax, eax
    ret
.ev:
    mov eax, [rbx+L_EVAL]
    ret
.chk:
    movzx edx, byte [rbx+S_KUS]
    call attacked
    setc [rbx+L_INCHK]
    jnc .tt
    mov eax, [rbx+L_DEPTH]
    test eax, eax
    jns .dp
    xor eax, eax
.dp:
    inc eax
    mov [rbx+L_DEPTH], eax
.tt:
    mov rax, [rbx+L_HASH]
    mov ecx, eax
    and ecx, TTMASK
    add rcx, tt
    cmp [rcx], rax
    jne .nott
    mov edx, [rcx+8]
    mov [rbx+L_TTMOVE], edx
    cmp dword [rbx+L_PLY], 0
    je .nott
    movsx eax, byte [rcx+14]
    cmp eax, [rbx+L_DEPTH]
    jl .nott
    movsx eax, word [rcx+12]
    mov edx, [rbx+L_PLY]
    neg edx
    call mateadj
    mov dl, [rcx+15]
    test dl, 1
    jz .c2
    cmp eax, [rbx+L_BETA]
    jge .ret
.c2:
    test dl, 2
    jz .nott
    cmp eax, [rbx+L_ALPHA]
    jle .ret
.nott:
    mov eax, [rbx+L_EVAL]
    mov ecx, [rbx+L_DEPTH]
    test ecx, ecx
    jg .full
    ; quiescence: stand pat
    mov [rbx+L_BEST], eax
    cmp eax, [rbx+L_BETA]
    jge .ret
    cmp eax, [rbx+L_ALPHA]
    jle .gen
    mov [rbx+L_ALPHA], eax
    jmp .gen
.full:
    ; internal iterative reduction
    cmp dword [rbx+L_TTMOVE], 0
    jne .iir
    cmp ecx, 4
    jl .iir
    dec ecx
    mov [rbx+L_DEPTH], ecx
.iir:
    mov dword [rbx+L_BEST], -INF
    cmp byte [rbx+L_INCHK], 0
    jne .gen
    mov edx, [rbx+L_BETA]
    sub edx, [rbx+L_ALPHA]
    dec edx
    jnz .gen
    ; improving: eval better than two plies ago -> bit 1 of L_PRUNE
    xor edx, edx
    cmp eax, [rbx-2*FRAME+L_EVAL]
    setg dl
    lea esi, [rdx*2+1]
    mov [rbx+L_PRUNE], sil
    ; reverse futility pruning
    cmp ecx, 7
    jg .nmp
    neg edx
    add edx, ecx
    imul edx, edx, -160
    add edx, eax
    cmp edx, [rbx+L_BETA]
    jge .ret
.nmp:
    ; null move pruning
    cmp eax, [rbx+L_BETA]
    jl .gen
    cmp byte [rbx+L_NPM], 0
    je .gen
    mov edx, ecx
    shr edx, 2
    neg edx
    lea edx, [rdx+rcx-3]
    mov edi, [rbx+L_BETA]
    neg edi
    lea esi, [rdi+1]
    mov ecx, 0x0808
    call descend
    cmp eax, [rbx+L_BETA]
    jl .gen
    mov eax, [rbx+L_BETA]
    ret
.gen:
    call gen
    lea rsi, [rbx+128]
    mov r8, rsi
    mov [rbx+L_CUR], esi
.sl:
    cmp rsi, rdi
    jae .sd
    lodsq
    movzx ecx, ah
    movsx edx, byte [rbx+rcx]
    neg edx
    mov ecx, eax
    shr ecx, 16
    add edx, ecx
    jz .q
    test ecx, ecx
    jnz .nd
    ; delta pruning in quiescence
    cmp dword [rbx+L_DEPTH], 0
    jg .see
    movsx ecx, word [mat+rdx*4-4]
    add ecx, [rbx+L_EVAL]
    add ecx, 400
    cmp ecx, [rbx+L_ALPHA]
    jl .sl
.see:
    ; capture by a more valuable piece on a defended square:
    ; skipped in quiescence, ordered after the quiet moves elsewhere
    movzx ecx, al
    movzx ecx, byte [rbx+rcx]
    cmp ecx, edx
    jbe .nd
    push rax
    push rdx
    push rsi
    movzx edx, ah
    call attacked
    pop rsi
    pop rdx
    pop rax
    jnc .nd
    cmp dword [rbx+L_DEPTH], 0
    jle .sl
    mov edx, 0x10000000
    jmp .s
.nd:
    shl edx, 4
    movzx ecx, al
    movzx ecx, byte [rbx+rcx]
    sub edx, ecx
    add edx, 0x40000000
    jmp .s
.q:
    cmp dword [rbx+L_DEPTH], 0
    jle .sl
    movzx ecx, ax
    mov edx, [hist+rcx*4]
    add edx, 0x20000000
    cmp eax, [rbx+L_KILLER]
    jne .s
    mov edx, 0x3FFFFFFF
.s:
    cmp eax, [rbx+L_TTMOVE]
    jne .s2
    mov edx, 0x7FFFFFFF
.s2:
    shl rdx, 32
    or rax, rdx
    mov [r8], rax
    add r8, 8
    jmp .sl
.sd:
    mov [rbx+L_END], r8d
.next:
    mov esi, [rbx+L_CUR]
    mov edi, [rbx+L_END]
    cmp esi, edi
    jae .done
    mov rdx, rsi
    mov rcx, rsi
.f: add rcx, 8
    cmp rcx, rdi
    jae .fd
    mov rax, [rcx]
    cmp rax, [rdx]
    jbe .f
    mov rdx, rcx
    jmp .f
.fd:
    mov rax, [rdx]
    mov rcx, [rsi]
    mov [rsi], rax
    mov [rdx], rcx
    add esi, 8
    mov [rbx+L_CUR], esi
    mov [rbx+L_MOVE], eax
    ; quiet?
    xor edx, edx
    movzx ecx, ah
    cmp byte [rbx+rcx], 0
    jne .nq
    cmp eax, 0xFFFF
    ja .nq
    inc edx
.nq:
    mov [rbx+L_QUIET], dl
    and dl, [rbx+L_PRUNE]
    jz .s1
    mov ecx, [rbx+L_LEGAL]
    test ecx, ecx
    jz .s1
    ; late move pruning
    mov eax, [rbx+L_DEPTH]
    mov esi, eax
    imul esi, eax
    add esi, 3
    test byte [rbx+L_PRUNE], 2
    jnz .imp
    shr esi, 1
.imp:
    cmp ecx, esi
    jae .next
    ; futility pruning
    imul eax, eax, 240
    add eax, [rbx+L_EVAL]
    cmp eax, [rbx+L_ALPHA]
    jle .next
.s1:
    cmp dword [rbx+L_LEGAL], 0
    je .fw
    ; null window search with late move reduction
    mov ecx, [rbx+L_MOVE]
    mov edx, [rbx+L_DEPTH]
    dec edx
    mov esi, [rbx+L_ALPHA]
    neg esi
    lea edi, [rsi-1]
    xor r8d, r8d
    mov eax, [rbx+L_LEGAL]
    cmp eax, 3
    jb .srch
    cmp edx, 2
    jb .srch
    cmp byte [rbx+L_QUIET], 0
    je .srch
    cmp byte [rbx+L_INCHK], 0
    jne .srch
    bsr r8d, edx
    bsr eax, eax
    imul r8d, eax
    shr r8d, 2
    inc r8d
    sub edx, r8d
.srch:
    push r8
    call descend
    pop r8
    jc .next
    inc dword [rbx+L_LEGAL]
    cmp eax, [rbx+L_ALPHA]
    jle .upd
    test r8d, r8d
    jnz .rs
    cmp eax, [rbx+L_BETA]
    jge .upd
.rs:
    dec dword [rbx+L_LEGAL]
.fw:
    mov ecx, [rbx+L_MOVE]
    mov edx, [rbx+L_DEPTH]
    dec edx
    mov esi, [rbx+L_ALPHA]
    neg esi
    mov edi, [rbx+L_BETA]
    neg edi
    call descend
    jc .next
    inc dword [rbx+L_LEGAL]
.upd:
    cmp eax, [rbx+L_BEST]
    jle .next
    mov [rbx+L_BEST], eax
    cmp eax, [rbx+L_ALPHA]
    jle .next
    mov [rbx+L_ALPHA], eax
    mov ecx, [rbx+L_MOVE]
    mov [rbx+L_BMOVE], ecx
    cmp dword [rbx+L_PLY], 0
    jne .nr0
    mov [rbp+G_BEST], ecx
.nr0:
    cmp eax, [rbx+L_BETA]
    jl .next
    cmp byte [rbx+L_QUIET], 0
    je .done
    mov [rbx+L_KILLER], ecx
    movzx ecx, cx
    mov edx, [rbx+L_DEPTH]
    imul edx, edx
    call hgrav
    add [hist+rcx*4], edx
    ; history malus for quiet moves tried before the cutoff move
    lea rsi, [rbx+128]
    mov edi, [rbx+L_CUR]
    sub edi, 8
.hm:
    cmp esi, edi
    jae .done
    lodsq
    movzx ecx, ah
    cmp byte [rbx+rcx], 0
    jne .hm
    cmp eax, 0xFFFF
    ja .hm
    movzx ecx, ax
    call hgrav
    sub [hist+rcx*4], edx
    jmp .hm
.done:
    mov eax, [rbx+L_BEST]
    cmp dword [rbx+L_LEGAL], 0
    jne .st
    cmp dword [rbx+L_DEPTH], 0
    jle .st
    xor eax, eax
    cmp byte [rbx+L_INCHK], al
    je .st
    mov eax, [rbx+L_PLY]
    sub eax, MATE
.st:
    mov [rbx+L_BEST], eax
    mov rcx, [rbx+L_HASH]
    mov edi, ecx
    and edi, TTMASK
    add rdi, tt
    mov [rdi], rcx
    mov ecx, [rbx+L_BMOVE]
    test ecx, ecx
    cmovz ecx, [rbx+L_TTMOVE]
    mov [rdi+8], ecx
    mov edx, [rbx+L_PLY]
    call mateadj
    mov [rdi+12], ax
    mov eax, [rbx+L_DEPTH]
    mov [rdi+14], al
    mov al, 1
    mov ecx, [rbx+L_BEST]
    cmp ecx, [rbx+L_BETA]
    jge .fl
    inc eax
    cmp dword [rbx+L_BMOVE], 0
    je .fl
    inc eax
.fl:
    mov [rdi+15], al
    xchg eax, ecx
.ret:
    ret

; =====================================================================
; data
; =====================================================================
dirs:   db 1, -1, 16, -16, 15, 17, -15, -17, 14, 18, 31, 33, -14, -18, -31, -33
amask:  dw 0x3070, 0x3070, 0x3070, 0x3070, 0x286A, 0x286A, 0x2868, 0x2868
        dw 4, 4, 4, 4, 4, 4, 4, 4
ptab:   db 0x88, 0x44, 0x40, 0x80, 0x80
csq:    db 0x00, 0x04, 0x07, 0x70, 0x77
cmk:    db 0xFD, 0xFC, 0xFE, 0xF7, 0xFB
phtab:  db 0, 0, 1, 1, 2, 4, 0, 0, 0, 0, 0, 4, 2, 1, 1, 0
startfen: db "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -"
s_uciok: db "id name Meow4k", 10, "uciok", 10, 0
s_info: db "info depth ", 0, " score cp ", 0, " pv ", 0
s_bm:   db "bestmove ", 0
%ifdef DEBUG
k_mt:   db "movetime", 0
%endif

mat:
    dd 153*65536+200
    dd 357*65536+675
    dd 355*65536+717
    dd 688*65536+936
    dd 1350*65536+1854
    dd 9*65536+23
    dd 69*65536-12
pdata:
    db 0,-4,-5,-7,-1,14,3,0, 0,-11,-13,-13,-9,-1,46,0
    db -33,-10,-9,5,8,16,32,-10, 8,8,4,-5,-2,1,-5,-9
    db -8,10,11,15,16,44,24,-112, -11,-10,0,12,19,1,-9,-2
    db -24,-2,5,13,11,14,1,-18, -12,-1,5,11,9,3,-4,-12
    db 2,15,11,3,-3,20,-2,-46, -2,-6,-1,1,5,0,-2,4
    db -8,3,8,-4,1,-5,7,-2, 1,0,-3,3,2,3,-1,-5
    db 3,-14,-14,-22,-10,6,12,39, -7,-1,-3,4,4,3,5,-5
    db -15,-10,6,11,15,6,-9,-3, 5,5,0,0,-5,1,3,-8
    db 28,19,3,-13,-22,11,-22,-5, -51,-30,-13,10,25,8,34,16
    db -6,-6,-6,-3,-4,0,5,20, -17,-12,0,4,13,14,6,-9
    db -7,-35,-54,-50,-11,41,45,71, -20,9,14,13,9,4,-3,-26
    db 11,19,-1,-47,-9,-22,28,20, -25,-7,5,16,10,16,0,-14
    db 0,-6,-6,-3,5,-10,19,0, 0,-38,-34,-20,0,45,46,0
    db 4,3,1,-9,2,11,-12,0, 8,4,-5,-5,-10,-10,8,10
mobw:
    dd 1*65536+3
    dd 6*65536+9
    dd 4*65536+9
    dd 4*65536+8
doubled:
    dd -38*65536-37
tempo:
    dd 37*65536+47

fend:

; =====================================================================
; bss
; =====================================================================
%ifdef DEBUG
absolute 0x402000                   ; debug build may exceed 4 KB
%else
absolute 0x401000
sizechk: resb 0x1000-(fend-ehdr)    ; assembly fails if the file exceeds 4096 bytes
%endif
G:      resb 64
buf:    resb 65536
outbuf: resb 512
zob:    resq 2048
pst:    resd 2048
hist:   resd 32768
alignb 4096
frames: resb FRAME*2048
tt:     resb 16<<TTBITS
bss_end:
