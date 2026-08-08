# Nexus Air-Gapped Repository Bundle

A Sonatype Nexus bundle that lets an isolated network run `docker pull`, `pip install`,
`npm install` and `dotnet add package` **exactly as written upstream** — no rewritten URLs,
no registry paths pasted into every command. Collection, verification, export, restore and
client setup are all scripted.

![Nexus](https://img.shields.io/badge/Sonatype-Nexus%203-1B1C30)
![Docker](https://img.shields.io/badge/images-82-2496ED?logo=docker&logoColor=white)
![PyPI](https://img.shields.io/badge/PyPI-332%20packages-3775A9?logo=pypi&logoColor=white)
![npm](https://img.shields.io/badge/npm-1%2C080%20packages-CB3837?logo=npm&logoColor=white)
![NuGet](https://img.shields.io/badge/NuGet-383%20packages-004880?logo=nuget&logoColor=white)
![verified](https://img.shields.io/badge/offline%20verification-28%2F28%20passed-2EA043)

> Documentation under [`docs/`](docs/) and [`build/README.md`](build/README.md) is in Korean —
> it is the operational runbook for the team that runs this network.

## What this fixes

The previous bundle failed in production three ways. Each root cause and its fix:

| Symptom | Root cause | Fix in this bundle |
|---|---|---|
| `pip` / `docker pull` returned corrupt packages or 404 | Everything lived in **proxy caches only**. A proxy serves the upstream index verbatim but stores only files it has actually fetched — so the moment a client picked the newest version off the index, it 404'd. | Real files are **loaded into hosted repositories**, and on the isolated network each group points at **hosted only**. |
| Things broke one by one starting a day after delivery | `metadataMaxAge=1440` (24 h). On expiry Nexus revalidates against upstream → unreachable → error. | Every proxy switched to `metadataMaxAge=-1`, `negativeCache=off`, `autoBlock=off`, and **offline**. |
| `docker pull` required typing the IP and repository path | No docker connector ports were configured, so only the path form `IP:18081/docker-group/library/redis:8` worked. | **Per-repository connector ports (5000–5004)** plus a **Host-header router (nginx)**. Upstream commands now work unchanged. |

```bash
docker pull redis:8
docker pull mcr.microsoft.com/dotnet/sdk:10.0
docker pull ghcr.io/huggingface/text-embeddings-inference:cpu-1.9
pip install matplotlib
npm install express
dotnet add package Newtonsoft.Json
```

---

## Contents

| Type | Count | Usage |
|---|---:|---|
| Docker images (Docker Hub) | 67 | `docker pull redis:8` |
| Docker images (mcr.microsoft.com) | 14 | `docker pull mcr.microsoft.com/dotnet/sdk:10.0` |
| Docker images (ghcr.io) | 1 | `docker pull ghcr.io/...` |
| Python packages | 332 packages / 342 versions | `pip install matplotlib` |
| npm packages | 1,080 packages / 1,288 versions | `npm install express` |
| NuGet packages | 383 packages / 585 versions | `dotnet add package Serilog` |

Python wheels cover all three targets in use — **linux cp311, linux cp312, windows cp312**.
npm includes the platform-specific optional dependencies for both Linux and Windows
(esbuild, rollup, sharp, and friends), which are easy to miss and fail only at install time.

Full inventory: [docs/반입물목록.md](docs/반입물목록.md) (Korean).

---

## What is not in this repository

The actual data in `payload/` — roughly **28 GB** of split tarballs and Docker image tarballs —
is not tracked by git. This repository holds the **recipe**: configuration, scripts, package
lists and documentation. The payload itself travels by USB, internal storage, or a release
artifact.

Two checksum files *are* committed:
[`payload/SHA256SUMS.txt`](payload/SHA256SUMS.txt) and
[`payload/nexus-data.tar.sha256`](payload/nexus-data.tar.sha256).
They are how you confirm that a payload you received belongs to this commit, and the
`restore` scripts check them before unpacking anything.

```
nexus-airgap-export/
├─ payload/            ← delivered separately (only its checksums live here)
└─ everything else     ← this repository
```

---

## Verification before export (28/28 passed)

Rather than asserting the fixes work, installs were **executed inside clean containers with
upstream blocked**. `registry-1.docker.io`, `pypi.org`, `registry.npmjs.org` and
`api.nuget.org` were all pinned to `127.0.0.1` for the duration, so no result here was
quietly rescued by a live internet connection.

| Check | Result |
|---|---|
| nginx Host routing (mcr / ghcr / quay) | 3/3 |
| `docker pull` — Hub mirror (alpine, redis, python, nginx, postgres) | 5/5 |
| `docker pull` — MCR / GHCR under their original names | 3/3 |
| An image that was *not* bundled **must fail** (jenkins) | passed |
| `pip install` (requests, matplotlib, fastapi, pandas, scikit-learn) | 5/5 |
| `npm install` (express, typescript, axios, vite) | 4/4 |
| `dotnet add package` (Newtonsoft.Json, Serilog, Dapper) | 3/3 |

Beyond that, all **2,904 downloaded archives were opened individually** — zero corrupt — and
1,140 npm metadata documents were reconciled against the tarballs actually held.

That sweep caught two real defects, both fixed and re-verified:

1. **Dependency dedupe dropping versions.** Resolving many packages in one pass lets pip, npm
   and NuGet collapse a dependency to a single version. The version needed to install one of
   those packages *on its own* then never gets downloaded — which is exactly how it will be
   installed on the isolated network.
   (`npm install express` → `No matching version found for content-type@^1.0.5`)
2. **Nexus npm metadata write race.** Uploading two versions of the same package concurrently
   makes Nexus rewrite the packument wholesale, and one version vanishes from the listing.
   The tarball is present in the repository but installs fail — a genuinely confusing state.
   112 packages were exposed to this.

---

## Quick start

### 1. Server (one Nexus host on the isolated network)

```powershell
# Windows
cd D:\nexus-airgap-export
.\scripts\restore.ps1
.\scripts\healthcheck.ps1
```

```bash
# Linux
cd /media/usb/nexus-airgap-export
chmod +x scripts/*.sh client/linux/*.sh    # built on Windows, so the exec bit is missing
sudo ./scripts/restore.sh
./scripts/healthcheck.sh
```

`restore` runs the whole sequence: per-part and per-image SHA256 verification → whole-stream
SHA256 verification → extraction → ownership → image load → start.
**It stops at the first failed check** rather than bringing up a corrupt instance silently.

It streams the split parts straight into `tar` instead of reassembling a combined archive
first, so you only need disk for the extracted size — not twice that.

### 2. Clients (every developer machine)

```powershell
# Windows, elevated PowerShell
.\client\windows\setup-client.ps1 -NexusIp 10.10.10.50
```

```bash
# Linux
sudo ./client/linux/setup-client.sh 10.10.10.50
```

---

## Layout

```
nexus-airgap-export/
├─ README.md                 this file
├─ payload/                  the data itself — only checksums are tracked here
├─ server/                   docker-compose + nginx config for the isolated server
├─ scripts/                  restore / healthcheck
├─ client/                   client machine setup (windows / linux)
├─ build/                    online-side tooling: add packages, rebuild the bundle
└─ docs/                     runbook, inventory, verification records
```

| Document | Contents |
|---|---|
| [docs/운영가이드.md](docs/운영가이드.md) | Structure, restore, client setup, troubleshooting, adding packages |
| [docs/반입물목록.md](docs/반입물목록.md) | Full image / package inventory — if it is not listed, it cannot be fetched |
| [docs/검증결과.csv](docs/검증결과.csv), [docs/검증로그.txt](docs/검증로그.txt) | Raw records for the 28 checks above |
| [docs/재점검로그-2026-08-04.md](docs/재점검로그-2026-08-04.md) | Re-verification of payload, hosted dependencies and restore tooling after a forced shutdown |
| [docs/추가반입-2026-08-05.md](docs/추가반입-2026-08-05.md) | Adding React (create-vite), Python and .NET packages, and the defects found doing so |
| [docs/추가반입-2026-08-08.md](docs/추가반입-2026-08-08.md) | Adding the .NET 9 (net9.0) NuGet set — the bundle previously held only 8.x and 10.x |
| [build/README.md](build/README.md) | How to add more packages from an online machine |

---

## Credentials

Only `.example` files are committed. The real files are blocked by
[`.gitignore`](.gitignore) — copy and fill them in per environment.

| Copy from | To | Used by |
|---|---|---|
| `server/.env.example` | `server/.env` | docker compose (ports) |
| `build/nxcred.txt.example` | `build/nxcred.txt` | `nx.ps1` (Nexus REST API) |
| `build/curlrc.example` | `build/curlrc` | `upload.ps1` (artifact upload) |

## Line endings

[`.gitattributes`](.gitattributes) pins `.sh`, `.conf`, `.yml` and `.mjs` to LF, and `.ps1` to
CRLF. This bundle is built on Windows and restored on Linux; without that, a CRLF checkout
breaks shebangs (`bad interpreter`) and nginx config parsing on the target host.
