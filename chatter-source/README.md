# Mickey Chatbox — private development source

This private repository is the single source of truth for Mickey Chatbox.

## Private-first release pipeline

1. All application development, feature work, tests, fixes, configuration and version changes happen here.
2. On a source update, the private workflow publishes only the public website shell (HTML pages, stylesheet and site icon) to `mickeychatbox-oss/Chatter-Android-Build`. It does not mirror Flutter source code.
3. The private workflow dispatches Android and iPhone/iPad web builds with the exact private commit SHA.
4. Public build workflows temporarily clone this private source revision into the ephemeral GitHub Actions runner, analyze/test/build, and publish outputs.
5. The public repository retains only website files, required workflow definitions, and its README. The compiled iPhone/iPad web app is deployed as the GitHub Pages site artifact; the APK is published as a public GitHub Release asset so website visitors can download it.
6. After a successful Android release, the public APK-return workflow verifies the APK and SHA-256 checksum, then copies the APK and release record into `device-bridge/downloads/` in this private repository.
7. The private source-sync workflow ignores `device-bridge/**`, so returning an APK does not trigger another build.

## Repository responsibilities

- **This private repository:** canonical source, development history, tests, private operational files, release backups and device bridge.
- **Public build repository:** website shell, build/deploy workflow definitions, GitHub Pages deployment and publicly downloadable APK release asset.
- **Temporary runner only:** full Flutter source checkout and intermediate build products; runner workspace is discarded when the job ends.

## Platform distribution

- Android: native ARM64 APK, downloadable from the public website and archived privately after release.
- iPhone/iPad: Flutter web app hosted on GitHub Pages and used through Safari.
- Never commit secrets or signing keys. Keep them in GitHub Actions secrets.
