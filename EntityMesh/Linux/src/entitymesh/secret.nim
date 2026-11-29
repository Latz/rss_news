## Secrets at rest on Linux: there is no per-user encryption API every desktop offers, so the API key is stored as it is
## in settings.json (written with mode 0600, see config.writeFileAtomic), like the other programs of this repository do.
## Windows seals it with DPAPI (Windows/src/entitymesh/secret.nim). Same surface on both.

proc protect*(text: string): string =
  discard text
  text
proc unprotect*(text: string): string =
  discard text
  text
