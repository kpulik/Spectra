import importlib.util
import pathlib
import unittest

script = pathlib.Path(__file__).with_name("prepare-automatic-update.py")
spec = importlib.util.spec_from_file_location("prepare_update", script)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
KEY = "A" * 43 + "="
BASE = f"{module.FEED}\n{KEY}\n0.1.2\n4\n"
FEED = ('<rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle">'
        '<channel><item><s:version>4</s:version><s:shortVersionString>0.1.2'
        '</s:shortVersionString></item></channel></rss>')


class AutomaticUpdateTests(unittest.TestCase):
    def test_bumps_display_and_build_once(self):
        self.assertEqual(module.next_channel(BASE, FEED).splitlines()[-2:], ["0.1.3", "5"])

    def test_reserves_numbers_for_unadvertised_assets(self):
        entries = ["Spectra-0.1.3-5.zip", "Spectra-0.1.3-6.zip", "ignore-999.zip"]
        self.assertEqual(module.next_channel(BASE, FEED, entries).splitlines()[-2:], ["0.1.3", "7"])

    def test_rejects_stale_feed(self):
        with self.assertRaisesRegex(ValueError, "disagree"):
            module.next_channel(BASE, FEED.replace(">4<", ">3<"))

    def test_rejects_other_destinations_and_noncanonical_keys(self):
        for config in (BASE.replace("kpulik", "example"), BASE.replace(KEY, "bad-key")):
            with self.assertRaises(ValueError):
                module.next_channel(config, FEED)


if __name__ == "__main__":
    unittest.main()
