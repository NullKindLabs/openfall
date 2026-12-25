"""Provider selection, model catalogs and OpenAI-compatible inference.

Cloud providers: OpenCode Go, OpenCode Console and any OpenAI-compatible HTTPS
endpoint. Local provider: an OpenAI-compatible server restricted to loopback
(e.g. Ollama at http://127.0.0.1:11434/v1). Windwake never switches provider or
model automatically on failure or when a saved model disappears.
"""

from __future__ import annotations

import http.client
import ipaddress
import json
import os
import socket
import ssl
import threading
import time
from dataclasses import dataclass, field
from typing import Any, Callable, Optional
from urllib.parse import urlsplit

from .privacy import SecretValue, redact, sanitized_excerpt
from .types import Problem

USER_AGENT = "Windwake-Desktop/0.2"
MAX_RESPONSE_BYTES = 8 * 1024 * 1024
DEFAULT_TIMEOUT = 90.0
CATALOG_MAX_AGE_SECONDS = 3600

LOCAL = "local"
OPENCODE_GO = "opencode-go"
OPENCODE_CONSOLE = "opencode-console"
OPENAI_COMPATIBLE = "openai-compatible"


@dataclass(frozen=True)
class ProviderDescriptor:
    id: str
    name: str
    kind: str  # "local" | "cloud"
    summary: str
    default_base_url: str
    requires_key: bool
    fixed_base_url: bool
    plan_label: str
    key_label: str


PROVIDERS: tuple[ProviderDescriptor, ...] = (
    ProviderDescriptor(
        id=LOCAL,
        name="Local model",
        kind="local",
        summary="An OpenAI-compatible server on this computer, such as Ollama or llama.cpp. Prompts stay on this device.",
        default_base_url="http://127.0.0.1:11434/v1",
        requires_key=False,
        fixed_base_url=False,
        plan_label="Stays on this computer",
        key_label="Local server key",
    ),
    ProviderDescriptor(
        id=OPENCODE_GO,
        name="OpenCode Go",
        kind="cloud",
        summary="Uses your OpenCode Go plan. Task text and screen context go to OpenCode.",
        default_base_url="https://opencode.ai/inference/go",
        requires_key=True,
        fixed_base_url=True,
        plan_label="OpenCode Go plan",
        key_label="OpenCode key",
    ),
    ProviderDescriptor(
        id=OPENCODE_CONSOLE,
        name="OpenCode Console",
        kind="cloud",
        summary="OpenCode Console uses paid credits. Task text and screen context go to OpenCode.",
        default_base_url="https://opencode.ai/inference",
        requires_key=True,
        fixed_base_url=True,
        plan_label="Pay as you go",
        key_label="OpenCode key",
    ),
    ProviderDescriptor(
        id=OPENAI_COMPATIBLE,
        name="OpenAI-compatible cloud",
        kind="cloud",
        summary="Any HTTPS OpenAI-compatible endpoint (for example OpenAI or a team gateway). Task text and screen context go to that endpoint.",
        default_base_url="",
        requires_key=True,
        fixed_base_url=False,
        plan_label="Cloud endpoint",
        key_label="API key",
    ),
)

PROVIDER_BY_ID: dict[str, ProviderDescriptor] = {p.id: p for p in PROVIDERS}


def provider(provider_id: str) -> ProviderDescriptor:
    try:
        return PROVIDER_BY_ID[provider_id]
    except KeyError as exc:
        raise ProviderError("unknown_provider", f"Unknown provider: {provider_id}") from exc


class ProviderError(Problem):
    def __init__(self, kind: str, message: str, status: Optional[int] = None, detail: Optional[str] = None) -> None:
        super().__init__(message)
        self.kind = kind
        self.message = message
        self.status = status
        self.detail = detail


class _Cancelled(ProviderError):
    def __init__(self) -> None:
        super().__init__("cancelled", "Stopped.")


def _is_cancelled(event: Any) -> bool:
    return bool(event is not None and event.is_set())


def _check_cancel(event: Any) -> None:
    if _is_cancelled(event):
        raise _Cancelled()


@dataclass(frozen=True)
class ModelCapabilities:
    supports_chat: bool = True
    supports_image_input: bool = False
    supports_reasoning: bool = False
    reasoning_efforts: tuple[str, ...] = ()
    token_limit_parameter: str = "max_tokens"
    max_output_tokens: Optional[int] = None
    context_window: Optional[int] = None
    is_verified: bool = True

    def supported_reasoning_effort(self, preferred: str) -> Optional[str]:
        if not self.supports_reasoning or not self.reasoning_efforts:
            return None
        available = {effort.lower(): effort for effort in self.reasoning_efforts}
        normalized = preferred.lower()
        if normalized in available:
            return available[normalized]
        fallback_order: dict[str, tuple[str, ...]] = {
            "max": ("high", "medium", "low"),
            "high": ("medium", "max", "low"),
            "medium": ("low", "high"),
            "low": ("minimal", "medium"),
        }
        for candidate in fallback_order.get(normalized, ("medium", "low")):
            if candidate in available:
                return available[candidate]
        return None

    def clamped_token_limit(self, requested: int) -> int:
        if self.max_output_tokens and self.max_output_tokens > 0:
            return min(requested, self.max_output_tokens)
        return requested

    def to_dict(self) -> dict[str, Any]:
        return {
            "supports_chat": self.supports_chat,
            "supports_image_input": self.supports_image_input,
            "supports_reasoning": self.supports_reasoning,
            "reasoning_efforts": list(self.reasoning_efforts),
            "token_limit_parameter": self.token_limit_parameter,
            "max_output_tokens": self.max_output_tokens,
            "context_window": self.context_window,
            "is_verified": self.is_verified,
        }

    @classmethod
    def from_dict(cls, raw: Any) -> "ModelCapabilities":
        if not isinstance(raw, dict):
            return cls()
        efforts = raw.get("reasoning_efforts") or []
        if not isinstance(efforts, list):
            efforts = []
        return cls(
            supports_chat=bool(raw.get("supports_chat", True)),
            supports_image_input=bool(raw.get("supports_image_input", False)),
            supports_reasoning=bool(raw.get("supports_reasoning", False)),
            reasoning_efforts=tuple(str(e) for e in efforts if isinstance(e, str)),
            token_limit_parameter=str(raw.get("token_limit_parameter") or "max_tokens"),
            max_output_tokens=raw.get("max_output_tokens") if isinstance(raw.get("max_output_tokens"), int) else None,
            context_window=raw.get("context_window") if isinstance(raw.get("context_window"), int) else None,
            is_verified=bool(raw.get("is_verified", True)),
        )


@dataclass(frozen=True)
class ModelDescriptor:
    id: str
    display_name: str
    owned_by: str = ""
    capabilities: ModelCapabilities = field(default_factory=ModelCapabilities)
    is_custom: bool = False
    source_note: str = ""

    def matches(self, query: str) -> bool:
        needle = query.strip().lower()
        if not needle:
            return True
        return needle in self.id.lower() or needle in self.display_name.lower()

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "display_name": self.display_name,
            "owned_by": self.owned_by,
            "capabilities": self.capabilities.to_dict(),
            "is_custom": self.is_custom,
            "source_note": self.source_note,
        }

    @classmethod
    def from_dict(cls, raw: Any) -> Optional["ModelDescriptor"]:
        if not isinstance(raw, dict):
            return None
        model_id = raw.get("id")
        if not isinstance(model_id, str) or not model_id.strip():
            return None
        return cls(
            id=model_id,
            display_name=str(raw.get("display_name") or model_id),
            owned_by=str(raw.get("owned_by") or ""),
            capabilities=ModelCapabilities.from_dict(raw.get("capabilities")),
            is_custom=bool(raw.get("is_custom", False)),
            source_note=str(raw.get("source_note") or ""),
        )


@dataclass
class CatalogSnapshot:
    provider_id: str
    base_url: str
    models: list[ModelDescriptor]
    fetched_at: float
    is_from_cache: bool = False

    def is_stale(self, now: Optional[float] = None, max_age: float = CATALOG_MAX_AGE_SECONDS) -> bool:
        return (time.time() if now is None else now) - self.fetched_at >= max_age

    def model(self, model_id: str) -> Optional[ModelDescriptor]:
        return next((m for m in self.models if m.id == model_id), None)

    def to_dict(self) -> dict[str, Any]:
        return {
            "provider_id": self.provider_id,
            "base_url": self.base_url,
            "fetched_at": self.fetched_at,
            "models": [m.to_dict() for m in self.models],
        }

    @classmethod
    def from_dict(cls, raw: Any) -> Optional["CatalogSnapshot"]:
        if not isinstance(raw, dict):
            return None
        models_raw = raw.get("models")
        if not isinstance(models_raw, list):
            return None
        models = [m for m in (ModelDescriptor.from_dict(item) for item in models_raw) if m is not None]
        provider_id = raw.get("provider_id")
        base_url = raw.get("base_url")
        fetched_at = raw.get("fetched_at")
        if not isinstance(provider_id, str) or not isinstance(base_url, str) or not isinstance(fetched_at, (int, float)):
            return None
        return cls(provider_id, base_url, models, float(fetched_at))


# --- Endpoint policy ---------------------------------------------------------


def _normalize_base_url(base_url: str) -> str:
    return base_url.strip().rstrip("/")


def validate_base_url(provider_id: str, base_url: str) -> str:
    descriptor = provider(provider_id)
    base = _normalize_base_url(base_url)
    if not base:
        raise ProviderError("untrusted_endpoint", "Enter an endpoint URL first.")
    if len(base) > 500 or any(ch.isspace() or ord(ch) < 0x20 for ch in base):
        raise ProviderError("untrusted_endpoint", "The endpoint URL contains unsupported characters.")
    try:
        parts = urlsplit(base)
    except ValueError as exc:
        raise ProviderError("untrusted_endpoint", "The endpoint URL is not valid.") from exc
    scheme = (parts.scheme or "").lower()
    host = (parts.hostname or "").lower()
    if not host or parts.username is not None or parts.password is not None:
        raise ProviderError("untrusted_endpoint", "The endpoint URL must have a host and no user name or password.")
    if parts.query or parts.fragment:
        raise ProviderError("untrusted_endpoint", "The endpoint URL cannot contain a query or fragment.")
    try:
        host.encode("ascii")
    except UnicodeEncodeError as exc:
        raise ProviderError("untrusted_endpoint", "Use an ASCII host name for the endpoint.") from exc

    if provider_id == OPENCODE_GO:
        if base != descriptor.default_base_url:
            raise ProviderError("untrusted_endpoint", "OpenCode Go uses its fixed trusted endpoint.")
    elif provider_id == OPENCODE_CONSOLE:
        if base != descriptor.default_base_url:
            raise ProviderError("untrusted_endpoint", "OpenCode Console uses its fixed trusted endpoint.")
    elif provider_id == LOCAL:
        if scheme not in ("http", "https"):
            raise ProviderError("untrusted_endpoint", "A local endpoint must be an http or https loopback URL.")
        if not _is_loopback_host(host):
            raise ProviderError("untrusted_endpoint", "The local provider only connects to this computer (127.0.0.1, localhost or ::1).")
    else:
        if scheme != "https":
            raise ProviderError("untrusted_endpoint", "A cloud endpoint must use https.")
        if _is_loopback_host(host):
            raise ProviderError("untrusted_endpoint", "Use the Local model provider for loopback endpoints.")
    return base


def _is_loopback_host(host: str) -> bool:
    host = host.lower().strip("[]")
    if host == "localhost":
        return True
    try:
        ip = ipaddress.ip_address(host)
        return bool(ip.is_loopback)
    except ValueError:
        return False


def models_url(provider_id: str, base_url: str) -> str:
    base = validate_base_url(provider_id, base_url)
    if provider_id in (OPENCODE_GO, OPENCODE_CONSOLE):
        return base + "/v1/models"
    return base + "/models"


def chat_completions_url(provider_id: str, base_url: str) -> str:
    base = validate_base_url(provider_id, base_url)
    if provider_id in (OPENCODE_GO, OPENCODE_CONSOLE):
        return base + "/openai/v1/chat/completions"
    return base + "/chat/completions"


def is_trusted_llm_url(provider_id: str, url: str) -> bool:
    """True when a URL is an allowed catalog/inference endpoint for the provider."""
    try:
        base = validate_base_url(provider_id, url)
    except ProviderError:
        # The full url may be models/chat path; validate from its origin/prefix.
        try:
            parts = urlsplit(url)
            if not parts.hostname or parts.username is not None or parts.password is not None:
                return False
        except ValueError:
            return False
        if provider_id in (OPENCODE_GO, OPENCODE_CONSOLE):
            descriptor = provider(provider_id)
            expected = descriptor.default_base_url
            if (parts.scheme or "").lower() != "https" or parts.hostname != "opencode.ai" or parts.port not in (None, 443):
                return False
            if provider_id == OPENCODE_GO:
                return url.startswith(expected + "/")
            return url.startswith(expected + "/") and not url.startswith("https://opencode.ai/inference/go/")
        if provider_id == LOCAL:
            return (parts.scheme or "").lower() in ("http", "https") and _is_loopback_host(parts.hostname or "")
        if provider_id == OPENAI_COMPATIBLE:
            return (parts.scheme or "").lower() == "https" and not _is_loopback_host(parts.hostname or "")
        return False
    expected = (
        models_url(provider_id, base),
        chat_completions_url(provider_id, base),
    )
    if url in expected:
        return True
    parts = urlsplit(url)
    if provider_id in (OPENCODE_GO, OPENCODE_CONSOLE):
        if (parts.scheme or "").lower() != "https" or parts.hostname != "opencode.ai" or parts.port not in (None, 443):
            return False
        if not url.startswith(base + "/"):
            return False
        return not (provider_id == OPENCODE_CONSOLE and url.startswith("https://opencode.ai/inference/go/"))
    return (parts.scheme or "").lower() in ("http", "https") if provider_id == LOCAL else (parts.scheme or "").lower() == "https"


# --- HTTP transport ----------------------------------------------------------


@dataclass
class HttpResponse:
    status: int
    headers: dict[str, str]
    body: bytes


def http_request(
    method: str,
    url: str,
    headers: Optional[dict[str, str]] = None,
    body: Optional[bytes] = None,
    timeout: float = DEFAULT_TIMEOUT,
    cancel_event: Any = None,
    max_bytes: int = MAX_RESPONSE_BYTES,
) -> HttpResponse:
    try:
        parts = urlsplit(url)
        scheme = (parts.scheme or "").lower()
        host = parts.hostname
        port = parts.port
    except ValueError as exc:
        raise ProviderError("untrusted_endpoint", "The provider URL is not valid.") from exc
    if scheme not in ("http", "https") or not host or parts.username is not None or parts.password is not None:
        raise ProviderError("untrusted_endpoint", "The provider URL must be http(s) with a host.")
    if port is None:
        port = 443 if scheme == "https" else 80
    path = parts.path or "/"
    if parts.query:
        path += "?" + parts.query

    deadline = time.monotonic() + timeout
    request_headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
    if body is not None:
        request_headers["Content-Type"] = "application/json"
        request_headers["Content-Length"] = str(len(body))
    if headers:
        request_headers.update(headers)

    ssl_context = ssl.create_default_context() if scheme == "https" else None
    conn: Optional[http.client.HTTPConnection] = None

    # Connect in short waits so Stop stays responsive even while a host is slow.
    while True:
        _check_cancel(cancel_event)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProviderError("timeout", "The provider took too long to respond.")
        connect_timeout = min(3.0, remaining)
        conn = (
            http.client.HTTPSConnection(host, port, timeout=connect_timeout, context=ssl_context)
            if scheme == "https"
            else http.client.HTTPConnection(host, port, timeout=connect_timeout)
        )
        try:
            conn.connect()
            break
        except (socket.timeout, TimeoutError):
            conn.close()
            if _is_cancelled(cancel_event):
                raise _Cancelled()
            if time.monotonic() >= deadline:
                raise ProviderError("timeout", "The provider took too long to respond.")
            continue
        except ssl.SSLError as exc:
            conn.close()
            raise ProviderError("network", "Could not establish a secure connection to the provider.") from exc
        except socket.gaierror as exc:
            conn.close()
            raise ProviderError("network", f"Could not find the provider host “{host}”.") from exc
        except OSError as exc:
            conn.close()
            if _is_cancelled(cancel_event):
                raise _Cancelled()
            raise ProviderError("network", f"Could not connect to the provider at {host}:{port}.") from exc

    def _set_sock_timeout(sock: Any, seconds: float) -> None:
        if sock is None:
            return
        try:
            sock.settimeout(seconds)
        except (OSError, ValueError):
            pass

    try:
        assert conn is not None
        remaining = max(0.1, deadline - time.monotonic())
        _set_sock_timeout(conn.sock, min(3.0, remaining))
        conn.request(method, path, body=body, headers=request_headers)
        _check_cancel(cancel_event)

        # Wait for the response headers in short slices, checking Stop and the deadline.
        response: Optional[http.client.HTTPResponse] = None
        while response is None:
            _check_cancel(cancel_event)
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ProviderError("timeout", "The provider took too long to respond.")
            _set_sock_timeout(conn.sock, min(0.25, remaining))
            try:
                response = conn.getresponse()
            except (socket.timeout, TimeoutError):
                continue
            except ssl.SSLError as exc:
                raise ProviderError("network", "Could not establish a secure connection to the provider.") from exc
            except (OSError, http.client.HTTPException) as exc:
                if _is_cancelled(cancel_event):
                    raise _Cancelled()
                raise ProviderError("network", "Could not reach the provider.") from exc

        # Read the body in short slices; this keeps Stop responsive during long replies.
        raw_sock = getattr(getattr(getattr(response, "fp", None), "raw", None), "_sock", None) or conn.sock
        chunks: list[bytes] = []
        size = 0
        while True:
            _check_cancel(cancel_event)
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ProviderError("timeout", "The provider took too long to respond.")
            _set_sock_timeout(raw_sock, min(0.25, remaining))
            try:
                chunk = response.read1(65536)
            except (socket.timeout, TimeoutError):
                continue
            except (OSError, http.client.HTTPException, ValueError) as exc:
                if _is_cancelled(cancel_event):
                    raise _Cancelled()
                if response.isclosed():
                    break
                raise ProviderError("network", "The provider connection ended unexpectedly.") from exc
            if not chunk:
                break
            chunks.append(chunk)
            size += len(chunk)
            if size > max_bytes:
                raise ProviderError("malformed", "The provider response was unexpectedly large.")
        headers_out = {k.lower(): v for k, v in response.getheaders()}
        return HttpResponse(status=response.status, headers=headers_out, body=b"".join(chunks))
    except ProviderError:
        raise
    except (socket.timeout, TimeoutError) as exc:
        if _is_cancelled(cancel_event):
            raise _Cancelled()
        raise ProviderError("timeout", "The provider took too long to respond.") from exc
    finally:
        if conn is not None:
            conn.close()


# --- Error classification ----------------------------------------------------


def _error_envelope(data: bytes) -> tuple[str, Optional[str]]:
    try:
        parsed = json.loads(data.decode("utf-8", errors="replace"))
    except (ValueError, UnicodeDecodeError):
        return "", None
    if not isinstance(parsed, dict):
        return "", None
    err = parsed.get("error")
    code = ""
    message: Optional[str] = None
    if isinstance(err, dict):
        code = str(err.get("code") or err.get("type") or "").lower()
        raw_message = err.get("message")
        if isinstance(raw_message, str):
            message = raw_message
    elif isinstance(err, str):
        message = err
    if message is None:
        desc = parsed.get("error_description")
        if isinstance(desc, str):
            message = desc
    return code, message


def classify_http_error(
    provider_id: str,
    status: int,
    data: bytes,
    secrets: tuple[str, ...] = (),
    model_id: Optional[str] = None,
) -> ProviderError:
    code, raw_message = _error_envelope(data)
    safe_message = None
    if raw_message:
        safe_message = redact(raw_message.strip(), secrets)
        if len(safe_message) > 180:
            safe_message = safe_message[:179] + "…"
    label = provider(provider_id).name

    def err(kind: str, message: str) -> ProviderError:
        return ProviderError(kind, message, status=status, detail=safe_message)

    if code in ("authentication_error", "invalid_api_key", "unauthenticated") or status == 401:
        return err("unauthorized", f"{label} rejected the key. Check the key in Settings → AI.")
    if code in ("permission_error", "permission_denied") or status == 403:
        detail = f": {safe_message}" if safe_message else ""
        return err("forbidden", f"{label} did not allow this request{detail}")
    if code in (
        "subscription_sharing_usage_limit_exceeded",
        "insufficient_quota",
        "quota_exceeded",
        "rate_limit_exceeded",
        "rate_limit_error",
    ) or status in (402, 429):
        detail = f": {safe_message}" if safe_message else ""
        return err("quota", f"{label} rate limit or quota reached{detail}")
    if code in ("model_not_found", "not_found_error") or (status == 404 and model_id):
        return err("unavailable_model", f"Model “{model_id or 'selected model'}” is unavailable on {label}. Choose another model.")
    if status in (503, 529) or code == "overloaded_error":
        return err("offline", f"{label} is temporarily unavailable." + (f" {safe_message}" if safe_message else ""))
    if status in (408, 504):
        return err("timeout", f"{label} took too long to respond.")
    excerpt = sanitized_excerpt(data, 160, secrets)
    if excerpt:
        return err("http", f"{label} HTTP {status}: {excerpt}")
    return err("http", f"{label} HTTP {status}. Check access, usage limits and model availability.")


# --- Catalog parsing ---------------------------------------------------------


def _normalized_efforts(values: Any) -> tuple[str, ...]:
    if isinstance(values, dict):
        values = list(values.keys())
    if not isinstance(values, list):
        return ()
    result: list[str] = []
    for value in values:
        if isinstance(value, str):
            normalized = value.strip().lower()
            if normalized and normalized not in result:
                result.append(normalized)
    return tuple(result)


def parse_models(data: bytes, provider_id: str) -> list[ModelDescriptor]:
    try:
        parsed = json.loads(data.decode("utf-8", errors="replace"))
    except ValueError as exc:
        raise ProviderError("malformed", "Could not read the model catalog: it is not valid JSON.") from exc
    items: Any
    if isinstance(parsed, list):
        items = parsed
    elif isinstance(parsed, dict):
        items = parsed.get("data")
        if items is None:
            items = parsed.get("models")
    else:
        items = None
    if not isinstance(items, list):
        raise ProviderError("malformed", "Could not read the model catalog: missing model list.")
    models: list[ModelDescriptor] = []
    seen: set[str] = set()
    for item in items:
        if not isinstance(item, dict):
            continue
        model_id = item.get("id")
        if not isinstance(model_id, str):
            model_id = item.get("name") if isinstance(item.get("name"), str) else None
        if not model_id:
            continue
        model_id = model_id.strip()
        if not model_id or len(model_id) > 200 or model_id in seen:
            continue
        if any(ch.isspace() for ch in model_id) or any(ord(ch) < 0x20 for ch in model_id):
            continue
        lower_id = model_id.lower()
        item_type = str(item.get("type") or "").lower()
        if "embed" in lower_id or item_type in ("embedding", "embeddings", "image", "audio"):
            continue
        caps_raw = item.get("capabilities") if isinstance(item.get("capabilities"), dict) else {}
        if caps_raw.get("chat") is False or caps_raw.get("supports_chat") is False:
            continue
        supports_image = bool(caps_raw.get("image_input") or caps_raw.get("vision") or caps_raw.get("image"))
        supports_reasoning = False
        efforts: tuple[str, ...] = ()
        reasoning = caps_raw.get("reasoning")
        if isinstance(reasoning, bool):
            supports_reasoning = reasoning
        elif isinstance(reasoning, dict):
            if isinstance(reasoning.get("supported"), bool):
                supports_reasoning = reasoning["supported"]
            if isinstance(reasoning.get("efforts"), list):
                efforts = _normalized_efforts(reasoning["efforts"])
            if isinstance(reasoning.get("variants"), dict):
                efforts = _normalized_efforts(list(reasoning["variants"].keys()))
            if isinstance(reasoning.get("levels"), list):
                efforts = _normalized_efforts(reasoning["levels"])
        if isinstance(caps_raw.get("reasoning_efforts"), list):
            efforts = _normalized_efforts(caps_raw["reasoning_efforts"])
        if isinstance(caps_raw.get("supported_reasoning_efforts"), list):
            efforts = _normalized_efforts(caps_raw["supported_reasoning_efforts"])
        if isinstance(caps_raw.get("reasoning"), list):
            efforts = _normalized_efforts(caps_raw["reasoning"])
            supports_reasoning = True
        if efforts:
            supports_reasoning = True
        if isinstance(item.get("reasoning"), bool):
            supports_reasoning = supports_reasoning or item["reasoning"]
        if isinstance(item.get("reasoning_efforts"), list):
            efforts = _normalized_efforts(item["reasoning_efforts"])
            if efforts:
                supports_reasoning = True
        if isinstance(item.get("supported_reasoning_efforts"), list):
            efforts = _normalized_efforts(item["supported_reasoning_efforts"])
            if efforts:
                supports_reasoning = True
        # OpenCode-compatible catalog flags sometimes put reasoning at the top level.
        if efforts and not supports_reasoning:
            supports_reasoning = True
        token_param = "max_tokens"
        raw_param = caps_raw.get("token_limit_parameter") or item.get("token_limit_parameter")
        if raw_param in ("max_tokens", "max_completion_tokens", "max_output_tokens"):
            token_param = str(raw_param)
        top = item.get("top_provider") if isinstance(item.get("top_provider"), dict) else {}
        context_window = _first_int(
            item.get("context_length"),
            item.get("context_window"),
            item.get("max_context_length"),
            caps_raw.get("context_window"),
            caps_raw.get("context_length"),
            top.get("context_length"),
        )
        max_output = _first_int(
            item.get("max_output_tokens"),
            caps_raw.get("max_output_tokens"),
            caps_raw.get("max_tokens"),
            top.get("max_completion_tokens"),
        )
        display = item.get("display_name") or item.get("displayName") or item.get("label")
        if not isinstance(display, str) or not display.strip():
            display = model_id
        owned = item.get("owned_by") or item.get("owned") or item.get("provider") or ""
        if not isinstance(owned, str):
            owned = ""
        models.append(
            ModelDescriptor(
                id=model_id,
                display_name=display.strip()[:120],
                owned_by=owned[:80],
                capabilities=ModelCapabilities(
                    supports_chat=True,
                    supports_image_input=supports_image,
                    supports_reasoning=supports_reasoning,
                    reasoning_efforts=efforts,
                    token_limit_parameter=token_param,
                    max_output_tokens=max_output,
                    context_window=context_window,
                    is_verified=True,
                ),
            )
        )
        seen.add(model_id)
    return models


def _first_int(*values: Any) -> Optional[int]:
    for value in values:
        if isinstance(value, bool):
            continue
        if isinstance(value, int) and value > 0:
            return value
    return None


# --- Selection and inference -------------------------------------------------


@dataclass(frozen=True)
class ResolvedModel:
    provider_id: str
    provider_name: str
    kind: str
    base_url: str
    model_id: str
    display_name: str
    capabilities: ModelCapabilities
    is_custom: bool = False
    credential: Optional[SecretValue] = field(default=None, repr=False, compare=False)

    def __repr__(self) -> str:
        return (
            f"ResolvedModel(provider_id={self.provider_id!r}, provider_name={self.provider_name!r}, "
            f"kind={self.kind!r}, base_url={self.base_url!r}, model_id={self.model_id!r}, "
            f"credential=<redacted>)"
        )

    @property
    def chat_url(self) -> str:
        return chat_completions_url(self.provider_id, self.base_url)

    @property
    def models_url(self) -> str:
        return models_url(self.provider_id, self.base_url)


def build_chat_payload(
    model: ModelDescriptor | ResolvedModel,
    system: str,
    user: str,
    preferred_reasoning: str = "low",
    max_tokens: int = 2048,
) -> dict[str, Any]:
    caps = model.capabilities
    limit = caps.clamped_token_limit(max_tokens)
    payload: dict[str, Any] = {
        "model": model.id if isinstance(model, ModelDescriptor) else model.model_id,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "stream": False,
    }
    effort = caps.supported_reasoning_effort(preferred_reasoning)
    if effort:
        payload["reasoning_effort"] = effort
    if caps.token_limit_parameter == "max_completion_tokens":
        payload["max_completion_tokens"] = limit
    elif caps.token_limit_parameter == "max_output_tokens":
        payload["max_output_tokens"] = limit
    else:
        payload["max_tokens"] = limit
    return payload


def _extract_content(parsed: dict[str, Any]) -> tuple[str, int]:
    choices = parsed.get("choices")
    if not isinstance(choices, list) or not choices:
        raise ProviderError("malformed", "The provider returned no choices.")
    first = choices[0] if isinstance(choices[0], dict) else {}
    message = first.get("message") if isinstance(first.get("message"), dict) else {}
    content = message.get("content")
    if isinstance(content, list):
        pieces: list[str] = []
        for part in content:
            if isinstance(part, dict) and part.get("type") in (None, "text", "output_text") and isinstance(part.get("text"), str):
                pieces.append(part["text"])
            elif isinstance(part, str):
                pieces.append(part)
        content = "".join(pieces)
    if content is None and isinstance(first.get("text"), str):
        content = first["text"]
    if not isinstance(content, str):
        content = ""
    usage = parsed.get("usage") if isinstance(parsed.get("usage"), dict) else {}
    tokens = usage.get("total_tokens")
    if not isinstance(tokens, int) or isinstance(tokens, bool) or tokens < 0:
        prompt_tokens = usage.get("prompt_tokens") if isinstance(usage.get("prompt_tokens"), int) else 0
        completion_tokens = usage.get("completion_tokens") if isinstance(usage.get("completion_tokens"), int) else 0
        tokens = prompt_tokens + completion_tokens if (prompt_tokens or completion_tokens) else 0
    if not content.strip():
        finish = first.get("finish_reason")
        detail = f" (finish reason: {finish})" if isinstance(finish, str) else ""
        raise ProviderError("empty_reply", "The provider returned an empty reply" + detail + ".")
    return content, tokens


def complete_chat(
    selection: ResolvedModel,
    system: str,
    user: str,
    cancel_event: Any = None,
    max_tokens: int = 2048,
    timeout: float = DEFAULT_TIMEOUT,
) -> tuple[str, int]:
    url = selection.chat_url
    if not is_trusted_llm_url(selection.provider_id, url):
        raise ProviderError("untrusted_endpoint", "Blocked an endpoint outside the provider's trusted origin.")
    payload = build_chat_payload(selection, system, user, max_tokens=max_tokens)
    body = json.dumps(payload).encode("utf-8")
    headers: dict[str, str] = {}
    secret_list: list[str] = []
    if selection.credential and selection.credential:
        token = selection.credential.reveal().strip()
        if not token or any(ch.isspace() for ch in token):
            raise ProviderError("missing_key", "Enter a valid API key in Settings → AI.")
        headers["Authorization"] = "Bearer " + token
        secret_list.append(token)
    try:
        response = http_request("POST", url, headers=headers, body=body, timeout=timeout, cancel_event=cancel_event)
    except _Cancelled:
        raise
    if response.status != 200:
        raise classify_http_error(selection.provider_id, response.status, response.body, tuple(secret_list), selection.model_id)
    try:
        parsed = json.loads(response.body.decode("utf-8", errors="replace"))
    except ValueError as exc:
        raise ProviderError("malformed", "The provider returned a reply that was not JSON.") from exc
    if not isinstance(parsed, dict):
        raise ProviderError("malformed", "The provider returned an unexpected reply.")
    if isinstance(parsed.get("error"), (dict, str)):
        code, message = _error_envelope(response.body)
        safe = redact(message or "The provider reported an error.", secret_list)
        raise ProviderError("provider_error", safe[:240], detail=safe[:240])
    return _extract_content(parsed)


@dataclass(frozen=True)
class ConnectionResult:
    ok: bool
    summary: str
    detail: str
    tokens: int = 0
    kind: str = ""


_TEST_SYSTEM = (
    "You are checking a Windwake model connection. Reply with one JSON object and nothing else: "
    '{"do":"answer","text":"OK"}'
)
_TEST_USER = "Reply with the JSON object now."


class ProviderBrain:
    """Agent brain frozen to one provider, endpoint, model and credential."""

    def __init__(self, selection: ResolvedModel) -> None:
        self.selection = selection

    def reply(self, system: str, user: str, cancel_event: Any = None) -> tuple[str, int]:
        return complete_chat(self.selection, system, user, cancel_event=cancel_event)

    def prepare(self, cancel_event: Any = None) -> None:  # pragma: no cover - intentionally no extra request
        return None


# --- Provider settings, keys, catalogs and connection tests ------------------


@dataclass
class ProviderSettings:
    provider_id: str = LOCAL
    endpoints: dict[str, str] = field(default_factory=dict)
    models: dict[str, str] = field(default_factory=dict)

    def endpoint(self, provider_id: Optional[str] = None) -> str:
        pid = provider_id or self.provider_id
        descriptor = provider(pid)
        if descriptor.fixed_base_url:
            return descriptor.default_base_url
        configured = self.endpoints.get(pid, "")
        return configured.strip() or descriptor.default_base_url

    def model_id(self, provider_id: Optional[str] = None) -> str:
        return self.models.get(provider_id or self.provider_id, "").strip()

    def to_dict(self) -> dict[str, Any]:
        return {
            "provider_id": self.provider_id,
            "endpoints": {k: v for k, v in self.endpoints.items() if isinstance(v, str)},
            "models": {k: v for k, v in self.models.items() if isinstance(v, str)},
        }

    @classmethod
    def from_dict(cls, raw: Any) -> "ProviderSettings":
        if not isinstance(raw, dict):
            return cls()
        provider_id = raw.get("provider_id")
        if provider_id not in PROVIDER_BY_ID:
            provider_id = LOCAL
        endpoints = raw.get("endpoints") if isinstance(raw.get("endpoints"), dict) else {}
        models = raw.get("models") if isinstance(raw.get("models"), dict) else {}
        valid_endpoints = {k: str(v)[:500] for k, v in endpoints.items() if k in PROVIDER_BY_ID and isinstance(v, str)}
        valid_models = {k: str(v)[:200] for k, v in models.items() if k in PROVIDER_BY_ID and isinstance(v, str)}
        return cls(provider_id=provider_id, endpoints=valid_endpoints, models=valid_models)


_ENV_KEYS: dict[str, str] = {
    OPENCODE_GO: "OPENCODE_API_KEY",
    OPENCODE_CONSOLE: "OPENCODE_API_KEY",
    OPENAI_COMPATIBLE: "WINDWAKE_CLOUD_API_KEY",
    LOCAL: "WINDWAKE_LOCAL_API_KEY",
}


class ProviderManager:
    def __init__(
        self,
        settings: Optional[ProviderSettings] = None,
        secret_store: Any = None,
        cache: Any = None,
        env: Optional[dict[str, str]] = None,
    ) -> None:
        self.settings = settings or ProviderSettings()
        self._apply_default_models()
        self.secret_store = secret_store
        self.cache = cache
        self._env = env if env is not None else dict(os.environ)
        self._session_keys: dict[str, str] = {}
        self._snapshots: dict[str, CatalogSnapshot] = {}
        self._disk_snapshots: dict[str, CatalogSnapshot] = {}
        self._snapshot_errors: dict[str, ProviderError] = {}
        self._lock = threading.RLock()
        self._load_cached_snapshots()

    def _apply_default_models(self) -> None:
        # Legacy macOS default for OpenCode (explicit, editable; not a fallback on failure).
        for pid in (OPENCODE_GO, OPENCODE_CONSOLE):
            self.settings.models.setdefault(pid, "deepseek-v4.1-flash")

    def _load_cached_snapshots(self) -> None:
        if self.cache is None:
            return
        for descriptor in PROVIDERS:
            try:
                snapshot = self.cache.load(descriptor.id)
            except Exception:
                snapshot = None
            if isinstance(snapshot, CatalogSnapshot) and snapshot.provider_id == descriptor.id:
                snapshot.is_from_cache = True
                self._disk_snapshots[descriptor.id] = snapshot

    # Settings and keys ------------------------------------------------------
    @property
    def provider_id(self) -> str:
        return self.settings.provider_id

    @property
    def catalog_cache(self) -> Any:
        return self.cache

    def set_provider(self, provider_id: str) -> None:
        provider(provider_id)
        self.settings.provider_id = provider_id

    def current_endpoint(self, provider_id: Optional[str] = None) -> str:
        return self.settings.endpoint(provider_id)

    def set_endpoint(self, provider_id: str, base_url: str) -> str:
        descriptor = provider(provider_id)
        if descriptor.fixed_base_url:
            normalized = descriptor.default_base_url
        else:
            normalized = validate_base_url(provider_id, base_url)
        with self._lock:
            self.settings.endpoints[provider_id] = normalized
            snapshot = self._snapshots.get(provider_id)
            if snapshot is not None and snapshot.base_url != normalized:
                self._snapshots.pop(provider_id, None)
            self._snapshot_errors.pop(provider_id, None)
        return normalized

    def selected_model_id(self, provider_id: Optional[str] = None) -> str:
        return self.settings.model_id(provider_id)

    def select_model(self, provider_id: str, model_id: str) -> None:
        provider(provider_id)
        cleaned = model_id.strip()
        if len(cleaned) > 200 or any(ch.isspace() or ord(ch) < 0x20 for ch in cleaned):
            raise ProviderError("bad_model", "Enter a model ID without spaces.")
        with self._lock:
            self.settings.models[provider_id] = cleaned

    def set_session_key(self, provider_id: str, key: str) -> None:
        provider(provider_id)
        cleaned = (key or "").strip()
        with self._lock:
            if cleaned:
                self._session_keys[provider_id] = cleaned
            else:
                self._session_keys.pop(provider_id, None)

    def clear_session_key(self, provider_id: str) -> None:
        with self._lock:
            self._session_keys.pop(provider_id, None)

    def saved_key(self, provider_id: str) -> Optional[str]:
        if self.secret_store is None:
            return None
        try:
            value = self.secret_store.load(provider_id)
        except Exception:
            return None
        if isinstance(value, str) and value.strip():
            return value.strip()
        return None

    def save_key(self, provider_id: str, key: str) -> bool:
        """Save to the OS keyring. Returns False when no keyring is available (session only)."""
        provider(provider_id)
        cleaned = (key or "").strip()
        if not cleaned:
            raise ProviderError("missing_key", "Enter a key before saving.")
        self.set_session_key(provider_id, cleaned)
        if self.secret_store is None or not getattr(self.secret_store, "available", False):
            return False
        self.secret_store.save(provider_id, cleaned)
        return True

    def remove_saved_key(self, provider_id: str) -> None:
        with self._lock:
            self._session_keys.pop(provider_id, None)
        if self.secret_store is not None:
            try:
                self.secret_store.delete(provider_id)
            except Exception:
                pass

    def key_for(self, provider_id: str) -> tuple[str, str]:
        """Return (secret, source) where source is session|saved|env|missing."""
        with self._lock:
            session = self._session_keys.get(provider_id)
        if session:
            return session, "session"
        saved = self.saved_key(provider_id)
        if saved:
            return saved, "saved"
        env_name = _ENV_KEYS.get(provider_id)
        env_value = (self._env.get(env_name, "") if env_name else "").strip()
        if env_value:
            return env_value, "env"
        return "", "missing"

    def key_status(self, provider_id: str) -> str:
        secret, source = self.key_for(provider_id)
        if secret:
            if source == "saved":
                return "saved"
            if source == "session" and self.saved_key(provider_id) == secret:
                return "saved"
            return source
        descriptor = provider(provider_id)
        if not descriptor.requires_key:
            return "not_required" if provider_id == LOCAL else "missing"
        return "missing"

    def key_is_saved(self, provider_id: str) -> bool:
        saved = self.saved_key(provider_id)
        if not saved:
            return False
        session, _ = self.key_for(provider_id)
        return bool(session) and session == saved

    def has_credential(self, provider_id: Optional[str] = None) -> bool:
        pid = provider_id or self.settings.provider_id
        descriptor = provider(pid)
        if not descriptor.requires_key:
            return True
        return bool(self.key_for(pid)[0])

    # Catalogs and selections ------------------------------------------------
    def snapshot(self, provider_id: Optional[str] = None) -> Optional[CatalogSnapshot]:
        pid = provider_id or self.settings.provider_id
        endpoint = self.current_endpoint(pid)
        with self._lock:
            snapshot = self._snapshots.get(pid)
            if snapshot is None or snapshot.base_url != endpoint:
                disk = self._disk_snapshots.get(pid)
                if disk is not None and disk.base_url == endpoint:
                    snapshot = disk
                    self._snapshots[pid] = disk
                else:
                    snapshot = None
        return snapshot

    def last_catalog_error(self, provider_id: Optional[str] = None) -> Optional[ProviderError]:
        return self._snapshot_errors.get(provider_id or self.settings.provider_id)

    def is_catalog_stale(self, provider_id: Optional[str] = None, now: Optional[float] = None) -> bool:
        snapshot = self.snapshot(provider_id)
        if snapshot is None:
            return False
        return snapshot.is_stale(now)

    def missing_selected_model_id(self, provider_id: Optional[str] = None) -> Optional[str]:
        pid = provider_id or self.settings.provider_id
        snapshot = self.snapshot(pid)
        selected = self.selected_model_id(pid)
        if snapshot is None or not selected:
            return None
        return None if snapshot.model(selected) is not None else selected

    def selected_descriptor(self, provider_id: Optional[str] = None) -> Optional[ModelDescriptor]:
        pid = provider_id or self.settings.provider_id
        selected = self.selected_model_id(pid)
        if not selected:
            return None
        snapshot = self.snapshot(pid)
        if snapshot is not None:
            found = snapshot.model(selected)
            if found is not None:
                return found
        return ModelDescriptor(
            id=selected,
            display_name=selected,
            capabilities=ModelCapabilities(supports_chat=True, supports_image_input=False, is_verified=False),
            is_custom=True,
            source_note="Manual ID · not verified in catalog",
        )

    def refresh_catalog(self, provider_id: Optional[str] = None, cancel_event: Any = None, timeout: float = 25.0) -> CatalogSnapshot:
        pid = provider_id or self.settings.provider_id
        descriptor = provider(pid)
        base = self.current_endpoint(pid)
        url = models_url(pid, base)
        if not is_trusted_llm_url(pid, url):
            error = ProviderError("untrusted_endpoint", "Blocked an endpoint outside the provider's trusted origin.")
            self._snapshot_errors[pid] = error
            raise error
        secret, source = self.key_for(pid)
        secret_list: list[str] = []
        headers: dict[str, str] = {}
        if descriptor.requires_key:
            if not secret:
                error = ProviderError("missing_key", f"Add a {descriptor.key_label.lower()} in Settings → AI to load models.")
                self._snapshot_errors[pid] = error
                raise error
            if any(ch.isspace() for ch in secret):
                error = ProviderError("missing_key", "The API key contains whitespace. Paste it again.")
                self._snapshot_errors[pid] = error
                raise error
            headers["Authorization"] = "Bearer " + secret
            secret_list.append(secret)
        elif secret:
            headers["Authorization"] = "Bearer " + secret
            secret_list.append(secret)
        _check_cancel(cancel_event)
        try:
            response = http_request("GET", url, headers=headers, timeout=timeout, cancel_event=cancel_event)
        except _Cancelled as exc:
            error = ProviderError("cancelled", "Model catalog refresh cancelled.")
            self._snapshot_errors[pid] = error
            raise error from exc
        except ProviderError as exc:
            self._snapshot_errors[pid] = exc
            raise
        if response.status != 200:
            error = classify_http_error(pid, response.status, response.body, tuple(secret_list))
            self._snapshot_errors[pid] = error
            raise error
        try:
            models = parse_models(response.body, pid)
        except ProviderError as exc:
            self._snapshot_errors[pid] = exc
            raise
        snapshot = CatalogSnapshot(pid, base, models, time.time(), is_from_cache=False)
        with self._lock:
            self._snapshots[pid] = snapshot
            self._disk_snapshots[pid] = snapshot
            self._snapshot_errors.pop(pid, None)
        if self.cache is not None:
            try:
                self.cache.save(snapshot)
            except Exception:
                pass
        return snapshot

    def load_catalog(self, provider_id: Optional[str] = None, force: bool = False, cancel_event: Any = None) -> Optional[CatalogSnapshot]:
        pid = provider_id or self.settings.provider_id
        snapshot = self.snapshot(pid)
        if snapshot is not None and not force and not snapshot.is_stale():
            return snapshot
        if snapshot is not None and not force:
            return snapshot
        return self.refresh_catalog(pid, cancel_event=cancel_event)

    # Resolving for tasks / tests --------------------------------------------
    def resolve_for_task(self, provider_id: Optional[str] = None) -> ResolvedModel:
        pid = provider_id or self.settings.provider_id
        descriptor = provider(pid)
        base = validate_base_url(pid, self.current_endpoint(pid))
        model_id = self.selected_model_id(pid)
        if not model_id:
            raise ProviderError("missing_model", "Choose a model in Settings → AI, or refresh the catalog.")
        model = self.selected_descriptor(pid)
        if model is None:  # defensive; selected_descriptor already requires model_id
            raise ProviderError("missing_model", "Choose a model in Settings → AI.")
        secret, source = self.key_for(pid)
        credential: Optional[SecretValue] = None
        if descriptor.requires_key:
            if not secret:
                raise ProviderError("missing_key", f"Add a {descriptor.key_label.lower()} in Settings → AI before running AI tasks.")
            if any(ch.isspace() for ch in secret):
                raise ProviderError("missing_key", "The API key contains whitespace. Paste it again.")
            credential = SecretValue(secret)
        elif secret:
            if any(ch.isspace() for ch in secret):
                raise ProviderError("missing_key", "The local server key contains whitespace.")
            credential = SecretValue(secret)
        return ResolvedModel(
            provider_id=pid,
            provider_name=descriptor.name,
            kind=descriptor.kind,
            base_url=base,
            model_id=model.id,
            display_name=model.display_name,
            capabilities=model.capabilities,
            is_custom=model.is_custom,
            credential=credential,
        )

    def brain_for_task(self, provider_id: Optional[str] = None) -> ProviderBrain:
        return ProviderBrain(self.resolve_for_task(provider_id))

    def test_connection(self, provider_id: Optional[str] = None, cancel_event: Any = None) -> ConnectionResult:
        pid = provider_id or self.settings.provider_id
        try:
            selection = self.resolve_for_task(pid)
        except ProviderError as exc:
            return ConnectionResult(False, exc.message, exc.message, 0, exc.kind)
        try:
            content, tokens = complete_chat(
                selection, _TEST_SYSTEM, _TEST_USER, cancel_event=cancel_event, max_tokens=128, timeout=45.0
            )
        except _Cancelled:
            return ConnectionResult(False, "Connection test cancelled.", "Cancelled.", 0, "cancelled")
        except ProviderError as exc:
            return ConnectionResult(False, exc.message, exc.detail or "", 0, exc.kind)
        # Verify the model can return Windwake action JSON, without acting on it.
        body = content.strip()
        if body.startswith("```"):
            start, end = body.find("{"), body.rfind("}")
            if start != -1 and end > start:
                body = body[start : end + 1]
        try:
            parsed = json.loads(body)
        except ValueError:
            return ConnectionResult(
                False,
                "Connected, but the model did not return the expected JSON action format.",
                sanitized_excerpt(content, 160),
                tokens,
                "format",
            )
        if not isinstance(parsed, dict) or not isinstance(parsed.get("do"), str):
            return ConnectionResult(
                False,
                "Connected, but the model did not return the expected JSON action format.",
                sanitized_excerpt(content, 160),
                tokens,
                "format",
            )
        return ConnectionResult(
            True,
            f"Connected to {selection.provider_name} with {selection.display_name}.",
            "The test model reply used the expected JSON action format.",
            tokens,
            "ok",
        )
