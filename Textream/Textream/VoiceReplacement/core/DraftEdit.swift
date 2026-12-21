import Foundation

/// Both Accessibility and NSString measure selections in UTF-16. Compare
/// whole characters so replacements never bisect a combining sequence.
struct DraftEdit {
    let range: NSRange
    let replacement: String

    init(selection: NSRange, previous: String, next: String) {
        if previous.isEmpty {
            range = selection
            replacement = next
            return
        }
        var before = previous.startIndex
        var after = next.startIndex
        while before < previous.endIndex, after < next.endIndex,
              previous[before] == next[after],
              String(previous[before]).utf16.elementsEqual(String(next[after]).utf16) {
            previous.formIndex(after: &before)
            next.formIndex(after: &after)
        }
        let prefix = previous[..<before].utf16.count
        range = NSRange(location: selection.location + prefix, length: previous.utf16.count - prefix)
        replacement = String(next[after...])
    }

    private init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    /// Typing cannot delete a selection without inserting something. Retype the last
    /// retained character so a deletion also works in fields that only accept keys.
    func retypingLastCharacter(of text: String) -> DraftEdit {
        guard replacement.isEmpty, range.length > 0, let last = text.last else { return self }
        let length = String(last).utf16.count
        guard range.location >= length else { return self }
        return DraftEdit(range: NSRange(location: range.location - length, length: range.length + length),
                         replacement: String(last))
    }
}
