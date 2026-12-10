# MV Tool Mobile

This is the canonical Android repository. Base further work on this repository's current main, retaining already-implemented features.

- Preserve the drawing layout editor, whole-photo fit with black margins, and double-back exit when changing other features.
- Preserve the Android application ID and existing sideload signing key so upgrades keep projects.
- Before a new APK release, increment both version name and build number in mobile/pubspec.yaml. Do not overwrite a release from another commit with the same version.
- Run Flutter analyze and tests for UI changes, and the appropriate Rust tests and clippy checks for engine changes. The CI workflow covers both.
- Integrate changes into this repository's main and verify the matching Release asset before reporting a GitHub deployment as complete. A locally built APK does not mean main or Release was updated.
- The user authorizes necessary source edits, commits, main integration, APK builds, and Releases for this project. If an action is blocked, do not repeat it; report the exact action and returned reason. Do not use browser automation unless the user explicitly changes that preference.
- Do not change docs/MANUAL.md unless asked.
