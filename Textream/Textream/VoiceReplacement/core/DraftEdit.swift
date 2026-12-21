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
}
