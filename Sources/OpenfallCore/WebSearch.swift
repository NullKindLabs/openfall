import Foundation

/// Builds fixed Google search URLs without accepting arbitrary navigation.
public enum WebSearch {
  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]

  static func validatedQuery(_ raw: String) throws -> String {
    for scalar in raw.unicodeScalars {
      if CharacterSet.newlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
        || bidiControls.contains(scalar.value)
      {
        throw Problem("Search query contains unsupported characters.")
      }
    }
    let query = raw.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else {
      throw Problem("Enter a search query.")
    }
    guard query.count <= 256 else {
      throw Problem("Search query must be 256 characters or fewer.")
    }
    return query
  }

  public static func url(for query: String) throws -> URL {
    let query = try validatedQuery(query)
    let encoded = percentEncode(query)
    var components = URLComponents()
    components.scheme = "https"
    components.host = "www.google.com"
    components.path = "/search"
    components.percentEncodedQuery = "q=" + encoded
    guard let url = components.url else {
      throw Problem("Could not build a web search URL.")
    }
    return url
  }

  private static func percentEncode(_ value: String) -> String {
    let hex = Array("0123456789ABCDEF".utf8)
    var output: [UInt8] = []
    output.reserveCapacity(value.utf8.count * 3)
    for byte in value.utf8 {
      switch byte {
      case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
        output.append(byte)
      default:
        output.append(0x25)
        output.append(hex[Int(byte >> 4)])
        output.append(hex[Int(byte & 0x0F)])
      }
    }
    return String(decoding: output, as: UTF8.self)
  }
}
