# AI Repository Guide

## Working Rules

- Start with the build, configuration, and CI files listed below.
- Avoid broad scans of kernel source directories. Inspect only the specific source paths required to implement or diagnose the requested change.
- Keep build integrations and generated edits in temporary build workspaces whenever possible; do not modify kernel sources unless explicitly requested.
- Keep changes focused, preserve upstream behavior, and validate the exact workflow or build behavior being changed.
- Write repository guidance and new workflow documentation in English.

## Build and CI Map

- `.github/workflows/` contains GitHub Actions workflows.
- `build.config.rock`, `build.config.rock.kleaf`, `build.config.common`, and `build.config.gki` contain build settings.
- `BUILD.bazel` defines the `//common:rock_dist` Kleaf target.
- `arch/arm64/configs/rock_612.fragment` contains the device configuration merged into the GKI defconfig. Check `build.config.rock` for its defconfig and merge setup.
- `scripts/ci/custom_module.config` contains optional module configuration entries applied only when the workflow's `use_custom_config` input is enabled.
- `scripts/ci/anykernel.sh` is the device-specific AnyKernel3 installer template used for Rock packages.
- `Makefile` defines the kernel version components.
- `scripts/ci/` contains repository-specific CI helpers.

## Target Context

- Device: Xiaomi POCO M5 / Redmi 11 Prime 4G (`rock`, MediaTek MT6789).
- Architecture: arm64.
- Kernel line: Android common `android16-6.12`.
- This repository's working branch at the time this guide was added: `6.12`.
- The Kleaf build target emits its distribution under `out/rock/dist`.

## Workflow References

- SukiSU/KPM/SUSFS workflow example: <https://github.com/fitronai/android_kernel_xiaomi_rock/tree/6.12/.github/workflows>
- Artifact packaging example: <https://github.com/watesfoz/android_kernel_xiaomi_rock/commit/dab2c49e6ac2f7347dad5b0804b6284207d0096c>
- Use these as behavioral references, not as drop-in files. Confirm compatibility with this checkout's build configuration before adapting them.
- Retrieve specific reference files through GitHub's raw content or API endpoints; do not clone an entire reference kernel repository just to inspect a workflow.

## Source and Build Boundaries

- Prefer build-time integration in a temporary Kleaf workspace for external kernel features such as SukiSU, KPM, and SUSFS.
- Do not commit generated configuration edits or downloaded third-party source into the kernel tree unless explicitly requested.
- Treat external branch and tag names as mutable. Record resolved commit IDs and checksums in build metadata.
- Keep Actions permissions minimal and do not expose credentials in workflow logs or artifacts.
