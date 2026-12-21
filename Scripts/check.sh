#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/prepare-ladybug.sh
build="$PWD/build/checks"
mkdir -p "$build" "$PWD/build/module-cache"
swiftflags=(-swift-version 5 -warnings-as-errors -module-cache-path "$PWD/build/module-cache" -target "$(uname -m)-apple-macos14.0")
graphflags=(-I Sources/CLadybug -L Vendor/ladybug/lib -llbug -Xlinker -rpath -Xlinker "$PWD/Vendor/ladybug/lib")
check() {
  local name="$1"
  shift
  swiftc "${swiftflags[@]}" "$@" "Tests/${name}Checks.swift" -o "$build/$name"
  "$build/$name"
}
check Evidence Sources/MyKG/Evidence.swift
check Library Sources/MyKG/Library.swift
check Wiki Sources/MyKG/{Library,KnowledgeWiki}.swift
check WikiRetrieval Sources/MyKG/{Library,KnowledgeWiki,WikiRetrieval,MemoSearch}.swift
check ExtractionContext Sources/MyKG/{ExtractionContext,Library}.swift
check GraphExtraction Sources/MyKG/{GraphExtraction,ExtractionContext,Library,Evidence}.swift
check KnowledgeLookup Sources/MyKG/{KnowledgeLookup,ExtractionContext,Library,Evidence}.swift
# The optional isolated-keychain test uses the macOS file-keychain creation API.
model=(Sources/MyKG/{ModelService,ChatGPTAuth,ChatGPTPlan,CodexCLI,ModelCatalog,Evidence,LayaJudge}.swift)
check Provider -no-warnings-as-errors "${model[@]}"
# Keep the isolation support limited to these four independently compiled programs.
check Laya "${model[@]}" Tests/ModelTestSupport.swift
check Connection "${model[@]}" Tests/ModelTestSupport.swift
check Codex "${model[@]}" Tests/ModelTestSupport.swift
check ChatGPTPlan "${model[@]}" Tests/ModelTestSupport.swift
check ChatGPTAuth "${model[@]}"
check Graph "${graphflags[@]}" Sources/MyKG/GraphIndex.swift
check GraphExploration "${graphflags[@]}" Sources/MyKG/{GraphExploration,GraphIndex,Library}.swift
workspace=(Sources/MyKG/{AttachmentFiles,Library,KnowledgeWiki,WikiRetrieval,MemoSearch,WikiContext,GraphIndex,GraphExtraction,ExtractionContext,KnowledgeLookup,Workspace}.swift "${model[@]}")
check Workspace "${graphflags[@]}" "${workspace[@]}" Tests/TopicSearchFixture.swift
check StorageContract "${graphflags[@]}" "${workspace[@]}"
check QueryContract "${graphflags[@]}" "${workspace[@]}"
check WikiProvenance "${graphflags[@]}" "${workspace[@]}"
check ConceptIdentity "${graphflags[@]}" "${workspace[@]}"
check ClaimCorrection "${graphflags[@]}" "${workspace[@]}"
check Clipboard Sources/MyKG/{DraftEditor,AttachmentFiles,Library,Evidence}.swift
