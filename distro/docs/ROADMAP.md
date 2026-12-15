# kerndd roadmap

The v1 release provides an x86_64 Live and Rescue system, offline installer,
installed CLI system, BIOS/UEFI GRUB boot, two-console support, and signed
system update tooling. The kernel remains the upstream Linux tree at the
repository root, with distribution infrastructure under `distro/`.

Future work, subject to hardware testing and maintainer priorities:

1. Publish and verify the signed v1 update repository over its public HTTPS
   endpoint.
2. Improve physical hardware qualification and document tested devices.
3. Add automated build and regression jobs for the release pipeline.
4. Evaluate an i686 target after x86_64 maintenance is established.

Maintain synchronization with Linux through the `upstream` remote. Preserve
the upstream source, history, build infrastructure, and notices. Do not claim
future features or test results before they are implemented and verified.
