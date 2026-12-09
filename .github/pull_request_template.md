## Summary

<!-- What does this change and why? Link the issue if there is one. -->

## Changes

<!-- Bullet list of the user-visible and internal changes. -->

## Tests

<!-- Commands and platforms you ran. CI is not a substitute for the suite on a local build. -->

- [ ] `godot --path demo --headless --script res://test/run_tests.gd` — zero failures
- [ ] `demo/test/determinism.gd` (if the tick or Rust core changed)
- [ ] `demo/test/benchmark.gd` (if performance-sensitive code changed)

## Checklist

- [ ] Public API changes are reflected in `doc_classes/BubbleLODManager.xml` and `docs/api.md`
- [ ] User-visible changes are reflected in `CHANGELOG.md`
- [ ] Documentation updated where needed
- [ ] No 2D claims or behaviour were added
