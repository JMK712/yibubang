---
name: dev-build
description: Watch the fork's Windows and Android dev push builds for an exact commit and download verified artifacts.
---

Use the project's existing build instructions if present. Confirm repository, branch, and exact SHA.
An authorized push to `JMK712/yibubang:dev` triggers both builds; do not dispatch duplicates or trigger release publication.
In Codex, prefer connected GitHub tools: match push runs to the exact commit, then list and download their artifacts and verify GitHub's archive SHA-256. Save the Windows ZIP under its versioned artifact name (append .zip) in Downloads or the requested directory. Never write credentials into this project.
Outside the connected workflow, run `node scripts/fetch-dev-builds.mjs <full-commit-sha> [output-directory]`. Requires Node, an authorized GitHub CLI and tar. If needed, set `GH_EXE` to the installed gh executable path.
Report the exact SHA, run links, file paths, and checksums, or blockers. Do not substitute an older green run or install the APK.
The fork APK may be debug-signed. Check package ID, signing certificate and version before offering a data-preserving update.
