import Foundation

/// The formatters `Formatting` reuses (see `FormatterCache`).
extension Formatting {
    struct DatePattern: Hashable, Sendable {
        let pattern: String
        let timeZone: TimeZone
    }

    struct Currency: Hashable, Sendable {
        let code: String
        let fractionDigits: Int
    }

    /// Fixed `en_US_POSIX` patterns: English words, the order the UI writes them in.
    static let dateFormatters = FormatterCache<DatePattern, DateFormatter> { key in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = key.timeZone
        formatter.dateFormat = key.pattern
        return formatter
    }

    /// `en_US` separators, half-up rounding to match the invoice (see `usd`).
    static let currencyFormatters = FormatterCache<Currency, NumberFormatter> { key in
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = key.code
        formatter.locale = Locale(identifier: "en_US")
        formatter.roundingMode = .halfUp
        formatter.minimumFractionDigits = key.fractionDigits
        formatter.maximumFractionDigits = key.fractionDigits
        return formatter
    }

    static func format(_ date: Date, _ pattern: String, _ timeZone: TimeZone) -> String {
        dateFormatters.format(DatePattern(pattern: pattern, timeZone: timeZone)) { $0.string(from: date) }
    }

    static func currency(_ amount: Decimal, code: String, fractionDigits: Int) -> String? {
        currencyFormatters.format(Currency(code: code, fractionDigits: fractionDigits)) {
            $0.string(from: amount as NSDecimalNumber)
        }
    }
}
