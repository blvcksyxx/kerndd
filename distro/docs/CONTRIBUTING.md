# Contributing to kerndd

## Project structure

The repository root contains the upstream Linux kernel source and its build
system. Distribution-owned files belong under `distro/`: specifications and
guides in `distro/docs/`, scripts in `distro/scripts/`, and supplied branding
in `distro/assets/branding/`. Do not replace the kernel root Makefile or
modify kernel source outside a scoped kernel task.

## Development environment

Use a supported Linux host. The current `distro/Makefile` provides `help`,
`check`, and `clean`; `check` requires `sh`, `make`, and `git`. No kernel or
target userspace build is implemented yet. Follow the upstream kernel's own
build documentation when kernel build work is introduced.

Run commands from the repository root unless a command specifies otherwise.
For example:

```sh
make -C distro help
make -C distro check
sh -n distro/scripts/check-deps.sh
```

Run relevant checks for each change and include the exact commands and results
in the pull request. Do not describe an unrun build or test as successful.

## Coding standards

- Keep changes small and focused; preserve existing kernel files, build
  infrastructure, history, and user assets.
- Prefer established upstream implementations and avoid unnecessary
  dependencies, services, abstractions, and duplicate functionality.
- Handle errors explicitly and validate external inputs.
- Keep source, identifiers, comments, and documentation in English.

### Shell scripts

Use POSIX `sh` unless Bash is required. Quote expansions, use `set -eu` where
appropriate, check command failures, and print actionable errors. Check shell
syntax with `sh -n`.

## Kernel changes

Prefer kernel configuration over source changes. Keep patches minimal,
document their purpose, follow Linux kernel contribution conventions, and
preserve a separate `upstream` remote for synchronization with
`torvalds/linux`. Do not alter the upstream kernel build system to perform
distribution orchestration; keep that orchestration under `distro/`.

## Dependencies and sources

Add dependencies only when they are needed and justified. Pin upstream source
versions or immutable commits for builds, and verify checksums or signatures
when available. Do not invent versions, configure options, or compiler flags.
Do not add downloaded source trees or generated build outputs unless a project
artifact rule requires them.

## Documentation and tests

Keep documentation concise, technically precise, and clear about what exists,
what is planned, and what has actually been verified. Document architecture
and changed interfaces in the relevant guides. Keep Markdown links valid and
record exact test commands and measured results; do not claim reproducibility
or hardware compatibility without evidence.

## Commits and pull requests

Use a concise imperative commit subject with a subsystem prefix when useful,
for example `distro: document build prerequisites`. Keep each commit focused.
Pull requests should explain the change, identify relevant risks, and list
verification commands with their results. Do not claim untested behavior.

## Licensing

Preserve the Linux kernel's license and all third-party licenses and notices.
Record userspace components and their required notices in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) as they are integrated.
Original kerndd-authored work may use MIT where appropriate; do not apply that
license to third-party code.
