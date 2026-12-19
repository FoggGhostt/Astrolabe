#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d -t astrolabe-skills-tests)"
trap 'rm -rf "$test_dir"' EXIT

xcrun swiftc -o "$test_dir/mentions" \
  "$repo_root/Tests/SkillMentionsTests.swift" \
  "$repo_root/LocalModels/App/SkillLibrary.swift" \
  "$repo_root/LocalModels/App/SkillMentions.swift" \
  "$repo_root/LocalModels/App/SkillPrompt.swift"
"$test_dir/mentions"

xcrun swiftc -o "$test_dir/library" \
  "$repo_root/Tests/SkillLibraryTests.swift" \
  "$repo_root/LocalModels/App/SkillLibrary.swift"
"$test_dir/library"

"$repo_root/Scripts/test-skill-tool-intent.sh"
