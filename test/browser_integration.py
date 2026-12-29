"""Opt-in real browser against the disposable backend; credentials stay on loopback."""
import json
import os
import pathlib
import subprocess
import tempfile

from archive_http import explicit_entitlement
from http_support import db_query, require, validate_schema


def run_browser_integration(port, login, redeem, mails):
    if os.environ.get("MT_F03_BROWSER_E2E") != "1":
        return
    require(bool(os.environ.get("PLAYWRIGHT_MODULE") and os.environ.get("ADAPTER_JS")), "browser tools missing")
    engines = os.environ.get("MT_F03_BROWSER_ENGINES", "chromium,webkit").split(",")
    require(all(engine in ("chromium", "webkit") for engine in engines), "unknown browser engine")
    db_query("UPDATE genesis.login_rate_limits SET window_started_at=clock_timestamp()-interval '16 minutes'")
    for engine in engines:
        require(login("idb-" + engine + "@example.invalid")[0] == 202, "browser synthetic login")
        fulfilled = redeem(mails()[-1]["token"])
        require(fulfilled[0] == 200, "browser synthetic redeem")
        grant = validate_schema(fulfilled[2], "login-token.json")
        explicit_entitlement(grant["accountId"])
        with tempfile.TemporaryDirectory(prefix="mt-browser-grant-") as directory:
            grant_file = pathlib.Path(directory) / "grant.json"
            gran = {"port": port, "accountId": grant["accountId"], "accessToken": grant["accessToken"]}
            grant_file.write_text(json.dumps(gran))
            grant_file.chmod(0o600)
            environment = dict(os.environ, MT_F03_LAB_GRANT=str(grant_file))
            subprocess.run(["node", "contracts/contract-tests/idb-browser.mjs", engine],
                           env=environment, check=True, timeout=90)
