# OpenCV 5.1.0 native codec libFuzzer runner

`V501-FUZZ-001` now has a hosted coverage-guided `imdecode` and multi-page decoder target. The workflow fetches OpenCV commit `e4f78fbcf1a773fbed69e14500e8b734963eb585` and instruments `core`, `imgproc` and `imgcodecs` with Clang 18 libFuzzer coverage, AddressSanitizer and UndefinedBehaviorSanitizer.

The corpus starts from deterministic 8 × 8 PNG, JPEG, BMP and TIFF outputs. WebP, JPEG 2000, OpenEXR, Radiance HDR and AVIF seeds are included when the pinned system codecs can produce them. JPEG 2000 uses a 32 × 32 seed to accommodate OpenJPEG's default wavelet resolutions. The target exercises both a single-image decode and a bounded multi-page decode. Environment limits cap dimensions at 64 × 64 and 4096 pixels; inputs are limited to 1 MiB, pages to four, a single input to five seconds and the fuzzer process to 2 GiB RSS. Runs last 15 minutes by default and may be dispatched for 60 to 3600 seconds.

The receipt records the exact source commit, instrumented OpenCV CMake cache, compiler and package manifest, initial and final corpus, coverage counters, feature count, execution units, failure class and all archived file hashes. A clean receipt requires coverage and corpus growth, no sanitizer/LSan error, no crash/timeout/OOM artifact and at least 80% of the requested run duration. Failure samples and bounded minimization logs remain in the raw Actions artifact for 30 days.

The runner source, workflow structure and failure classifier passed local static/unit checks. The first hosted CMake build, fuzz execution and independently verified receipt have not run yet, so this does not claim 5.1 native fuzz acceptance or close `V501-FUZZ-001`.
