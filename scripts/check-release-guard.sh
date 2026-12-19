#!/usr/bin/env bash
# Validate the checkout before building, and again before permanent signing.
set -euo pipefail

readonly PINNED_SIGNING_CERT_SHA256="708d7a231f8ba86815ab3c2057526f0df31f8448860d0deff23ec200300bf563"
readonly tag_pattern='^v[0-9]+\.[0-9]+\.[0-9]+$'

fail() {
  echo "::error::$*" >&2
  exit 1
}

version_from_pubspec() {
  sed -n '/^version:/ { s/^version:[[:space:]]*//; s/[[:space:]]*$//; p; }'
}

current_version() {
  version_from_pubspec < pubspec.yaml
}

check_release() {
  local version=$1 code=$2 tag tags previous prior_code out commit
  [[ ${REF_TYPE:-} == tag ]] || fail "A release requires a tag."
  [[ ${REF_NAME:-} =~ $tag_pattern ]] || fail "Expected a vX.Y.Z tag."
  [[ $REF_NAME == "v$version" ]] || fail "Tag does not match pubspec.yaml."
  commit="$(git rev-parse HEAD)" || fail "Cannot resolve HEAD."
  git merge-base --is-ancestor "$commit" refs/remotes/origin/main || fail "Tagged commit is not on main."

  if out="$(gh release view "$REF_NAME" 2>&1)"; then
    fail "A release for $REF_NAME already exists."
  elif ! grep -Eiq '^release not found[[:space:]]*$|^HTTP 404: Not Found .*[/]releases/tags/' <<< "$out"; then
    fail "Cannot check release existence for $REF_NAME. Check GitHub access and retry."
  fi

  tags="$(git tag --list 'v*')" || fail "Cannot list version tags."
  while IFS= read -r tag; do
    [[ $tag =~ $tag_pattern && $tag != "$REF_NAME" ]] || continue
    previous="$(git show "$tag:pubspec.yaml" | version_from_pubspec)" || fail "Cannot read $tag:pubspec.yaml."
    [[ $previous =~ ^[0-9]+\.[0-9]+\.[0-9]+\+([1-9][0-9]*)$ ]] || fail "Invalid version at $tag."
    prior_code=${BASH_REMATCH[1]}
    # Compare decimal strings without overflowing shell arithmetic.
    if (( ${#code} < ${#prior_code} )) ||
        { (( ${#code} == ${#prior_code} )) && [[ ! $code > $prior_code ]]; }; then
      fail "versionCode must exceed $prior_code at $tag."
    fi
  done <<< "$tags"
}

validate() {
  local release version code value cert
  [[ "$(git rev-parse --is-shallow-repository)" == false ]] || fail "A full checkout is required."
  git rev-parse --verify --quiet refs/remotes/origin/main >/dev/null || fail "Missing origin/main."
  value="$(current_version)" || fail "Cannot read pubspec.yaml."
  [[ $value =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+([1-9][0-9]*)$ ]] || fail "Expected version: X.Y.Z+positiveInteger."
  version=${BASH_REMATCH[1]}
  code=${BASH_REMATCH[2]}

  case "${EVENT:-}" in
    push) release=true ;;
    workflow_dispatch)
      case "${DRY_RUN:-}" in
        true) release=false ;;
        false) release=true ;;
        *) fail "Invalid dry_run value." ;;
      esac ;;
    *) fail "Unsupported release event." ;;
  esac

  if [[ ${1:-} == --require-signing-cert ]]; then
    cert="$(printf '%s' "${SIGNING_CERT_SHA256:-}" | tr -d ': \r\n' | tr 'A-F' 'a-f')"
    [[ $cert =~ ^[0-9a-f]{64}$ && $cert == "$PINNED_SIGNING_CERT_SHA256" ]] ||
      fail "Missing or incorrect signing certificate."
  fi
  if [[ $release == true ]]; then
    check_release "$version" "$code"
  fi
  if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    printf 'release=%s\nversion=%s\nversion_code=%s\napk=BookAudioReader-%s.apk\n' \
      "$release" "$version" "$code" "$version" >> "$GITHUB_OUTPUT"
  fi
  echo "Version $version+$code, release=$release"
}

# Fixtures live only in the test subshell. No credentials, network or temporary Git history.
fixture() (
  local scenario=$1 shallow=false main=true ancestor=true published=false fixture_version=1.2.3+5
  local EVENT=push DRY_RUN=false REF_TYPE=tag REF_NAME=v1.2.3
  unset SIGNING_CERT_SHA256 GITHUB_OUTPUT
  current_version() { echo "$fixture_version"; }
  git() {
    case "$*" in
      'rev-parse --is-shallow-repository') echo "$shallow" ;;
      'rev-parse --verify --quiet refs/remotes/origin/main') "$main" ;;
      'rev-parse HEAD') echo HEAD ;;
      'merge-base --is-ancestor HEAD refs/remotes/origin/main') "$ancestor" ;;
      'tag --list v*') printf '%s\n' v1.2.1 v1.2.2 v1.2.3 v9 v-test ;;
      'show v1.2.1:pubspec.yaml') echo 'version: 1.2.1+4' ;;
      'show v1.2.2:pubspec.yaml') echo 'version: 1.2.2+3' ;;
      'show v1.2.3:pubspec.yaml') echo 'version: 1.2.3+5' ;;
      'show v9:pubspec.yaml'|'show v-test:pubspec.yaml') echo 'version: 9.0.0+99' ;;
      *) return 2 ;;
    esac
  }
  gh() {
    [[ $* == 'release view v1.2.3' ]] || return 2
    if [[ $published == true ]]; then return 0; fi
    if [[ $published == unknown ]]; then echo "HTTP 401"; else echo "release not found"; fi
    return 1
  }
  case "$scenario" in
    shallow) shallow=true ;;
    missing-main) main=false ;;
    off-main) ancestor=false ;;
    missing-cert) ;;
    wrong-cert) SIGNING_CERT_SHA256=${PINNED_SIGNING_CERT_SHA256/7/0} ;;
    valid-cert) SIGNING_CERT_SHA256="$(sed 's/../&:/g' <<< "${PINNED_SIGNING_CERT_SHA256^^}")" ;;
    branch) EVENT=workflow_dispatch; REF_TYPE=branch ;;
    mismatch) REF_NAME=v1.2.4 ;;
    v9|v-test) REF_NAME=$scenario ;;
    equal) fixture_version=1.2.3+4 ;;
    lower) fixture_version=1.2.3+2 ;;
    zero) fixture_version=1.2.3+0 ;;
    exists) published=true ;;
    unknown) published=unknown ;;
    rerun) EVENT=workflow_dispatch ;;
    dry) EVENT=workflow_dispatch; DRY_RUN=true; REF_TYPE=branch; ancestor=false ;;
    event) EVENT=pull_request ;;
    invalid-dry) EVENT=workflow_dispatch; DRY_RUN='' ;;
  esac
  shift
  validate "$@"
)

expect_result() {
  local scenario=$1 expected=$2 out status=0
  shift 2
  out="$(fixture "$scenario" "$@" 2>&1)" || status=$?
  [[ $out == *"$expected"* ]] || fail "$scenario returned: $out"
  if [[ $expected == release=* ]]; then
    [[ $status == 0 ]] || fail "$scenario should pass."
  else
    [[ $status == 1 ]] || fail "$scenario should fail."
  fi
}

self_test() {
  expect_result shallow 'full checkout'
  expect_result missing-main 'Missing origin/main'
  expect_result off-main 'not on main'
  expect_result missing-cert 'incorrect signing certificate' --require-signing-cert
  expect_result wrong-cert 'incorrect signing certificate' --require-signing-cert
  expect_result valid-cert release=true --require-signing-cert
  expect_result branch 'requires a tag'
  expect_result mismatch 'does not match'
  expect_result v9 'Expected a vX.Y.Z'
  expect_result v-test 'Expected a vX.Y.Z'
  expect_result equal 'versionCode must exceed'
  expect_result lower 'versionCode must exceed'
  expect_result zero 'Expected version'
  expect_result exists 'already exists'
  expect_result unknown 'Cannot check release'
  expect_result rerun release=true
  expect_result dry release=false
  expect_result event 'Unsupported release event'
  expect_result invalid-dry 'Invalid dry_run'

  local EVENT=workflow_dispatch DRY_RUN=true REF_TYPE=branch GITHUB_OUTPUT='' out
  if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then
    if out="$(validate 2>&1)" || [[ $out != *'full checkout'* ]]; then
      fail "Expected shallow checkout rejection."
    fi
  else
    validate
  fi
  echo "Release guard self-test passed."
}

case "$#:${1:-}" in
  0:|1:--require-signing-cert) validate "$@" ;;
  1:--self-test) self_test ;;
  *) fail "Usage: $0 [--require-signing-cert | --self-test]" ;;
esac
