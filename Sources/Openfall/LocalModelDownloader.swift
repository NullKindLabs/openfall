import Foundation
import OpenfallCore

/// Blocks cross-origin redirects during explicit user-initiated GGUF downloads of allowlisted HTTPS hosts.
private final class LocalModelRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let allowsCustomHosts: Bool

  init(allowsCustomHosts: Bool) {
    self.allowsCustomHosts = allowsCustomHosts
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url,
      (try? LocalModelDownloadPolicy.validate(url: url, allowsCustomHTTPSHosts: allowsCustomHosts)) != nil
    else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

/// Explicit user-initiated downloader for local GGUF model files. Never runs commands or loads a server.
final class URLSessionModelFileDownloader: ModelFileDownloader, @unchecked Sendable {
  private let allowsCustomHosts: Bool

  init(allowsCustomHosts: Bool = false) {
    self.allowsCustomHosts = allowsCustomHosts
  }

  func download(request: URLRequest, to destination: URL) async throws {
    guard let url = request.url else {
      throw LocalModelDownloadError.urlNotAllowed("Missing download URL.")
    }
    try LocalModelDownloadPolicy.validate(url: url, allowsCustomHTTPSHosts: allowsCustomHosts)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCache = nil
    let delegate = LocalModelRedirectDelegate(allowsCustomHosts: allowsCustomHosts)
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (temporaryURL, response) = try await session.download(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw Problem("Unexpected non-HTTP response.")
    }
    guard (200...299).contains(http.statusCode) else {
      throw LocalModelDownloadError.downloadFailed("Server returned HTTP \(http.statusCode).")
    }
    if let finalURL = response.url {
      try LocalModelDownloadPolicy.validate(
        url: finalURL, allowsCustomHTTPSHosts: allowsCustomHosts)
    }
    let fileManager = FileManager.default
    try? fileManager.removeItem(at: destination)
    do {
      try fileManager.moveItem(at: temporaryURL, to: destination)
      try? fileManager.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: destination.path)
    } catch {
      throw LocalModelDownloadError.downloadFailed(error.localizedDescription)
    }
  }
}
