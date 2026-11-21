# kerndd Design Direction

## Brand

- Name: kerndd (working name; check repository/domain/trademark availability before public branding).
- Style: minimal technological.
- Palette: monochrome black and white.
- No decorative gradients, neon colors, emoji-driven interface, or generic cyberpunk visuals.
- Documentation/site structure: reference-oriented and easy to navigate, inspired by the information architecture of Arch Wiki without copying its content or branding.

## Existing assets

The repository contains user-provided SVG and TXT branding resources under
`distro/assets/branding/`. Inspect these before creating anything. Preserve
and integrate the existing assets. Do not overwrite, regenerate, or rename
them without a clear reason.

## CLI

- Default output monochrome.
- Login prompt: `root@kerndd:~#`.
- Boot sequence: quiet, no custom splash or verbose progress UI by default.
- Interactive login: print the existing ASCII branding on each login, then show the shell prompt. This resolves the preference for a clean boot with a recurring login logo.
- Do not print Fastfetch/system statistics automatically. Fastfetch remains a separate command/package and uses the owner's existing assets.
- Errors: short technical message plus a concise actionable hint.
- Updates: one-command workflow with minimal output; detailed output should be available via a verbose option.

## Proposed command interfaces

```sh
kpk install openssh
kpk remove bash
kpk update
kpk search python
kpk update-system

kd service start ssh
kd service stop ssh
kd service status ssh

kd monitor
kd network
```

These are proposed interfaces, not a mandate to implement all commands in the first milestone.

## TUI

The installer should be keyboard-driven and menu-oriented, inspired by Archinstall. Keep it separate from the minimal installed system. Support offline installation from packages on the ISO and online installation from signed GitHub-hosted repository metadata/packages.

## Distinguishing feature: resource-budgeted profiles

Each profile (`minimal`, `router`, `rescue`, `server`) declares its package set and build options. CI should publish a compact report for each profile:

- compressed rootfs size;
- kernel and initramfs sizes;
- full ISO size;
- installed file-system size;
- QEMU boot success/failure;
- boot time and measured idle memory where a repeatable measurement method exists.

The report makes the “lightweight” claim measurable. Do not make builds fail based on noisy RAM measurements until the measurement method is stable. Size budgets may become CI thresholds after baseline data is collected.
