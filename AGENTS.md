# Rules for agents changing this repository

## Raise the version

Every pull request that changes the client, verifier, Gateway plugin or
operator command must raise the version. Pull requests that change only
documentation, tests or CI keep it.

- New feature or changed behavior: raise the minor version, `0.4.0` to `0.5.0`.
- Bug fix only: raise the patch version, `0.4.0` to `0.4.1`.

In the same pull request:

1. Set the same version in `package.json` and `openclaw.plugin.json`.
2. Add a section with that version and date at the top of `CHANGELOG.md`. Say
   what changed for the operator or PC user, and what to do when upgrading.
3. Compare with `main` before opening the pull request. If another merged
   change already used the version, take the next one.

Rules for operating support sessions are in section 2 of
[`INSTALL.md`](INSTALL.md).
