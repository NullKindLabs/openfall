import Darwin
import Foundation
import OpenfallCore

/// Single-use HTTP callback listener bound strictly to IPv4 loopback (127.0.0.1).
/// Closes immediately on success, error callback, cancellation, or timeout.
final class LoopbackCallbackServer: @unchecked Sendable {
  let redirectURI: URL
  private let lock = NSLock()
  private var listenFD: Int32
  private var closed = false

  init(path: String = SIWCConfiguration.callbackPath) throws {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw SIWCError.tokenExchangeFailed("Could not open local callback socket.")
    }

    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else {
      Darwin.close(fd)
      throw SIWCError.tokenExchangeFailed("Could not bind local loopback callback port.")
    }
    guard Darwin.listen(fd, 4) == 0 else {
      Darwin.close(fd)
      throw SIWCError.tokenExchangeFailed("Could not listen on loopback callback port.")
    }

    var bound = sockaddr_in()
    var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &bound) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.getsockname(fd, $0, &boundLen)
      }
    }
    guard nameResult == 0 else {
      Darwin.close(fd)
      throw SIWCError.tokenExchangeFailed("Could not read loopback callback port.")
    }
    let port = Int(UInt16(bigEndian: bound.sin_port))
    guard let url = URL(string: "http://127.0.0.1:\(port)\(path)"),
      TrustedEndpointPolicy.isLoopbackRedirectURI(url)
    else {
      Darwin.close(fd)
      throw SIWCError.invalidRedirectURI
    }
    self.listenFD = fd
    self.redirectURI = url
  }

  deinit {
    close()
  }

  func close() {
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return }
    closed = true
    if listenFD >= 0 {
      Darwin.shutdown(listenFD, SHUT_RDWR)
      Darwin.close(listenFD)
      listenFD = -1
    }
  }

  private func currentFD() -> Int32 {
    lock.lock()
    defer { lock.unlock() }
    return closed ? -1 : listenFD
  }

  /// Waits for one matching GET request to `redirectURI.path`, then closes the socket.
  func waitForCallback(timeout: TimeInterval = 180) async throws -> URL {
    let deadline = Date().addingTimeInterval(timeout)
    defer { close() }
    let expectedPath = redirectURI.path
    let baseURL = redirectURI

    return try await withTaskCancellationHandler {
      try await Task.detached(priority: .userInitiated) { [weak self] () -> URL in
        while true {
          if Task.isCancelled { throw SIWCError.cancelled }
          guard let self else { throw SIWCError.cancelled }
          let fd = self.currentFD()
          guard fd >= 0 else { throw SIWCError.cancelled }
          guard Date() < deadline else {
            throw SIWCError.tokenExchangeFailed("Sign-in timed out waiting for browser callback.")
          }

          var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
          let ready = Darwin.poll(&pfd, 1, 150)
          if ready == 0 { continue }
          if ready < 0 {
            if errno == EINTR { continue }
            throw SIWCError.cancelled
          }

          var clientAddr = sockaddr_in()
          var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
          let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
              Darwin.accept(fd, $0, &clientLen)
            }
          }
          if clientFD < 0 {
            if errno == EINTR { continue }
            if self.currentFD() < 0 { throw SIWCError.cancelled }
            continue
          }

          defer {
            Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
          }

          // Limit request read to 16 KB to keep the callback surface tiny.
          var buffer = [UInt8](repeating: 0, count: 16_384)
          let bytesRead = Darwin.recv(clientFD, &buffer, buffer.count, 0)
          guard bytesRead > 0 else { continue }
          let requestText = String(decoding: buffer.prefix(bytesRead), as: UTF8.self)
          guard let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first else {
            Self.sendResponse(clientFD, status: "400 Bad Request", body: "Invalid request.")
            continue
          }
          let parts = firstLine.split(separator: " ")
          guard parts.count >= 2, parts[0] == "GET" else {
            Self.sendResponse(clientFD, status: "405 Method Not Allowed", body: "Method not allowed.")
            continue
          }
          let target = String(parts[1])
          guard target.hasPrefix("/"), !target.hasPrefix("//"),
            let callbackURL = URL(string: target, relativeTo: baseURL)?.absoluteURL,
            callbackURL.scheme?.lowercased() == baseURL.scheme?.lowercased(),
            callbackURL.host == baseURL.host,
            callbackURL.port == baseURL.port,
            callbackURL.user == nil,
            callbackURL.password == nil,
            callbackURL.fragment == nil,
            callbackURL.path == expectedPath
          else {
            Self.sendResponse(clientFD, status: "404 Not Found", body: "Not found.")
            continue
          }

          // Static response: never reflect query parameters or codes into HTML.
          Self.sendHTMLConfirmation(clientFD)
          return callbackURL
        }
      }.value
    } onCancel: { [weak self] in
      self?.close()
    }
  }

  private static func sendHTMLConfirmation(_ fd: Int32) {
    let html = """
      <!doctype html>
      <html lang="en">
      <head><meta charset="utf-8"><title>Windwake</title>
      <style>body{font-family:-apple-system,system-ui,sans-serif;padding:48px;text-align:center;color:#1b2430;background:#f4f7f9}p{color:#4a5868}</style>
      </head>
      <body><h1>You can return to Windwake</h1><p>Sign-in response received. You may close this tab.</p></body>
      </html>
      """
    sendResponse(fd, status: "200 OK", contentType: "text/html; charset=utf-8", body: html)
  }

  private static func sendResponse(
    _ fd: Int32, status: String, contentType: String = "text/plain; charset=utf-8", body: String
  ) {
    let bodyBytes = Array(body.utf8)
    let header =
      "HTTP/1.1 \(status)\r\n"
      + "Content-Type: \(contentType)\r\n"
      + "Content-Length: \(bodyBytes.count)\r\n"
      + "Cache-Control: no-store\r\n"
      + "Connection: close\r\n"
      + "X-Content-Type-Options: nosniff\r\n\r\n"
    let payload = Array(header.utf8) + bodyBytes
    payload.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var sent = 0
      while sent < payload.count {
        let n = Darwin.send(fd, base.advanced(by: sent), payload.count - sent, 0)
        if n <= 0 { break }
        sent += n
      }
    }
  }
}
