# Fastfetch

Installed interactive login sessions run Fastfetch once, using the existing
kerndd ASCII logo and monochrome configuration. The welcome text identifies
kerndd v1 and its developer and project links. Fastfetch is skipped by
non-interactive shells, including remote commands, and by Live and Rescue
environments.

Set `KERNDD_NO_FASTFETCH=1` before starting an interactive login shell to
disable the automatic display. Run `fastfetch` manually to display system
information at any time. The GPU field may be unavailable when the kernel or
hardware exposes no supported information.
