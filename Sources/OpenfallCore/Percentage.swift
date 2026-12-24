import Foundation

/// Keep the arithmetic local. Only a separate explicit launch request can propose opening an app.
public struct Percentage: Equatable, Sendable {
  public let expression: String
  public let result: String
  public let openCalculator: Bool

  public init?(_ input: String) {
    let text = input.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    let number = #"([+-]?(?:[0-9]{1,3}(?:,[0-9]{3}){1,4}|[0-9]{1,15})(?:\.[0-9]{1,6})?)"#
    let pattern =
      #"^(?:(?:i need to calculate how much|calculate|what is|how much is|find) )?"#
      + number + #" *(?:%|percent) of "# + number
      + #"(?: is)?[?.!]?(?:(?: | and |, )((?:please )?open (?:calculator|the appropriate (?:app|application)))[.!]?)?$"#
    guard text.count <= 1000, let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    else { return nil }
    func value(_ i: Int) -> Decimal? {
      let raw = (text as NSString).substring(with: match.range(at: i))
        .replacingOccurrences(of: ",", with: "")
      return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }
    guard var rate = value(1), var amount = value(2) else { return nil }
    var product = Decimal()
    var answer = Decimal()
    guard NSDecimalMultiply(&product, &rate, &amount, .plain) == .noError,
      NSDecimalMultiplyByPowerOf10(&answer, &product, -2, .plain) == .noError
    else { return nil }
    expression = "\(rate)% of \(amount)"
    result = "\(answer)"
    openCalculator = match.range(at: 3).location != NSNotFound
  }
}
