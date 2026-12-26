#!/usr/bin/env python3
"""Static invariants for Keychain storage ownership, privacy, and docs."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
failures: list[str] = []
checks = 0


def check(ok: bool, label: str, detail: str = "") -> None:
    global checks
    checks += 1
    if not ok:
        suffix = f": {detail}" if detail else ""
        failures.append(f"{label}{suffix}")


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    return text


def main() -> int:
    source = (ROOT / "Sources/Openfall/ProviderStorage.swift").read_text(encoding="utf-8")
    code = strip_comments(source)
    build = (ROOT / "scripts/build-app.sh").read_text(encoding="utf-8")
    docs_path = ROOT / "docs/v005-keychain.md"
    docs = docs_path.read_text(encoding="utf-8") if docs_path.is_file() else ""

    # Preserved identifiers.
    check('"app.openfall.desktop"' in code, "OpenCode service identity preserved")
    check('"OpenCode key"' in code, "OpenCode account identity preserved")
    check('"app.openfall.desktop.chatgpt"' in code, "ChatGPT service identity preserved")
    check(
        "ProviderAccountRef(provider: .chatGPT, accountID: profileID).profileKey" in code,
        "ChatGPT account still derives from preserved profileKey",
    )

    # Never broaden Keychain access or migrate keychain domains.
    for forbidden in (
        r"\bkSecUseDataProtectionKeychain\b",
        r"\bkSecAttrAccessGroup\b",
        r"\bkSecAttrSynchronizable\b",
        r"\bkSecAttrAccess\b",
        r"\bSecAccess\b",
        r"\bSecTrustedApplication",
    ):
        check(
            re.search(forbidden, code) is None,
            f"ProviderStorage avoids forbidden Keychain broadening token {forbidden}",
        )

    # Updates only touch value data; accessibility is only set on add.
    update_match = re.search(
        r"func updateData\(for item: KeychainItem, data: Data\) -> Int32 \{(.*?)\n    \}",
        code,
        flags=re.S,
    )
    check(update_match is not None, "updateData backend implementation found")
    if update_match:
        update_body = update_match.group(1)
        check("kSecValueData" in update_body, "updateData updates value data")
        check("kSecAttrAccessible" not in update_body, "updateData does not rewrite accessibility")
        check("SecItemUpdate" in update_body, "updateData uses SecItemUpdate")
        check("SecItemAdd" not in update_body and "SecItemDelete" not in update_body, "updateData does not add/delete")

    add_match = re.search(
        r"func addData\(for item: KeychainItem, data: Data\) -> Int32 \{(.*?)\n    \}",
        code,
        flags=re.S,
    )
    check(add_match is not None, "addData backend implementation found")
    if add_match:
        add_body = add_match.group(1)
        check(
            "kSecAttrAccessibleWhenUnlockedThisDeviceOnly" in add_body,
            "new items keep preserved accessible attribute",
        )
        check("kSecValueData" in add_body, "new items include value data")
        check("SecItemAdd" in add_body, "addData uses SecItemAdd")

    check(
        code.count("kSecAttrAccessibleWhenUnlockedThisDeviceOnly") == 1,
        "accessible attribute appears only when creating a new item",
    )

    # No token caching in storage; only the coordinator's in-flight read result exists.
    store_start = code.find("final class ChatGPTKeychainStore")
    store_end = code.find("final class FileCatalogStorage", store_start)
    check(store_start != -1 and store_end != -1, "ChatGPTKeychainStore boundaries found")
    if store_start != -1 and store_end != -1:
        store_code = code[store_start:store_end]
        check("UserDefaults" not in store_code, "ChatGPTKeychainStore never uses UserDefaults")
        check("static var" not in store_code, "ChatGPTKeychainStore has no static token cache")
        check("cache" not in store_code.lower(), "ChatGPTKeychainStore contains no cache implementation")
    check("readFlights.removeValue(forKey: item)" in code, "in-flight read result is removed after completion")
    check("Data(key.utf8)" in code and "JSONEncoder().encode(bundle)" in code, "credentials encoded only for Keychain writes")

    # Typed errors and explicit recovery APIs exist.
    for token in (
        "enum KeychainAccessError",
        "case userCanceled",
        "case authorizationDenied",
        "case interactionNotAllowed",
        "case invalidStoredData",
        "requiresExplicitRecovery",
        "static func recover()",
        "func recoverKeychainAccess(profileID: String)",
        "func loadTokensResult(profileID: String)",
        "func saveTokensResult(_ bundle: SIWCTokenBundle, profileID: String)",
        "func removeTokensResult(profileID: String)",
    ):
        check(token in code, f"ProviderStorage declares {token}")

    # Signing script invariants.
    for token in (
        "WINDWAKE_SIGN_IDENTITY",
        "OPENFALL_SIGN_IDENTITY",
        "Openfall Local Signing",
        "--identifier app.openfall.desktop",
        "warning: signing ad hoc",
        "Keychain",
        "not found",
    ):
        check(token in build, f"build-app.sh contains {token}")

    # Documentation covers diagnosis, limits, recovery, and hooks.
    check(docs_path.is_file(), "docs/v005-keychain.md exists")
    for token in (
        "Always Allow",
        "ad hoc",
        "cdhash",
        "kSecUseDataProtectionKeychain",
        "Retry Keychain Access",
        "WINDWAKE_SIGN_IDENTITY",
        "Limits without certificates",
        "Required integration hooks",
    ):
        check(token.lower() in docs.lower(), f"docs/v005-keychain.md mentions {token}")

    if failures:
        for failure in failures:
            print(f"FAIL {failure}", file=sys.stderr)
        print(f"FAIL Keychain static checks ({len(failures)} of {checks} failed)", file=sys.stderr)
        return 1
    print(f"PASS Keychain static checks ({checks} checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
