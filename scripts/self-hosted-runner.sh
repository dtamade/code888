#!/usr/bin/env sh
# code888 self-hosted GitHub Actions runner bootstrap (P03a).
#
# The hosted ubuntu-latest runner is the default; a self-hosted Linux runner is
# the fallback when hosted minutes are unavailable or when the perf lane needs
# a dedicated machine. This script only prepares one runner directory:
# it never edits repository settings and never prints the registration token.
#
# Usage:
#   scripts/self-hosted-runner.sh configure --url <repo-url> --token <token> \
#     [--name code888-linux-1] [--labels self-hosted,linux,perf] \
#     [--version 2.321.0] [--sha256 <tarball-sha256>] [--dir ~/actions-runner] \
#     [--service]
#   scripts/self-hosted-runner.sh verify [--dir ~/actions-runner]
#   scripts/self-hosted-runner.sh print-labels [--dir ~/actions-runner]
#
# Requirements: Linux x86_64, curl, tar, git, and a C toolchain for the repo
# gates. `--sha256` (or RUNNER_SHA256) is mandatory: release artifacts are
# pinned, and a runner tarball is no exception.
set -eu

DEFAULT_VERSION="2.321.0"
DEFAULT_DIR="${HOME}/actions-runner"

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
}

die() {
  echo "self-hosted-runner: $*" >&2
  exit 1
}

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

configure() {
  url=""
  token="${RUNNER_TOKEN:-}"
  name="$(hostname 2>/dev/null || echo code888-runner)"
  labels="self-hosted,linux"
  version="${RUNNER_VERSION:-$DEFAULT_VERSION}"
  sha="${RUNNER_SHA256:-}"
  dir="$DEFAULT_DIR"
  service=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --url) url="$2"; shift 2 ;;
      --token) token="$2"; shift 2 ;;
      --name) name="$2"; shift 2 ;;
      --labels) labels="$2"; shift 2 ;;
      --version) version="$2"; shift 2 ;;
      --sha256) sha="$2"; shift 2 ;;
      --dir) dir="$2"; shift 2 ;;
      --service) service=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown configure option: $1" ;;
    esac
  done
  [ -n "$url" ] || die "--url is required (https://github.com/<owner>/<repo>)"
  [ -n "$token" ] || die "--token or RUNNER_TOKEN is required (repo registration token)"
  [ -n "$sha" ] || die "--sha256 or RUNNER_SHA256 is required (pinned runner tarball)"
  case "$(uname -s)" in Linux) : ;; *) die "only Linux is supported" ;; esac
  case "$(uname -m)" in x86_64|amd64) : ;; *) die "only x86_64 is supported" ;; esac
  need curl
  need tar
  need git

  tarball="actions-runner-linux-x64-${version}.tar.gz"
  archive="${dir}/${tarball}"
  mkdir -p "$dir"
  if [ ! -f "$archive" ]; then
    curl -fL --retry 3 --retry-delay 2 \
      -o "$archive" \
      "https://github.com/actions/runner/releases/download/v${version}/${tarball}"
  fi
  actual=$(sha256sum "$archive" | awk '{print $1}')
  [ "$actual" = "$sha" ] || die "sha256 mismatch for ${tarball}: got ${actual}, want ${sha}"

  tar -xzf "$archive" -C "$dir"
  if [ -f "${dir}/.runner" ]; then
    echo "self-hosted-runner: ${dir} is already configured; re-run with a fresh --dir to reconfigure"
  else
    # --unattended keeps config.sh non-interactive; token is never echoed.
    (cd "$dir" && ./config.sh --unattended --url "$url" --token "$token" \
      --name "$name" --labels "$labels" --work _work)
  fi
  if [ "$service" = "1" ]; then
    (cd "$dir" && sudo ./svc.sh install && sudo ./svc.sh start)
  else
    echo "self-hosted-runner: configured; start with: (cd \"$dir\" && ./run.sh)"
    echo "self-hosted-runner: or install a service: (cd \"$dir\" && sudo ./svc.sh install && sudo ./svc.sh start)"
  fi
}

verify() {
  dir="$DEFAULT_DIR"
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) dir="$2"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown verify option: $1" ;;
    esac
  done
  [ -d "$dir" ] || die "runner directory missing: $dir"
  [ -x "${dir}/bin/Runner.Listener" ] || die "Runner.Listener missing under ${dir}/bin"
  if [ -f "${dir}/.runner" ]; then
    echo "self-hosted-runner: configured ($dir)"
  else
    echo "self-hosted-runner: extracted but not configured ($dir)"
  fi
  "${dir}/bin/Runner.Listener" --version 2>/dev/null || true
}

case "${1:-}" in
  configure) shift; configure "$@" ;;
  verify) shift; verify "$@" ;;
  -h|--help|"") usage ;;
  *) die "unknown command: $1 (use configure|verify)" ;;
esac
