import SwiftUI
import AppKit

/// Identidade visual do EstudaPDF (v2.1): laranja como cor de destaque,
/// cartões claros arredondados com sombra leve e barras de progresso finas.
/// Só camada visual — nenhum comportamento depende daqui.
enum Theme {
    /// Laranja principal do app (mockup aprovado pelo Sandro).
    static let orange = Color(red: 0.96, green: 0.44, blue: 0.07)
    /// Âmbar para o fim do gradiente das barras de progresso.
    static let amber = Color(red: 1.0, green: 0.62, blue: 0.16)
    /// Laranja mais escuro para fundos com texto branco pequeno (contraste).
    static let orangeDark = Color(red: 0.72, green: 0.27, blue: 0.01)

    static var orangeGradient: LinearGradient {
        LinearGradient(colors: [amber, orange],
                       startPoint: .leading, endPoint: .trailing)
    }

    /// Fundo de cartão: branco no modo claro, cinza escuro no escuro.
    static var cardBackground: Color {
        Color(nsColor: .controlBackgroundColor)
    }

    /// Cor estável derivada do título, para o selo do livro na barra lateral
    /// e para a capa provisória enquanto a miniatura do PDF não chega.
    static func bookColor(for title: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.49, green: 0.23, blue: 0.93),  // violeta
            Color(red: 0.75, green: 0.27, blue: 0.07),  // laranja queimado
            Color(red: 0.10, green: 0.35, blue: 0.85),  // azul
            Color(red: 0.04, green: 0.47, blue: 0.38),  // verde-azulado
            Color(red: 0.80, green: 0.20, blue: 0.45),  // rosa
            Color(red: 0.62, green: 0.45, blue: 0.02),  // mostarda
            Color(red: 0.16, green: 0.47, blue: 0.16),  // verde
            Color(red: 0.15, green: 0.45, blue: 0.70),  // azul-petróleo
        ]
        let seed = title.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[seed % palette.count]
    }
}

/// Barra de progresso fina e arredondada, no estilo do mockup.
struct ThinProgressBar: View {
    /// Fração concluída, 0...1 (valores fora disso são limitados).
    let fraction: Double
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(Theme.orangeGradient)
                    .frame(width: geometry.size.width * clampedFraction)
            }
        }
        .frame(height: height)
    }

    private var clampedFraction: CGFloat {
        guard fraction.isFinite else { return 0 }
        return CGFloat(min(1, max(0, fraction)))
    }
}

extension View {
    /// Cartão arredondado com borda sutil e sombra leve, claro e escuro.
    func estudaCard(cornerRadius: CGFloat = 16) -> some View {
        self
            .background(Theme.cardBackground,
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
    }
}
