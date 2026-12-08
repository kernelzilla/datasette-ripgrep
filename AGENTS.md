# AGENTS.md — datasette-ripgrep

A [Datasette](https://datasette.io/) plugin that provides a web interface for
searching file trees using [ripgrep](https://github.com/BurntSushi/ripgrep)
(`rg`) or [ripgrep-all](https://github.com/phiresky/ripgrep-all) (`rga`). rga
extends search coverage into PDFs, Office documents, e-books and archives.

## Layout

- `datasette_ripgrep/__init__.py` — the whole plugin: `run_ripgrep()`
  subprocess wrapper, `/-/ripgrep` search view, `/-/ripgrep/view/<subpath>`
  file viewer, `register_routes` and `menu_links` hooks.
- `datasette_ripgrep/templates/` — Jinja templates for both views.
- `tests/test_ripgrep.py` — pytest-asyncio suite; needs `rg` on `PATH`
  (skipped otherwise) and `rga` on `PATH` for the rga tests.
- `Dockerfile` — hardened, rootless container image (see below).
- `compose.yaml` — Docker Compose wrapper for the same hardened runtime.
- `deploy/ansible/` — DevSec hardening playbook run inside the image build.
- `deploy/datasette.yaml` — default container configuration.

## Development

```bash
python3 -m venv venv
source venv/bin/activate
pip install -e '.[test]'
pytest
```

`rg` is required for most tests; `rga` (which also needs `rga-preproc` next to
it on `PATH`) is required for the rga tests — both are skipped when missing.

## Key implementation details

- The search engine is selected per-request with `?engine=rg|rga` or per
  deployment with the `engine` plugin config value. Engine names are checked
  against the `ENGINES` whitelist in `__init__.py` before being passed to
  `asyncio.create_subprocess_exec` — never interpolate user input into the
  binary name or the argument list.
- `rga --json` emits ripgrep-compatible JSON events but always reports
  `"line_number": null` (preprocessed content is virtual). Templates must
  tolerate missing line numbers; matches inside archives also prefix
  `lines.text` with the inner path, e.g. `inner.txt: match text`.
- `rga` requires a writable cache (it writes a config file and a cache DB
  under `XDG_CONFIG_HOME`/`XDG_CACHE_DIR`). Its zip, tar and decompression
  adapters are implemented internally in Rust — do not re-add `unzip` or
  `xz-utils` for them. The external helpers are `pdftotext`, `pandoc` and,
  for `--rga-accurate`, `file`.
- `view_file` resolves paths and enforces `is_relative_to` the configured
  root — keep any new file-serving code behind that check. Binary files are
  served with a detected content type instead of being decoded as UTF-8.
- Packaging is `pyproject.toml` (PEP 621) only — there is no `setup.py`.

## Container

```bash
docker build -t datasette-ripgrep .

# Scan - the CI gate is: zero fixable CRITICAL findings
trivy image --severity CRITICAL --ignore-unfixed --exit-code 1 datasette-ripgrep

# Run unprivileged with a read-only root filesystem
docker run --rm -p 8001:8001 \
  --read-only --tmpfs /tmp:exec \
  --tmpfs /home/datasette/.cache:rw,mode=1777 \
  --cap-drop ALL --security-opt no-new-privileges \
  -v /path/to/search/root:/data:ro \
  datasette-ripgrep
```

- Runs as user `datasette` (uid 999). Mount the search root at `/data` and an
  optional custom config at `/config/datasette.yaml`.
- `deploy/ansible/harden.yml` applies `devsec.hardening.os_hardening` inside
  the build. Modules that cannot work during `docker build` (sysctl, auditd,
  mounts, /proc hidepid) are disabled via role variables — keep them disabled.
  Ansible runs in a temporary venv on Debian's system Python because only that
  Python can use the `python3-apt` bindings; the runtime Python is newer.
- ansible, python3-apt, python3-venv, kmod, pip and ensurepip are removed from
  the final image on purpose. Rebuild a derived image to add packages.
  `gpg-from-sq` is intentionally preferred over the full classic GnuPG suite
  to satisfy poppler's libgpgme dependency with less attack surface.
- Pin and checksum (`RGA_VERSION`/`RGA_SHA256`) are duplicated in the
  Dockerfile and the test/publish workflows — update all three together.

## Conventions

- Topic-grouped commits; match the existing `git log` style (short imperative
  subject lines).
- Tests use `@pytest.mark.asyncio` with `asyncio_mode = "strict"`.
