import Foundation

/// Parser de um subconjunto de LaTeX matemático, só com Foundation.
///
/// Cobre o que o MinerU (e material de estudo em geral) gera ao converter
/// PDF para Markdown: `$...$` inline e `$$...$$` em bloco, frações, raízes,
/// somatórios/integrais com limites, gregas, operadores, matrizes
/// (`pmatrix`, `cases`, `aligned`…), `\left( \right)`, `\text{...}`,
/// sub/sobrescritos aninhados e acentos (`\vec`, `\hat`, `\bar`…).
///
/// Segurança: isto é só uma árvore de nós para desenhar. Nenhum comando é
/// executado — `\input`, `\href`, `\write` e qualquer comando fora do
/// subconjunto fazem o parse falhar (`nil`) e o leitor mostra o texto
/// original da fórmula, legível. Rede zero, arquivo zero. Tetos de tamanho,
/// profundidade e número de nós contra fórmula patológica.

// MARK: - Árvore da fórmula

enum MathTextStyle: Equatable {
    case variable     // letra solta: itálico, como no LaTeX
    case upright      // dígito, \text, nome de função
    case bold
    case italicText
    case typewriter
}

enum MathSymbolKind: Equatable {
    case ordinary
    case binary       // + − × · … (espaço dos dois lados)
    case relation     // = < > ≤ ∈ → … (espaço maior)
    case punctuation  // , ; (espaço depois)
    case opening
    case closing
}

enum MathMatrixKind: Equatable {
    case plain        // matrix, aligned, gathered
    case parentheses  // pmatrix
    case brackets     // bmatrix
    case braces       // Bmatrix
    case bars         // vmatrix
    case doubleBars   // Vmatrix
    case cases        // cases: chave à esquerda, células à esquerda
}

enum MathAccentKind: Equatable {
    case vector, hat, wideHat, tilde, wideTilde, bar, overline, underline
    case dot, doubleDot, acute, grave, breve, check, ring
    case overBrace, underBrace, boxed
}

indirect enum MathNode: Equatable {
    case row([MathNode])
    case text(String, style: MathTextStyle)
    case symbol(String, kind: MathSymbolKind)
    case fraction(numerator: MathNode, denominator: MathNode, rule: Bool)
    case root(index: MathNode?, radicand: MathNode)
    case scripts(base: MathNode, sub: MathNode?, sup: MathNode?)
    /// ∑ ∏ ∫ ⋃ … ou função com limite (`\lim`). `limits` = sub/sobre vão
    /// embaixo/em cima no modo display (somatório sim, integral não).
    case bigOperator(symbol: String, lower: MathNode?, upper: MathNode?,
                     limits: Bool)
    case delimited(left: String?, right: String?, content: MathNode)
    case matrix(kind: MathMatrixKind, rows: [[MathNode]])
    case accent(kind: MathAccentKind, base: MathNode)
    case styled(style: MathTextStyle, content: MathNode)
    /// Espaço horizontal em frações de em (`\,` = 0.17, `\quad` = 1…).
    case space(Double)
}

// MARK: - Parser

enum LaTeXParser {
    /// Tetos contra fórmula patológica (arquivo gerado/malicioso).
    static let maximumSourceLength = 6_000
    static let maximumDepth = 40
    static let maximumNodes = 3_000

    /// `nil` = fora do subconjunto ou inválida: quem chama mostra o texto
    /// original. Nunca lança, nunca executa nada.
    static func parse(_ source: String) -> MathNode? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumSourceLength else {
            return nil
        }
        var parser = Parser(characters: Array(trimmed))
        guard let node = parser.parseRow(stop: .endOfInput),
              parser.atEnd else { return nil }
        return node
    }
}

private enum StopToken {
    case endOfInput, closingBrace, closingBracket, right, endEnvironment
    case cellSeparator, rowBreak
}

private struct Parser {
    let characters: [Character]
    var position = 0
    var depth = 0
    var nodeCount = 0

    var atEnd: Bool { position >= characters.count }

    private func peek(_ offset: Int = 0) -> Character? {
        let target = position + offset
        return target < characters.count ? characters[target] : nil
    }

    private mutating func countNode() -> Bool {
        nodeCount += 1
        return nodeCount <= LaTeXParser.maximumNodes
    }

    /// Lê uma sequência de itens até o terminador pedido. Devolve `nil` se
    /// algo estiver malformado ou fora do subconjunto.
    mutating func parseRow(stop: StopToken) -> MathNode? {
        var items: [MathNode] = []
        while !atEnd {
            let character = characters[position]
            switch character {
            case "}":
                if case .closingBrace = stop {
                    position += 1
                    return .row(items)
                }
                return nil
            case "]":
                if case .closingBracket = stop {
                    position += 1
                    return .row(items)
                }
                items.append(.symbol("]", kind: .closing))
                position += 1
            case "&":
                if case .cellSeparator = stop {
                    position += 1
                    return .row(items)
                }
                return nil
            case "^", "_":
                guard let base = items.popLast() else { return nil }
                position += 1
                guard let script = parseArgument() else { return nil }
                guard let merged = attachScript(to: base, script: script,
                                                isSuperscript: character == "^")
                else { return nil }
                items.append(merged)
            case " ", "\t", "\n":
                position += 1
            case "~":
                items.append(.space(0.28))
                position += 1
            case "\\":
                if let terminator = terminatorAhead() {
                    switch (stop, terminator) {
                    case (.right, .right), (.endEnvironment, .endEnvironment),
                         (.cellSeparator, .rowBreak), (.rowBreak, .rowBreak):
                        consumeTerminator(terminator)
                        return .row(items)
                    default:
                        return nil
                    }
                }
                guard let node = parseCommand() else { return nil }
                if case .row(let children) = node, children.isEmpty {
                    // Comando só de estilo/espaço zero: não entra na fila,
                    // para não virar base de um ^/_ seguinte.
                    continue
                }
                items.append(node)
            default:
                guard let node = parseAtom() else { return nil }
                items.append(node)
            }
            guard countNode() else { return nil }
        }
        if case .endOfInput = stop {
            return .row(items)
        }
        return nil  // terminador esperado nunca veio
    }

    private enum Terminator { case right, endEnvironment, rowBreak }

    private func terminatorAhead() -> Terminator? {
        guard peek() == "\\" else { return nil }
        if peek(1) == "\\" { return .rowBreak }
        let name = commandNameAhead()
        if name == "right" { return .right }
        if name == "end" { return .endEnvironment }
        return nil
    }

    private func commandNameAhead() -> String? {
        guard peek() == "\\" else { return nil }
        var cursor = position + 1
        var name = ""
        while cursor < characters.count, characters[cursor].isLetter {
            name.append(characters[cursor])
            cursor += 1
        }
        return name.isEmpty ? nil : name
    }

    private mutating func consumeTerminator(_ terminator: Terminator) {
        switch terminator {
        case .rowBreak:
            position += 2  // \\
            // `\\[6pt]` ou `\\*`: espaçamento opcional é ignorado.
            if peek() == "*" { position += 1 }
            if peek() == "[" {
                while !atEnd, peek() != "]" { position += 1 }
                if peek() == "]" { position += 1 }
            }
        case .right, .endEnvironment:
            // Só o nome; quem chamou lê o delimitador/ambiente em seguida.
            position += 1
            while let c = peek(), c.isLetter { position += 1 }
        }
    }

    /// Junta `^`/`_` à base. Somatório/integral viram limites; repetir o
    /// mesmo script (`x^2^3`) é erro, como no LaTeX.
    private func attachScript(to base: MathNode, script: MathNode,
                              isSuperscript: Bool) -> MathNode? {
        switch base {
        case .bigOperator(let symbol, let lower, let upper, let limits):
            if isSuperscript {
                guard upper == nil else { return nil }
                return .bigOperator(symbol: symbol, lower: lower,
                                    upper: script, limits: limits)
            }
            guard lower == nil else { return nil }
            return .bigOperator(symbol: symbol, lower: script,
                                upper: upper, limits: limits)
        case .scripts(let inner, let sub, let sup):
            if isSuperscript {
                guard sup == nil else { return nil }
                return .scripts(base: inner, sub: sub, sup: script)
            }
            guard sub == nil else { return nil }
            return .scripts(base: inner, sub: script, sup: sup)
        default:
            return .scripts(base: base,
                            sub: isSuperscript ? nil : script,
                            sup: isSuperscript ? script : nil)
        }
    }

    /// Argumento de comando/script: `{...}` ou um único átomo/comando.
    private mutating func parseArgument() -> MathNode? {
        while let c = peek(), c == " " || c == "\t" || c == "\n" {
            position += 1
        }
        guard let character = peek() else { return nil }
        if character == "{" {
            position += 1
            depth += 1
            guard depth <= LaTeXParser.maximumDepth else { return nil }
            let node = parseRow(stop: .closingBrace)
            depth -= 1
            return node
        }
        if character == "\\" {
            if terminatorAhead() != nil { return nil }
            return parseCommand()
        }
        return parseAtom()
    }

    /// Texto cru de `\text{...}`/`\mbox{...}`: sem interpretar comandos,
    /// só desescapando o básico. Chave aninhada é achatada.
    private mutating func parseRawTextArgument() -> String? {
        while let c = peek(), c == " " { position += 1 }
        guard peek() == "{" else {
            // \text x (sem chaves): um caractere só.
            guard let c = peek() else { return nil }
            position += 1
            return String(c)
        }
        position += 1
        var result = ""
        var braceDepth = 1
        while !atEnd {
            let character = characters[position]
            position += 1
            switch character {
            case "{":
                braceDepth += 1
            case "}":
                braceDepth -= 1
                if braceDepth == 0 { return result }
            case "\\":
                if let next = peek(), "\\{}$%&#_ ".contains(next) {
                    result.append(next)
                    position += 1
                } else {
                    result.append("\\")
                }
            default:
                result.append(character)
            }
            guard result.count <= 2_000 else { return nil }
        }
        return nil
    }

    private mutating func parseAtom() -> MathNode? {
        guard let character = peek() else { return nil }
        position += 1
        switch character {
        case "{":
            position -= 1
            return parseArgument()
        case "(":
            return .symbol("(", kind: .opening)
        case ")":
            return .symbol(")", kind: .closing)
        case "[":
            return .symbol("[", kind: .opening)
        case "]":
            return .symbol("]", kind: .closing)
        case "|":
            return .symbol("|", kind: .ordinary)
        case "+", "-", "*", "/":
            let glyph = character == "-" ? "−" : String(character)
            return .symbol(glyph, kind: .binary)
        case "=", "<", ">":
            return .symbol(String(character), kind: .relation)
        case ",", ";":
            return .symbol(String(character), kind: .punctuation)
        case ":", "!", "?", ".":
            return .symbol(String(character), kind: .ordinary)
        case "'":
            // Prima: '' vira ″, ''' vira ‴.
            var count = 1
            while peek() == "'", count < 3 {
                count += 1
                position += 1
            }
            return .symbol(["′", "″", "‴"][count - 1], kind: .ordinary)
        case "`":
            return .text("‘", style: .upright)
        case "\"":
            return .text("”", style: .upright)
        default:
            if character.isLetter {
                // Letras seguidas continuam variáveis (itálico), como no
                // LaTeX: "sen" sem barra é s·e·n.
                var text = String(character)
                while let next = peek(), next.isLetter {
                    text.append(next)
                    position += 1
                }
                return .text(text, style: .variable)
            }
            if character.isNumber {
                var text = String(character)
                while let next = peek(),
                      next.isNumber || (next == "." && (peek(1)?.isNumber ?? false))
                        || (next == "," && (peek(1)?.isNumber ?? false)) {
                    text.append(next)
                    position += 1
                }
                return .text(text, style: .upright)
            }
            // Outro caractere qualquer (acentos, símbolos Unicode já
            // prontos do MinerU): mostra como está.
            return .text(String(character), style: .upright)
        }
    }

    // MARK: Comandos

    private mutating func parseCommand() -> MathNode? {
        // characters[position] == "\\"
        guard let next = peek(1) else { return nil }
        if !next.isLetter {
            position += 2
            switch next {
            case ",": return .space(0.17)
            case ":": return .space(0.22)
            case ";": return .space(0.28)
            case "!": return .space(-0.17)
            case " ": return .space(0.28)
            case "%", "$", "&", "#", "_", "{", "}":
                return .text(String(next), style: .upright)
            case "|":
                return .symbol("‖", kind: .ordinary)
            case "/":
                return .row([])  // correção itálica: nada a desenhar
            default:
                return nil
            }
        }

        var name = ""
        var cursor = position + 1
        while cursor < characters.count, characters[cursor].isLetter {
            name.append(characters[cursor])
            cursor += 1
        }
        position = cursor
        if peek() == "*" { position += 1 }  // \operatorname* etc.

        if let glyph = Self.symbols[name] {
            return .symbol(glyph.text, kind: glyph.kind)
        }
        if Self.functions.contains(name) {
            let limits = Self.limitFunctions.contains(name)
            return .bigOperator(symbol: name, lower: nil, upper: nil,
                                limits: limits)
        }
        if let big = Self.bigOperators[name] {
            return .bigOperator(symbol: big.symbol, lower: nil, upper: nil,
                                limits: big.limits)
        }

        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            guard let numerator = parseArgument(),
                  let denominator = parseArgument() else { return nil }
            return .fraction(numerator: numerator, denominator: denominator,
                             rule: true)
        case "binom", "dbinom", "tbinom":
            guard let top = parseArgument(),
                  let bottom = parseArgument() else { return nil }
            return .delimited(
                left: "(", right: ")",
                content: .fraction(numerator: top, denominator: bottom,
                                   rule: false))
        case "sqrt":
            var index: MathNode?
            while peek() == " " { position += 1 }
            if peek() == "[" {
                position += 1
                depth += 1
                guard depth <= LaTeXParser.maximumDepth else { return nil }
                index = parseRow(stop: .closingBracket)
                depth -= 1
                guard index != nil else { return nil }
            }
            guard let radicand = parseArgument() else { return nil }
            return .root(index: index, radicand: radicand)
        case "text", "textrm", "mbox", "operatorname", "textnormal":
            guard let text = parseRawTextArgument() else { return nil }
            return .text(text, style: .upright)
        case "textit", "textsl":
            guard let text = parseRawTextArgument() else { return nil }
            return .text(text, style: .italicText)
        case "textbf":
            guard let text = parseRawTextArgument() else { return nil }
            return .text(text, style: .bold)
        case "mathrm", "mathnormal":
            guard let content = parseArgument() else { return nil }
            return .styled(style: .upright, content: content)
        case "mathbf", "boldsymbol", "bm":
            guard let content = parseArgument() else { return nil }
            return .styled(style: .bold, content: content)
        case "mathit":
            guard let content = parseArgument() else { return nil }
            return .styled(style: .italicText, content: content)
        case "mathtt":
            guard let content = parseArgument() else { return nil }
            return .styled(style: .typewriter, content: content)
        case "mathbb":
            guard let content = parseArgument() else { return nil }
            return .text(Self.mapLetters(content, using: Self.blackboard),
                         style: .upright)
        case "mathcal", "mathscr":
            guard let content = parseArgument() else { return nil }
            return .text(Self.mapLetters(content, using: Self.script),
                         style: .upright)
        case "mathfrak":
            guard let content = parseArgument() else { return nil }
            return .text(Self.mapLetters(content, using: Self.fraktur),
                         style: .upright)
        case "mathsf", "mathbold":
            guard let content = parseArgument() else { return nil }
            return content
        case "vec", "hat", "widehat", "tilde", "widetilde", "bar",
             "overline", "underline", "dot", "ddot", "acute", "grave",
             "breve", "check", "mathring", "overbrace", "underbrace",
             "boxed", "fbox":
            guard let base = parseArgument() else { return nil }
            let kind: MathAccentKind
            switch name {
            case "vec": kind = .vector
            case "hat": kind = .hat
            case "widehat": kind = .wideHat
            case "tilde": kind = .tilde
            case "widetilde": kind = .wideTilde
            case "bar": kind = .bar
            case "overline": kind = .overline
            case "underline": kind = .underline
            case "dot": kind = .dot
            case "ddot": kind = .doubleDot
            case "acute": kind = .acute
            case "grave": kind = .grave
            case "breve": kind = .breve
            case "check": kind = .check
            case "mathring": kind = .ring
            case "overbrace": kind = .overBrace
            case "underbrace": kind = .underBrace
            default: kind = .boxed
            }
            return .accent(kind: kind, base: base)
        case "left":
            return parseDelimited()
        case "begin":
            return parseEnvironment()
        case "quad":
            return .space(1)
        case "qquad":
            return .space(2)
        case "hspace", "kern", "mkern", "mskip":
            // Largura pedida é ignorada em favor de um espaço padrão:
            // interpretar unidade do arquivo não muda a leitura.
            _ = parseRawTextArgument()
            return .space(0.5)
        case "displaystyle", "textstyle", "scriptstyle",
             "scriptscriptstyle", "limits", "nolimits", "centering",
             "small", "large", "Large", "normalsize", "footnotesize",
             "scriptsize", "tiny", "huge", "Huge", "bf", "it", "rm",
             "cal", "mit", "em":
            return .row([])
        case "big", "Big", "bigg", "Bigg", "bigl", "Bigl", "biggl",
             "Biggl", "bigr", "Bigr", "biggr", "Biggr", "bigm", "Bigm",
             "biggm", "Biggm":
            // Tamanho de delimitador avulso: desenha o delimitador normal.
            guard let delimiter = parseDelimiterToken() else { return nil }
            return .symbol(delimiter ?? "", kind: .ordinary)
        case "color":
            _ = parseRawTextArgument()
            return .row([])
        case "textcolor", "colorbox":
            _ = parseRawTextArgument()
            return parseArgument()
        case "not":
            // \not=, \not\in: só as combinações comuns; resto é fallback.
            guard let following = parseCommandOrAtom() else { return nil }
            if case .symbol(let glyph, _) = following,
               let negated = Self.negated[glyph] {
                return .symbol(negated, kind: .relation)
            }
            return nil
        case "stackrel", "overset":
            guard let top = parseArgument(),
                  let bottom = parseArgument() else { return nil }
            return .scripts(base: bottom, sub: nil, sup: top)
        case "underset":
            guard let bottom = parseArgument(),
                  let top = parseArgument() else { return nil }
            return .scripts(base: top, sub: bottom, sup: nil)
        case "cancel", "bcancel", "xcancel", "sout":
            // Risco sobre o conteúdo não é desenhado; o conteúdo fica.
            return parseArgument()
        case "phantom", "hphantom", "vphantom":
            _ = parseArgument()
            return .space(0.5)
        case "nonumber", "notag", "label", "tag":
            if name == "label" || name == "tag" {
                _ = parseRawTextArgument()
            }
            return .row([])
        default:
            // Fora do subconjunto (inclusive \input, \href, \write…):
            // parse falha e o leitor mostra o texto original, inerte.
            return nil
        }
    }

    private mutating func parseCommandOrAtom() -> MathNode? {
        while peek() == " " { position += 1 }
        guard let character = peek() else { return nil }
        if character == "\\" { return parseCommand() }
        return parseAtom()
    }

    /// Delimitador depois de `\left`/`\right`/`\big`: `(`, `\{`, `|`,
    /// `\langle`, `.` (nenhum)…
    private mutating func parseDelimiterToken() -> String?? {
        while peek() == " " { position += 1 }
        guard let character = peek() else { return nil }
        if character == "." {
            position += 1
            return .some(nil)
        }
        if character == "\\" {
            guard let name = commandNameAhead() else {
                // \{ \} \| \/…
                guard let next = peek(1) else { return nil }
                position += 2
                switch next {
                case "{": return "{"
                case "}": return "}"
                case "|": return "‖"
                default: return nil
                }
            }
            let glyphs = ["langle": "⟨", "rangle": "⟩",
                          "lfloor": "⌊", "rfloor": "⌋",
                          "lceil": "⌈", "rceil": "⌉",
                          "lbrace": "{", "rbrace": "}",
                          "lbrack": "[", "rbrack": "]",
                          "vert": "|", "Vert": "‖", "lvert": "|",
                          "rvert": "|", "lVert": "‖", "rVert": "‖",
                          "uparrow": "↑", "downarrow": "↓",
                          "Uparrow": "⇑", "Downarrow": "⇓",
                          "updownarrow": "↕", "Updownarrow": "⇕",
                          "backslash": "\\"]
            guard let glyph = glyphs[name] else { return nil }
            position += 1 + name.count
            return glyph
        }
        if "()[]|/<>".contains(character) {
            position += 1
            return String(character)
        }
        return nil
    }

    private mutating func parseDelimited() -> MathNode? {
        guard let left = parseDelimiterToken() else { return nil }
        depth += 1
        guard depth <= LaTeXParser.maximumDepth else { return nil }
        let content = parseRow(stop: .right)
        depth -= 1
        guard let content else { return nil }
        guard let right = parseDelimiterToken() else { return nil }
        return .delimited(left: left, right: right, content: content)
    }

    private mutating func parseEnvironment() -> MathNode? {
        guard let rawName = parseRawTextArgument() else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "*", with: "")
        let kind: MathMatrixKind
        switch name {
        case "matrix", "smallmatrix", "aligned", "align", "gathered",
             "gather", "split", "multline", "eqnarray", "equation",
             "displaymath", "math":
            kind = .plain
        case "pmatrix": kind = .parentheses
        case "bmatrix": kind = .brackets
        case "Bmatrix": kind = .braces
        case "vmatrix": kind = .bars
        case "Vmatrix": kind = .doubleBars
        case "cases", "dcases": kind = .cases
        case "array":
            kind = .plain
            _ = parseRawTextArgument()  // especificação de colunas {ccc}
        default:
            return nil
        }

        depth += 1
        guard depth <= LaTeXParser.maximumDepth else { return nil }
        defer { depth -= 1 }

        var rows: [[MathNode]] = []
        var currentRow: [MathNode] = []
        while true {
            // Uma célula: para em &, \\ ou \end.
            let cell = parseCell()
            guard let cell else { return nil }
            currentRow.append(cell.node)
            guard rows.count <= 200, currentRow.count <= 50 else { return nil }
            switch cell.terminator {
            case .cell:
                continue
            case .row:
                rows.append(currentRow)
                currentRow = []
            case .end:
                rows.append(currentRow)
                // Confere o nome do \end{...}.
                guard let endName = parseRawTextArgument(),
                      endName.trimmingCharacters(in: .whitespaces)
                        .replacingOccurrences(of: "*", with: "") == name
                else { return nil }
                // Linha final vazia (\\ antes do \end) não vira linha.
                if let last = rows.last, last.count == 1,
                   case .row(let children) = last[0], children.isEmpty,
                   rows.count > 1 {
                    rows.removeLast()
                }
                if rows.count == 1, rows[0].count == 1, kind == .plain {
                    return rows[0][0]
                }
                return .matrix(kind: kind, rows: rows)
            }
        }
    }

    private enum CellTerminator { case cell, row, end }

    /// Célula de matriz: como `parseRow`, mas os três terminadores são
    /// aceitos e reportados. Implementado varrendo com os stops existentes:
    /// tenta célula, linha e fim pelo terminador que aparecer.
    private mutating func parseCell() -> (node: MathNode,
                                          terminator: CellTerminator)? {
        // Espia o próximo terminador de topo para escolher o stop; a
        // varredura respeita chaves aninhadas.
        var braceDepth = 0
        var cursor = position
        var found: CellTerminator?
        while cursor < characters.count {
            let character = characters[cursor]
            if character == "\\" {
                if braceDepth == 0 {
                    if cursor + 1 < characters.count,
                       characters[cursor + 1] == "\\" {
                        found = .row
                        break
                    }
                    var nameEnd = cursor + 1
                    var name = ""
                    while nameEnd < characters.count,
                          characters[nameEnd].isLetter {
                        name.append(characters[nameEnd])
                        nameEnd += 1
                    }
                    if name == "end" {
                        found = .end
                        break
                    }
                    if name == "begin" {
                        // Ambiente aninhado: pula até o \end dele.
                        var envDepth = 1
                        cursor = nameEnd
                        while cursor < characters.count, envDepth > 0 {
                            if characters[cursor] == "\\" {
                                var innerEnd = cursor + 1
                                var inner = ""
                                while innerEnd < characters.count,
                                      characters[innerEnd].isLetter {
                                    inner.append(characters[innerEnd])
                                    innerEnd += 1
                                }
                                if inner == "begin" { envDepth += 1 }
                                if inner == "end" { envDepth -= 1 }
                                cursor = innerEnd
                            } else {
                                cursor += 1
                            }
                        }
                        continue
                    }
                }
                cursor += 2
                continue
            }
            switch character {
            case "{":
                braceDepth += 1
            case "}":
                braceDepth -= 1
                if braceDepth < 0 { return nil }
            case "&" where braceDepth == 0:
                found = .cell
            default:
                break
            }
            if found != nil { break }
            cursor += 1
        }
        guard let terminator = found else { return nil }
        let stop: StopToken
        switch terminator {
        case .cell: stop = .cellSeparator
        case .row: stop = .rowBreak
        case .end: stop = .endEnvironment
        }
        guard let node = parseRow(stop: stop) else { return nil }
        return (node, terminator)
    }

    // MARK: Tabelas de símbolos

    private static let negated: [String: String] = [
        "=": "≠", "∈": "∉", "⊂": "⊄", "⊆": "⊈", "∃": "∄",
        "∼": "≁", "≈": "≉", "≡": "≢", "≤": "≰", "≥": "≱",
    ]

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "sec", "csc", "cot", "sinh", "cosh", "tanh",
        "coth", "arcsin", "arccos", "arctan", "log", "ln", "exp", "deg",
        "dim", "ker", "gcd", "arg", "Pr", "det", "lim", "limsup", "liminf",
        "max", "min", "sup", "inf",
    ]

    private static let limitFunctions: Set<String> = [
        "lim", "limsup", "liminf", "max", "min", "sup", "inf", "det", "Pr",
    ]

    private static let bigOperators: [String: (symbol: String, limits: Bool)] = [
        "sum": ("∑", true), "prod": ("∏", true), "coprod": ("∐", true),
        "int": ("∫", false), "iint": ("∬", false), "iiint": ("∭", false),
        "oint": ("∮", false), "oiint": ("∯", false),
        "bigcup": ("⋃", true), "bigcap": ("⋂", true),
        "bigvee": ("⋁", true), "bigwedge": ("⋀", true),
        "bigoplus": ("⨁", true), "bigotimes": ("⨂", true),
        "bigodot": ("⨀", true), "biguplus": ("⨄", true),
        "bigsqcup": ("⨆", true),
    ]

    private static let symbols: [String: (text: String, kind: MathSymbolKind)] = {
        var table: [String: (String, MathSymbolKind)] = [:]
        func add(_ names: [String: String], _ kind: MathSymbolKind) {
            for (name, glyph) in names { table[name] = (glyph, kind) }
        }
        // Gregas
        add(["alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
             "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
             "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
             "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
             "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ",
             "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "φ",
             "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
             "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
             "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
             "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω"], .ordinary)
        // Operadores binários
        add(["cdot": "·", "cdots": "⋯", "times": "×", "div": "÷",
             "pm": "±", "mp": "∓", "ast": "∗", "star": "⋆", "circ": "∘",
             "bullet": "•", "oplus": "⊕", "ominus": "⊖", "otimes": "⊗",
             "oslash": "⊘", "odot": "⊙", "cup": "∪", "cap": "∩",
             "uplus": "⊎", "sqcup": "⊔", "sqcap": "⊓", "vee": "∨",
             "wedge": "∧", "setminus": "∖", "wr": "≀", "diamond": "⋄",
             "bigtriangleup": "△", "bigtriangledown": "▽",
             "triangleleft": "◁", "triangleright": "▷", "amalg": "⨿",
             "dagger": "†", "ddagger": "‡"], .binary)
        // Relações
        add(["leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠",
             "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼",
             "simeq": "≃", "cong": "≅", "propto": "∝", "ll": "≪",
             "gg": "≫", "subset": "⊂", "supset": "⊃", "subseteq": "⊆",
             "supseteq": "⊇", "sqsubseteq": "⊑", "sqsupseteq": "⊒",
             "in": "∈", "notin": "∉", "ni": "∋", "vdash": "⊢",
             "dashv": "⊣", "models": "⊨", "perp": "⊥", "parallel": "∥",
             "mid": "∣", "nmid": "∤", "prec": "≺", "succ": "≻",
             "preceq": "≼", "succeq": "≽", "asymp": "≍", "bowtie": "⋈",
             "smile": "⌣", "frown": "⌢", "doteq": "≐", "triangleq": "≜",
             "coloneqq": "≔", "eqqcolon": "≕", "leqq": "≦", "geqq": "≧",
             "lesssim": "≲", "gtrsim": "≳", "subsetneq": "⊊",
             "supsetneq": "⊋"], .relation)
        // Setas
        add(["rightarrow": "→", "to": "→", "leftarrow": "←", "gets": "←",
             "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
             "Leftrightarrow": "⇔", "iff": "⇔", "mapsto": "↦",
             "longmapsto": "⟼", "longrightarrow": "⟶",
             "longleftarrow": "⟵", "longleftrightarrow": "⟷",
             "Longrightarrow": "⟹", "Longleftarrow": "⟸",
             "Longleftrightarrow": "⟺", "uparrow": "↑",
             "downarrow": "↓", "updownarrow": "↕", "Uparrow": "⇑",
             "Downarrow": "⇓", "Updownarrow": "⇕", "nearrow": "↗",
             "searrow": "↘", "swarrow": "↙", "nwarrow": "↖",
             "hookrightarrow": "↪", "hookleftarrow": "↩",
             "rightharpoonup": "⇀", "leftharpoonup": "↼",
             "rightleftharpoons": "⇌", "leadsto": "⇝"], .relation)
        // Ordinários e miscelânea
        add(["infty": "∞", "partial": "∂", "nabla": "∇", "forall": "∀",
             "exists": "∃", "nexists": "∄", "emptyset": "∅",
             "varnothing": "∅", "angle": "∠", "measuredangle": "∡",
             "triangle": "△", "square": "□", "Box": "□", "blacksquare": "■",
             "prime": "′", "ell": "ℓ", "hbar": "ℏ", "imath": "ı",
             "jmath": "ȷ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ",
             "wp": "℘", "surd": "√", "top": "⊤",
             "bot": "⊥", "neg": "¬", "lnot": "¬", "flat": "♭",
             "natural": "♮", "sharp": "♯", "clubsuit": "♣",
             "diamondsuit": "♦", "heartsuit": "♥", "spadesuit": "♠",
             "ldots": "…", "dots": "…", "vdots": "⋮", "ddots": "⋱",
             "degree": "°", "checkmark": "✓",
             "therefore": "∴", "because": "∵", "qed": "∎",
             "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋",
             "lceil": "⌈", "rceil": "⌉", "lbrace": "{", "rbrace": "}",
             "vert": "|", "Vert": "‖", "backslash": "\\",
             "complement": "∁", "mho": "℧", "Finv": "Ⅎ"], .ordinary)
        return table
    }()

    private static func mapLetters(_ node: MathNode,
                                   using table: [Character: String]) -> String {
        switch node {
        case .text(let text, _):
            return text.map { table[$0] ?? String($0) }.joined()
        case .row(let children):
            return children.map { mapLetters($0, using: table) }.joined()
        case .symbol(let glyph, _):
            return glyph
        default:
            return ""
        }
    }

    private static let blackboard: [Character: String] = [
        "A": "𝔸", "B": "𝔹", "C": "ℂ", "D": "𝔻", "E": "𝔼", "F": "𝔽",
        "G": "𝔾", "H": "ℍ", "I": "𝕀", "J": "𝕁", "K": "𝕂", "L": "𝕃",
        "M": "𝕄", "N": "ℕ", "O": "𝕆", "P": "ℙ", "Q": "ℚ", "R": "ℝ",
        "S": "𝕊", "T": "𝕋", "U": "𝕌", "V": "𝕍", "W": "𝕎", "X": "𝕏",
        "Y": "𝕐", "Z": "ℤ",
    ]

    private static let script: [Character: String] = [
        "A": "𝒜", "B": "ℬ", "C": "𝒞", "D": "𝒟", "E": "ℰ", "F": "ℱ",
        "G": "𝒢", "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦", "L": "ℒ",
        "M": "ℳ", "N": "𝒩", "O": "𝒪", "P": "𝒫", "Q": "𝒬", "R": "ℛ",
        "S": "𝒮", "T": "𝒯", "U": "𝒰", "V": "𝒱", "W": "𝒲", "X": "𝒳",
        "Y": "𝒴", "Z": "𝒵",
    ]

    private static let fraktur: [Character: String] = [
        "A": "𝔄", "B": "𝔅", "C": "ℭ", "D": "𝔇", "E": "𝔈", "F": "𝔉",
        "G": "𝔊", "H": "ℌ", "I": "ℑ", "J": "𝔍", "K": "𝔎", "L": "𝔏",
        "M": "𝔐", "N": "𝔑", "O": "𝔒", "P": "𝔓", "Q": "𝔔", "R": "ℜ",
        "S": "𝔖", "T": "𝔗", "U": "𝔘", "V": "𝔙", "W": "𝔚", "X": "𝔛",
        "Y": "𝔜", "Z": "ℨ",
    ]
}

// MARK: - Busca e seleção sobre fórmulas renderizadas

/// Uma fórmula já renderizada no texto: o range do caractere de anexo no
/// NSTextView e o LaTeX original, para busca e seleção enxergarem a fórmula
/// como texto (o anexo sozinho é um U+FFFC).
struct RenderedFormula: Equatable {
    var range: NSRange
    var source: String
    var display: Bool

    var delimitedSource: String {
        display ? "$$\(source)$$" : "$\(source)$"
    }
}

enum FormulaText {
    /// Ranges de busca no texto renderizado + dentro das fórmulas (o termo
    /// casa com o LaTeX original e o destaque cai no anexo inteiro).
    static func searchRanges(of query: String, in text: String,
                             formulas: [RenderedFormula],
                             limit: Int = 500)
        -> (ranges: [NSRange], truncated: Bool) {
        let base = MarkdownSearch.ranges(of: query, in: text, limit: limit)
        var ranges = base.ranges
        var truncated = base.truncated
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return (ranges, truncated) }
        for formula in formulas {
            let source = formula.delimitedSource as NSString
            let found = source.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive])
            guard found.location != NSNotFound else { continue }
            if ranges.count >= limit {
                truncated = true
                break
            }
            if !ranges.contains(formula.range) {
                ranges.append(formula.range)
            }
        }
        ranges.sort { $0.location < $1.location }
        return (ranges, truncated)
    }

    /// Texto de uma seleção com os anexos de fórmula trocados pelo LaTeX
    /// original — flashcard e cópia levam `$x^2$`, não um caractere opaco.
    static func expandSelection(_ text: String, range: NSRange,
                                formulas: [RenderedFormula]) -> String {
        let nsText = text as NSString
        guard range.location >= 0,
              range.location + range.length <= nsText.length else {
            return ""
        }
        let inside = formulas
            .filter { NSIntersectionRange($0.range, range).length > 0 }
            .sorted { $0.range.location < $1.range.location }
        guard !inside.isEmpty else {
            return nsText.substring(with: range)
        }
        var result = ""
        var cursor = range.location
        for formula in inside {
            let start = max(formula.range.location, range.location)
            if start > cursor {
                result += nsText.substring(
                    with: NSRange(location: cursor, length: start - cursor))
            }
            result += formula.delimitedSource
            cursor = max(cursor, min(formula.range.location
                                     + formula.range.length,
                                     range.location + range.length))
        }
        if cursor < range.location + range.length {
            result += nsText.substring(
                with: NSRange(location: cursor,
                              length: range.location + range.length - cursor))
        }
        return result
    }
}
