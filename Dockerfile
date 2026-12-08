# syntax=docker/dockerfile:1
#
# datasette-ripgrep container image.
#
# - Runs as an unprivileged user (no root).
# - DevSec Ansible hardening baseline (devsec.hardening.os_hardening)
#   is applied to the filesystem at build time.
# - Includes ripgrep, ripgrep-all (rga) and the adapter helpers needed
#   to search inside PDFs, Office documents, e-books and archives.
#
# Build:  docker build -t datasette-ripgrep .
# Scan:   trivy image --severity CRITICAL --exit-code 1 datasette-ripgrep
# Run:    docker run --rm -p 8001:8001 \
#           --read-only --tmpfs /tmp:exec \
#           --tmpfs /home/datasette/.cache:rw,mode=1777 \
#           --cap-drop ALL --security-opt no-new-privileges \
#           -v /path/to/code:/data:ro \
#           datasette-ripgrep

ARG PYTHON_VERSION=3.15
ARG PIP_VERSION=26.3
ARG SETUPTOOLS_VERSION=84.2.1
ARG ANSIBLE_CORE_VERSION=2.22.1
ARG RGA_VERSION=0.10.10
ARG RGA_SHA256=a969c25b182ac84aa672518313b5f741091decf7d93d03a020bcfe517b9ff4e8

# ---------------------------------------------------------------------------
# Stage 1: fetch + verify the pinned rga release
# ---------------------------------------------------------------------------
FROM python:${PYTHON_VERSION}-slim-trixie AS rga
ARG RGA_VERSION
ARG RGA_SHA256
ADD --checksum=sha256:${RGA_SHA256} \
    https://github.com/phiresky/ripgrep-all/releases/download/v${RGA_VERSION}/ripgrep_all-v${RGA_VERSION}-x86_64-unknown-linux-musl.tar.gz \
    /tmp/rga.tar.gz
RUN tar -xzf /tmp/rga.tar.gz -C /tmp \
 && install -m 0755 -D \
      /tmp/ripgrep_all-v${RGA_VERSION}-x86_64-unknown-linux-musl/rga \
      /opt/rga/rga \
 && install -m 0755 -D \
      /tmp/ripgrep_all-v${RGA_VERSION}-x86_64-unknown-linux-musl/rga-preproc \
      /opt/rga/rga-preproc

# ---------------------------------------------------------------------------
# Stage 2: runtime image
# ---------------------------------------------------------------------------
FROM python:${PYTHON_VERSION}-slim-trixie
ARG PYTHON_VERSION
ARG PIP_VERSION
ARG SETUPTOOLS_VERSION
ARG ANSIBLE_CORE_VERSION
ARG RGA_VERSION

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Patch the base OS, then install:
#   ripgrep        - the rg binary rga delegates to
#   poppler-utils  - pdftotext, used by the rga poppler adapter (PDFs)
#   pandoc         - used by the rga pandoc adapter (docx/odt/epub/html)
#   file           - mime detection for --rga-accurate
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && apt-get install -y --no-install-recommends \
      ripgrep \
 # poppler's libgpgme dependency otherwise pulls in the full classic GnuPG
 # suite; gpg-from-sq satisfies it with the smaller Sequoia implementation
      gpg-from-sq \
      poppler-utils \
      pandoc \
      file \
      ca-certificates \
 # python3-apt lets Ansible's package_facts/apt modules work during the
 # hardening step below; python3-venv isolates Ansible's build-time-only
 # dependencies from the runtime Python installation
      python3-apt \
      python3-venv

COPY --from=rga /opt/rga/ /usr/local/bin/

# Apply the DevSec Ansible hardening baseline at build time, then remove
# Ansible again inside the same layer so no build tooling remains in the
# final image.
COPY deploy/ansible/ /tmp/ansible/
RUN pip install --no-cache-dir --upgrade \
      "pip==${PIP_VERSION}" "setuptools==${SETUPTOOLS_VERSION}" \
 # ensurepip's bundled wheels are only needed to bootstrap pip and would
 # otherwise be flagged by vulnerability scanners
 && rm -rf "/usr/local/lib/python${PYTHON_VERSION}/ensurepip" \
 # Ansible runs against the Debian system Python so its python3-apt bindings
 # work even when the runtime Python is a newer upstream release. Keeping
 # Ansible in a virtualenv also means its dependencies never enter the final
 # runtime site-packages.
 && /usr/bin/python3 -m venv --system-site-packages /tmp/ansible-venv \
 && /tmp/ansible-venv/bin/pip install --no-cache-dir --upgrade "pip==${PIP_VERSION}" \
 && /tmp/ansible-venv/bin/pip install --no-cache-dir "ansible-core==${ANSIBLE_CORE_VERSION}" \
 && /tmp/ansible-venv/bin/ansible-galaxy collection install -r /tmp/ansible/requirements.yml \
 # The os_hardening role unconditionally remounts /proc with hidepid=; that
 # is impossible during docker build (no CAP_SYS_ADMIN) and pointless in an
 # image anyway. Guard it behind the hidepid_option variable.
 && sed -i '/state: mounted/a\  when: hidepid_option | int > 0' \
      /root/.ansible/collections/ansible_collections/devsec/hardening/roles/os_hardening/tasks/minimize_access.yml \
 && ANSIBLE_CONFIG=/tmp/ansible/ansible.cfg \
      /tmp/ansible-venv/bin/ansible-playbook /tmp/ansible/harden.yml \
 # python3-apt, python3-venv (and the system python they pull in) were only
 # needed for the hardening run - remove them to shrink the runtime attack surface
 && apt-get purge -y python3-apt python3-venv kmod \
 && apt-get autoremove -y --purge \
 && rm -rf /root/.ansible /tmp/ansible-venv /tmp/ansible /tmp/* /var/lib/apt/lists/*

# Install the plugin (plus test extras omitted - runtime only)
WORKDIR /src
COPY pyproject.toml README.md LICENSE ./
COPY datasette_ripgrep ./datasette_ripgrep
RUN pip install --no-cache-dir . \
 # No package manager ships in the runtime image - rebuild a derived
 # image to add packages. Also removes pip's vendored libraries which
 # otherwise show up as unfixed vulnerabilities in scans.
 && pip uninstall -y pip \
 && rm -rf /src

# Unprivileged runtime user, search-root and config directories
RUN groupadd --system datasette \
 && useradd --system --gid datasette --create-home --shell /usr/sbin/nologin \
      datasette \
 && mkdir -p /data /home/datasette/.cache \
 && chown -R datasette:datasette /data /home/datasette

COPY deploy/datasette.yaml /config/datasette.yaml

USER datasette
# rga writes a config file and its cache DB under the XDG directories;
# point both at the writable cache dir so --read-only works
ENV XDG_CACHE_DIR=/home/datasette/.cache \
    XDG_CONFIG_HOME=/home/datasette/.cache
WORKDIR /data

EXPOSE 8001
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8001/-/versions.json', timeout=4)"]

ENTRYPOINT ["datasette", "serve"]
CMD ["--host", "0.0.0.0", "--port", "8001", "--config", "/config/datasette.yaml"]
