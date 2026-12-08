import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptExport {
    let title: String
    let date: Date
    let version: String
    let transcript: String
    var memoPrompt = MemoPrompt.effective(in: nil)

    func markdown(forMemo: Bool) -> String {
        var sections: [String] = []
        if forMemo {
            sections.append("## Задание для модели\n\n" + memoPrompt)
        }
        let displayedDate = date.formatted(.dateTime.year().month(.wide).day().hour().minute())
        let dateReference = ISO8601DateFormatter()
        dateReference.timeZone = .current
        let timestamp = dateReference.string(from: date)
        sections.append("""
        ## Встреча «\(title)»

        Дата встречи — \(displayedDate) (\(timestamp))\\
        Версия расшифровки — \(version)

        ## Расшифровка

        \(transcript)
        """)
        return sections.joined(separator: "\n\n") + "\n"
    }

    func filename(forMemo: Bool) -> String {
        let stamp = date.formatted(Date.FormatStyle()
            .year(.defaultDigits).month(.twoDigits).day(.twoDigits)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let safeStamp = stamp.map { $0.isNumber ? $0 : "-" }
            .split(separator: "-").map { String($0) }.joined(separator: "-")
        return "Встреча-\(safeStamp)-\(version.lowercased())\(forMemo ? "-для-мемо" : "")"
    }
}

struct TranscriptMarkdownDocument: FileDocument {
    static let readableContentTypes: [UTType] = [UTType(filenameExtension: "md") ?? .plainText]

    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
