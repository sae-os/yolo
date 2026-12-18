# Configuration format 1

A distribution owns its suite definitions. Place `yolo.sexp` in the current
directory or pass `--config FILE`. YOLO never searches parent directories.
Prefix a filename beginning with a dash with `./`.

```scheme
(yolo
  (format 1)
  ; Arguments remain separate even when they contain spaces.
  (suite "build" (command "make" "build"))
  (suite "check" (command "./scripts/check" "two words" "")))
```

## Grammar

```ebnf
document = "(" "yolo" format [inputs] suite+ ")" ;
format   = "(" "format" "1" ")" ;
inputs   = "(" "inputs" rule+ ")" ;
rule     = "(" ("include" | "exclude") string ")" ;
suite    = "(" "suite" string command ")" ;
command  = "(" "command" string string* ")" ;
```

The keywords and version are bare atoms. Strings use double quotes.
The only escapes are `\"` for a quote and `\\` for a backslash.
Spaces, tabs, CR and LF separate atoms. Outside strings a semicolon
starts a comment through the next LF or end of file. UTF-8 is required.
Malformed input and NUL bytes are rejected even inside comments.

One complete expression must contain exactly one initial format declaration
and at least one suite. Unknown declarations and repeated fields fail.
Suite identifiers are unique and match `[a-z][a-z0-9._-]*` in ASCII.
Each suite has one command. Its first string names an executable and must
contain a non-whitespace character and no control characters. The remaining
strings are literal arguments, including empty strings and whitespace.
No interpolation, shell expansion, includes or executable lookup occurs.

The inclusive limits are 4 MiB per input, 128 nested lists, 250,000 tokens
(counting parentheses) and 64 KiB per decoded string in UTF-8 bytes.

## Reading a configuration

`yolo list` shows suites in declaration order. Its command column quotes
ambiguous arguments for display. It is not a shell script.
`yolo validate` checks only configuration syntax and semantics.
Both work without Git, MESS or a network connection.

`yolo validate --locked` validates the configuration first, then invokes
`mess validate --locked --json --manifest FILE` using the adjacent
`manifest.sexp`. MESS checks the adjacent lock offline. YOLO requires
schema 1, a successful exit and matching positive project and pin counts.
It captures up to 1 MiB per output stream. Success establishes lock
consistency only. It says nothing about remote availability or build success.

## Diagnostics

Successful output goes to stdout. Errors go to stderr. Source locations
use one-based lines and Unicode character columns. Diagnostics show the
first unrecoverable syntax or decoding error, or up to 50 semantic errors
in source order.

| Codes | Meaning |
| --- | --- |
| E001–E049 | Encoding, tokens and lexical limits |
| E050–E099 | Structure and nesting |
| E100–E199 | Configuration declarations |
| E200–E299 | Suite identifiers and executable validation |
| E300–E399 | File input |
| E400–E449 | MESS subprocess, protocol and lock errors |

Exit 0 indicates success. Exit 1 indicates an absent or inconsistent lock.
Exit 2 indicates bad arguments or invalid declarations. Exit 3 indicates a
distribution conflict. Exit 4 covers I/O, unavailable dependencies and
subprocess failures.

One optional inputs block may appear anywhere after format, including between suites.
See [local input selection](local.md) for path rules and examples.
