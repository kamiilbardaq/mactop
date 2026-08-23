# PSX-391 R1.2 reproducible build, archive reconciliation, and seal contract

## Canonical technical candidate recipe

The only PSX-391 R1.2 correction-candidate entry point is:

```sh
PSX349_GO=/approved/go/bin/go \
PSX349_PYTHON=/approved/python3 \
scripts/psx349/verify_reproducible_release.sh \
  <40-hex-source-commit> <new-empty-output-directory> \
  https://github.com/kamiilbardaq/mactop/pull/<PSX-391-PR-number>
```

The script requires the exact Go/Xcode/SDK/clang/Python versions and Go executable hash in `toolchain_lock.json`, disables toolchain and dependency-network drift, creates two standalone clean clones, and binds:

- `Version=psx349-r1.2+first12(source_commit)`;
- exact 40-hex `SourceCommit` and `SourceTree` via `-X`;
- `-buildvcs=false`, `-trimpath`, empty Go build ID, `SOURCE_DATE_EPOCH=commit timestamp`, and ld64 `-no_uuid`;
- normalized tar ownership, modes, order, timestamps, and gzip header;
- byte-identical signed Mach-O, CodeDirectory metadata, release archive, SPDX SBOM, in-toto/SLSA attestation, evidence manifest, and evidence bundle from two clean roots.
- byte-identical packaged review-document bytes whose machine-readable R1.2 fields reconcile with the signing report, source/build manifest, SBOM, attestation subjects, evidence manifest, and bundle entries.
- a canonical execution PATH independent of caller ordering, duplicate entries, or wrapper insertion, plus host-path aliases and known Go/Python test-runner elapsed fields normalized before evidence hashing without changing commands, test counts, semantic PASS/FAIL classes, inputs, or exit statuses.

The build preserves ld64's deterministic arm64 ad-hoc signature. Only a genuinely unsigned linker result with zero `LC_CODE_SIGNATURE` may receive one deterministic `codesign --force --sign - --timestamp=none --identifier a.out` normalization. Any invalid, malformed, duplicate, identity-signed, entitlement-bearing, provisioning-profile-bearing, modified-after-signing, or provenance-mismatched state fails closed.

The final candidate must have exactly one `LC_CODE_SIGNATURE`, `Signature=adhoc`, `Identifier=a.out`, no authority or certificate chain, no team identifier, no provisioning profile, no entitlements, and a successful `codesign --verify --strict --verbose=2`. Its checksum is rebound after all inspections to prove no post-sign binary mutation.

The ad-hoc signature is only the platform launch seal required for an arm64 Mach-O. It does not authorize provider execution in this stage, distribution, installation, notarization bypass, merge, product integration, live telemetry, Gate B, or R3 promotion. The verifier never executes the provider, including with `--version`.

The archive retains the repository `LICENSE` and `LICENSE_SUPPLY_CHAIN_REVIEW.md`. The A-B01–A-B06 source/data restrictions, exact API inventory, dependency closure, filesystem restrictions, and rollback boundary remain unchanged.

`create_reproducible_archive.py` rejects a stale or contradictory packaged review before writing an archive. `assemble_evidence.py` validates the signing classification before assembly and calls `reconcile_release_contract.py` against the completed archive, evidence directory, and deterministic bundle. The canonical verifier repeats that pure/static reconciliation independently for both clean roots and requires `UNDETERMINED=0`; it never normalizes away a semantic mismatch.

## Independent review, then human-owner SSH tag

The new branch and PR must first receive a fresh independent read-only contract review over the exact frozen commit, tree, binary SHA-256, full CodeDirectory SHA-256, normalized signature-metadata SHA-256, review-document SHA-256, archive SHA-256, SBOM SHA-256, attestation SHA-256, evidence-manifest SHA-256, and evidence-bundle SHA-256. Only a `PASS` permits creation of a separate human-owner seal ticket. That later ticket requires the human owner to:

1. provide an SSH public key whose `ssh-keygen -lf -E sha256` fingerprint is exactly `SHA256:7OStfGhP+ytJ85JiqDBT0khdZDLX2wWLU48iEpdwHsk`;
2. place only the declared principal/key in a controlled allowed-signers file outside the repository;
3. create an SSH-signed annotated tag on the exact frozen commit, with the complete tuple in the tag message;
4. push that tag without changing the candidate branch;
5. configure `gpg.ssh.allowedSignersFile` to the controlled file and require successful `git verify-tag --raw <tag>` plus exact tag-object/commit/tree readback.

No signature over an unfrozen object is useful. No agent may invent a key, weaken fingerprint matching, substitute an unverified/lightweight tag, treat the ad-hoc platform seal as an owner/distribution signature, merge, install, execute telemetry, run Gate B, or promote R3. Only after the independent PSX-391 review passes and the later owner seal succeeds may a fresh exact-tag R2 review be started; no prior R2/R3 decision transfers.
