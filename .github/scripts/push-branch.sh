#!/usr/bin/env bash
# Publish a freshly built update branch. The checkout keeps no credentials on
# disk, so the token is passed for this one command only.
set -euo pipefail
branch="$1"
auth="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)"
git -c "http.extraheader=$auth" push -f origin "$branch"
