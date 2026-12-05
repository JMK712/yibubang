---
name: dev-build
description: Watch the fork's Windows and Android dev push builds for an exact commit and download verified artifacts.
---

Use the project's existing build instructions if present. Confirm repository, branch, and exact SHA.
An authorized push to `JMK712/yibubang:dev` triggers both builds; do not dispatch duplicates or trigger release publication.
Reuse existing GitHub CLI authorization; never write credentials into this project.
Run `node scripts/fetch-dev-builds.mjs <full-commit-sha>`. Requires Node, GitHub CLI and tar. If needed, set `GH_EXE` to the installed gh executable path.
Report the exact SHA, run links, file paths, and checksums, or blockers. Do not substitute an older green run or install the APK.
The fork APK may be debug-signed. Check package ID, signing certificate and version before offering a data-preserving update.
