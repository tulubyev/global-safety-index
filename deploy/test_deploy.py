"""Exercise production deploy failure paths with a fake Docker CLI."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).parent


class DeployTests(unittest.TestCase):
    def run_deploy(self, mode="ok", command=None):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            script = (HERE / "deploy.sh").read_text()
            script = script.replace("/var/lib/safety-deploy", str(root / "state"))
            script = script.replace("/opt/safety-deploy", str(root / "config"))
            script = script.replace("/var/www/safety/backend/.env", str(root / "backend.env"))
            (root / "deploy.sh").write_text(script)
            (root / "backend.env").write_text("DATABASE_URL=placeholder\n")
            (root / "config").mkdir()
            (root / "config/compose.yml").touch()
            binary = root / "bin"
            binary.mkdir()
            (binary / "flock").write_text("#!/bin/sh\nexit 0\n")
            docker = binary / "docker"
            docker.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
a=sys.argv[1:]; p=Path(os.environ['MOCK_LOG'])
with p.open('a') as f: f.write(json.dumps({'args':a,'api':os.environ.get('SAFETY_API_IMAGE','')})+'\\n')
mode=os.environ['MOCK_MODE']
if a[:2]==['image','inspect']:
 print('ghcr.io/tulubyev/global-safety-index-api@sha256:'+'a'*64 if 'api' in a[-1] else 'ghcr.io/tulubyev/global-safety-index-frontend@sha256:'+'b'*64)
elif a and a[0]=='inspect':
 if mode=='missing': sys.exit(1)
 print('sha256:'+'c'*64)
elif a and a[0]=='pull' and mode=='pull-fail': sys.exit(1)
elif 'up' in a and mode in ['health-fail','rollback-fail']:
 if 'rollback' not in os.environ.get('SAFETY_API_IMAGE','') or mode=='rollback-fail': sys.exit(1)
elif a and a[0]=='exec' and mode=='api-fail' and 'rollback' not in os.environ.get('SAFETY_API_IMAGE',''): sys.exit(1)
""")
            for path in binary.iterdir():
                path.chmod(0o755)
            curl = binary / "curl"
            curl.write_text("""#!/usr/bin/env python3
import os, sys
from pathlib import Path
if os.environ['MOCK_MODE']=='public-fail': sys.exit(22)
if '--output' in sys.argv:
 p=sys.argv[sys.argv.index('--output')+1]
 if p!='/dev/null': Path(p).write_text('{"countries":238,"updated":"2026-12-15"}')
""")
            curl.chmod(0o755)
            log = root / "calls.jsonl"
            env = dict(os.environ, PATH=str(binary) + os.pathsep + os.environ["PATH"],
                       MOCK_LOG=str(log), MOCK_MODE=mode)
            result = subprocess.run(["bash", str(root / "deploy.sh"),
                                     command if command is not None else "deploy " + "d" * 40],
                                    env=env, text=True, capture_output=True)
            calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
            state = root / "state/current.env"
            return result, calls, state.read_text() if state.exists() else ""

    def test_invalid_input_never_calls_docker(self):
        for value in ["deploy main", "deploy " + "a" * 40 + "; id", "", "rollback latest"]:
            result, calls, _ = self.run_deploy(command=value)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(calls, [])

    def test_pull_failure_never_replaces_containers(self):
        result, calls, state = self.run_deploy("pull-fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("up" in c["args"] for c in calls))
        self.assertEqual(state, "")

    def test_missing_baseline_stops_before_switch(self):
        result, calls, _ = self.run_deploy("missing")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("up" in c["args"] for c in calls))

    def test_success_persists_digest_pair(self):
        result, calls, state = self.run_deploy()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("@sha256:", state)
        self.assertNotIn("rollback", state)
        pulls = [i for i,c in enumerate(calls) if c['args'][0]=='pull']
        switch = next(i for i,c in enumerate(calls) if 'up' in c['args'])
        self.assertEqual(len(pulls), 2)
        self.assertLess(max(pulls), switch)

    def test_health_failure_rolls_back_but_reports_failure(self):
        for mode in ["health-fail", "api-fail", "public-fail"]:
            result, calls, state = self.run_deploy(mode)
            self.assertNotEqual(result.returncode, 0)
            switches = [c for c in calls if 'up' in c['args']]
            self.assertEqual(len(switches), 2)
            self.assertIn("rollback", switches[-1]['api'])
            self.assertIn("rollback", state)

    def test_rollback_failure_is_explicit(self):
        result, _, _ = self.run_deploy("rollback-fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ROLLBACK FAILED", result.stderr)


if __name__ == "__main__":
    unittest.main()
