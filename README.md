# Meow4k

A 3917-byte UCI chess program for x86-64, written in NASM assembly.
Requires an x86-64-v4 processor.

No C library. No runtime. Just Linux system calls.

## Build

``` sh
./build.sh
```

You need NASM 3.01 and Linux x86-64 with AVX-512 F/BW, BMI1, BMI2 and
RDRAND. The build fails if the release binary is larger than 4096
bytes.

## UCI

Commands:

-   `uci`
-   `isready`
-   `ucinewgame` (ignored)
-   `position startpos|fen ... [moves ...]`
-   `go wtime/btime/winc/binc`
-   `quit`

Meow4k reports the search after each iteration and then sends
`bestmove`. Commands it does not use are ignored. `go infinite`, `stop`
and `ponder` are not supported.

## Design

-   **Board:** 128-byte 0x88 board, always kept from the side-to-move's
    point of view. After a move, the board is flipped and the piece
    colors are reversed with AVX-512 instructions.
-   **Moves:** pseudo-legal generation followed by a king-safety check.
    Castling checks the king's path.
-   **Make/unmake:** copy-make, with a 4 KB frame per ply. Unmake
    restores the previous frame.
-   **Search:** iterative deepening, aspiration windows, PVS,
    quiescence, transposition table, null-move pruning, futility
    pruning, LMR, killer moves, history heuristic, repetition detection
    and the 50-move rule.
-   **Evaluation:** Texel-tuned on Zurichess `quiet-labeled v7`. Uses
    material, piece-square tables, mobility, passed and doubled pawns,
    and a tempo bonus.
-   **Hash:** Zobrist hash, recalculated at each node.
-   **Time:** soft limit `t/40 + inc/2`; hard limit `t/8 + inc/2`.
-   **Size:** short strings are stored in unused ELF header fields to
    keep the tournament binary within 4096 bytes.

## License

Meow4k is released under the MIT License.
