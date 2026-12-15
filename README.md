# ShieldSwarm SBOM Upload Action

Upload CycloneDX JSON (1.4–1.7) or SPDX JSON (2.2–2.3) SBOMs to ShieldSwarm from GitHub Actions.

The action downloads a pinned [ShieldSwarm CLI](https://github.com/shieldswarm/cli) release, verifies its SHA-256 checksum against `checksums.txt`, automatically compresses uncompressed JSON SBOMs, and uploads directly to your workspace's Regional Data Zone.

## Quick Start

1. In ShieldSwarm, go to **Workspace settings › Service accounts** and create a service account with **SBOMs: Write** permission.
2. Generate an API key (`ssw_sa_…`) and add it to your repository secrets as `SHIELDSWARM_API_KEY`.
3. Add the upload step to your workflow after generating your SBOM:

```yaml
- name: Generate SBOM
  uses: anchore/sbom-action@v0
  with:
    format: cyclonedx-json
    output-file: sbom.cdx.json

- name: Upload SBOM to ShieldSwarm
  uses: shieldswarm/sbom-action@v1
  with:
    api-key: ${{ secrets.SHIELDSWARM_API_KEY }}
    workspace: ${{ vars.SHIELDSWARM_WORKSPACE }}
    file: sbom.cdx.json
    endpoints: |
      api.example.com
      api.example.com/auth
```

In GitHub Actions, `subject` (e.g. `github.com/<owner>/<repo>`) and `git-sha` are detected automatically for repository SBOMs.

### Container Image SBOM Example

```yaml
- name: Upload container image SBOM
  uses: shieldswarm/sbom-action@v1
  with:
    api-key: ${{ secrets.SHIELDSWARM_API_KEY }}
    workspace: ${{ vars.SHIELDSWARM_WORKSPACE }}
    file: image.cdx.json
    subject-kind: image
    subject: ghcr.io/acme/api
    endpoints: api.example.com
```

### Private CLI Repository Testing

While `shieldswarm/cli` is private, pass `cli-token` with read access to `shieldswarm/cli` releases:

```yaml
- name: Upload SBOM to ShieldSwarm
  uses: shieldswarm/sbom-action@v1
  with:
    api-key: ${{ secrets.SHIELDSWARM_API_KEY }}
    workspace: ${{ vars.SHIELDSWARM_WORKSPACE }}
    file: sbom.cdx.json
    endpoints: api.example.com
    cli-token: ${{ secrets.SHIELDSWARM_CLI_TOKEN }}
```

Once `shieldswarm/cli` is public, `cli-token` is not required.

## Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `api-key` | No* | — | ShieldSwarm Service Account API key (`sboms.write`). *Required unless `SHIELDSWARM_API_KEY` is set in `env`. |
| `workspace` | Yes | — | ShieldSwarm workspace UUID or `workspaces/<uuid>`. |
| `file` | Yes | — | Path to CycloneDX JSON (1.4–1.7) or SPDX JSON (2.2–2.3) SBOM file (plain or `.gz`). |
| `endpoints` | Yes | — | Public endpoints served by this software, such as `api.example.com` or `api.example.com/auth` (newline- or comma-separated, 1–20). |
| `subject` | No | Auto-detected | Subject key without tag or digest (e.g. `github.com/acme/api` or `ghcr.io/acme/api`). |
| `subject-kind` | No | `repository` | `repository` or `image`. |
| `git-sha` | No | Auto-detected | 40- or 64-character hex commit SHA. |
| `request-id` | No | Auto-generated | Optional UUID idempotency key. |
| `api-url` | No | `https://app.shieldswarm.com` | ShieldSwarm Control Plane URL. |
| `timeout` | No | `60s` | Upload timeout duration. |
| `cli-version` | No | `v1.1.0` | Pinned `shieldswarm/cli` release tag to download and verify. |
| `cli-token` | No | — | Optional GitHub token for private `shieldswarm/cli` releases. |

## Outputs

| Output | Description |
| --- | --- |
| `sbom-id` | ShieldSwarm ID of the uploaded SBOM. |
| `format` | Detected SBOM format (`cyclonedx` or `spdx`). |
| `spec-version` | Detected SBOM specification version. |
| `components` | Distinct identified packages in the SBOM. |
| `unidentified-components` | Packages without a package URL. |
| `open-findings` | Open findings supported by this SBOM. |
| `current` | Whether this SBOM is now the subject's current SBOM. |
| `request-id` | Idempotency request UUID used for the upload. |

## License

Apache-2.0 — see [LICENSE](LICENSE).
