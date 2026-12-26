# MWQ_Coroutine

[Chinese supplement](README_CN.md)

MWQ_Coroutine is a general-purpose stackless coroutine library for Delphi and Free Pascal, including Lazarus.

## Design goals

- Share one Object Pascal core that suspends and resumes coroutines through explicit state machines.
- Drive each scheduler from a single thread and support both real and simulated clocks.
- Keep the core dependent only on the compiler's runtime library. Applications can choose optional adapters for thread pools, networking, files, and databases.

## Current milestone

- **Tag:** `v1.0.0-runtime-core` — Phase 1 pure stackless coroutine runtime library core is complete and verified across DCC32 37.0, DCC64 37.0, and FPC 3.2.2 Win32 (`43/43` shared tests passing, warning-free, FPC HeapTrc 0 unfreed blocks).
- **Status:** Paused at the Phase 1 runtime core milestone before starting async/ecosystem library integration acceptance tests and Phase 2 (Pascal source translator).

## Development plan and progress

The [implementation plan](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md) guides development. This repository tracks milestone tasks, acceptance results, and revisions to the plan.
