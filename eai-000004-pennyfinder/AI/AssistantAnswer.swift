import Foundation

/// The model's final answer, read out of the JSON it replies with.
///
/// The app asks Anthropic to hold the answer to a schema (`AssistantTools.answerSchema`), and
/// the instructions describe the same shape, so the answer is JSON whether or not the schema
/// is being enforced. Nothing in it is shown as the model wrote it: every string is cleaned of
/// formatting marks first, and the screen lays the parts out itself.
struct AssistantAnswer: Equatable {
    struct Pick: Equatable {
        var id: String
        var reason: String
        var action: String
        var priority: AssistantChecklist.Priority
        var department: StoreDepartment?
        /// Words for the kind of item, for finding where such things are shelved.
        var kind: String
        /// The name on the store's map the model says the item is shelved under, if it gave one.
        var shelfLabel: String = ""
    }

    var title: String
    var summary: String
    var picks: [Pick]
    var tips: [String]

    /// Reads an answer. Text around the object, or a code fence, is ignored. Nil when there
    /// is no JSON object with any of the answer's parts in it.
    static func parse(_ text: String) -> AssistantAnswer? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any],
              object["summary"] != nil || object["items"] != nil || object["title"] != nil
        else { return nil }
        let rows = object["items"] as? [[String: Any]] ?? []
        let picks = rows.compactMap { row -> Pick? in
            guard let id = (row["id"] as? String)?.nilIfBlank else { return nil }
            return Pick(
                id: id,
                reason: AssistantText.plain(row["reason"] as? String),
                action: AssistantText.plain(row["action"] as? String),
                priority: (row["priority"] as? String).flatMap { AssistantChecklist.Priority(rawValue: $0.lowercased()) } ?? .then,
                department: (row["department"] as? String).flatMap { StoreDepartment(rawValue: $0.lowercased()) },
                kind: AssistantText.plain(row["kind"] as? String),
                shelfLabel: AssistantText.plain(row["shelf_label"] as? String)
            )
        }
        let tips = (object["tips"] as? [Any] ?? []).compactMap { $0 as? String }.map { AssistantText.plain($0) }.filter { !$0.isEmpty }
        return AssistantAnswer(
            title: AssistantText.plain(object["title"] as? String),
            summary: AssistantText.plain(object["summary"] as? String),
            picks: picks,
            tips: Array(tips.prefix(3))
        )
    }
}

extension AssistantText {
    /// A string from the model as plain words on one line: no Markdown emphasis, headings,
    /// bullets, code marks or links, and no line breaks.
    static func plain(_ text: String?) -> String {
        guard var text = text?.nilIfBlank else { return "" }
        // [words](address) keeps the words.
        text = text.replacing(#/\[([^\]]+)\]\([^)]*\)/#) { String($0.output.1) }
        var lines: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var line = line.trimmingCharacters(in: .whitespaces)
            // A heading or a bullet at the start of a line.
            line = line.replacing(#/^(#{1,6}\s+|[-*•–]\s+|>\s+)/#, with: "")
            if !line.isEmpty { lines.append(line) }
        }
        var joined = lines.joined(separator: " ")
        for mark in ["**", "__", "`", "*"] { joined = joined.replacingOccurrences(of: mark, with: "") }
        // _emphasis_ around a word, leaving an underscore inside one alone.
        joined = joined.replacing(#/(^|\s)_([^_]+)_(?=[\s.,;:!?]|$)/#) { "\($0.output.1)\($0.output.2)" }
        while joined.contains("  ") { joined = joined.replacingOccurrences(of: "  ", with: " ") }
        return joined.trimmingCharacters(in: .whitespaces)
    }

    /// Text the model wrote outside the JSON it was asked for, as paragraphs of plain words.
    static func paragraphs(_ text: String) -> String {
        text.components(separatedBy: "\n\n").map { plain($0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
