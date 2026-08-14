# install-tooling

One script that installs a versioned toolkit from a GitLab Generic Package
Registry — pinned by a file in your repo, checksum-verified before it touches
your working tree.

It exists to separate two things that are usually conflated: **who may use a
shared toolkit** and **who may read its source**. A registry token scoped to
`read_package_registry` downloads a release. It does not grant `git clone`, and
therefore no commit history — which matters when one toolkit serves several
unrelated clients.

## Install

```bash
curl -O https://raw.githubusercontent.com/bochen-io/install-tooling/main/install-tooling.sh
chmod +x install-tooling.sh
cp .tooling.conf.example .tooling.conf   # set PROJECT
echo v1.0.0 > .tooling-version
./install-tooling.sh
```

## Use

```bash
./install-tooling.sh                    # install the pinned version
./install-tooling.sh --check            # does installed match declared?
./install-tooling.sh --version v1.2.0   # one-off override
./install-tooling.sh --project g/repo   # one-off source override
```

`--check` is the one worth wiring into CI or a pre-commit hook: it fails when
what you have differs from what the repo declares, which is the failure mode
that otherwise goes unnoticed until someone debugs a version nobody else runs.

## Configuration

`.tooling.conf`, beside the script:

| Key | Required | Default | Meaning |
|---|---|---|---|
| `PROJECT` | yes | — | GitLab project publishing the package |
| `PACKAGE` | no | `tools` | generic package name |
| `TARGET` | no | `tooling` | install directory |
| `HOST` | no | `https://gitlab.com` | GitLab instance (self-hosted works) |
| `VAULT` | no | — | 1Password vault holding the token |

Version lives in `.tooling-version` — a separate file on purpose, so bumping it
is a one-line diff someone approves in review, rather than a side effect of a
merge to `main`.

## Token

The auth header is chosen from the token prefix, because GitLab wants a
different one per credential type against the same endpoint — and sending the
wrong one returns 401 on a valid token, which reads like a typo:

| Prefix | Header | Credential |
|---|---|---|
| `gldt-` | `DEPLOY-TOKEN` | deploy token — per recipient, scoped, revocable alone |
| `glpat-` | `PRIVATE-TOKEN` | personal / project access token |
| `glcbt-` | `JOB-TOKEN` | CI job token |

Anything unrecognised falls back to `PRIVATE-TOKEN`; set `TOOLING_TOKEN_HEADER`
to override.

Prefer a **deploy token** scoped to `read_package_registry`, issued on the
project rather than the group — a group token grants access to every project's
packages in it. Either credential works; the environment variable wins, so CI
needs no password manager and a developer with 1Password never pastes a token
anywhere.

```bash
TOOLING_REGISTRY_TOKEN=glpat-xxx ./install-tooling.sh
./install-tooling.sh    # reads op://<VAULT>/TOOLING_REGISTRY_TOKEN/password
```

With neither, it says exactly what to set instead of failing silently.

## Publishing side

The package is expected at:

```
{HOST}/api/v4/projects/{PROJECT}/packages/generic/{PACKAGE}/{VERSION}/
    {PACKAGE}-{VERSION}.tar.gz
    {PACKAGE}-{VERSION}.tar.gz.sha256
```

A tag-triggered job that produces both:

```yaml
publish:
  rules: [{ if: $CI_COMMIT_TAG }]
  script:
    - tar -czf "tools-${CI_COMMIT_TAG}.tar.gz" bin/
    - sha256sum "tools-${CI_COMMIT_TAG}.tar.gz" > "tools-${CI_COMMIT_TAG}.tar.gz.sha256"
    - |
      for f in tools-${CI_COMMIT_TAG}.tar.gz tools-${CI_COMMIT_TAG}.tar.gz.sha256; do
        curl --fail --header "JOB-TOKEN: ${CI_JOB_TOKEN}" --upload-file "$f" \
          "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/packages/generic/tools/${CI_COMMIT_TAG}/${f}"
      done
```

Tags only — a version should be something someone decided, not somewhere
`main` drifted to.

## Notes

The checksum is verified **before** unpacking: an archive that fails
verification never reaches the target directory.

`--check` compares against `TARGET/.version`, written at install time. Editing
files under `TARGET` by hand will not be detected — reinstall instead.

MIT.
