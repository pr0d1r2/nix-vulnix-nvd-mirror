#!/usr/bin/env bash
set -Eeuo pipefail

workflow="$(cd "$(dirname "$0")" && pwd)/.github/workflows/mirror.yml"
ci_workflow="$(cd "$(dirname "$0")" && pwd)/.github/workflows/ci.yml"
lock_workflow="$(cd "$(dirname "$0")" && pwd)/.github/workflows/update-nixpkgs-lock.yml"
repo_dir="$(cd "$(dirname "$0")" && pwd)"

assert_contains() {
  local description="$1" pattern="$2"
  if ! grep -Eq -- "$pattern" "$workflow"; then
    echo "FAIL: $description" >&2
    exit 1
  fi
  echo "PASS: $description"
}

assert_contains "mirror is gated by the reusable CI workflow" 'uses: \./\.github/workflows/ci\.yml'
if ! grep -Eq -- 'workflow_call:' "$ci_workflow"; then
  echo "FAIL: CI workflow is callable by mirror" >&2
  exit 1
fi
echo "PASS: CI workflow is callable by mirror"
while IFS= read -r action_reference; do
  case "$action_reference" in
    ./*) ;;
    *)
      if [[ ! "$action_reference" =~ ^[^/]+/[^@]+@[0-9a-f]{40}$ ]]; then
        echo "FAIL: CI workflow action is not pinned to a full commit SHA: $action_reference" >&2
        exit 1
      fi
  esac
done < <(awk '$1 == "uses:" { print $2 }' "$ci_workflow")
echo "PASS: CI workflow actions are SHA-pinned"
assert_contains "mirror waits for checks" 'needs: check'
assert_contains "download receives the optional NVD API key secret" 'NVD_API_KEY: \$\{\{ secrets\.NVD_API_KEY \}\}'
if ! grep -Eq 'if \[ -n "\$\{NVD_API_KEY:-\}" \]; then' "$repo_dir/download.sh"; then
  echo "FAIL: download must tolerate an absent NVD_API_KEY" >&2
  exit 1
fi
echo "PASS: download tolerates an absent NVD_API_KEY"
assert_contains "checkout fetches full history for lock commits" 'fetch-depth: 0'
assert_contains "lock publication fetches main explicitly before rebasing" 'git fetch origin main'
assert_contains "lock publication rebases the detached checkout" 'git rebase origin/main'
if grep -Eq 'git pull --rebase origin main' "$workflow"; then
  echo "FAIL: lock publication must not pull from a detached checkout" >&2
  exit 1
fi
echo "PASS: lock publication does not pull from a detached checkout"
assert_contains "feed hashes use Nix SRI format" 'nix hash file --sri --type sha256'
assert_contains "flat feed paths are pre-seeded" 'nix-store --add-fixed sha256'
assert_contains "all local feeds are pre-seeded in one command" 'nix-store --add-fixed sha256 public/\*\.json\.gz'
assert_contains "the nvd-cache package is built" 'nix build -L \.#nvd-cache'
assert_contains "Cachix receives an auth token" 'authToken:.*CACHIX_AUTH_TOKEN'
assert_contains "the cache output is explicitly pushed" 'cachix push pr0d1r2'
assert_contains "cache retention is limited to seven days" 'cachix pin.*--keep-days 7'
assert_contains "feed-lock commits skip redundant CI" '\[skip ci\]'
assert_contains "Pages write permission is granted" 'pages: write'
assert_contains "Pages deployment has an OIDC token" 'id-token: write'
assert_contains "Pages deployment uses the GitHub Pages environment" 'environment: github-pages'
assert_contains "Pages artifact is uploaded" 'actions/upload-pages-artifact@'
assert_contains "Pages artifact is deployed" 'actions/deploy-pages@'

if grep -Eq 'peaceiris/actions-gh-pages|force_orphan|gh-pages' "$workflow"; then
  echo "FAIL: workflow must not publish a gh-pages branch" >&2
  exit 1
fi
echo "PASS: workflow has no gh-pages branch deployment"

# §B.27: main is protected (a PR is required), so the lock lands through a PR
# the workflow merges itself, and it lands AFTER the cache is published — a
# refused lock push must never again skip the build and the Cachix push.
if grep -Eq 'git push origin HEAD:main' "$workflow"; then
  echo "FAIL: the lock must not be pushed straight to protected main" >&2
  exit 1
fi
echo "PASS: the lock is not pushed straight to protected main"
assert_contains "the lock lands through a pull request" 'gh pr create'
assert_contains "the workflow merges its own lock pull request" 'gh pr merge'
assert_contains "the lock uses the repository's supported merge strategy" 'gh pr merge.*--rebase.*--delete-branch'
if grep -Eq 'gh pr merge.*--merge|gh pr merge.*--squash' "$workflow"; then
  echo "FAIL: the lock must not request a merge-commit strategy" >&2
  exit 1
fi
echo "PASS: the lock does not request a merge-commit strategy"
assert_contains "the job may open pull requests" 'pull-requests: write'
lock_line="$(grep -n 'name: Publish feed lock' "$workflow" | cut -d: -f1)"
pin_line="$(grep -n 'cachix pin' "$workflow" | cut -d: -f1)"
if [ -z "$lock_line" ] || [ -z "$pin_line" ] || [ "$lock_line" -lt "$pin_line" ]; then
  echo "FAIL: the lock is published after the cache, so its failure cannot skip it" >&2
  exit 1
fi
echo "PASS: the lock is published after the cache"

for pattern in \
  "cron: '0 5 * * *'" \
  'nix flake update nixpkgs-lock' \
  'old_rev=' \
  'new_rev=' \
  'gh pr create' \
  'actions/checkout@df4cb1c069e1874edd31b4311f1884172cec0e10' \
  'cachix/install-nix-action@8aa03977d8d733052d78f4e008a241fd1dbf36b3'; do
  if ! grep -Fq -- "$pattern" "$lock_workflow"; then
    echo "FAIL: nixpkgs-lock workflow missing $pattern" >&2
    exit 1
  fi
done
echo "PASS: nixpkgs-lock workflow updates only changed locks and opens PRs"

if grep -Eq '@(main|master|v[0-9])([[:space:]]|$)' "$lock_workflow"; then
  echo "FAIL: nixpkgs-lock workflow has an unpinned action" >&2
  exit 1
fi
echo "PASS: nixpkgs-lock workflow actions are SHA-pinned"

for workflow_file in "$ci_workflow" "$workflow" "$lock_workflow"; do
  if ! grep -Fq 'nix develop .#default --command' "$workflow_file"; then
    echo "FAIL: $workflow_file must run project commands inside the dev shell" >&2
    exit 1
  fi
done
echo "PASS: project workflow commands run inside nix develop"
if ! grep -Fq 'nix develop .#default --command nix run .#confirm' "$ci_workflow"; then
  echo "FAIL: CI must run the materialization confirmation app" >&2
  exit 1
fi
echo "PASS: CI runs the materialization confirmation app"
echo "Workflow regression checks passed"
