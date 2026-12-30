import unittest

from flutter_coverage import measure, report


class CoverageTests(unittest.TestCase):
    def test_merge_repeated_lines_and_exclude_generated_files(self):
        self.assertEqual(measure([
            "SF:lib/main.dart", "DA:1,0", "DA:2,0", "end_of_record",
            "SF:lib/main.dart", "DA:1,3", "SF:lib/bridge/api.dart", "DA:3,1",
            "SF:test/example.dart", "DA:4,3",
        ]), (1, 2))

    def test_no_silent_success_on_empty_or_malformed_input(self):
        for case in ([], ["DA:1,1"], ["SF:lib/a.dart", "DA:1,oops"]):
            with self.assertRaises(ValueError):
                measure(case)

    def test_percentage_points(self):
        self.assertIn("-5.00 percentage points", report((3, 4), (8, 10)))
        self.assertIn("+5.00 percentage points", report((8, 10), (3, 4)))


if __name__ == "__main__":
    unittest.main()
