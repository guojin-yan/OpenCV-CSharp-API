#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import unittest


MODULE_PATH = Path(__file__).with_name("Measure-CodecNativeLibfuzzer.py")
SPEC = importlib.util.spec_from_file_location("codec_native_libfuzzer_measure", MODULE_PATH)
MEASURE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MEASURE)
VERIFIER_PATH = Path(__file__).with_name("Test-CodecNativeLibfuzzerEvidence.py")
VERIFIER_SPEC = importlib.util.spec_from_file_location("codec_native_libfuzzer_verifier", VERIFIER_PATH)
VERIFIER = importlib.util.module_from_spec(VERIFIER_SPEC)
assert VERIFIER_SPEC.loader is not None
VERIFIER_SPEC.loader.exec_module(VERIFIER)


class LibFuzzerEvidenceTests(unittest.TestCase):
    def test_measurement_and_verification_source_inventories_match(self):
        self.assertEqual(VERIFIER.SOURCE_PATHS, MEASURE.SOURCE_INPUTS)

    def test_parses_coverage_and_final_execution_statistics(self):
        output = "\n".join(
            [
                "#2 INITED cov: 17 ft: 29 corp: 2/72b exec/s: 0 rss: 32Mb",
                "#8 NEW cov: 31 ft: 48 corp: 3/99b exec/s: 0 rss: 33Mb",
                "stat::number_of_executed_units: 80000",
                "stat::new_units_added: 14",
            ]
        )
        self.assertEqual(
            MEASURE.parse_libfuzzer_stats(output),
            {
                "initialCoverageCounters": 17,
                "finalCoverageCounters": 31,
                "finalFeatureCount": 48,
                "executedUnits": 80000,
                "newUnitsAdded": 14,
                "maximumObservedCorpusBytes": 99,
            },
        )

    def test_classifies_expected_native_failures_separately(self):
        stats = {
            "initialCoverageCounters": 1,
            "finalCoverageCounters": 3,
            "finalFeatureCount": 4,
            "executedUnits": 10,
            "newUnitsAdded": 1,
        }
        self.assertEqual(MEASURE.classify_run(0, True, "", 0, stats), "hang")
        self.assertEqual(MEASURE.classify_run(77, False, "ERROR: libFuzzer: timeout after 5 seconds", 0, stats), "hang")
        self.assertEqual(MEASURE.classify_run(77, False, "std::bad_alloc", 0, stats), "oom")
        self.assertEqual(MEASURE.classify_run(1, False, "ERROR: libFuzzer: out-of-memory", 0, stats), "oom")
        self.assertEqual(
            MEASURE.classify_run(1, False, "LeakSanitizer: detected memory leaks", 0, stats),
            "resource-leak",
        )
        self.assertEqual(MEASURE.classify_run(1, False, "AddressSanitizer: heap-buffer-overflow", 1, stats), "sanitizer-failure")
        self.assertEqual(MEASURE.classify_run(1, False, "", 1, stats), "crash")
        self.assertEqual(MEASURE.classify_run(0, False, "", 0, {**stats, "finalCoverageCounters": 0}), "coverage-missing")
        self.assertEqual(MEASURE.classify_run(0, False, "", 0, stats), "clean")


if __name__ == "__main__":
    unittest.main()
