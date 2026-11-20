# vtracer

Colour tracing for the "To vector" tool. Command-line binary for Apple silicon from
https://github.com/visioncortex/vtracer, release 1.0.0-alpha.4 (`vtracer-aarch64-apple-darwin.tar.gz`), MIT licence
(see LICENSE). `scripts/bundle_tools.py` copies it into the app's `Resources/Tools`; Debug builds and tests use it here.

To update: download the new `vtracer-aarch64-apple-darwin.tar.gz` from the releases page, replace `vtracer`, and run
the tests (`VectorTracerTests`).
