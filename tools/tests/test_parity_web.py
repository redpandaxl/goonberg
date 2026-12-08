"""The fixture test_quant_parity.lua reads holds the web app's numbers for the same histories.
This checks they're still what the web code computes (skipped without a goonberg-web checkout)."""
import os
import unittest

from tools.tests import parity_web


class ParityWeb(unittest.TestCase):
    def test_fixture_matches_web_code(self):
        if not parity_web.web_checkout():
            self.skipTest("no goonberg-web checkout (set GOONBERG_WEB)")
        self.assertEqual(parity_web.run("check"), 0)


if __name__ == "__main__":
    unittest.main()
