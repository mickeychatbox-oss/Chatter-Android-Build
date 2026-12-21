# Security Policy

This repository is a public website and controlled build/deployment boundary for Mickey Chatbox. Application source and signing material belong in the private `mickeychatbox-oss/Chatter` repository and must not be committed here.

## Reporting a vulnerability

Do not publish exploit details, credentials, private-source excerpts, or user data in public issues. Report suspected vulnerabilities through GitHub's private vulnerability reporting feature when available, or contact the repository owner privately.

## Operational rules

- Do not add application source, secrets, keystores, service-account files, or private user data.
- Do not run production workflows from untrusted pull requests or arbitrary source revisions.
- Only source commits reachable from the private repository's `main` branch may be built or deployed.
- Keep workflow permissions minimal and third-party Actions pinned to immutable commit SHAs.
- Verify production APK identity, signature, and checksum before release.
