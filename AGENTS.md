# Repository guidance

LocalCut Studio is a native video editor for macOS 27 on Apple silicon. All media
work happens on the user's Mac, and preview and export share one render path.
This file is the shared entry point for coding agents. The linked documents hold
the project's rules. Read the ones that apply to the task.

- [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md): purpose, principles,
  interface and accessibility
- [Architecture](docs/architecture.md): layers, the render path, ownership,
  concurrency, sandbox and resource lifetime
- [Decisions](docs/decisions.md): reasons for unusual choices
- [Roadmap](docs/roadmap.md): open work
- [Contributing](CONTRIBUTING.md): build, test, code style,
  [review priorities](CONTRIBUTING.md#review-priorities) and
  [writing](CONTRIBUTING.md#writing)
- [Testing](docs/TESTING.md): CI, unreliable tests and manual checks
- [Project files](docs/PROJECT_SCHEMA.md): what is saved and where
- [User guide](docs/USER-GUIDE.md) and
  [keyboard shortcuts](docs/keyboard-shortcuts.md)

Code, tests and CI are the truth. If a document disagrees with them, correct the
document in the same change.
