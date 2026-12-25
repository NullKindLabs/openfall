"""OS keyring storage for provider keys.

Linux: Secret Service via libsecret (PyGObject Secret). Windows: Credential
Manager via advapi32. When no keyring is usable, keys stay in memory for the
session only; they are never written to preferences files.
"""

from __future__ import annotations

import ctypes
import sys
import threading
from typing import Optional

SCHEMA_NAME = "dev.nullkindlabs.windwake.provider"
_WINDOWS_TARGET_PREFIX = "Windwake:"


class UnavailableKeyStore:
    available = False
    backend_name = "Unavailable (keys stay in memory for this session)"

    def load(self, provider_id: str) -> Optional[str]:
        return None

    def save(self, provider_id: str, secret: str) -> None:
        raise RuntimeError("No system keyring is available.")

    def delete(self, provider_id: str) -> None:
        return None


class LinuxSecretStore:
    backend_name = "Secret Service (libsecret)"

    def __init__(self) -> None:
        self.available = False
        self._schema = None
        self._secret = None
        try:
            import gi

            gi.require_version("Secret", "1")
            from gi.repository import Gio, Secret  # type: ignore

            self._secret = Secret
            self._schema = Secret.Schema.new(
                SCHEMA_NAME,
                Secret.SchemaFlags.NONE,
                {"provider": Secret.SchemaAttributeType.STRING},
            )
            # Availability must reflect a reachable Secret Service with a
            # collection, not merely installed libsecret bindings; otherwise
            # sessions without a keyring daemon offer a store whose first save
            # fails. Bound the synchronous service lookup with a cancellable.
            cancellable = Gio.Cancellable()
            cancel_timer = threading.Timer(1.5, cancellable.cancel)
            cancel_timer.daemon = True
            cancel_timer.start()
            try:
                service = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, cancellable)
            finally:
                cancel_timer.cancel()
            if service is None:
                return
            collections = service.get_collections()
            if not collections:
                return
            self.available = True
        except Exception:
            self.available = False

    def _attrs(self, provider_id: str) -> dict[str, str]:
        return {"provider": provider_id}

    def load(self, provider_id: str) -> Optional[str]:
        if not self.available or self._secret is None:
            return None
        try:
            value = self._secret.password_lookup_sync(self._schema, self._attrs(provider_id), None)
        except Exception:
            return None
        return value if isinstance(value, str) and value else None

    def save(self, provider_id: str, secret: str) -> None:
        if not self.available or self._secret is None:
            raise RuntimeError("Secret Service is unavailable.")
        try:
            ok = self._secret.password_store_sync(
                self._schema,
                self._attrs(provider_id),
                self._secret.COLLECTION_DEFAULT,
                f"Windwake {provider_id} key",
                secret,
                None,
            )
        except Exception as exc:
            raise RuntimeError(f"Could not save the key in the system keyring: {exc}") from exc
        if not ok:
            raise RuntimeError("Could not save the key in the system keyring.")

    def delete(self, provider_id: str) -> None:
        if not self.available or self._secret is None:
            return
        try:
            self._secret.password_clear_sync(self._schema, self._attrs(provider_id), None)
        except Exception:
            pass


if sys.platform == "win32":  # pragma: no cover - Windows only
    from ctypes import wintypes

    class _FILETIME(ctypes.Structure):
        _fields_ = [("dwLowDateTime", wintypes.DWORD), ("dwHighDateTime", wintypes.DWORD)]

    class _CREDENTIALW(ctypes.Structure):
        _fields_ = [
            ("Flags", wintypes.DWORD),
            ("Type", wintypes.DWORD),
            ("TargetName", wintypes.LPWSTR),
            ("Comment", wintypes.LPWSTR),
            ("LastWritten", _FILETIME),
            ("CredentialBlobSize", wintypes.DWORD),
            ("CredentialBlob", ctypes.POINTER(ctypes.c_byte)),
            ("Persist", wintypes.DWORD),
            ("AttributeCount", wintypes.DWORD),
            ("Attributes", ctypes.c_void_p),
            ("TargetAlias", wintypes.LPWSTR),
            ("UserName", wintypes.LPWSTR),
        ]


class WindowsCredentialStore:  # pragma: no cover - Windows only
    CRED_TYPE_GENERIC = 1
    CRED_PERSIST_LOCAL_MACHINE = 2
    ERROR_NOT_FOUND = 1168
    backend_name = "Windows Credential Manager"

    def __init__(self) -> None:
        self.available = False
        self._advapi = None
        if sys.platform != "win32":
            return
        try:
            advapi = ctypes.WinDLL("advapi32", use_last_error=True)
            advapi.CredWriteW.argtypes = [ctypes.POINTER(_CREDENTIALW), wintypes.DWORD]
            advapi.CredWriteW.restype = wintypes.BOOL
            advapi.CredReadW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(ctypes.POINTER(_CREDENTIALW))]
            advapi.CredReadW.restype = wintypes.BOOL
            advapi.CredDeleteW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD]
            advapi.CredDeleteW.restype = wintypes.BOOL
            advapi.CredFree.argtypes = [ctypes.c_void_p]
            advapi.CredFree.restype = None
            self._advapi = advapi
            self.available = True
        except Exception:
            self.available = False

    @staticmethod
    def _target(provider_id: str) -> str:
        return _WINDOWS_TARGET_PREFIX + provider_id

    def save(self, provider_id: str, secret: str) -> None:
        if not self.available or self._advapi is None:
            raise RuntimeError("Windows Credential Manager is unavailable.")
        blob = secret.encode("utf-16-le")
        buffer = (ctypes.c_char * len(blob)).from_buffer_copy(blob)
        cred = _CREDENTIALW()
        ctypes.memset(ctypes.byref(cred), 0, ctypes.sizeof(cred))
        cred.Type = self.CRED_TYPE_GENERIC
        cred.TargetName = self._target(provider_id)
        cred.Comment = "Windwake provider API key"
        cred.CredentialBlobSize = len(blob)
        cred.CredentialBlob = ctypes.cast(buffer, ctypes.POINTER(ctypes.c_byte))
        cred.Persist = self.CRED_PERSIST_LOCAL_MACHINE
        ok = self._advapi.CredWriteW(ctypes.byref(cred), 0)
        error = ctypes.get_last_error()
        try:
            ctypes.memset(buffer, 0, len(blob))
        except Exception:
            pass
        if not ok:
            raise RuntimeError(f"Could not save the key in Windows Credential Manager (error {error}).")

    def load(self, provider_id: str) -> Optional[str]:
        if not self.available or self._advapi is None:
            return None
        cred_ptr = ctypes.POINTER(_CREDENTIALW)()
        ok = self._advapi.CredReadW(self._target(provider_id), self.CRED_TYPE_GENERIC, 0, ctypes.byref(cred_ptr))
        if not ok:
            return None
        try:
            cred = cred_ptr.contents
            size = int(cred.CredentialBlobSize)
            if size <= 0 or not cred.CredentialBlob:
                return None
            raw = ctypes.string_at(cred.CredentialBlob, size)
            value = raw.decode("utf-16-le", errors="ignore")
            return value if value else None
        except Exception:
            return None
        finally:
            try:
                self._advapi.CredFree(cred_ptr)
            except Exception:
                pass

    def delete(self, provider_id: str) -> None:
        if not self.available or self._advapi is None:
            return
        try:
            self._advapi.CredDeleteW(self._target(provider_id), self.CRED_TYPE_GENERIC, 0)
        except Exception:
            pass


def select_secret_store():
    """Return the platform key store, or an unavailable store (session-only keys)."""
    if sys.platform == "win32":
        store = WindowsCredentialStore()
        return store if store.available else UnavailableKeyStore()
    if sys.platform.startswith("linux"):
        store = LinuxSecretStore()
        return store if store.available else UnavailableKeyStore()
    return UnavailableKeyStore()
