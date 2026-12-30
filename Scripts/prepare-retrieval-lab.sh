#!/bin/bash
# App-only offline fixtures. Never stage a provider, route, developer output or replay file.
set -euo pipefail
dest="${1:?Pass the Kristal resource directory}"
cd "$(dirname "$0")/context_eval"
mkdir -p "$dest/context_eval/blind" "$dest/context_eval/profiles"
cp profiles/{resume-session,verify-original,review-recent}.json "$dest/context_eval/profiles/"
cp lab.py "$dest/retrieval_lab.py"
cp {answers,engine,facets,scoring}.py {discussions,facets,gaps,originals,questions}.json "$dest/context_eval/"
cp blind/{originals,questions}.json "$dest/context_eval/blind/"
