# MWQ.Coroutine Source Translator Usage Guide (M6)

[Chinese supplement](MWQ_COROUTINE_COMPILER_GUIDE_CN.md)

`MWQ.Coroutine.Compiler` is a standalone, zero-dependency Object Pascal source-to-source translator that compiles linear `{ @coroutine }` template files (`*.coro.pas`) into standard `.pas` state machines targeting the Phase 1 `MWQ_Coroutine` runtime. Both the compiler executable and its generated `.pas` units build identically on Delphi (DCC32/DCC64) and Free Pascal / Lazarus (FPC 3.2.2+).

---

## 1. Building the Compiler

Run from the `MWQ_Coroutine` repository root (directing outputs to an isolated directory):

```powershell
# Delphi Win32
dcc32 -B -NSSystem -Ucompiler -N0out\dcc32 -Eout\dcc32 compiler\MWQ.Coroutine.Compiler.dpr

# Delphi Win64
dcc64 -B -NSSystem -Ucompiler -N0out\dcc64 -Eout\dcc64 compiler\MWQ.Coroutine.Compiler.dpr

# Free Pascal 3.2.2 (Win32)
fpc -B -Mdelphi -Fucompiler -FUout\fpc -FEout\fpc compiler\MWQ.Coroutine.Compiler.dpr
```

---

## 2. Command-Line Reference

```text
MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line]
```

| Option | Required | Description |
|---|---|---|
| `-i <file>` | Yes | Input `.coro.pas` template file. Never include `.coro.pas` directly in the target app build. |
| `-o <file>` | No | Output standard `.pas` unit path. Must differ from `-i`. Written as **UTF-8 with BOM + CRLF**. |
| `-m <file>` | No | Optional SourceMap file mapping `<output_line> -> <src_file>:<line>:<col> state=<N>`. |
| `-d<NAME>` | No | Repeatable conditional define (for example `-dFPC`, `-dWIN64`, `-dDEBUG`). Controls `{$IFDEF}` / `{$IFNDEF}` / `{$ELSE}` / `{$ENDIF}`. |
| `--check` | No | Parse and validate only without writing output files. |
| `--emit-line` | No | Emit `{$IFNDEF FPC}{$LINE <line> "<file>"}{$ENDIF}` before lowered source statements for Delphi debugger line mapping (FPC 3.2.2 ignores `{$LINE}`). |
| `-h`, `--help` | No | Print usage text and exit with code `0`. |

**Exit codes:** `0` = success, `1` = syntax/validation/overwrite error, `2` = invalid CLI arguments.

**Overwrite safety:** Every generated `.pas` file starts with:

```pascal
// @generated-by MWQ.Coroutine.Compiler
```

If `-o <file>` already exists and does **not** begin with that banner, the compiler refuses to overwrite it and exits with `CORO009`.

---

## 3. Writing `.coro.pas` Templates

### 3.1 Marking Coroutines and Providing a Scheduler

Place an ordinary `{ @coroutine }` comment within 3 lines above both the `interface` declaration and the `implementation` body of each coroutine procedure:

```pascal
unit Demo.MyTask;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TMyTaskInput = record
    Scheduler: TCoroScheduler;
    Step1: TCoroFuture;
    Step2: TCoroFuture;
  end;

{ @coroutine }
procedure RunMyTask(const AInput: TMyTaskInput);

implementation

{ @coroutine }
procedure RunMyTask(const AInput: TMyTaskInput);
var
  I: Integer;
begin
  try
    for I := 1 to 3 do
    begin
      Await(AInput.Step1);
      if I = 2 then
        Continue;
      Await(AInput.Step2);
    end;
  finally
    // Cleanup executes once in LIFO order on normal exit, Break, Continue, Exit, cancel, or exception.
  end;
end;

end.
```

**Scheduler lookup rule:** The emitter resolves the `TCoroScheduler` expression automatically from:
1. The first parameter typed as `TCoroScheduler`, or
2. `<FirstParam>.Scheduler` (for example `AInput.Scheduler`).

If neither exists, the compiler reports `CORO012`.

### 3.2 Supported Syntax Subset

| Construct | Supported | Notes |
|---|---|---|
| Standalone `Await(futureExpr);` | Yes | Suspends on `TCoroFuture`, subscribes with `TCoroWaitToken`, unsubscribes on resume/cancel/finalize. |
| Assignments (`:=`, `+=`, `-=`, `*=`, `/=`) | Yes | Parameters and locals are lifted to typed fields on `T<Name>Frame`. |
| `if..then..else` | Yes | Lowered to states when containing `Await`/`Exit`/loop jumps; emitted inline otherwise. |
| `while..do` | Yes | Supports `Await`, `Break`, `Continue`, `Exit`. |
| `for..to` / `for..downto` | Yes | Evaluates end bound once into typed `_ForEnd_<N>` frame field; overflow-safe `Inc`/`Dec` step block. |
| `repeat..until` | Yes | `Continue` jumps to `until` condition; `Break` jumps past loop. |
| `case..of` (single, comma list, `a..b` range, `else`) | Yes | Native `case` dispatch preserves ordinal and enum types without extra fields. |
| `Break`, `Continue`, `Exit` | Yes | Unwinds enclosing active `try..finally` blocks in reverse (LIFO) order before branching/completing. |
| Nested `try..finally` spanning `Await` | Yes | Each active handler runs at most once per entry in LIFO order; resets on loop re-entry. |
| Conditional directives | Yes | `{$IFDEF}`, `{$IFNDEF}`, `{$ELSE}`, `{$ENDIF}`, `{$DEFINE}`, `{$UNDEF}` driven by `-d<NAME>`. |
| Multiple coroutines per unit | Yes | Each `{ @coroutine }` procedure generates its own `T<Name>Frame` and `Spawn<Name>`. |

### 3.3 Calling Generated Code

For a procedure `RunMyTask(const AInput: TMyTaskInput)`, the generated unit exports:

```pascal
type
  PRunMyTaskFrame = ^TRunMyTaskFrame;
  TRunMyTaskFrame = record
    State: Integer;
    AInput: TMyTaskInput;
    // Lifted locals, _ForEnd_N, ActiveFuture, ActiveSubId, CleanupActive/Done, FinalizeCount
  end;

function SpawnRunMyTask(const AInput: TMyTaskInput;
  AFinalizeCount: PInteger = nil): TCoroHandle;
```

Spawn and drive it with the Phase 1 scheduler exactly like a handwritten state machine:

```pascal
LHandle := SpawnRunMyTask(LInput);
while LSched.Poll(64, 0) = 0 do
  ;
```

The generated unit automatically injects missing core `uses` (`MWQ.Coroutine.Types`, `MWQ.Coroutine.Core`, `MWQ.Coroutine.Event`, `MWQ.Coroutine.Future`, `MWQ.Coroutine.Scheduler`) and adjusts `unit <Name>;` to match the output filename.

---

## 4. Debugging, Line Mapping, and SourceMaps

Every lowered statement carries a trailing source-location comment with original file, 1-based line, 1-based column, and state ID:

```pascal
          LFrame^.LIndex := 0; // @src sample_loop_finally.coro.pas:36:3 state=0
```

- **Delphi (`--emit-line`):** Emits `{$IFNDEF FPC}{$LINE 36 "sample_loop_finally.coro.pas"}{$ENDIF}` so Delphi breakpoints and stack traces resolve back to `.coro.pas`.
- **FPC / Lazarus (`-m <file.map>`):** Because FPC 3.2.2 ignores `{$LINE}`, use `-m` to generate a standalone SourceMap:

```text
# MWQ.Coroutine SourceMap (out_line -> src_file:line:col state=N)
60 -> compiler\tests\sample_loop_finally.coro.pas:61:11 state=-1
98 -> compiler\tests\sample_loop_finally.coro.pas:36:3 state=0
134 -> compiler\tests\sample_loop_finally.coro.pas:48:7 state=4
```

---

## 5. Diagnostic Reference

All errors use standard IDE-clickable format `file(line,col): error [CODE]: message`:

| Code | Meaning | Resolution |
|---|---|---|
| `CORO000` | No `{ @coroutine }` implementation procedure found | Add `{ @coroutine }` directly above the `implementation` procedure header. |
| `CORO001` | Nested procedure/function inside a coroutine | Move the helper routine to unit scope. |
| `CORO002` | `with` statement inside a coroutine | Replace `with` with explicit record/object qualifiers. |
| `CORO003` | `for..in` loop inside a coroutine | Replace with an index-based `for` or `while` loop over a snapshot array. |
| `CORO004` | `Await` inside `finally` or `except` | Keep cleanup blocks synchronous; perform async work before `try..finally`. |
| `CORO005` | Embedded or multiple `Await` calls in one expression | Split into standalone `Await(future);` statements. |
| `CORO006` | `try..except` spanning an `Await` suspension point | Inspect `TCoroFuture.Status` / `PeekError` after `Await`, or keep `try..except` inside a non-suspending block. |
| `CORO007` | `Await` called with wrong argument count | Pass exactly one `TCoroFuture` expression: `Await(LFuture);`. |
| `CORO009` | Output collides with input or existing handwritten file | Pick a separate generated `.pas` path (or remove the old non-generated file manually). |
| `CORO010` | Lexical, directive, or syntax error | Fix the reported Pascal syntax or unmatched `{$IFDEF}`/`{$ENDIF}` at `(line,col)`. |
| `CORO011` | Unknown command-line argument | Check CLI flags with `--help`. |
| `CORO012` | Cannot resolve `TCoroScheduler` or `for` loop variable type | Pass a `TCoroScheduler` parameter / `.Scheduler` input field, and declare `for` loop variables in `var`. |
| `CORO013` | `Break` or `Continue` outside any loop | Move inside `while`, `for`, or `repeat`. |
| `CORO014` | `Break`/`Continue`/`Exit` inside `finally`/`except`, or `Exit(value)` in a procedure | Remove illegal jumps from cleanup blocks and use bare `Exit;`. |

---

## 6. Build Integration Examples

### Delphi Pre-Build Event (`Project -> Options -> Build Events`)

```bat
"$(PROJECTDIR)\..\..\compiler\bin\MWQ.Coroutine.Compiler.exe" -i "$(PROJECTDIR)\src\MyTask.coro.pas" -o "$(PROJECTDIR)\gen\Gen.MyTask.pas" -m "$(PROJECTDIR)\gen\Gen.MyTask.map" --emit-line
```

### Lazarus (`Project Options -> Compiler Commands -> Execute Before`)

```bat
MWQ.Coroutine.Compiler.exe -i src\MyTask.coro.pas -o gen\Gen.MyTask.pas -m gen\Gen.MyTask.map -dFPC
```

Add `gen` to the project unit search path and keep `*.coro.pas` excluded from the project's compiled unit list.
