# datasette-ripgrep

[![PyPI](https://img.shields.io/pypi/v/datasette-ripgrep.svg)](https://pypi.org/project/datasette-ripgrep/)
[![Changelog](https://img.shields.io/github/v/release/simonw/datasette-ripgrep?include_prereleases&label=changelog)](https://github.com/simonw/datasette-ripgrep/releases)
[![Tests](https://github.com/simonw/datasette-ripgrep/workflows/Test/badge.svg)](https://github.com/simonw/datasette-ripgrep/actions?query=workflow%3ATest)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](https://github.com/simonw/datasette-ripgrep/blob/main/LICENSE)

Web interface for searching your code using [ripgrep](https://github.com/BurntSushi/ripgrep) — or [ripgrep-all](https://github.com/phiresky/ripgrep-all), which also searches inside PDFs, Office documents, e-books and archives — built as a [Datasette](https://datasette.io/) plugin

For background on this project see [datasette-ripgrep: deploy a regular expression search engine for your source code](https://simonwillison.net/2020/Nov/28/datasette-ripgrep/).

## Demo

Try this plugin out at https://ripgrep.datasette.io/-/ripgrep - where you can run regular expression searches across the source code of Datasette and all of the `datasette-*` plugins belonging to the [simonw GitHub user](https://github.com/simonw).

Some example searches:

- [with.\*AsyncClient](https://ripgrep.datasette.io/-/ripgrep?pattern=with.*AsyncClient) - regular expression search for `with.*AsyncClient`
- [.plugin_config, literal=on](https://ripgrep.datasette.io/-/ripgrep?pattern=.plugin_config\(&literal=on) - a non-regular expression search for `.plugin_config(`
- [with.\*AsyncClient glob=datasette/\*\*](https://ripgrep.datasette.io/-/ripgrep?pattern=with.*AsyncClient&glob=datasette%2F%2A%2A) - search for that pattern only within the `datasette/` top folder
- ["sqlite-utils\[">\] glob=setup.py](https://ripgrep.datasette.io/-/ripgrep?pattern=%22sqlite-utils%5B%22%3E%5D&glob=setup.py) - a regular expression search for packages that depend on either `sqlite-utils` or `sqlite-utils>=some-version`
- [test glob=!\*.html](https://ripgrep.datasette.io/-/ripgrep?pattern=test&glob=%21*.html) - search for the string `test` but exclude results in HTML files

## Installation

Install this plugin in the same environment as Datasette.

    $ datasette install datasette-ripgrep

The `rg` executable needs to be [installed](https://github.com/BurntSushi/ripgrep/blob/master/README.md#installation) such that it can be run by this tool.

Optionally also install [ripgrep-all](https://github.com/phiresky/ripgrep-all) (`rga`, plus `rga-preproc` which it shells out to) to enable searching inside PDFs, Office documents, e-books and archives. rga needs external helper tools for some adapters: `pdftotext` (poppler-utils) for PDFs, `pandoc` for Office documents and e-books, and `unzip`/`tar` for archives.

## Usage

This plugin requires configuration: it needs to a `path` setting so that it knows where to run searches.

Create a `datasette.yaml` file that looks like this:

```yaml
plugins:
  datasette-ripgrep:
    path: /path/to/your/files
```

Now run Datasette using `datasette --config datasette.yaml`. The plugin will add an interface at `/-/ripgrep` for running searches.

## Plugin configuration

The `"path"` configuration is required. Optional extra configuration options are:

- `time_limit` - floating point number. The `rg` process will be terminated if it takes longer than this limit. The default is one second, `1.0`.
- `max_lines` - integer. The `rg` process will be terminated if it returns more than this number of lines. The default is `2000`.
- `engine` - `"rg"` (the default) or `"rga"`. Use `"rga"` to search inside binary documents and archives in addition to plain text files. Individual searches can also select the engine with the `?engine=rga` query string argument, or with the "Search inside documents" checkbox shown when `rga` is installed.
- `rga_accurate` - boolean, default `false`. Pass `--rga-accurate` to `rga`, which detects file types by their magic bytes instead of by extension. Slower, but finds content in files with missing or misleading extensions.

Notes on rga results:

- ripgrep-all does not report line numbers (preprocessed content is virtual), so rga matches link to the containing file rather than a line anchor.
- Matches inside archives prefix the line with the path inside the archive, for example `inner.txt: matched text`.
- rga needs a writable cache directory — set `XDG_CACHE_DIR` if `HOME` is not writable.

## Running in Docker

A hardened container image is provided. It runs Datasette as an unprivileged
user, has the [DevSec OS hardening baseline](https://dev-sec.io/) applied at
build time, and ships `rg`, `rga`, poppler-utils and pandoc.

Build and scan it:

    docker build -t datasette-ripgrep .
    trivy image --severity CRITICAL --ignore-unfixed --exit-code 1 datasette-ripgrep

Run it read-only and rootless, with the directory to search mounted at `/data`:

    docker run --rm -p 8001:8001 \
      --read-only --tmpfs /tmp:exec \
      --tmpfs /home/datasette/.cache:rw,mode=1777 \
      --cap-drop ALL --security-opt no-new-privileges \
      -v /path/to/your/files:/data:ro \
      datasette-ripgrep

The default configuration (`deploy/datasette.yaml`) searches `/data` with
`engine: rga` and a 10 second time limit. Mount your own config over
`/config/datasette.yaml` to change that. The tmpfs for
`/home/datasette/.cache` is where rga keeps its config and extracted-text
cache; `mode=1777` is needed because Docker tmpfs mounts are root-owned.

A Docker Compose file applying the same hardened settings is included:

    docker compose up --build

By default it searches an empty `./data` directory and publishes the web
interface on localhost port 8001. Set the search root, config file, bind
address or port with environment variables:

    DATASETTE_RIPGREP_DATA=/path/to/your/files \
    DATASETTE_RIPGREP_CONFIG=/path/to/datasette.yaml \
    DATASETTE_RIPGREP_BIND=0.0.0.0 \
    DATASETTE_RIPGREP_PORT=8001 \
    docker compose up --build

The image intentionally has no `pip`, `apt` lists or Ansible inside — create
a derived image to add packages. See `AGENTS.md` for more details.

## Development

To set up this plugin locally, first checkout the code. Then create a new virtual environment:

    cd datasette-ripgrep
    python3 -mvenv venv
    source venv/bin/activate

Or if you are using `pipenv`:

    pipenv shell

Now install the dependencies and tests:

    pip install -e '.[test]'

To run the tests:

    pytest
