# Mickey Chatbox independent release operations

Each platform is released independently. A failure or pending check on one platform must not block a platform whose own release workflow succeeds.

## Website / iPhone and iPad browser app

1. Open **Actions → Deploy Chatter website and iPhone web app**.
2. Select **Run workflow** on the `main` branch.
3. Enter the exact 40-character private Chatter commit SHA in `source_sha`.
4. Start the workflow. It independently runs Flutter analysis, tests, web release compilation, Pages packaging and deployment.
5. The existing Pages site is replaced only if this workflow reaches the successful Deploy website step. A failed build leaves the previous deployment in place.

Workflow: `.github/workflows/pages.yml`

## Android release APK

1. Open **Actions → Chatter Android verification and release build**.
2. Select **Run workflow** on the `main` branch.
3. Enter the exact 40-character private Chatter commit SHA in `source_sha`.
4. Start the workflow. It independently runs analysis, tests, signed release APK compilation, package/version/SDK/signature checks and GitHub Release publication.
5. The existing latest APK release is not changed unless all preceding steps pass and the publish step succeeds.

Workflow: `.github/workflows/android.yml`

## Release discipline

- Use a source SHA that has already passed the relevant platform validation.
- Do not use a debug artifact as a production Android release.
- Do not wait for iOS native compilation to publish a passing website or Android release.
- Do not overwrite a working platform with an unsuccessful build.
- Record the exact source SHA and workflow run URL for every deployment.
- Website and Android workflow runs are separate; start either one without waiting for the other.
- Native iOS IPA signing/distribution is a separate release path and is not implied by a successful iPhone/iPad browser deployment.
