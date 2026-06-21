import Foundation

enum TagListFormatter {
    static func tags(from text: String) -> Set<String> {
        Set(
            text
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.isEmpty == false }
        )
    }

    static func tags(fromOptional text: String?) -> Set<String>? {
        guard let text else {
            return nil
        }

        return tags(from: text)
    }

    static func normalizedTags(from tags: Set<String>) -> Set<String> {
        Set(normalizedTagList(from: tags))
    }

    static func displayText(from tags: Set<String>) -> String {
        normalizedTagList(from: tags).joined(separator: ", ")
    }

    static func storageText(from tags: Set<String>) -> String? {
        let value = normalizedTagList(from: tags).joined(separator: ",")
        return value.isEmpty ? nil : value
    }

    private static func normalizedTagList(from tags: Set<String>) -> [String] {
        tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
            .sorted()
    }
}
