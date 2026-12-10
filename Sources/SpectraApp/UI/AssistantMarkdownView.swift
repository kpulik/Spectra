import Foundation
import SwiftUI

/// A deliberately small, native Markdown presentation for model replies.
/// No HTML view, network-fetched media, or actionable links.
enum AssistantMarkdown {
    enum Block: Equatable {
        case paragraph(String)
        case heading(level: Int, text: String)
        case item(marker: String, indent: Int, text: String)
        case quote(String)
        case code(String)
    }

    static func blocks(_ source: String) -> [Block] {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var result: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var fence: (marker: Character, length: Int)?

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        for line in text.components(separatedBy: "\n") {
            let body = line.drop(while: { $0.isWhitespace })
            if let active = fence {
                let run = body.prefix(while: { $0 == active.marker })
                if run.count >= active.length && body.dropFirst(run.count).allSatisfy(\.isWhitespace) {
                    result.append(.code(code.joined(separator: "\n")))
                    code.removeAll()
                    fence = nil
                } else {
                    code.append(line)
                }
                continue
            }

            if let marker = body.first, marker == "`" || marker == "~" {
                let run = body.prefix(while: { $0 == marker })
                if run.count >= 3 {
                    flushParagraph()
                    fence = (marker, run.count)
                    continue
                }
            }
            if body.isEmpty {
                flushParagraph()
                continue
            }

            let hashes = body.prefix(while: { $0 == "#" })
            if (1...6).contains(hashes.count), body.dropFirst(hashes.count).first?.isWhitespace == true {
                flushParagraph()
                result.append(.heading(level: hashes.count, text: body.dropFirst(hashes.count)
                    .trimmingCharacters(in: .whitespaces)))
            } else if let (marker, item) = listItem(body) {
                flushParagraph()
                let indent = line.prefix(while: { $0.isWhitespace }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                result.append(.item(marker: marker, indent: indent, text: item))
            } else if body.first == ">" {
                flushParagraph()
                result.append(.quote(body.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(line)
            }
        }

        if fence != nil { result.append(.code(code.joined(separator: "\n"))) }
        flushParagraph()
        return result
    }

    static func inline(_ source: String) -> AttributedString {
        guard let parsed = try? AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace
        )) else { return AttributedString(source) }
        // Preserve emphasis and inline code only. Provider output cannot activate links
        // (including file URLs or custom schemes) or cause image fetches.
        var safe = AttributedString()
        for run in parsed.runs {
            var fragment = AttributedString(String(parsed[run.range].characters))
            fragment.inlinePresentationIntent = run.inlinePresentationIntent
            safe.append(fragment)
        }
        return safe
    }

    private static func listItem(_ line: Substring) -> (String, String)? {
        if let first = line.first, ["-", "*", "+"].contains(first),
           line.dropFirst().first?.isWhitespace == true {
            return ("•", line.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        let number = line.prefix(while: { $0.isASCII && $0.isNumber })
        guard (1...9).contains(number.count) else { return nil }
        let tail = line.dropFirst(number.count)
        guard let delimiter = tail.first, delimiter == "." || delimiter == ")",
              tail.dropFirst().first?.isWhitespace == true else { return nil }
        return (String(number) + String(delimiter), tail.dropFirst().trimmingCharacters(in: .whitespaces))
    }
}

struct AssistantMarkdownView: View {
    let source: String

    var body: some View {
        let blocks = AssistantMarkdown.blocks(source)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(blocks.indices, id: \.self) { index in
                content(blocks[index])
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func content(_ block: AssistantMarkdown.Block) -> some View {
        switch block {
        case .paragraph(let text):
            formatted(text)
        case .heading(let level, let text):
            formatted(text)
                .font(level < 3 ? .headline : .callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        case .item(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker).foregroundStyle(.secondary)
                formatted(text)
            }
            .padding(.leading, CGFloat(min(indent, 12)) * 3)
        case .quote(let text):
            formatted(text)
                .foregroundStyle(.secondary)
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 2)
                }
        case .code(let text):
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func formatted(_ text: String) -> some View {
        Text(AssistantMarkdown.inline(text))
            .fixedSize(horizontal: false, vertical: true)
    }
}
