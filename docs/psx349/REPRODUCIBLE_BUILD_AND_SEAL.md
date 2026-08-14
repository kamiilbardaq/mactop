# PSX-355 reproducible build, archive, and seal contract

## Canonical technical candidate recipe

The only release-candidate entry point is:

```sh
PSX349_GO=/approved/go/bin/go \
PSX349_PYTHON=/approved/python3 \
scripts/psx349/verify_reproducible_release.sh \
  <40-hex-source-commit> <new-empty-output-directory> \
  https://github.com/kamiilbardaq/mactop/pull/1
```

The script requires the exact Go/Xcode/SDK/clang/Python versions and Go executable hash in `toolchain_lock.json`, disables toolchain/network dependency drift, creates two standalone clean clones, and binds:

- `Version=psx355-r1.1+first12(source_commit)`;
- exact 40-hex `SourceCommit` and `SourceTree` via `-X`;
- `-buildvcs=false`, `-trimpath`, empty Go build ID, `SOURCE_DATE_EPOCH=commit timestamp`, and ld64 `-no_uuid`;
- normalized tar ownership, modes, order, timestamps, and gzip header;
- byte-identical unsigned binary and archive from both clean checkouts.

The script never runs the provider. It removes ld64's ad-hoc signature, rejects any remaining signature or `LC_CODE_SIGNATURE`, and labels the result `UNSIGNED_STATIC_REVIEW_ARTIFACT`. The attached SBOM, in-toto/SLSA-format provenance statement, API surfaces, test logs, hashes, and evidence manifest are generated only after both rebuilds reconcile.

## Human-owner SSH tag (only after exact hashes are frozen)

The seal ticket must name the frozen commit, tree, binary SHA-256, archive SHA-256, SBOM SHA-256, attestation SHA-256, and evidence-manifest SHA-256. The human owner must then:

1. provide an SSH public key whose `ssh-keygen -lf -E sha256` fingerprint is exactly `SHA256:7OStfGhP+ytJ85JiqDBT0khdZDLX2wWLU48iEpdwHsk`;
2. place only the declared principal/key in a controlled allowed-signers file outside the repository;
3. create an SSH-signed annotated tag on the exact frozen commit, with the complete tuple in the tag message;
4. push that tag without changing the candidate branch;
5. configure `gpg.ssh.allowedSignersFile` to the controlled file and require successful `git verify-tag --raw <tag>` plus exact tag-object/commit/tree readback.

No signature over an unfrozen object is useful. No agent may invent a key, weaken fingerprint matching, substitute an unsigned/lightweight tag, relabel an ad-hoc binary, merge, install, execute telemetry, run Gate B, or promote R3. Only after this seal succeeds may a fresh independent R2 review be started.
