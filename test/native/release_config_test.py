import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('release_config', Path(__file__).resolve().parents[2] / 'scripts/check-native-release-config.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class ReleaseConfigTests(unittest.TestCase):
    def test_debug_firebase_does_not_satisfy_release_and_variant_wins(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            def put(name, value):
                p = root / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(json.dumps(value))
            put('assets/legal/service-policy.json', {'publicationReady': False, 'operatorName': '임시', 'supportEmail': ''})
            def config(package):
                return {'client': [{'client_info': {'android_client_info': {'package_name': package}}}]}
            put('android/app/src/debug/google-services.json', config('com.gracenote.grace_note'))
            checks = module.inspect_release(root, 'android')
            self.assertFalse(checks['release_firebase_registration'])
            self.assertFalse(checks['public_policy_ready'])
            self.assertFalse(checks['upload_key_fields'])
            put('android/app/google-services.json', config('com.gracenote.grace_note'))
            self.assertTrue(module.inspect_release(root, 'android')['release_firebase_registration'])
            put('android/app/src/release/google-services.json', config('com.gracenote.grace_note.dev'))
            self.assertFalse(module.inspect_release(root, 'android')['release_firebase_registration'])

if __name__ == '__main__':
    unittest.main()
