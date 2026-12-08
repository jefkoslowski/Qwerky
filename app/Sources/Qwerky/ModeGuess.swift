import Foundation

/// Which mode the typed text calls for: a calculation opens Text, a leading ":" or the word "emoji" opens Emoji, anything else is Search.
/// The shape is checked first and cheaply; only calculation-shaped text is put to the answering plugins, so a bare number, a date or a
/// version number stays in Search.
enum ModeGuess {
    private static let calculation = try! NSRegularExpression(pattern: #"^[\s\d.,()+\-*/^%×÷x]+$"#)
    private static let date = try! NSRegularExpression(pattern: #"^\d{4}-\d{1,2}(-\d{1,2})?$"#)
    private static let version = try! NSRegularExpression(pattern: #"^\d+(\.\d+){2,}$"#)
    private static let conversion = try! NSRegularExpression(pattern: #"^-?[\d.][\d.,]*\s*[^\d\s].*\b(to|in|into)\b"#, options: .caseInsensitive)

    /// `answers` says whether the calculator, unit converter or text engine answers this text; it is asked only for text shaped like a calculation.
    static func mode(for text: String, answers: (String) -> Bool) -> Mode {
        if isEmojiShaped(text) { return .emoji }
        return isCalculationShaped(text) && answers(text.trimmingCharacters(in: .whitespaces)) ? .text : .search
    }

    /// An operator between two numbers ("12*3", "(2+3)^2/5"), or a number-led conversion ("5 km to mi", "3pm london to tokyo").
    static func isCalculationShaped(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let last = t.last else { return false }
        if matches(conversion, t) { return true }
        guard matches(calculation, t), last.isNumber || ")%".contains(last),
              !matches(date, t), !matches(version, t) else { return false }
        let numbers = t.split(whereSeparator: { !$0.isNumber && $0 != "." }).filter { $0.contains(where: \.isNumber) }
        let hasOperator = t.contains { "+-*/^×÷x".contains($0) }
        return numbers.count >= 2 && hasOperator
    }

    /// Text mode keeps an automatic switch while the text still opens with a number, so editing mid-calculation does not bounce.
    static func startsWithNumber(_ text: String) -> Bool {
        let t = text.drop(while: { $0 == " " || $0 == "(" || $0 == "-" || $0 == "." })
        return t.first?.isNumber == true
    }

    static func isEmojiShaped(_ text: String) -> Bool {
        text.hasPrefix(":") || words(text).contains("emoji")
    }

    /// What Emoji mode searches for: the text without its leading ":" and without the word "emoji".
    static func emojiQuery(_ text: String) -> String {
        let body = text.hasPrefix(":") ? String(text.dropFirst()) : text
        return body.split(separator: " ").filter { $0.lowercased() != "emoji" }.joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] { text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
