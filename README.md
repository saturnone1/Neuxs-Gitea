# Neuxs-Gitea Air-Gapped Platform

[한국어](README.ko.md) · **English**

> Configuration repository for an air-gapped development platform: Gitea for source and packages, Harbor for container images, and Gitea Runner for CI/CD.

![Gitea](https://img.shields.io/badge/Gitea-1.27.0-609926)
![Harbor](https://img.shields.io/badge/Harbor-2.15.2-60B932)
![Runner](https://img.shields.io/badge/Gitea%20Runner-1.0.0-609926)
![Scripts](https://img.shields.io/badge/scripts-PowerShell%20%7C%20Python-5391FE)

The current configuration and installers live in [`gitea-eval/`](gitea-eval/); the older `build`, `client`, `server`, `scripts` and `payload` folders are history and reference material from the previous Nexus setup.

## Features

- **Gitea** — Git repositories, issues and pull requests, Actions, and NuGet / npm / PyPI package registries.
- **Harbor** — Docker/OCI registry with one project per origin registry.
- **Gitea Runner** — CI/CD on Rocky Linux 9/10 with .NET SDK 8/9/10 job environments.
- **Offline-first** — scripts to prepare, validate and transfer the air-gap bundle, verify offline package sets (npm, NuGet, Python, React/.NET) and migrate from Nexus.
- **Default ports** — Gitea HTTPS `14500`, Git SSH `14522`, Harbor HTTPS `14543`.

## Architecture

```mermaid
flowchart LR
  dev[Developer PC<br/>git · npm · NuGet · pip · docker] -- "HTTPS / SSH" --> gitea[Gitea<br/>repos · Actions · packages]
  dev --> harbor[Harbor<br/>OCI images]
  gitea --> runner[Gitea Runner<br/>Rocky Linux + .NET SDK]
  runner --> harbor
  bundle[Offline bundle<br/>SFTP / secure media] -. one-time import .-> gitea
  bundle -.-> harbor
```

## Quick start

1. Read [`gitea-eval/README.md`](gitea-eval/README.md) for the full composition.
2. Install the server: [`gitea-eval/docs/01-서버-설치.md`](gitea-eval/docs/01-서버-설치.md).
3. Configure developer PCs: [`gitea-eval/docs/02-클라이언트-설정.md`](gitea-eval/docs/02-클라이언트-설정.md).
4. Learn repository and package use: [`gitea-eval/docs/03-Gitea-사용.md`](gitea-eval/docs/03-Gitea-사용.md).

Dry-run validation from an administrator PowerShell, then install with your server's address (the installer takes `-ServerIP`):

```powershell
cd gitea-eval
.\setup-airgap-platform.ps1 -ValidateOnly
.\setup-airgap-platform.ps1 -ServerIP <your-server-ip> -OpenFirewall
```

Real Gitea/Harbor data, offline images, certificate private keys and administrator credentials are never committed; the offline bundle travels separately by SFTP or secure media. The generated CA private key stays inside the server bundle only.

## Requirements

A Windows administrator PowerShell for the setup scripts, Docker on the server, and an offline bundle prepared on a connected machine. Documentation is in Korean.

## License

No license file is present in this repository, so all rights are reserved by the owner by default. Gitea, Harbor and the mirrored packages and images keep their own upstream licenses.
