import unittest
from check_format import changed_ranges, unformatted


class ChangedFormatting(unittest.TestCase):
    def test_hunks(self):
        diff = b"@@ -1,0 +2 @@\n+first\n@@ -6 +7,0 @@\n@@ -8 +8,2 @@ fn main()\n"
        self.assertEqual(list(changed_ranges(diff)), [range(1, 2), range(7, 9)])

    def test_ignore_existing_drift(self):
        source = b"old( );\nnew( );\n"
        expected = b"old();\nnew();\n"
        self.assertEqual(list(unformatted(source, expected, [range(1, 2)])), [2])
        self.assertEqual(list(unformatted(source, expected, [range(2, 3)])), [])

    def test_insertions_and_final_newline(self):
        for original in [b"a\nb\n", b"a\n\nb"]:
            self.assertTrue(list(unformatted(original, b"a\n\nb\n", [range(0, 3)])))


if __name__ == "__main__":
    unittest.main()
