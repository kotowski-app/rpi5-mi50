# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.9.0] - 2026-12-11

First beta release: a working MI50-on-RPi5 LLM inference box, packaged.

### Added

- `rpi5-amdgpu-kernel` deb (`arm64`) — RPi5 kernel with AMD GPU support; see kernel/README.md.
- `mi50-bar-resize` deb — boot service that resizes MI50 BAR0 before amdgpu loads; see mi50-bar-resize/README.md.