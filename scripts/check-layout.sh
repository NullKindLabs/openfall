#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || -z "$1" || "$1" != /* ]]; then
  echo "usage: $0 /absolute/output/folder" >&2
  exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd -P)"
out_dir="$1"

# Offline only: remove provider credentials from the build and temporary app.
unset OPENCODE_API_KEY OPENCODE_GO_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY DEEPSEEK_API_KEY

mkdir -p "$out_dir"
if [[ ! -d "$out_dir" || ! -w "$out_dir" ]]; then
  echo "error: output folder is not writable: $out_dir" >&2
  exit 1
fi
out_dir="$(cd "$out_dir" && pwd -P)"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/windwake-layout.XXXXXX")"
pid=""
names=(idle-500 idle-800 calculator-preview-500 calculator-preview-800)

cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for name in "${names[@]}"; do
  rm -f "$out_dir/$name.png"
done

pkg="$tmp/Openfall"
mkdir -p "$pkg"
cp "$root/Package.swift" "$pkg/Package.swift"
cp -R "$root/Sources" "$pkg/Sources"
cp -R "$root/Tests" "$pkg/Tests"

python3 - "$pkg/Sources/Openfall/Panel.swift" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
anchor = re.compile(r"\.onAppear\s*\{\s*guard\s+!loaded\s+else\s*\{\s*return\s*\}")
matches = list(anchor.finditer(text))
if len(matches) != 1:
    raise SystemExit(f"layout injection anchor count: {len(matches)}")
injected = """.onAppear {
        #if DEBUG
          if let flag = CommandLine.arguments.firstIndex(of: "--check-layout"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            let folder = CommandLine.arguments[flag + 1]
            Task { await checkLayout(folder) }
          }
        #endif
        guard !loaded else { return }"""
start, end = matches[0].span()
path.write_text(text[:start] + injected + text[end:], encoding="utf-8")
PY

cat > "$pkg/Sources/Openfall/LayoutSmoke.swift" <<'SWIFT'
#if DEBUG
  import AppKit
  import Foundation
  import OpenfallCore
  // ScreenCaptureKit is used ONLY in this temporary debug harness to render Windwake's own window
  // (never shipped in the app bundle), and falls back to layer.render(in:) if unavailable.
  import ScreenCaptureKit

  @MainActor extension Panel {
    func checkLayout(_ folder: String) async {
      let directory = URL(fileURLWithPath: folder, isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      } catch {
        layoutFail("could not create output folder: \(error.localizedDescription)")
      }

      guard
        await layoutWait(240, until: {
          layoutWindow() != nil && Smoke.frames["Preview next step"] != nil
        }),
        let window = layoutWindow()
      else { layoutFail("initial window did not render") }

      guard
        goal.isEmpty, action == nil, sequence == nil, context == nil, history.isEmpty, !busy
      else { layoutFail("initial state was not idle") }
      await layoutPause(400)

      for width in [CGFloat(500), CGFloat(800)] {
        guard await layoutResize(window, width: width) else {
          layoutFail(
            "window did not reach width \(Int(width)) (actual \((window.contentView?.bounds.width ?? 0).rounded()))")
        }
        guard await layoutCapture(window, folder: directory, name: "idle-\(Int(width))") else {
          layoutFail("could not capture idle at width \(Int(width))")
        }
      }

      receiveInput("open Calculator", id: UUID(), isFinal: true)
      guard
        await layoutWait(120, until: {
          goal == "open Calculator" && action == .open("Calculator") && sequence == nil
            && context == nil && history.isEmpty && !busy
        })
      else { layoutFail("local Calculator preview did not appear · status: \(status)") }
      await layoutPause(400)

      for width in [CGFloat(500), CGFloat(800)] {
        guard await layoutResize(window, width: width) else {
          layoutFail(
            "window did not reach width \(Int(width)) for Calculator preview (actual \((window.contentView?.bounds.width ?? 0).rounded()))")
        }
        guard await layoutCapture(window, folder: directory, name: "calculator-preview-\(Int(width))")
        else {
          layoutFail("could not capture Calculator preview at width \(Int(width))")
        }
      }

      print("PASS layout → idle and local Calculator preview at 500 and 800 widths")
      exit(0)
    }

    private func layoutWindow() -> NSWindow? {
      NSApp.windows.first(where: {
        $0.title.hasPrefix("Windwake") || $0.title.hasPrefix("Openfall")
      })
    }

    private func layoutWait(
      _ ticks: Int, interval: Int = 50, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func layoutPause(_ milliseconds: Int = 250) async {
      try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    private func layoutResize(_ window: NSWindow, width: CGFloat) async -> Bool {
      let height = window.contentView?.bounds.height ?? 600
      for _ in 0..<12 {
        window.setContentSize(NSSize(width: width, height: height))
        await layoutPause(80)
        guard abs((window.contentView?.bounds.width ?? 0) - width) < 0.5 else { continue }
        if let view = window.contentView {
          let fitted = view.fittingSize
          if fitted.height > 1, abs(fitted.height - view.bounds.height) > 1 {
            window.setContentSize(NSSize(width: width, height: fitted.height))
            await layoutPause(80)
            guard abs((window.contentView?.bounds.width ?? 0) - width) < 0.5 else { continue }
          }
        }
        window.contentView?.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.needsDisplay = true
        window.displayIfNeeded()
        await layoutPause(250)
        let actual = window.contentView?.bounds.width ?? 0
        if abs(actual - width) < 0.5 { return true }
      }
      return false
    }

    private func layoutCapture(_ window: NSWindow, folder: URL, name: String) async -> Bool {
      guard let view = window.contentView else { return false }
      view.needsLayout = true
      view.layoutSubtreeIfNeeded()
      view.needsDisplay = true
      window.displayIfNeeded()

      var image = await layoutScreenCapture(window)
      if image == nil || !(image.map { layoutImageHasContent($0) } ?? false) {
        image = layoutLayerCapture(window)
      }
      guard let image, layoutImageHasContent(image) else {
        print("\(name).png blank or unavailable")
        return false
      }
      guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { return false }
      let url = folder.appendingPathComponent(name + ".png", isDirectory: false)
      do {
        try png.write(to: url, options: .atomic)
      } catch {
        print("\(name).png write failed: \(error.localizedDescription)")
        return false
      }
      print("\(name).png \(image.width)x\(image.height)")
      return true
    }

    private func layoutImageHasContent(_ image: CGImage) -> Bool {
      let width = image.width
      let height = image.height
      guard width > 0, height > 0 else { return false }
      let bytesPerRow = width * 4
      var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
      guard
        let context = CGContext(
          data: &pixels, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      var opaque = 0
      var sampled = 0
      var buckets = Set<UInt32>()
      var minLuma = 255
      var maxLuma = 0
      for y in stride(from: 0, to: height, by: 2) {
        let row = y * bytesPerRow
        for x in stride(from: 0, to: width, by: 2) {
          let offset = row + x * 4
          let red = pixels[offset]
          let green = pixels[offset + 1]
          let blue = pixels[offset + 2]
          let alpha = pixels[offset + 3]
          sampled += 1
          guard alpha > 16 else { continue }
          opaque += 1
          buckets.insert(
            (UInt32(red >> 3) << 10) | (UInt32(green >> 3) << 5) | UInt32(blue >> 3))
          let luma = (Int(red) * 299 + Int(green) * 587 + Int(blue) * 114) / 1000
          minLuma = min(minLuma, luma)
          maxLuma = max(maxLuma, luma)
        }
      }
      return opaque * 5 >= sampled && buckets.count >= 24 && maxLuma - minLuma >= 12
    }

    private func layoutScreenCapture(_ window: NSWindow) async -> CGImage? {
      let windowID = CGWindowID(window.windowNumber)
      do {
        let content = try await SCShareableContent.currentProcess
        guard let shareable = content.windows.first(where: { $0.windowID == windowID }) else {
          print("ScreenCaptureKit did not list Windwake window \(windowID)")
          return nil
        }
        let filter = SCContentFilter(desktopIndependentWindow: shareable)
        let scale = max(window.backingScaleFactor, 1)
        let configuration = SCStreamConfiguration()
        configuration.width = max(Int((shareable.frame.width * scale).rounded()), 1)
        configuration.height = max(Int((shareable.frame.height * scale).rounded()), 1)
        configuration.showsCursor = false
        configuration.capturesAudio = false
        return try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: configuration)
      } catch {
        print("ScreenCaptureKit capture failed: \(error.localizedDescription)")
        return nil
      }
    }

    private func layoutLayerCapture(_ window: NSWindow) -> CGImage? {
      guard let view = window.contentView, let layer = view.layer else { return nil }
      let scale = max(window.backingScaleFactor, 1)
      let width = max(Int((view.bounds.width * scale).rounded()), 1)
      let height = max(Int((view.bounds.height * scale).rounded()), 1)
      guard
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      if view.isFlipped {
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
      } else {
        context.scaleBy(x: scale, y: scale)
      }
      layer.render(in: context)
      return context.makeImage()
    }

    private func layoutFail(_ reason: String) -> Never {
      print("Layout check failed: \(reason) · status: \(status) · goal: \(goal)")
      exit(1)
    }
  }
#endif
SWIFT

swift build --package-path "$pkg" --scratch-path "$tmp/build" --product Openfall
exe="$tmp/build/debug/Openfall"
if [[ ! -x "$exe" ]]; then
  echo "error: temporary executable missing: $exe" >&2
  exit 1
fi

home="$tmp/home"
mkdir -p "$home"
HOME="$home" CFFIXED_USER_HOME="$home" "$exe" --check-layout "$out_dir" >"$tmp/layout.log" 2>&1 &
pid=$!
deadline=$((SECONDS + 45))
status=0
while kill -0 "$pid" 2>/dev/null; do
  if (( SECONDS >= deadline )); then
    echo "error: layout check timed out" >&2
    kill "$pid" 2>/dev/null || true
    status=124
    break
  fi
  sleep 0.2
done
if (( status == 0 )); then
  wait "$pid" || status=$?
else
  wait "$pid" 2>/dev/null || true
fi
pid=""
cat "$tmp/layout.log"

if (( status != 0 )); then
  echo "Layout check failed (exit $status)" >&2
  exit "$status"
fi

for name in "${names[@]}"; do
  file="$out_dir/$name.png"
  if [[ ! -s "$file" ]]; then
    echo "error: expected PNG was not written: $file" >&2
    exit 1
  fi
done

printf 'PASS layout PNGs written to %s\n' "$out_dir"
for name in "${names[@]}"; do
  printf '  %s\n' "$out_dir/$name.png"
done
