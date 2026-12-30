#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_binary="$(mktemp -t astrolabe-skill-tool-tests)"
trap 'rm -f "$test_binary"' EXIT

xcrun swiftc -o "$test_binary" \
  "$repo_root/Tests/SkillToolIntentTests.swift" \
  "$repo_root/LocalModels/App/SkillLibrary.swift" \
  "$repo_root/LocalModels/App/SkillMentions.swift" \
  "$repo_root/LocalModels/Tools/ChatToolIntent.swift" \
  "$repo_root/LocalModels/Telegram/TelegramTypes.swift" \
  "$repo_root/LocalModels/Telegram/TelegramDateRange.swift" \
  "$repo_root/LocalModels/Telegram/TelegramSearch.swift" \
  "$repo_root/LocalModels/Telegram/TelegramFormattedText.swift" \
  "$repo_root/LocalModels/Tools/ChatToolPreferences.swift" \
  "$repo_root/LocalModels/Tools/SkillWriteRequest.swift" \
  "$repo_root/LocalModels/Tools/WebPage.swift" \
  "$repo_root/LocalModels/Tools/WebPageText.swift" \
  "$repo_root/LocalModels/Tools/WebPageNavigation.swift" \
  "$repo_root/LocalModels/Tools/WebChatTools.swift"
"$test_binary"
