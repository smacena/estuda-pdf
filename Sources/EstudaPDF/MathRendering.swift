import AppKit

/// Desenho das fórmulas LaTeX no leitor de Markdown.
///
/// A árvore de `LaTeX.swift` vira caixas medidas (largura, subida e descida
/// em relação à linha de base) e é desenhada numa `NSImage` com as fontes
/// do sistema — fração empilhada com traço, raiz com vínculo, somatório
/// com limites em cima/embaixo, matriz com delimitadores do tamanho do
/// conteúdo. A imagem entra no NSTextView como anexo com a base alinhada
/// ao texto; o LaTeX original fica em atributos do anexo para busca,
/// seleção e tooltip (ver `MarkdownReaderView`).
///
/// Sem dependência externa e sem rede: nada de MathJax/KaTeX. Fórmula que
/// o parser recusa não chega aqui — o leitor mostra o texto original.

extension NSAttributedString.Key {
    /// LaTeX original de um anexo de fórmula.
    static let mathSource = NSAttributedString.Key("EstudaPDFMathSource")
    /// `true` se a fórmula é display (`$$...$$`).
    static let mathDisplay = NSAttributedString.Key("EstudaPDFMathDisplay")
}

enum MathRenderer {
    struct Rendered {
        var image: NSImage
        /// Tamanho em pontos já com o teto de largura aplicado.
        var size: NSSize
        /// Quanto a fórmula desce abaixo da linha de base do texto.
        var descent: CGFloat
    }

    /// Cache por (fonte, tamanho, display, cor): reler o arquivo ou trocar
    /// o tamanho da fonte não redesenha as mesmas fórmulas. Teto pequeno —
    /// documento com centenas de fórmulas não segura tudo na memória.
    private static let cache: NSCache<NSString, CachedFormula> = {
        let cache = NSCache<NSString, CachedFormula>()
        cache.countLimit = 400
        return cache
    }()

    private final class CachedFormula {
        let rendered: Rendered
        init(_ rendered: Rendered) { self.rendered = rendered }
    }

    /// `nil` quando o parser recusa a fórmula (fora do subconjunto): quem
    /// chama mostra o texto original.
    static func render(source: String, display: Bool, fontSize: CGFloat,
                       color: NSColor, maxWidth: CGFloat) -> Rendered? {
        let key = "\(display)|\(fontSize)|\(maxWidth)|\(color)|\(source)"
            as NSString
        if let cached = cache.object(forKey: key) {
            return cached.rendered
        }
        guard let node = LaTeXParser.parse(source) else { return nil }
        let layout = MathLayout(fontSize: fontSize, display: display)
        let box = layout.box(for: node, size: fontSize,
                             style: .variable, display: display)
        var width = max(box.width, 1)
        var height = max(box.ascent + box.descent, 1)
        var descent = box.descent
        var scale: CGFloat = 1
        if width > maxWidth {
            // Fórmula larga demais para a coluna: encolhe proporcional em
            // vez de estourar a janela (o tooltip guarda o original).
            scale = maxWidth / width
            width = maxWidth
            height *= scale
            descent *= scale
        }
        let capturedBox = box
        let capturedScale = scale
        let image = NSImage(size: NSSize(width: width, height: height),
                            flipped: false) { _ in
            // A cor dinâmica (labelColor) resolve na hora de desenhar:
            // modo claro/escuro acompanha sem redesenhar o documento.
            color.set()
            let transform = NSAffineTransform()
            transform.scale(by: capturedScale)
            transform.concat()
            capturedBox.draw(NSPoint(x: 0, y: capturedBox.descent))
            return true
        }
        let rendered = Rendered(image: image,
                                size: NSSize(width: width, height: height),
                                descent: descent)
        cache.setObject(CachedFormula(rendered), forKey: key)
        return rendered
    }
}

// MARK: - Caixas medidas

/// Caixa de um pedaço da fórmula: largura e quanto sobe/desce da linha de
/// base. `draw` recebe o ponto da linha de base (canto esquerdo).
private struct MathBox {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    var draw: (NSPoint) -> Void

    static func empty(width: CGFloat = 0) -> MathBox {
        MathBox(width: width, ascent: 0, descent: 0) { _ in }
    }
}

private struct MathLayout {
    let fontSize: CGFloat
    let display: Bool

    private func font(size: CGFloat, style: MathTextStyle) -> NSFont {
        switch style {
        case .typewriter:
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .bold:
            return serifFont(size: size, bold: true, italic: false)
        case .variable, .italicText:
            return serifFont(size: size, bold: false, italic: true)
        case .upright:
            return serifFont(size: size, bold: false, italic: false)
        }
    }

    /// Serifada do sistema (parecida com a do LaTeX) sem depender de uma
    /// fonte específica estar instalada.
    private func serifFont(size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: size,
                                     weight: bold ? .bold : .regular)
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) {
            descriptor = serif
        }
        var traits = descriptor.symbolicTraits
        if italic { traits.insert(.italic) }
        if bold { traits.insert(.bold) }
        descriptor = descriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private func textBox(_ text: String, size: CGFloat,
                         style: MathTextStyle) -> MathBox {
        let font = font(size: size, style: style)
        let attributed = NSAttributedString(
            string: text, attributes: [.font: font])
        let measured = attributed.size()
        return MathBox(
            width: measured.width,
            ascent: font.ascender,
            descent: -font.descender
        ) { origin in
            // draw(at:) desenha com a origem no canto inferior esquerdo
            // da caixa do texto; a linha de base fica `descender` acima.
            attributed.draw(at: NSPoint(x: origin.x,
                                        y: origin.y + font.descender))
        }
    }

    func box(for node: MathNode, size: CGFloat, style: MathTextStyle,
             display: Bool) -> MathBox {
        switch node {
        case .row(let children):
            return rowBox(children, size: size, style: style,
                          display: display)
        case .text(let text, let textStyle):
            return textBox(text, size: size,
                           style: style == .variable ? textStyle : style)
        case .symbol(let glyph, _):
            return textBox(glyph, size: size,
                           style: style == .variable ? .upright : style)
        case .space(let em):
            return .empty(width: CGFloat(em) * size)
        case .styled(let styledStyle, let content):
            return box(for: content, size: size, style: styledStyle,
                       display: display)
        case .fraction(let numerator, let denominator, let rule):
            return fractionBox(numerator: numerator,
                               denominator: denominator, rule: rule,
                               size: size, style: style, display: display)
        case .root(let index, let radicand):
            return rootBox(index: index, radicand: radicand, size: size,
                           style: style, display: display)
        case .scripts(let base, let sub, let sup):
            return scriptsBox(base: base, sub: sub, sup: sup, size: size,
                              style: style, display: display)
        case .bigOperator(let symbol, let lower, let upper, let limits):
            return bigOperatorBox(symbol: symbol, lower: lower,
                                  upper: upper, limits: limits, size: size,
                                  style: style, display: display)
        case .delimited(let left, let right, let content):
            let inner = box(for: content, size: size, style: style,
                            display: display)
            return delimitedBox(left: left, right: right, content: inner,
                                size: size)
        case .matrix(let kind, let rows):
            return matrixBox(kind: kind, rows: rows, size: size,
                             style: style, display: display)
        case .accent(let kind, let base):
            return accentBox(kind: kind, base: base, size: size,
                             style: style, display: display)
        }
    }

    /// Sequência horizontal com o respiro dos operadores: relação ganha
    /// mais espaço, binário menos, vírgula só depois. No começo da linha
    /// ou depois de abertura, `−` é sinal, não operação: sem respiro.
    private func rowBox(_ children: [MathNode], size: CGFloat,
                        style: MathTextStyle, display: Bool) -> MathBox {
        var boxes: [MathBox] = []
        var previousKind: MathSymbolKind?
        for child in children {
            if case .symbol(_, let kind) = child,
               kind == .binary || kind == .relation,
               let previous = previousKind,
               previous != .opening, previous != .binary,
               previous != .relation {
                boxes.append(.empty(width: size
                                    * (kind == .relation ? 0.28 : 0.22)))
            }
            boxes.append(box(for: child, size: size, style: style,
                             display: display))
            if case .symbol(_, let kind) = child {
                previousKind = kind
                if kind == .binary || kind == .relation
                    || kind == .punctuation {
                    boxes.append(.empty(width: size
                                        * (kind == .relation ? 0.28
                                           : kind == .binary ? 0.22 : 0.16)))
                }
            } else {
                previousKind = .ordinary
            }
        }
        // Respiro no fim da linha não conta.
        while let last = boxes.last, last.width > 0, last.ascent == 0,
              last.descent == 0, boxes.count > 1 {
            boxes.removeLast()
        }
        let width = boxes.reduce(0) { $0 + $1.width }
        let ascent = boxes.map(\.ascent).max() ?? 0
        let descent = boxes.map(\.descent).max() ?? 0
        return MathBox(width: width, ascent: ascent, descent: descent) { origin in
            var x = origin.x
            for box in boxes {
                box.draw(NSPoint(x: x, y: origin.y))
                x += box.width
            }
        }
    }

    private func fractionBox(numerator: MathNode, denominator: MathNode,
                             rule: Bool, size: CGFloat,
                             style: MathTextStyle,
                             display: Bool) -> MathBox {
        // No meio do texto a fração encolhe um pouco (textstyle); em bloco
        // fica no tamanho cheio (displaystyle).
        let partSize = display ? size : size * 0.88
        let top = box(for: numerator, size: partSize, style: style,
                      display: false)
        let bottom = box(for: denominator, size: partSize, style: style,
                         display: false)
        let padding = size * 0.28
        let width = max(top.width, bottom.width) + padding * 2
        let axis = size * 0.25  // altura do traço sobre a linha de base
        let gap = size * 0.16
        let topBaseline = axis + gap + top.descent
        let bottomBaseline = axis - gap - bottom.ascent
        let ascent = topBaseline + top.ascent
        let descent = -(bottomBaseline - bottom.descent)
        return MathBox(width: width, ascent: ascent,
                       descent: max(descent, 0)) { origin in
            top.draw(NSPoint(x: origin.x + (width - top.width) / 2,
                             y: origin.y + topBaseline))
            bottom.draw(NSPoint(x: origin.x + (width - bottom.width) / 2,
                                y: origin.y + bottomBaseline))
            if rule {
                let path = NSBezierPath()
                path.lineWidth = max(0.7, size * 0.045)
                path.move(to: NSPoint(x: origin.x + size * 0.06,
                                      y: origin.y + axis))
                path.line(to: NSPoint(x: origin.x + width - size * 0.06,
                                      y: origin.y + axis))
                path.stroke()
            }
        }
    }

    private func rootBox(index: MathNode?, radicand: MathNode,
                         size: CGFloat, style: MathTextStyle,
                         display: Bool) -> MathBox {
        let inner = box(for: radicand, size: size, style: style,
                        display: display)
        let indexBox = index.map {
            box(for: $0, size: size * 0.62, style: style, display: false)
        }
        let signWidth = size * 0.62
        let indexWidth = indexBox.map { max($0.width - size * 0.18, 0) } ?? 0
        let topGap = size * 0.22
        let width = indexWidth + signWidth + inner.width + size * 0.14
        let ascent = inner.ascent + topGap
        let descent = inner.descent
        return MathBox(width: width, ascent: ascent, descent: descent) { origin in
            let contentX = origin.x + indexWidth + signWidth
            inner.draw(NSPoint(x: contentX, y: origin.y))
            // Sinal de raiz desenhado: gancho, diagonal e vínculo sobre o
            // radicando — acompanha qualquer altura de conteúdo.
            let top = origin.y + ascent - size * 0.04
            let bottom = origin.y - descent
            let path = NSBezierPath()
            path.lineWidth = max(0.8, size * 0.055)
            path.lineJoinStyle = .miter
            let hookX = origin.x + indexWidth
            path.move(to: NSPoint(x: hookX, y: origin.y + size * 0.18))
            path.line(to: NSPoint(x: hookX + signWidth * 0.34,
                                  y: origin.y + size * 0.18))
            path.line(to: NSPoint(x: hookX + signWidth * 0.58, y: bottom))
            path.line(to: NSPoint(x: contentX - size * 0.04, y: top))
            path.line(to: NSPoint(x: origin.x + width - size * 0.03, y: top))
            path.stroke()
            if let indexBox {
                indexBox.draw(NSPoint(
                    x: origin.x,
                    y: origin.y + ascent * 0.52))
            }
        }
    }

    private func scriptsBox(base: MathNode, sub: MathNode?, sup: MathNode?,
                            size: CGFloat, style: MathTextStyle,
                            display: Bool) -> MathBox {
        let baseBox = box(for: base, size: size, style: style,
                          display: display)
        let scriptSize = max(size * 0.7, 7)
        let supBox = sup.map {
            box(for: $0, size: scriptSize, style: style, display: false)
        }
        let subBox = sub.map {
            box(for: $0, size: scriptSize, style: style, display: false)
        }
        let scriptWidth = max(supBox?.width ?? 0, subBox?.width ?? 0)
        let width = baseBox.width + scriptWidth + size * 0.04
        let supBaseline = size * 0.48
        let subBaseline = -size * 0.24
        let ascent = max(baseBox.ascent,
                         supBox.map { supBaseline + $0.ascent } ?? 0)
        let descent = max(baseBox.descent,
                          subBox.map { -subBaseline + $0.descent } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: descent) { origin in
            baseBox.draw(origin)
            let scriptX = origin.x + baseBox.width + size * 0.04
            supBox?.draw(NSPoint(x: scriptX, y: origin.y + supBaseline))
            subBox?.draw(NSPoint(x: scriptX, y: origin.y + subBaseline))
        }
    }

    private func bigOperatorBox(symbol: String, lower: MathNode?,
                                upper: MathNode?, limits: Bool,
                                size: CGFloat, style: MathTextStyle,
                                display: Bool) -> MathBox {
        let isFunctionName = symbol.count > 1
        let symbolSize = isFunctionName ? size
            : size * (display ? 1.55 : 1.18)
        let symbolBox = textBox(symbol, size: symbolSize, style: .upright)
        let scriptSize = max(size * 0.68, 7)
        let lowerBox = lower.map {
            box(for: $0, size: scriptSize, style: style, display: false)
        }
        let upperBox = upper.map {
            box(for: $0, size: scriptSize, style: style, display: false)
        }

        if limits, display, lowerBox != nil || upperBox != nil {
            // Limites em cima/embaixo, centrados no símbolo.
            let width = max(symbolBox.width, lowerBox?.width ?? 0,
                            upperBox?.width ?? 0) + size * 0.12
            let gap = size * 0.1
            let upperBaseline = symbolBox.ascent + gap
                + (upperBox?.descent ?? 0)
            let lowerBaseline = -(symbolBox.descent + gap
                                  + (lowerBox?.ascent ?? 0))
            let ascent = upperBox.map { upperBaseline + $0.ascent }
                ?? symbolBox.ascent
            let descent = lowerBox.map { -lowerBaseline + $0.descent }
                ?? symbolBox.descent
            return MathBox(width: width, ascent: ascent,
                           descent: descent) { origin in
                symbolBox.draw(NSPoint(
                    x: origin.x + (width - symbolBox.width) / 2,
                    y: origin.y))
                if let upperBox {
                    upperBox.draw(NSPoint(
                        x: origin.x + (width - upperBox.width) / 2,
                        y: origin.y + upperBaseline))
                }
                if let lowerBox {
                    lowerBox.draw(NSPoint(
                        x: origin.x + (width - lowerBox.width) / 2,
                        y: origin.y + lowerBaseline))
                }
            }
        }

        // Inline (ou integral): limites viram sub/sobre ao lado.
        let scriptWidth = max(lowerBox?.width ?? 0, upperBox?.width ?? 0)
        let width = symbolBox.width
            + (scriptWidth > 0 ? scriptWidth + size * 0.05 : 0)
        let supBaseline = size * 0.5
        let subBaseline = -size * 0.26
        let ascent = max(symbolBox.ascent,
                         upperBox.map { supBaseline + $0.ascent } ?? 0)
        let descent = max(symbolBox.descent,
                          lowerBox.map { -subBaseline + $0.descent } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: descent) { origin in
            symbolBox.draw(origin)
            let scriptX = origin.x + symbolBox.width + size * 0.05
            upperBox?.draw(NSPoint(x: scriptX, y: origin.y + supBaseline))
            lowerBox?.draw(NSPoint(x: scriptX, y: origin.y + subBaseline))
        }
    }

    /// Delimitadores que crescem com o conteúdo (glifo em fonte maior,
    /// centrado no eixo matemático).
    private func delimitedBox(left: String?, right: String?,
                              content: MathBox, size: CGFloat) -> MathBox {
        let axis = size * 0.25
        let needed = max(content.ascent - axis, content.descent + axis)
        let delimiterSize = min(max(size, needed * 1.55), size * 3.4)
        let leftBox = left.map {
            textBox($0, size: delimiterSize, style: .upright)
        }
        let rightBox = right.map {
            textBox($0, size: delimiterSize, style: .upright)
        }
        // Glifo grande desce/sobe demais da base: recentra no eixo.
        func shift(_ box: MathBox) -> CGFloat {
            let glyphCenter = (box.ascent - box.descent) / 2
            return axis - glyphCenter
        }
        let leftShift = leftBox.map(shift) ?? 0
        let rightShift = rightBox.map(shift) ?? 0
        let width = (leftBox?.width ?? 0) + content.width
            + (rightBox?.width ?? 0)
        let ascent = max(content.ascent,
                         leftBox.map { $0.ascent + leftShift } ?? 0,
                         rightBox.map { $0.ascent + rightShift } ?? 0)
        let descent = max(content.descent,
                          leftBox.map { $0.descent - leftShift } ?? 0,
                          rightBox.map { $0.descent - rightShift } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: descent) { origin in
            var x = origin.x
            if let leftBox {
                leftBox.draw(NSPoint(x: x, y: origin.y + leftShift))
                x += leftBox.width
            }
            content.draw(NSPoint(x: x, y: origin.y))
            x += content.width
            if let rightBox {
                rightBox.draw(NSPoint(x: x, y: origin.y + rightShift))
            }
        }
    }

    private func matrixBox(kind: MathMatrixKind, rows: [[MathNode]],
                           size: CGFloat, style: MathTextStyle,
                           display: Bool) -> MathBox {
        let cellSize = display ? size : size * 0.94
        let cellBoxes: [[MathBox]] = rows.map { row in
            row.map { box(for: $0, size: cellSize, style: style,
                          display: false) }
        }
        let columns = cellBoxes.map(\.count).max() ?? 0
        var columnWidths = [CGFloat](repeating: 0, count: columns)
        for row in cellBoxes {
            for (column, cell) in row.enumerated() {
                columnWidths[column] = max(columnWidths[column], cell.width)
            }
        }
        let columnGap = size * 0.85
        let rowGap = size * 0.42
        let rowHeights = cellBoxes.map { row in
            (row.map(\.ascent).max() ?? 0) + (row.map(\.descent).max() ?? 0)
        }
        let gridWidth = columnWidths.reduce(0, +)
            + columnGap * CGFloat(max(columns - 1, 0))
        let gridHeight = rowHeights.reduce(0, +)
            + rowGap * CGFloat(max(rows.count - 1, 0))
        let axis = size * 0.25
        let grid = MathBox(
            width: gridWidth,
            ascent: gridHeight / 2 + axis,
            descent: gridHeight / 2 - axis
        ) { origin in
            var top = origin.y + gridHeight / 2 + axis
            for (rowIndex, row) in cellBoxes.enumerated() {
                let rowAscent = row.map(\.ascent).max() ?? 0
                let baseline = top - rowAscent
                var x = origin.x
                for (column, cell) in row.enumerated() {
                    let cellX = kind == .cases
                        ? x
                        : x + (columnWidths[column] - cell.width) / 2
                    cell.draw(NSPoint(x: cellX, y: baseline))
                    x += columnWidths[column] + columnGap
                }
                top -= rowHeights[rowIndex] + rowGap
            }
        }
        switch kind {
        case .plain:
            return grid
        case .parentheses:
            return delimitedBox(left: "(", right: ")", content: grid,
                                size: size)
        case .brackets:
            return delimitedBox(left: "[", right: "]", content: grid,
                                size: size)
        case .braces:
            return delimitedBox(left: "{", right: "}", content: grid,
                                size: size)
        case .bars:
            return delimitedBox(left: "|", right: "|", content: grid,
                                size: size)
        case .doubleBars:
            return delimitedBox(left: "‖", right: "‖", content: grid,
                                size: size)
        case .cases:
            return delimitedBox(left: "{", right: nil, content: grid,
                                size: size)
        }
    }

    private func accentBox(kind: MathAccentKind, base: MathNode,
                           size: CGFloat, style: MathTextStyle,
                           display: Bool) -> MathBox {
        let baseBox = box(for: base, size: size, style: style,
                          display: display)
        let gap = size * 0.1
        switch kind {
        case .underline, .underBrace:
            let extra = size * 0.34
            return MathBox(width: baseBox.width, ascent: baseBox.ascent,
                           descent: baseBox.descent + extra) { origin in
                baseBox.draw(origin)
                let y = origin.y - baseBox.descent - gap
                if kind == .underline {
                    let path = NSBezierPath()
                    path.lineWidth = max(0.7, size * 0.045)
                    path.move(to: NSPoint(x: origin.x, y: y))
                    path.line(to: NSPoint(x: origin.x + baseBox.width, y: y))
                    path.stroke()
                } else {
                    let brace = self.textBox("⏟", size: size,
                                             style: .upright)
                    brace.draw(NSPoint(
                        x: origin.x + (baseBox.width - brace.width) / 2,
                        y: y - brace.ascent))
                }
            }
        case .boxed:
            let padding = size * 0.22
            let width = baseBox.width + padding * 2
            let ascent = baseBox.ascent + padding
            let descent = baseBox.descent + padding
            return MathBox(width: width, ascent: ascent,
                           descent: descent) { origin in
                baseBox.draw(NSPoint(x: origin.x + padding, y: origin.y))
                let rect = NSRect(x: origin.x,
                                  y: origin.y - descent,
                                  width: width,
                                  height: ascent + descent)
                let path = NSBezierPath(rect: rect)
                path.lineWidth = max(0.7, size * 0.045)
                path.stroke()
            }
        default:
            let extra = size * 0.42
            return MathBox(width: baseBox.width,
                           ascent: baseBox.ascent + extra,
                           descent: baseBox.descent) { origin in
                baseBox.draw(origin)
                let topY = origin.y + baseBox.ascent + gap
                switch kind {
                case .vector:
                    let path = NSBezierPath()
                    path.lineWidth = max(0.8, size * 0.05)
                    let startX = origin.x + size * 0.04
                    let endX = origin.x + baseBox.width - size * 0.02
                    let y = topY + size * 0.12
                    path.move(to: NSPoint(x: startX, y: y))
                    path.line(to: NSPoint(x: endX, y: y))
                    path.move(to: NSPoint(x: endX - size * 0.22,
                                          y: y + size * 0.13))
                    path.line(to: NSPoint(x: endX, y: y))
                    path.line(to: NSPoint(x: endX - size * 0.22,
                                          y: y - size * 0.13))
                    path.stroke()
                case .bar, .overline:
                    let path = NSBezierPath()
                    path.lineWidth = max(0.7, size * 0.045)
                    path.move(to: NSPoint(x: origin.x, y: topY + size * 0.1))
                    path.line(to: NSPoint(x: origin.x + baseBox.width,
                                          y: topY + size * 0.1))
                    path.stroke()
                case .overBrace:
                    let brace = self.textBox("⏞", size: size,
                                             style: .upright)
                    brace.draw(NSPoint(
                        x: origin.x + (baseBox.width - brace.width) / 2,
                        y: topY))
                default:
                    let glyph: String
                    switch kind {
                    case .hat, .wideHat: glyph = "^"
                    case .tilde, .wideTilde: glyph = "~"
                    case .dot: glyph = "˙"
                    case .doubleDot: glyph = "¨"
                    case .acute: glyph = "´"
                    case .grave: glyph = "`"
                    case .breve: glyph = "˘"
                    case .check: glyph = "ˇ"
                    case .ring: glyph = "˚"
                    default: glyph = ""
                    }
                    let mark = self.textBox(glyph, size: size * 0.9,
                                            style: .upright)
                    mark.draw(NSPoint(
                        x: origin.x + (baseBox.width - mark.width) / 2,
                        y: topY))
                }
            }
        }
    }
}
