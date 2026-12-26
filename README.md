# MWQ_Coroutine

[Chinese supplement](README_CN.md)

MWQ_Coroutine is a general-purpose stackless coroutine library for Delphi and Free Pascal, including Lazarus.

## Design goals

- Share one Object Pascal core that suspends and resumes coroutines through explicit state machines.
- Drive each scheduler from a single thread and support both real and simulated clocks.
- Keep the core dependent only on the compiler's runtime library. Applications can choose optional adapters for thread pools, networking, files, and databases.

## Development plan and progress

The [implementation plan](docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md) guides development. This repository tracks milestone tasks, acceptance results, and revisions to the plan.
