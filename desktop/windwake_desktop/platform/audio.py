"""Microphone capture adapters (Linux PipeWire/ALSA tools, Windows WinMM).

Recording is created only on explicit user action by `SpeechService`; output
is a private 16 kHz mono 16-bit WAV inside a 0700 temporary directory.
"""

from __future__ import annotations

import ctypes
import os
import shutil
import signal
import subprocess
import sys
import threading
import time
import wave
from pathlib import Path
from typing import Optional

from ..core.speech import SpeechError, sanitized_subprocess_env


class LinuxRecorder:
    """Records via pw-record / parecord / arecord; never uses a shell."""

    def __init__(self) -> None:
        self._tool = self._choose_tool()
        self._process: Optional[subprocess.Popen] = None
        self._log_handle = None
        self._log_path: Optional[Path] = None
        self._output: Optional[Path] = None

    @staticmethod
    def _choose_tool() -> tuple[Optional[str], Optional[str]]:
        for name, label in (("parecord", "PulseAudio/PipeWire (parecord)"), ("pw-record", "PipeWire (pw-record)"), ("arecord", "ALSA (arecord)")):
            path = shutil.which(name)
            if path:
                return path, label
        return None, None

    @property
    def available(self) -> bool:
        return self._tool[0] is not None

    @property
    def description(self) -> str:
        return self._tool[1] or "No microphone capture tool (install pipewire-bin or alsa-utils)"

    def _argv(self, output: Path) -> list[str]:
        tool, label = self._tool
        assert tool is not None
        if label and "parecord" in label:
            return [tool, "--file-format=wav", "--rate=16000", "--channels=1", "--channel-map=mono", str(output)]
        if label and "pw-record" in label:
            return [tool, "--rate=16000", "--channels=1", "--channel-map=mono", "--format=s16", str(output)]
        return [tool, "-q", "-f", "S16_LE", "-r", "16000", "-c", "1", "-t", "wav", str(output)]

    def start(self, output_path: Path) -> None:
        if not self.available:
            raise SpeechError("No microphone capture tool is available (install pipewire-bin or alsa-utils).")
        output_path.parent.mkdir(parents=True, exist_ok=True)
        log_path = output_path.with_suffix(".log")
        self._log_path = log_path
        self._output = output_path
        self._log_handle = open(log_path, "wb")
        try:
            os.chmod(log_path, 0o600)
        except OSError:
            pass
        try:
            self._process = subprocess.Popen(
                self._argv(output_path),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=self._log_handle,
                env=sanitized_subprocess_env(),
                shell=False,
                start_new_session=True,
            )
        except OSError as exc:
            self._close_log()
            raise SpeechError(str(exc)) from exc
        # Give the recorder a moment to fail fast (no sound server / no device).
        time.sleep(0.18)
        if self._process.poll() is not None:
            detail = self._read_log()
            self._close_log()
            raise SpeechError(detail or "The audio recorder exited before recording.")

    def _read_log(self) -> str:
        if self._log_path is None:
            return ""
        try:
            data = self._log_path.read_bytes()[:2048]
            return " ".join(data.decode("utf-8", errors="replace").split())[:180]
        except OSError:
            return ""

    def _close_log(self) -> None:
        try:
            if self._log_handle is not None:
                self._log_handle.close()
        except OSError:
            pass
        self._log_handle = None

    def _stop_process(self) -> None:
        process = self._process
        self._process = None
        if process is None:
            return
        if process.poll() is None:
            try:
                os.killpg(process.pid, signal.SIGINT)
            except OSError:
                try:
                    process.send_signal(signal.SIGINT)
                except OSError:
                    pass
            try:
                process.wait(timeout=1.5)
            except subprocess.TimeoutExpired:
                try:
                    process.terminate()
                except OSError:
                    pass
                try:
                    process.wait(timeout=1.0)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except OSError:
                        process.kill()
                    try:
                        process.wait(timeout=1.0)
                    except subprocess.TimeoutExpired:
                        pass
        self._close_log()

    def stop(self) -> Path:
        self._stop_process()
        output = self._output
        if output is None or not output.is_file() or output.stat().st_size <= 44:
            raise SpeechError("No audio was captured. Check the microphone and try again.")
        try:
            with output.open("rb") as handle:
                header = handle.read(12)
            if not (header.startswith(b"RIFF") and header[8:12] == b"WAVE"):
                raise SpeechError("The microphone recorder did not produce a WAV file.")
        except OSError as exc:
            raise SpeechError("No audio was captured. Check the microphone and try again.") from exc
        try:
            os.chmod(output, 0o600)
        except OSError:
            pass
        return output

    def abort(self) -> None:
        self._stop_process()
        if self._output is not None:
            try:
                self._output.unlink()
            except OSError:
                pass


# --- Windows WinMM recorder --------------------------------------------------

if sys.platform == "win32":  # pragma: no cover - exercised on Windows CI
    from ctypes import wintypes

    _WAVE_MAPPER = 0xFFFFFFFF
    _WAVE_FORMAT_PCM = 1
    _CALLBACK_NULL = 0
    _WHDR_DONE = 0x00000001

    class _WAVEFORMATEX(ctypes.Structure):
        _fields_ = [
            ("wFormatTag", wintypes.WORD),
            ("nChannels", wintypes.WORD),
            ("nSamplesPerSec", wintypes.DWORD),
            ("nAvgBytesPerSec", wintypes.DWORD),
            ("nBlockAlign", wintypes.WORD),
            ("wBitsPerSample", wintypes.WORD),
            ("cbSize", wintypes.WORD),
        ]

    class _WAVEHDR(ctypes.Structure):
        _fields_ = [
            ("lpData", ctypes.c_char_p),
            ("dwBufferLength", wintypes.DWORD),
            ("dwBytesRecorded", wintypes.DWORD),
            ("dwUser", ctypes.c_void_p),
            ("dwFlags", wintypes.DWORD),
            ("dwLoops", wintypes.DWORD),
            ("lpNext", ctypes.c_void_p),
            ("reserved", ctypes.c_void_p),
        ]


class WindowsRecorder:  # pragma: no cover - Windows only
    """Records 16 kHz mono 16-bit PCM with waveIn* (WinMM)."""

    RATE = 16000
    BUFFER_FRAMES = 1600  # 0.1 s
    BUFFER_COUNT = 8

    def __init__(self) -> None:
        self._output: Optional[Path] = None
        self._thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()
        self._ready = threading.Event()
        self._error: Optional[Exception] = None
        self._winmm = None

    @property
    def available(self) -> bool:
        if sys.platform != "win32":
            return False
        try:
            self._winmm = ctypes.WinDLL("winmm", use_last_error=True)
            return int(self._winmm.waveInGetNumDevs()) > 0
        except Exception:
            return False

    @property
    def description(self) -> str:
        if sys.platform != "win32":
            return "Windows WinMM microphone (Windows only)"
        return "Windows microphone (WinMM)" if self.available else "No Windows recording device found (WinMM)"

    def start(self, output_path: Path) -> None:
        if not self.available:
            raise SpeechError("No microphone recording device is available.")
        self._output = output_path
        self._stop_event.clear()
        self._ready.clear()
        self._error = None
        self._thread = threading.Thread(target=self._run, name="windwake-audio", daemon=True)
        self._thread.start()
        self._ready.wait(timeout=2.0)
        if self._error is not None:
            raise SpeechError(str(self._error))
        if not self._ready.is_set():
            self._stop_event.set()
            raise SpeechError("The microphone did not start.")

    def _run(self) -> None:
        from ctypes import wintypes

        winmm = self._winmm or ctypes.WinDLL("winmm", use_last_error=True)
        self._winmm = winmm
        winmm.waveInGetNumDevs.restype = wintypes.UINT
        winmm.waveInOpen.argtypes = [ctypes.POINTER(ctypes.c_void_p), wintypes.UINT, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT]
        winmm.waveInOpen.restype = wintypes.UINT
        winmm.waveInPrepareHeader.argtypes = [ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT]
        winmm.waveInPrepareHeader.restype = wintypes.UINT
        winmm.waveInUnprepareHeader.argtypes = [ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT]
        winmm.waveInUnprepareHeader.restype = wintypes.UINT
        winmm.waveInAddBuffer.argtypes = [ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT]
        winmm.waveInAddBuffer.restype = wintypes.UINT
        winmm.waveInStart.argtypes = [ctypes.c_void_p]
        winmm.waveInStart.restype = wintypes.UINT
        winmm.waveInStop.argtypes = [ctypes.c_void_p]
        winmm.waveInStop.restype = wintypes.UINT
        winmm.waveInReset.argtypes = [ctypes.c_void_p]
        winmm.waveInReset.restype = wintypes.UINT
        winmm.waveInClose.argtypes = [ctypes.c_void_p]
        winmm.waveInClose.restype = wintypes.UINT
        fmt = _WAVEFORMATEX()
        fmt.wFormatTag = _WAVE_FORMAT_PCM
        fmt.nChannels = 1
        fmt.nSamplesPerSec = self.RATE
        fmt.wBitsPerSample = 16
        fmt.nBlockAlign = 2
        fmt.nAvgBytesPerSec = self.RATE * 2
        fmt.cbSize = 0
        handle = ctypes.c_void_p()
        rc = winmm.waveInOpen(ctypes.byref(handle), _WAVE_MAPPER, ctypes.byref(fmt), 0, 0, _CALLBACK_NULL)
        if rc != 0:
            self._error = SpeechError(f"Could not open the microphone (WinMM error {rc}).")
            self._ready.set()
            return
        buffer_bytes = self.BUFFER_FRAMES * 2
        buffers = [ctypes.create_string_buffer(buffer_bytes) for _ in range(self.BUFFER_COUNT)]
        headers = [_WAVEHDR() for _ in range(self.BUFFER_COUNT)]

        def prepare(index: int) -> int:
            header = headers[index]
            ctypes.memset(ctypes.byref(header), 0, ctypes.sizeof(header))
            header.lpData = ctypes.cast(buffers[index], ctypes.c_char_p)
            header.dwBufferLength = buffer_bytes
            rc_prepare = winmm.waveInPrepareHeader(handle, ctypes.byref(header), ctypes.sizeof(header))
            if rc_prepare != 0:
                return rc_prepare
            return winmm.waveInAddBuffer(handle, ctypes.byref(header), ctypes.sizeof(header))

        try:
            for i in range(self.BUFFER_COUNT):
                rc_add = prepare(i)
                if rc_add != 0:
                    raise SpeechError(f"Could not prepare the microphone buffer (WinMM error {rc_add}).")
            rc_start = winmm.waveInStart(handle)
            if rc_start != 0:
                raise SpeechError(f"Could not start recording (WinMM error {rc_start}).")
            self._ready.set()
            frames = bytearray()
            while True:
                stopping = self._stop_event.is_set()
                for i in range(self.BUFFER_COUNT):
                    header = headers[i]
                    if header.dwFlags & _WHDR_DONE:
                        recorded = int(header.dwBytesRecorded)
                        if recorded > 0:
                            frames.extend(buffers[i].raw[:recorded])
                        winmm.waveInUnprepareHeader(handle, ctypes.byref(header), ctypes.sizeof(header))
                        if not stopping:
                            prepare(i)
                if stopping:
                    # One final pass after reset collects the last completed buffer.
                    break
                time.sleep(0.015)
            winmm.waveInStop(handle)
            winmm.waveInReset(handle)
            # Collect anything that completed while stopping.
            for i in range(self.BUFFER_COUNT):
                header = headers[i]
                if header.dwFlags & _WHDR_DONE:
                    recorded = int(header.dwBytesRecorded)
                    if recorded > 0 and not frames.endswith(buffers[i].raw[:recorded]):
                        frames.extend(buffers[i].raw[:recorded])
                    winmm.waveInUnprepareHeader(handle, ctypes.byref(header), ctypes.sizeof(header))
            if self._output is not None:
                self._output.parent.mkdir(parents=True, exist_ok=True)
                with wave.open(str(self._output), "wb") as handle_wav:
                    handle_wav.setnchannels(1)
                    handle_wav.setsampwidth(2)
                    handle_wav.setframerate(self.RATE)
                    handle_wav.writeframes(bytes(frames))
                try:
                    os.chmod(self._output, 0o600)
                except OSError:
                    pass
        except Exception as exc:
            self._error = exc
            if not self._ready.is_set():
                self._ready.set()
            try:
                winmm.waveInStop(handle)
            except Exception:
                pass
        finally:
            try:
                winmm.waveInClose(handle)
            except Exception:
                pass

    def stop(self) -> Path:
        self._stop_event.set()
        if self._thread is not None:
            self._thread.join(timeout=3.0)
        if self._error is not None:
            raise SpeechError(str(self._error))
        if self._output is None or not self._output.is_file() or self._output.stat().st_size <= 44:
            raise SpeechError("No audio was captured. Check the microphone and try again.")
        return self._output

    def abort(self) -> None:
        self._stop_event.set()
        if self._thread is not None:
            self._thread.join(timeout=3.0)
        if self._output is not None:
            try:
                self._output.unlink()
            except OSError:
                pass


def create_recorder():
    if sys.platform == "win32":
        return WindowsRecorder()
    return LinuxRecorder()
