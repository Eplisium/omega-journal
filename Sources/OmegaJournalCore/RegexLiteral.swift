import Foundation

extension NSRegularExpression {
    /// A regex built from a pattern literal written in the source.
    ///
    /// A bad literal is a programmer error that the first test touching the pattern
    /// catches, so this traps with the pattern in the message instead of making every
    /// static `let` handle a throw. Never pass user input here: use
    /// `try? NSRegularExpression(pattern:)` for patterns built at run time.
    public static func compiled(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("Invalid regex literal \(pattern): \(error)")
        }
    }
}
