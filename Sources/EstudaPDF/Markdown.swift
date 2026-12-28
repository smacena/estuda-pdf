import Foundation

/// Parser de Markdown próprio, só com Foundation (sem dependência externa).
///
/// Por que não `AttributedString(markdown:)` do sistema: ele não cobre
/// tabelas, imagens, listas de tarefas nem a divisão em seções que o
/// progresso usa, e o comportamento varia entre versões do macOS. Este
/// parser é determinístico, roda na suíte de testes no Linux e trata o
/// arquivo como texto comum: HTML embutido NUNCA é executado nem renderizado
/// como HTML (vira texto literal), imagem remota nunca é baixada e link só
/// abre por clique do usuário nos esquemas permitidos (ver políticas abaixo).
///
/// Não é um CommonMark completo: cobre o que aparece em material de estudo
/// (títulos, parágrafos, listas inclusive de tarefas e aninhadas, código,
/// citações, tabelas GFM, links/imagens inline e por referência, ênfase,
/// front matter simples). O que ele não entende vira texto legível, nunca
/// some.

// MARK: - Modelo do documento

indirect enum MarkdownInline: Equatable {
    case text(String)
    case code(String)
    case strong([MarkdownInline])
    case emphasis([MarkdownInline])
    case strikethrough([MarkdownInline])
    case link(text: [MarkdownInline], destination: String)
    case image(alt: String, destination: String)
    /// Fórmula LaTeX (`$...$`, ou `$$...$$`/`\[...\]` com display).
    /// Guarda o fonte original: busca, seleção e fallback usam ele.
    case math(source: String, display: Bool)
    case lineBreak

    var plainText: String {
        switch self {
        case .text(let value), .code(let value):
            return value
        case .strong(let children), .emphasis(let children),
             .strikethrough(let children), .link(let children, _):
            return children.map(\.plainText).joined()
        case .image(let alt, _):
            return alt
        case .math(let source, let display):
            return display ? "$$\(source)$$" : "$\(source)$"
        case .lineBreak:
            return "\n"
        }
    }
}

struct MarkdownListItem: Equatable {
    /// Nível de aninhamento (0 = lista principal), limitado na leitura.
    var level: Int
    /// "•" para lista comum, "1."/"2."… para numerada (número do arquivo).
    var marker: String
    /// Lista de tarefas: `nil` = item comum, senão marcado ou não.
    var checked: Bool?
    var inlines: [MarkdownInline]
}

enum MarkdownTableAlignment: Equatable {
    case none, left, center, right
}

indirect enum MarkdownBlock: Equatable {
    case heading(level: Int, inlines: [MarkdownInline])
    case paragraph([MarkdownInline])
    case list(items: [MarkdownListItem])
    case codeBlock(language: String?, text: String)
    case blockquote(blocks: [MarkdownBlock])
    case table(headers: [[MarkdownInline]],
               alignments: [MarkdownTableAlignment],
               rows: [[[MarkdownInline]]])
    case thematicBreak
    /// Bloco `$$...$$` sozinho no parágrafo (formato do MinerU).
    case mathBlock(source: String)

    var plainText: String {
        switch self {
        case .heading(_, let inlines), .paragraph(let inlines):
            return inlines.map(\.plainText).joined()
        case .list(let items):
            return items.map { $0.inlines.map(\.plainText).joined() }
                .joined(separator: "\n")
        case .codeBlock(_, let text):
            return text
        case .blockquote(let blocks):
            return blocks.map(\.plainText).joined(separator: "\n")
        case .table(let headers, _, let rows):
            let headerText = headers.map { $0.map(\.plainText).joined() }
                .joined(separator: " | ")
            let rowText = rows.map { row in
                row.map { $0.map(\.plainText).joined() }.joined(separator: " | ")
            }
            return ([headerText] + rowText).joined(separator: "\n")
        case .thematicBreak:
            return ""
        case .mathBlock(let source):
            return "$$\(source)$$"
        }
    }
}

/// Uma seção do documento: é a unidade de progresso do Markdown, no lugar da
/// página do PDF. Nasce num título (ver `MarkdownParser.parse`).
struct MarkdownSection: Equatable {
    var title: String
    /// Nível do título que abriu a seção (0 = trecho antes do primeiro título).
    var level: Int
    var blocks: [MarkdownBlock]

    var plainText: String {
        blocks.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct MarkdownDocument: Equatable {
    /// Título do front matter ou do primeiro `#`, se houver.
    var title: String?
    var sections: [MarkdownSection]

    var plainText: String {
        sections.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Tem algo para mostrar? Documento só com imagem (sem texto nem alt)
    /// também conta — importar não pode recusar por `plainText` vazio.
    var hasVisibleContent: Bool {
        if !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        func blockHasImage(_ block: MarkdownBlock) -> Bool {
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                return inlines.contains {
                    if case .image = $0 { return true }
                    return false
                }
            case .blockquote(let blocks):
                return blocks.contains(where: blockHasImage)
            case .mathBlock:
                return true
            case .list, .codeBlock, .table, .thematicBreak:
                return false
            }
        }
        return sections.contains { $0.blocks.contains(where: blockHasImage) }
    }
}

// MARK: - Políticas de segurança (link e imagem)

/// Para onde um link do Markdown pode ir. Só clique do usuário abre algo, e
/// só `http`/`https`/`mailto`: `javascript:`, `file:`, caminho relativo e
/// qualquer outro esquema são bloqueados (o texto continua visível).
enum MarkdownLinkTarget: Equatable {
    case web(URL)
    case anchor(String)
    case blocked
}

enum MarkdownLinkPolicy {
    static func classify(_ destination: String) -> MarkdownLinkTarget {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F })
        else { return .blocked }
        if trimmed.hasPrefix("#") {
            let anchor = String(trimmed.dropFirst())
            return anchor.isEmpty ? .blocked : .anchor(anchor)
        }
        if trimmed.hasPrefix("//") {
            // URL sem esquema: trata como https, nunca como arquivo local.
            if let url = URL(string: "https:" + trimmed), url.host != nil {
                return .web(url)
            }
            return .blocked
        }
        if let colon = trimmed.firstIndex(of: ":") {
            let scheme = trimmed[..<colon].lowercased()
            let isScheme = !scheme.isEmpty
                && scheme.first!.isLetter
                && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) }
            if isScheme {
                guard ["http", "https", "mailto"].contains(scheme),
                      let url = URL(string: trimmed) else { return .blocked }
                if scheme != "mailto", url.host == nil { return .blocked }
                return .web(url)
            }
        }
        // Caminho relativo (outro arquivo, pasta): não abre nada. Abrir
        // arquivo arbitrário a partir de um MD seria convite a executar
        // aplicativo disfarçado de link de estudo.
        return .blocked
    }

    /// Slug de âncora no estilo GitHub: minúsculas, sem acento, espaços
    /// viram "-", pontuação some. Serve para casar `[ir](#capitulo-1)`
    /// com o título "Capítulo 1".
    static func slug(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                   locale: nil)
        var result = ""
        var lastWasDash = false
        for character in folded {
            if character.isLetter || character.isNumber {
                result.append(character)
                lastWasDash = false
            } else if character.isWhitespace || character == "-" || character == "_" {
                if !result.isEmpty, !lastWasDash {
                    result.append("-")
                    lastWasDash = true
                }
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result
    }
}

/// De onde uma imagem do Markdown pode vir. Rede zero: imagem remota vira
/// aviso na tela, nunca download. Só caminho relativo ao arquivo, com
/// extensão de imagem conhecida (SVG fica fora: pode carregar script em
/// renderizadores que o interpretam; aqui vira aviso).
enum MarkdownImageSource: Equatable {
    case localRelative(path: String)
    case remote
    case blocked
}

enum MarkdownImagePolicy {
    static let allowedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp",
    ]

    static func classify(_ destination: String) -> MarkdownImageSource {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blocked }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || trimmed.hasPrefix("//") {
            return .remote
        }
        // Qualquer esquema (data:, file:, …) ou caminho absoluto: bloqueado.
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") { return .blocked }
        if let colon = trimmed.firstIndex(of: ":"),
           !trimmed[..<colon].contains("/"),
           trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) {
            return .blocked
        }
        // Query/fragmento não fazem sentido em arquivo local.
        let pathPart = trimmed.split(whereSeparator: { $0 == "?" || $0 == "#" })
            .first.map(String.init) ?? trimmed
        let decoded = pathPart.removingPercentEncoding ?? pathPart
        let ext = (decoded as NSString).pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { return .blocked }
        return .localRelative(path: decoded)
    }
}

// MARK: - Busca no documento

enum MarkdownSearch {
    /// Ocorrências do termo no texto, sem diferenciar maiúsculas nem
    /// acentos, com teto (mesmo espírito dos 500 do PDF). Ranges em
    /// coordenadas UTF-16, prontos para o NSTextView destacar.
    static func ranges(of query: String, in text: String,
                       limit: Int = 500) -> (ranges: [NSRange], truncated: Bool) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, limit > 0 else { return ([], false) }
        let nsText = text as NSString
        var result: [NSRange] = []
        var searchRange = NSRange(location: 0, length: nsText.length)
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        while searchRange.length > 0 {
            let found = nsText.range(of: term, options: options, range: searchRange)
            guard found.location != NSNotFound else { break }
            if result.count >= limit {
                return (result, true)
            }
            result.append(found)
            let next = found.location + max(found.length, 1)
            searchRange = NSRange(location: next, length: nsText.length - next)
        }
        return (result, false)
    }
}

// MARK: - Parser

enum MarkdownParser {
    /// Tetos contra arquivo patológico (MD gigante ou gerado por máquina):
    /// acima disso o resto é ignorado na leitura, sem travar o app.
    static let maximumBlocks = 100_000
    static let maximumLineLength = 100_000

    /// Decodifica o arquivo: UTF-8 (com ou sem BOM), UTF-16 com BOM, e
    /// Windows-1252 como último recurso (MD antigo salvo no Bloco de Notas).
    static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        var body = data
        if body.starts(with: [0xEF, 0xBB, 0xBF]) {
            body = body.dropFirst(3)
        }
        if let text = String(data: body, encoding: .utf8) {
            return text
        }
        return String(data: body, encoding: .windowsCP1252)
            ?? String(data: body, encoding: .isoLatin1)
    }

    static func parse(_ source: String) -> MarkdownDocument {
        var lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.count > maximumLineLength ? String($0.prefix(maximumLineLength)) : $0 }

        var frontMatterTitle: String?
        if let first = lines.first,
           first.trimmingCharacters(in: .whitespaces) == "---",
           let close = lines.dropFirst().prefix(200).firstIndex(where: {
               let trimmed = $0.trimmingCharacters(in: .whitespaces)
               return trimmed == "---" || trimmed == "..."
           }) {
            for line in lines[1..<close] {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2,
                      parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "title"
                else { continue }
                var value = parts[1].trimmingCharacters(in: .whitespaces)
                if value.count >= 2,
                   (value.hasPrefix("\"") && value.hasSuffix("\""))
                    || (value.hasPrefix("'") && value.hasSuffix("'")) {
                    value = String(value.dropFirst().dropLast())
                }
                if !value.isEmpty { frontMatterTitle = value }
            }
            lines = Array(lines[(close + 1)...])
        }

        let (cleanLines, references) = extractReferenceDefinitions(lines)
        var parser = BlockParser(lines: cleanLines, references: references, depth: 0)
        let blocks = parser.parseBlocks()

        let firstHeadingTitle = blocks.compactMap { block -> String? in
            if case .heading(1, let inlines) = block {
                let text = inlines.map(\.plainText).joined()
                    .trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
            return nil
        }.first
        let title = frontMatterTitle ?? firstHeadingTitle

        return MarkdownDocument(title: title,
                                sections: splitSections(blocks: blocks, documentTitle: title))
    }

    /// Seções = unidade de progresso. Fronteira nos `##` se houver algum;
    /// senão nos `#`; senão o documento inteiro é uma seção só. O trecho
    /// antes do primeiro título de fronteira vira seção própria quando tem
    /// conteúdo; se é só o título `#` do documento, ele entra no topo da
    /// primeira seção em vez de virar uma seção vazia para "estudar".
    static func splitSections(blocks: [MarkdownBlock],
                              documentTitle: String?) -> [MarkdownSection] {
        let hasLevel2 = blocks.contains {
            if case .heading(2, _) = $0 { return true }
            return false
        }
        let hasLevel1 = blocks.contains {
            if case .heading(1, _) = $0 { return true }
            return false
        }
        guard hasLevel1 || hasLevel2 else {
            return [MarkdownSection(title: documentTitle ?? "Documento",
                                    level: 0, blocks: blocks)]
        }
        let boundaryLevel = hasLevel2 ? 2 : 1

        var sections: [MarkdownSection] = []
        var currentBlocks: [MarkdownBlock] = []
        var currentTitle: String?
        var currentLevel = 0

        func flush() {
            guard !currentBlocks.isEmpty else { return }
            sections.append(MarkdownSection(
                title: currentTitle ?? documentTitle ?? "Introdução",
                level: currentLevel, blocks: currentBlocks))
            currentBlocks = []
            currentTitle = nil
            currentLevel = 0
        }

        for block in blocks {
            if case .heading(let level, let inlines) = block, level == boundaryLevel {
                let onlyDocumentTitle = sections.isEmpty && currentTitle == nil
                    && currentBlocks.allSatisfy {
                        if case .heading = $0 { return true }
                        return false
                    }
                if onlyDocumentTitle {
                    // Só o `# Título` antes do primeiro `##`: fica no topo
                    // da primeira seção, sem seção fantasma.
                    currentBlocks.append(block)
                    let headingText = inlines.map(\.plainText).joined()
                        .trimmingCharacters(in: .whitespaces)
                    currentTitle = headingText.isEmpty ? nil : headingText
                    currentLevel = level
                    continue
                }
                flush()
                currentBlocks = [block]
                let headingText = inlines.map(\.plainText).joined()
                    .trimmingCharacters(in: .whitespaces)
                currentTitle = headingText.isEmpty ? nil : headingText
                currentLevel = level
            } else {
                currentBlocks.append(block)
            }
        }
        flush()
        if sections.isEmpty {
            return [MarkdownSection(title: documentTitle ?? "Documento",
                                    level: 0, blocks: blocks)]
        }
        return sections
    }

    /// Definições `[id]: destino` saem do fluxo e alimentam os links por
    /// referência. Dentro de bloco de código cercado, a linha é código.
    private static func extractReferenceDefinitions(
        _ lines: [String]) -> (lines: [String], references: [String: String]) {
        var references: [String: String] = [:]
        var result: [String] = []
        var inFence = false
        var fenceMarker = ""
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fenceStart(trimmed) {
                if !inFence {
                    inFence = true
                    fenceMarker = fence.marker
                } else if fence.marker == fenceMarker {
                    inFence = false
                }
                result.append(line)
                continue
            }
            if !inFence, let definition = referenceDefinition(trimmed) {
                references[definition.id] = definition.destination
                continue
            }
            result.append(line)
        }
        return (result, references)
    }

    fileprivate static func fenceStart(_ trimmed: String)
        -> (marker: String, language: String?)? {
        for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) {
            let rest = trimmed.dropFirst(marker.count)
                .trimmingCharacters(in: .whitespaces)
            // ``` no meio de texto inline não é cerca: a linha é só a cerca
            // mais a linguagem opcional (sem espaços nem crases).
            guard !rest.contains("`"), !rest.contains(" ") else { return nil }
            return (marker, rest.isEmpty ? nil : rest)
        }
        return nil
    }

    private static func referenceDefinition(_ trimmed: String)
        -> (id: String, destination: String)? {
        guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]"),
              trimmed[trimmed.index(after: close)...].hasPrefix(":") else { return nil }
        let id = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            .trimmingCharacters(in: .whitespaces).lowercased()
        var rest = trimmed[trimmed.index(close, offsetBy: 2)...]
            .trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, !rest.isEmpty else { return nil }
        if rest.hasPrefix("<"), let end = rest.firstIndex(of: ">") {
            rest = String(rest[rest.index(after: rest.startIndex)..<end])
        } else {
            rest = rest.split(separator: " ").first.map(String.init) ?? rest
        }
        return (id, rest)
    }
}

// MARK: - Blocos

private struct BlockParser {
    let lines: [String]
    let references: [String: String]
    let depth: Int
    var index = 0
    var blockCount = 0

    mutating func parseBlocks() -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        while index < lines.count, blockCount < MarkdownParser.maximumBlocks {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }
            blockCount += 1

            if let math = displayMathStart(trimmed) {
                blocks.append(parseDisplayMath(opening: math))
            } else if let fence = MarkdownParser.fenceStart(trimmed) {
                blocks.append(parseFencedCode(marker: fence.marker,
                                              language: fence.language))
            } else if let heading = atxHeading(trimmed) {
                index += 1
                blocks.append(.heading(level: heading.level,
                                       inlines: inline(heading.text)))
            } else if isThematicBreak(trimmed) {
                index += 1
                blocks.append(.thematicBreak)
            } else if trimmed.hasPrefix(">") {
                blocks.append(parseBlockquote())
            } else if isTableStart() {
                blocks.append(parseTable())
            } else if listItem(line) != nil {
                blocks.append(parseList())
            } else if line.hasPrefix("    ") || line.hasPrefix("\t") {
                blocks.append(parseIndentedCode())
            } else {
                blocks.append(parseParagraph())
            }
        }
        return blocks
    }

    private func inline(_ text: String) -> [MarkdownInline] {
        var parser = InlineParser(text: text, references: references, depth: 0)
        return parser.parse()
    }

    private func atxHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        var rest = trimmed[...]
        while rest.hasPrefix("#"), level < 7 {
            level += 1
            rest = rest.dropFirst()
        }
        guard level >= 1, level <= 6 else { return nil }
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Fechamento opcional "## Título ##".
        while text.hasSuffix("#") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private func isThematicBreak(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" }
            || compact.allSatisfy { $0 == "*" }
            || compact.allSatisfy { $0 == "_" }
    }

    private mutating func parseFencedCode(marker: String,
                                          language: String?) -> MarkdownBlock {
        index += 1  // linha da cerca de abertura
        var codeLines: [String] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if let fence = MarkdownParser.fenceStart(trimmed), fence.marker == marker {
                index += 1
                break
            }
            codeLines.append(lines[index])
            index += 1
        }
        return .codeBlock(language: language,
                          text: codeLines.joined(separator: "\n"))
    }

    /// Abertura de fórmula em bloco: `$$` ou `\[` no começo da linha.
    private func displayMathStart(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("$$") { return "$$" }
        if trimmed.hasPrefix("\\[") { return "\\[" }
        return nil
    }

    /// `$$ ... $$` em uma ou várias linhas. Sem fechamento, volta a ser
    /// parágrafo comum (texto original visível, nada some).
    private mutating func parseDisplayMath(opening: String) -> MarkdownBlock {
        let closing = opening == "$$" ? "$$" : "\\]"
        let firstLine = lines[index].trimmingCharacters(in: .whitespaces)
        var rest = String(firstLine.dropFirst(opening.count))
        var collected: [String] = []
        var cursor = index
        while true {
            if let closeRange = rest.range(of: closing) {
                let before = String(rest[..<closeRange.lowerBound])
                if !before.trimmingCharacters(in: .whitespaces).isEmpty {
                    collected.append(before)
                }
                let after = String(rest[closeRange.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                index = cursor + 1
                let source = collected.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if source.isEmpty {
                    return .paragraph(inline(firstLine))
                }
                if after.isEmpty {
                    return .mathBlock(source: source)
                }
                // Texto depois do fechamento na mesma linha: a fórmula
                // entra inline no parágrafo, sem perder o resto.
                return .paragraph(inline("$$\(source)$$ \(after)"))
            }
            collected.append(rest)
            cursor += 1
            guard cursor < lines.count, collected.count <= 500 else {
                // Sem fechamento: parágrafo comum a partir daqui.
                return parseParagraph()
            }
            rest = lines[cursor]
        }
    }

    private mutating func parseIndentedCode() -> MarkdownBlock {
        var codeLines: [String] = []
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("    ") {
                codeLines.append(String(line.dropFirst(4)))
            } else if line.hasPrefix("\t") {
                codeLines.append(String(line.dropFirst()))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                codeLines.append("")
            } else {
                break
            }
            index += 1
        }
        while codeLines.last?.isEmpty == true { codeLines.removeLast() }
        return .codeBlock(language: nil, text: codeLines.joined(separator: "\n"))
    }

    private mutating func parseBlockquote() -> MarkdownBlock {
        var inner: [String] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(">") else { break }
            var content = String(trimmed.dropFirst())
            if content.hasPrefix(" ") { content.removeFirst() }
            inner.append(content)
            index += 1
        }
        // Citação dentro de citação tem teto: MD malicioso não recursiona
        // sem fim.
        if depth >= 4 {
            return .paragraph(inline(inner.joined(separator: "\n")))
        }
        var sub = BlockParser(lines: inner, references: references, depth: depth + 1)
        return .blockquote(blocks: sub.parseBlocks())
    }

    private func isTableStart() -> Bool {
        guard index + 1 < lines.count, lines[index].contains("|") else { return false }
        let delimiter = lines[index + 1].trimmingCharacters(in: .whitespaces)
        guard delimiter.contains("-") else { return false }
        let cells = tableCells(delimiter)
        return !cells.isEmpty && cells.allSatisfy { cell in
            let compact = cell.replacingOccurrences(of: " ", with: "")
            return compact.count >= 1
                && compact.allSatisfy { $0 == "-" || $0 == ":" }
                && compact.contains("-")
        }
    }

    private func tableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        // `\|` dentro da célula é pipe literal, não separador.
        let placeholder = "\u{E000}"
        return text.replacingOccurrences(of: "\\|", with: placeholder)
            .split(separator: "|", omittingEmptySubsequences: false)
            .map {
                $0.replacingOccurrences(of: placeholder, with: "|")
                    .trimmingCharacters(in: .whitespaces)
            }
    }

    private mutating func parseTable() -> MarkdownBlock {
        let headerCells = tableCells(lines[index])
        let delimiterCells = tableCells(lines[index + 1])
        index += 2
        let alignments: [MarkdownTableAlignment] = headerCells.indices.map { i in
            guard i < delimiterCells.count else { return .none }
            let cell = delimiterCells[i].replacingOccurrences(of: " ", with: "")
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): return .center
            case (false, true): return .right
            case (true, false): return .left
            case (false, false): return .none
            }
        }
        var rows: [[[MarkdownInline]]] = []
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, line.contains("|") else { break }
            var cells = tableCells(line)
            // Linha curta completa com vazio; longa é cortada no nº de colunas.
            if cells.count < headerCells.count {
                cells += Array(repeating: "", count: headerCells.count - cells.count)
            } else if cells.count > headerCells.count {
                cells = Array(cells.prefix(headerCells.count))
            }
            rows.append(cells.map { inline($0) })
            index += 1
            if rows.count >= MarkdownParser.maximumBlocks { break }
        }
        return .table(headers: headerCells.map { inline($0) },
                      alignments: alignments, rows: rows)
    }

    private struct RawListItem {
        var indent: Int
        var marker: String
        var ordered: Bool
        var text: String
    }

    private func listItem(_ line: String) -> RawListItem? {
        var indent = 0
        var rest = line[...]
        while rest.hasPrefix(" "), indent < 24 {
            indent += 1
            rest = rest.dropFirst()
        }
        if rest.hasPrefix("\t") {
            indent += 4
            rest = rest.dropFirst()
        }
        guard let first = rest.first else { return nil }
        if "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.hasPrefix(" ") || after.hasPrefix("\t") else { return nil }
            // "- - -" é linha horizontal, não lista.
            if isThematicBreak(line.trimmingCharacters(in: .whitespaces)) { return nil }
            return RawListItem(indent: indent, marker: "•", ordered: false,
                               text: after.trimmingCharacters(in: .whitespaces))
        }
        if first.isNumber {
            var digits = ""
            var cursor = rest
            while let c = cursor.first, c.isNumber, digits.count < 9 {
                digits.append(c)
                cursor = cursor.dropFirst()
            }
            guard let punctuation = cursor.first, punctuation == "." || punctuation == ")" else {
                return nil
            }
            let after = cursor.dropFirst()
            guard after.hasPrefix(" ") || after.hasPrefix("\t") else { return nil }
            return RawListItem(indent: indent, marker: "\(digits).", ordered: true,
                               text: after.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private mutating func parseList() -> MarkdownBlock {
        var items: [MarkdownListItem] = []
        var baseIndent: Int?
        var baseOrdered: Bool?
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                // Linha em branco só continua a lista se o próximo bloco
                // ainda for item dela.
                var lookahead = index + 1
                while lookahead < lines.count,
                      lines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                // Lista de bolinhas seguida de numerada (ou vice-versa) são
                // duas listas, mesmo separadas só por linha em branco.
                if lookahead < lines.count, let next = listItem(lines[lookahead]),
                   next.indent > (baseIndent ?? 0) || next.ordered == baseOrdered {
                    index = lookahead
                    continue
                }
                break
            }
            if let raw = listItem(line) {
                if baseIndent == nil {
                    baseIndent = raw.indent
                    baseOrdered = raw.ordered
                }
                let level = min(6, max(0, (raw.indent - (baseIndent ?? 0)) / 2))
                var text = raw.text
                var checked: Bool?
                if text.hasPrefix("[ ] ") || text == "[ ]" {
                    checked = false
                    text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ")
                            || text == "[x]" || text == "[X]" {
                    checked = true
                    text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                items.append(MarkdownListItem(level: level, marker: raw.marker,
                                              checked: checked,
                                              inlines: inline(text)))
                index += 1
            } else if line.hasPrefix("  "), !items.isEmpty {
                // Continuação indentada do item anterior.
                let continuation = inline(trimmed)
                var last = items.removeLast()
                if !last.inlines.isEmpty {
                    last.inlines.append(.text(" "))
                }
                last.inlines.append(contentsOf: continuation)
                items.append(last)
                index += 1
            } else {
                break
            }
            if items.count >= MarkdownParser.maximumBlocks { break }
        }
        return .list(items: items)
    }

    private mutating func parseParagraph() -> MarkdownBlock {
        var paragraphLines: [String] = []
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }
            if !paragraphLines.isEmpty {
                // Título setext: linha única seguida de === ou ---.
                if paragraphLines.count == 1,
                   trimmed.allSatisfy({ $0 == "=" }) || trimmed.allSatisfy({ $0 == "-" }),
                   trimmed.count >= 1, !trimmed.isEmpty {
                    let level = trimmed.hasPrefix("=") ? 1 : 2
                    index += 1
                    return .heading(level: level, inlines: inline(paragraphLines[0]))
                }
                // Outro bloco começando encerra o parágrafo.
                if displayMathStart(trimmed) != nil
                    || MarkdownParser.fenceStart(trimmed) != nil
                    || atxHeading(trimmed) != nil
                    || trimmed.hasPrefix(">")
                    || isThematicBreak(trimmed)
                    || listItem(line) != nil
                    || isTableStart() {
                    break
                }
            }
            paragraphLines.append(line.trimmingCharacters(in: .whitespaces))
            index += 1
        }
        return .paragraph(inline(paragraphLines.joined(separator: "\n")))
    }
}

// MARK: - Inline

private struct InlineParser {
    let characters: [Character]
    let references: [String: String]
    let depth: Int
    var position = 0

    init(text: String, references: [String: String], depth: Int) {
        self.characters = Array(text)
        self.references = references
        self.depth = depth
    }

    private init(characters: [Character], references: [String: String], depth: Int) {
        self.characters = characters
        self.references = references
        self.depth = depth
    }

    mutating func parse() -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var buffer = ""

        func flush() {
            if !buffer.isEmpty {
                result.append(.text(buffer))
                buffer = ""
            }
        }

        while position < characters.count {
            let character = characters[position]
            switch character {
            case "\\":
                if let math = parseBracketMath() {
                    flush()
                    result.append(math)
                    continue
                }
                if position + 1 < characters.count {
                    let next = characters[position + 1]
                    if next == "\n" {
                        flush()
                        result.append(.lineBreak)
                        position += 2
                        continue
                    }
                    if "\\`*_{}[]()#+-.!|~<>$".contains(next) {
                        buffer.append(next)
                        position += 2
                        continue
                    }
                }
                buffer.append(character)
                position += 1

            case "\n":
                // Dois espaços antes da quebra = quebra de linha forçada.
                if buffer.hasSuffix("  ") {
                    buffer = String(buffer.dropLast(2))
                    flush()
                    result.append(.lineBreak)
                } else {
                    buffer.append(" ")
                }
                position += 1

            case "$":
                if let math = parseDollarMath(buffer: buffer) {
                    flush()
                    result.append(math)
                } else {
                    buffer.append(character)
                    position += 1
                }

            case "`":
                if let code = parseCodeSpan() {
                    flush()
                    result.append(.code(code))
                } else {
                    // Sem fechamento: consome a corrida inteira de uma vez
                    // (linha cheia de crases não vira varredura quadrática).
                    while position < characters.count, characters[position] == "`" {
                        buffer.append("`")
                        position += 1
                    }
                }

            case "!" where peek(1) == "[":
                if let image = parseLinkOrImage(isImage: true) {
                    flush()
                    result.append(image)
                } else {
                    buffer.append(character)
                    position += 1
                }

            case "[":
                if let link = parseLinkOrImage(isImage: false) {
                    flush()
                    result.append(link)
                } else {
                    buffer.append(character)
                    position += 1
                }

            case "<":
                if let autolink = parseAutolink() {
                    flush()
                    result.append(autolink)
                } else if matches("<!--") {
                    // Comentário HTML some; o resto do HTML é texto literal.
                    skipHTMLComment()
                } else if matchesCaseInsensitive("<br>") || matchesCaseInsensitive("<br/>")
                            || matchesCaseInsensitive("<br />") {
                    flush()
                    result.append(.lineBreak)
                    position += characters[position...].prefix(while: { $0 != ">" }).count + 1
                } else {
                    buffer.append(character)
                    position += 1
                }

            case "&":
                if let entity = parseEntity() {
                    buffer.append(entity)
                } else {
                    buffer.append(character)
                    position += 1
                }

            case "*", "_", "~":
                if depth < 10, let styled = parseEmphasis() {
                    flush()
                    result.append(styled)
                } else {
                    while position < characters.count,
                          characters[position] == character {
                        buffer.append(character)
                        position += 1
                    }
                }

            case "h" where matches("http://") || matches("https://"):
                if let link = parseBareURL() {
                    flush()
                    result.append(link)
                } else {
                    buffer.append(character)
                    position += 1
                }

            default:
                buffer.append(character)
                position += 1
            }
        }
        flush()
        return result
    }

    private func peek(_ offset: Int) -> Character? {
        let target = position + offset
        return target < characters.count ? characters[target] : nil
    }

    private func matches(_ text: String) -> Bool {
        let needle = Array(text)
        guard position + needle.count <= characters.count else { return false }
        return Array(characters[position..<(position + needle.count)]) == needle
    }

    private func matchesCaseInsensitive(_ text: String) -> Bool {
        let needle = Array(text.lowercased())
        guard position + needle.count <= characters.count else { return false }
        return String(characters[position..<(position + needle.count)])
            .lowercased() == text.lowercased()
    }

    private mutating func skipHTMLComment() {
        position += 4  // <!--
        while position + 2 < characters.count {
            if characters[position] == "-", characters[position + 1] == "-",
               characters[position + 2] == ">" {
                position += 3
                return
            }
            position += 1
        }
        position = characters.count
    }

    /// `\(...\)` inline e `\[...\]` display.
    private mutating func parseBracketMath() -> MarkdownInline? {
        guard peek(1) == "(" || peek(1) == "[" else { return nil }
        let display = peek(1) == "["
        let closing: Character = display ? "]" : ")"
        var cursor = position + 2
        var content = ""
        while cursor + 1 < characters.count, content.count <= 3_000 {
            if characters[cursor] == "\\", characters[cursor + 1] == closing {
                let source = content.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard !source.isEmpty else { return nil }
                position = cursor + 2
                return .math(source: source, display: display)
            }
            content.append(characters[cursor])
            cursor += 1
        }
        return nil
    }

    /// `$...$` e `$$...$$`. Regras para não confundir com preço: o `$` de
    /// abertura não vem colado em letra/dígito ("R$10"), não é seguido de
    /// espaço ("R$ 10"), o fechamento não é precedido de espaço nem
    /// seguido de dígito, e o conteúdo precisa parecer fórmula (letra,
    /// comando ou operador) — "$10,00$" continua texto.
    private mutating func parseDollarMath(buffer: String) -> MarkdownInline? {
        if let last = buffer.last, last.isLetter || last.isNumber {
            return nil
        }
        let display = peek(1) == "$"
        let openingLength = display ? 2 : 1
        guard let first = peek(openingLength), !first.isWhitespace,
              first != "$" else { return nil }
        var cursor = position + openingLength
        var content = ""
        while cursor < characters.count, content.count <= 3_000 {
            let character = characters[cursor]
            if character == "\\", cursor + 1 < characters.count {
                content.append(character)
                content.append(characters[cursor + 1])
                cursor += 2
                continue
            }
            if character == "$" {
                if display {
                    guard peekAt(cursor + 1) == "$" else {
                        content.append(character)
                        cursor += 1
                        continue
                    }
                }
                let source = content.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard Self.looksLikeMath(source),
                      !content.hasSuffix(" "), !content.hasSuffix("\n")
                else { return nil }
                if let after = peekAt(cursor + openingLength),
                   after.isNumber {
                    return nil
                }
                position = cursor + openingLength
                return .math(source: source, display: display)
            }
            if character == "\n", !display {
                return nil  // fórmula inline não atravessa linha
            }
            content.append(character)
            cursor += 1
        }
        return nil
    }

    private func peekAt(_ index: Int) -> Character? {
        index < characters.count ? characters[index] : nil
    }

    private static func looksLikeMath(_ source: String) -> Bool {
        guard !source.isEmpty else { return false }
        let hasLetterOrCommand = source.contains {
            $0.isLetter || $0 == "\\"
        }
        guard hasLetterOrCommand else { return false }
        // Com espaços e sem nenhum sinal matemático, é frase entre cifrões
        // ("$10 e R$20"), não fórmula.
        if source.contains(" ") {
            return source.contains {
                "\\^_=< >+*/(){}[]|".contains($0) && $0 != " "
            }
        }
        return true
    }

    private mutating func parseCodeSpan() -> String? {
        var runLength = 0
        while peek(runLength) == "`" { runLength += 1 }
        var cursor = position + runLength
        while cursor < characters.count {
            if characters[cursor] == "`" {
                var closing = 0
                while cursor + closing < characters.count,
                      characters[cursor + closing] == "`" {
                    closing += 1
                }
                if closing == runLength {
                    var content = String(characters[(position + runLength)..<cursor])
                    content = content.replacingOccurrences(of: "\n", with: " ")
                    if content.count >= 2, content.hasPrefix(" "),
                       content.hasSuffix(" "),
                       content.trimmingCharacters(in: .whitespaces).count > 0 {
                        content = String(content.dropFirst().dropLast())
                    }
                    position = cursor + closing
                    return content
                }
                cursor += closing
            } else {
                cursor += 1
            }
        }
        return nil
    }

    /// `[texto](destino)`, `[texto][ref]`, `[ref]` e as versões com `!`.
    private mutating func parseLinkOrImage(isImage: Bool) -> MarkdownInline? {
        let bracketStart = position + (isImage ? 1 : 0)
        guard bracketStart < characters.count,
              characters[bracketStart] == "[" else { return nil }
        // Fecha o colchete respeitando aninhamento e código inline.
        var depthBracket = 0
        var cursor = bracketStart
        var closeIndex: Int?
        // Rótulo gigante não é link: teto evita varredura quadrática com
        // milhares de "[" sem fechamento.
        let scanLimit = min(characters.count, bracketStart + 10_000)
        while cursor < scanLimit {
            let character = characters[cursor]
            if character == "\\" {
                cursor += 2
                continue
            }
            if character == "[" { depthBracket += 1 }
            if character == "]" {
                depthBracket -= 1
                if depthBracket == 0 {
                    closeIndex = cursor
                    break
                }
            }
            cursor += 1
        }
        guard let close = closeIndex else { return nil }
        let labelCharacters = Array(characters[(bracketStart + 1)..<close])
        let afterClose = close + 1

        var destination: String?
        var endPosition = afterClose
        if afterClose < characters.count, characters[afterClose] == "(" {
            guard let parsed = parseDestination(from: afterClose) else { return nil }
            destination = parsed.destination
            endPosition = parsed.end
        } else if afterClose < characters.count, characters[afterClose] == "[" {
            var refEnd = afterClose + 1
            while refEnd < characters.count, characters[refEnd] != "]" {
                refEnd += 1
            }
            guard refEnd < characters.count else { return nil }
            let refID = String(characters[(afterClose + 1)..<refEnd])
                .trimmingCharacters(in: .whitespaces).lowercased()
            let lookup = refID.isEmpty
                ? String(labelCharacters).trimmingCharacters(in: .whitespaces).lowercased()
                : refID
            guard let found = references[lookup] else { return nil }
            destination = found
            endPosition = refEnd + 1
        } else {
            // Atalho `[ref]` só vira link se a referência existir.
            let lookup = String(labelCharacters)
                .trimmingCharacters(in: .whitespaces).lowercased()
            guard let found = references[lookup] else { return nil }
            destination = found
        }
        guard let destination else { return nil }
        position = endPosition
        if isImage {
            var altParser = InlineParser(characters: labelCharacters,
                                         references: references, depth: depth + 1)
            let alt = altParser.parse().map(\.plainText).joined()
            return .image(alt: alt, destination: destination)
        }
        var labelParser = InlineParser(characters: labelCharacters,
                                       references: references, depth: depth + 1)
        return .link(text: labelParser.parse(), destination: destination)
    }

    /// `(destino "título")` ou `(<destino com espaço>)`.
    private func parseDestination(from openParen: Int)
        -> (destination: String, end: Int)? {
        var cursor = openParen + 1
        while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
        var destination = ""
        if cursor < characters.count, characters[cursor] == "<" {
            cursor += 1
            while cursor < characters.count, characters[cursor] != ">" {
                destination.append(characters[cursor])
                cursor += 1
            }
            guard cursor < characters.count else { return nil }
            cursor += 1
        } else {
            var parenDepth = 0
            while cursor < characters.count {
                let character = characters[cursor]
                if character == "\\", cursor + 1 < characters.count {
                    destination.append(characters[cursor + 1])
                    cursor += 2
                    continue
                }
                if character == "(" { parenDepth += 1 }
                if character == ")" {
                    if parenDepth == 0 { break }
                    parenDepth -= 1
                }
                if character == " " || character == "\n" { break }
                destination.append(character)
                cursor += 1
            }
        }
        // Título opcional entre aspas/parênteses até o fecha-parênteses.
        while cursor < characters.count, characters[cursor] != ")" {
            cursor += 1
        }
        guard cursor < characters.count else { return nil }
        return (destination, cursor + 1)
    }

    private mutating func parseAutolink() -> MarkdownInline? {
        var cursor = position + 1
        var content = ""
        while cursor < characters.count, characters[cursor] != ">" {
            let character = characters[cursor]
            guard character != " ", character != "\n", character != "<" else {
                return nil
            }
            content.append(character)
            cursor += 1
        }
        guard cursor < characters.count, !content.isEmpty else { return nil }
        let lower = content.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower.hasPrefix("mailto:") {
            position = cursor + 1
            return .link(text: [.text(content)], destination: content)
        }
        if content.contains("@"), !content.contains(":") {
            position = cursor + 1
            return .link(text: [.text(content)], destination: "mailto:" + content)
        }
        return nil
    }

    private mutating func parseBareURL() -> MarkdownInline? {
        var cursor = position
        var url = ""
        while cursor < characters.count {
            let character = characters[cursor]
            if character.isWhitespace || character == "<" || character == ">" {
                break
            }
            url.append(character)
            cursor += 1
        }
        // Pontuação final é da frase, não da URL.
        while let last = url.last, ".,;:!?".contains(last) {
            url.removeLast()
            cursor -= 1
        }
        if url.hasSuffix(")"), !url.contains("(") {
            url.removeLast()
            cursor -= 1
        }
        guard url.count > "https://".count else { return nil }
        position = cursor
        return .link(text: [.text(url)], destination: url)
    }

    private mutating func parseEntity() -> String? {
        var cursor = position + 1
        var name = ""
        while cursor < characters.count, characters[cursor] != ";",
              name.count < 10 {
            let character = characters[cursor]
            guard character.isLetter || character.isNumber || character == "#" else {
                return nil
            }
            name.append(character)
            cursor += 1
        }
        guard cursor < characters.count, characters[cursor] == ";",
              !name.isEmpty else { return nil }
        let decoded: String?
        switch name.lowercased() {
        case "amp": decoded = "&"
        case "lt": decoded = "<"
        case "gt": decoded = ">"
        case "quot": decoded = "\""
        case "apos", "#39": decoded = "'"
        case "nbsp": decoded = "\u{00A0}"
        default:
            if name.hasPrefix("#x") || name.hasPrefix("#X"),
               let value = UInt32(name.dropFirst(2), radix: 16),
               let scalar = Unicode.Scalar(value) {
                decoded = String(scalar)
            } else if name.hasPrefix("#"),
                      let value = UInt32(name.dropFirst()),
                      let scalar = Unicode.Scalar(value) {
                decoded = String(scalar)
            } else {
                decoded = nil
            }
        }
        guard let decoded else { return nil }
        position = cursor + 1
        return decoded
    }

    private mutating func parseEmphasis() -> MarkdownInline? {
        let marker = characters[position]
        var runLength = 0
        while peek(runLength) == marker { runLength += 1 }

        // `~` só vale dobrado (riscado); `_` no meio de palavra não enfatiza.
        if marker == "~", runLength < 2 { return nil }
        if marker == "_", position > 0 {
            let previous = characters[position - 1]
            if previous.isLetter || previous.isNumber { return nil }
        }

        let useLength: Int
        if marker == "~" {
            useLength = 2
        } else if runLength >= 3 {
            useLength = 3
        } else {
            useLength = runLength
        }

        // Procura o fechamento com o mesmo marcador, sem conteúdo vazio nem
        // começando/terminando em espaço (regra prática do CommonMark).
        var cursor = position + useLength
        guard cursor < characters.count, !characters[cursor].isWhitespace else {
            return nil
        }
        while cursor < characters.count {
            if characters[cursor] == marker {
                var closingRun = 0
                while cursor + closingRun < characters.count,
                      characters[cursor + closingRun] == marker {
                    closingRun += 1
                }
                let contentEnd = cursor
                let validClose = closingRun >= useLength
                    && contentEnd > position + useLength
                    && !characters[contentEnd - 1].isWhitespace
                    && !(marker == "_" && cursor + useLength < characters.count
                         && (characters[cursor + useLength].isLetter
                             || characters[cursor + useLength].isNumber))
                if validClose {
                    let inner = Array(characters[(position + useLength)..<contentEnd])
                    var sub = InlineParser(characters: inner,
                                           references: references, depth: depth + 1)
                    let children = sub.parse()
                    position = cursor + useLength
                    switch (marker, useLength) {
                    case ("~", _):
                        return .strikethrough(children)
                    case (_, 3):
                        return .strong([.emphasis(children)])
                    case (_, 2):
                        return .strong(children)
                    default:
                        return .emphasis(children)
                    }
                }
                cursor += closingRun
            } else if characters[cursor] == "`" {
                // Não fecha ênfase dentro de código inline.
                cursor += 1
                while cursor < characters.count, characters[cursor] != "`" {
                    cursor += 1
                }
                cursor += 1
            } else {
                cursor += 1
            }
        }
        return nil
    }
}
