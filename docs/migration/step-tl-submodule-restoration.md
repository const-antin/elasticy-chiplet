# step_tl submodule restoration

`a06ef515c00875d971d7464c4c97555582795a8a` imported the standalone
`step_tl` repository into the integration tree. `fcab79cd` subsequently moved
its nested submodule registrations into the parent repository.

The restored submodule uses `https://github.com/stanford-ppl/step_tl.git`,
pinned to the imported baseline `e7ebd6aa0383baa2658b979b77c17302ec0d1685`.
This commit is available upstream and includes its own `.gitmodules`.
Use `./scripts/bootstrap.sh` to initialize it and its nested dependencies.

The later integration commit `2e1ac406` changed three frontend files:

- `end_to_end/dynamic_combined_elasticy.py`
- `end_to_end/dynamic_combined_elasticy_tp.py`
- `src/sim/__init__.py`

Those changes unify attention/merge/mask stage annotations and preserve phase
insertion order. They are saved in `patches/step-tl-post-import.patch`; they
are not applied to the restored baseline. To port them to the standalone
repository, run from the integration repository root:

```bash
git -C step_tl apply --check -p2 ../docs/migration/patches/step-tl-post-import.patch
git -C step_tl apply -p2 ../docs/migration/patches/step-tl-post-import.patch
```

Publish any resulting standalone commit before updating the parent gitlink,
so a fresh checkout can resolve the pin.
