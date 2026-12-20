#!/usr/bin/env python3
"""Disable installed Firefox add-ons in the seeded profile, so users opt in.

Policies can install an add-on but not leave it disabled, so the state is set
through AddonManager while the build-time Firefox runs with marionette.
Usage: disable_addons.py ADDON_ID [ADDON_ID...]
"""
import sys

from marionette_driver.marionette import Marionette


def main():
    client = Marionette("localhost", port=2828)
    client.start_session()
    client.set_context(client.CONTEXT_CHROME)
    failed = client.execute_async_script("""
        const [ids, resolve] = arguments;
        const {AddonManager} = ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs");
        (async () => {
            const failed = [];
            for (const id of ids) {
                const addon = await AddonManager.getAddonByID(id);
                if (addon) await addon.disable(); else failed.push(id);
            }
            return failed;
        })().then(resolve, e => resolve([String(e)]));
    """, script_args=[sys.argv[1:]], script_timeout=30000)
    client.delete_session()
    if failed:
        sys.exit(f"[!] Could not disable: {', '.join(failed)}")
    print(f"[+] Disabled: {', '.join(sys.argv[1:])}")


if __name__ == "__main__":
    main()
