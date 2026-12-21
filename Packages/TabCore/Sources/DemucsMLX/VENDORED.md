# Vendored: DemucsMLX

Source: https://github.com/kylehowells/demucs-mlx-swift @ 8d9743208589c310df4ef82508eda2f56bc1c30d
License: MIT (see LICENSE in this folder)

Why vendored: the upstream package depends on `swift-transformers` (Hub) only to
download weights, which pulls ~25 transitive packages (swift-nio, swift-crypto, …).
Vendoring lets us depend on `mlx-swift` alone and keeps the app strictly offline.

Local changes:
- `ModelLoader.swift`: removed the Hugging Face download fallback and `import Hub`.
- `FusedKernel.swift` (new) + `FusedMetalKernels.swift`: every generated variant of a custom kernel gets
  its own name. MLX caches compiled kernels by name and frees the old pipeline when the source under a
  name changes, even if the GPU is still using it.
- `DemucsSeparator.swift`: the model is loaded on the same serial queue that runs separation.
- `DemucsSeparator.swift`, `SeparationEngine.swift`: stems and chunks are copied in bulk instead of per sample.
