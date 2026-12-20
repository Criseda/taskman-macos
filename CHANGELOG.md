# Changelog

## Unreleased

Nothing released yet. Work towards v1.0.0 follows the tickets in
[AGENTS.md](AGENTS.md).

### Added

- Process list (the Details page from ticket 6): every process with Name, PID, User, CPU %, Memory, Threads and disk read and write rates, updated
  every second and sortable by any column. Other users' processes show "—" where their numbers need the admin
  helper (v1.1).
- Search by name, PID or bundle ID as you type (⌘F).
- Tree view: View → Show Processes as Tree (⌥⌘T) nests each process under its parent.
