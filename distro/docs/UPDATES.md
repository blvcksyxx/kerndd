# Signed system updates

`krn` is a full-system updater, not a package manager. It retrieves signed
metadata and one system archive over HTTPS, checks the Ed25519 signature and
SHA-256 digest, confirms the target architecture and release, then asks before
applying the update. A journal supports recovery from an interrupted update.

The v1 image is configured for the GitHub Releases path
`https://github.com/blvcksyxx/kerndd/releases/download/v1`. This endpoint is
not considered operational until the release files are published and
`krn upgrade` is verified against the public HTTPS URL. Until then, no public
update service is promised.

The repository consists of:

- `metadata`, an ASCII `KERNDD-REPOSITORY 1` record containing release,
  architecture, kernel, artifact name, byte size, SHA-256, and package version;
- `metadata.sig`, an Ed25519 signature over the exact metadata bytes;
- `kerndd-system-x86_64.tar.gz`, a gzip-compressed tar archive of regular
  files beneath approved system paths and `/etc/os-release`.

To create release metadata and an artifact from a prepared payload, provide the
release's private signing key explicitly:

```sh
python3 distro/scripts/repository.py \
  --root /path/to/prepared-update-root \
  --release 1 \
  --kernel 6.18.64 \
  --private-key /secure/path/release.key \
  --output /path/to/repository
```

The generator verifies that the key matches the public trust anchor installed
in kerndd. Keep the private key outside the repository, ISO, build outputs, and
logs. A trust-anchor change requires a new image. Publish all three repository
files at the configured release URL over HTTPS.

Users can run `krn version`, then `sudo krn upgrade` to check and apply an
update. The updater preserves configuration and user data and recovers an
interrupted transaction on the next invocation. Treat update tooling with
care and retain independent backups.
