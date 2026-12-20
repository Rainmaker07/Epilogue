import Foundation

extension String {
    /// `nil` when the string is empty or only whitespace.
    var nonEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
