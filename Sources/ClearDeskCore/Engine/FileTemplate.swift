import Foundation

/// Starter files for “New File”.
public struct FileTemplate: Identifiable, Hashable, Sendable {
    public let title: String
    public let fileName: String
    public let contents: String
    public var id: String { fileName }

    public static let all: [FileTemplate] = [
        FileTemplate(title: "Text File", fileName: "untitled.txt", contents: ""),
        FileTemplate(title: "Markdown", fileName: "untitled.md", contents: ""),
        FileTemplate(title: "Rich Text", fileName: "untitled.rtf", contents: "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 }"),
        FileTemplate(title: "CSV Table", fileName: "untitled.csv", contents: ""),
        FileTemplate(title: "JSON", fileName: "untitled.json", contents: "{\n}\n"),
        FileTemplate(title: "HTML Page", fileName: "untitled.html", contents: "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"utf-8\">\n  <title>Untitled</title>\n</head>\n<body>\n\n</body>\n</html>\n"),
        FileTemplate(title: "Python Script", fileName: "untitled.py", contents: ""),
        FileTemplate(title: "Swift File", fileName: "untitled.swift", contents: "import Foundation\n"),
        FileTemplate(title: "Shell Script", fileName: "untitled.sh", contents: "#!/bin/zsh\n")
    ]
}
