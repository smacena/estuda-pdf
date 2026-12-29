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

/// Bloco cinza da tela esqueleto: tem a forma do conteúdo que está vindo
/// (linha de texto, título, capa), em vez de uma rodinha genérica. Pulsa
/// de leve para mostrar que está trabalhando, sem distrair da leitura.
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 14
    var cornerRadius: CGFloat = 5

    @State private var pulsing = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.secondary.opacity(pulsing ? 0.16 : 0.28))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(
                    autoreverses: true)) {
                    pulsing = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Esqueleto do leitor enquanto o documento abre: página com título e
/// linhas, na forma do que vai aparecer, com a etapa escrita embaixo
/// (mostrar o trabalho, não só girar).
struct ReaderSkeletonView: View {
    let caption: String

    var body: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                SkeletonBlock(width: 280, height: 26, cornerRadius: 7)
                SkeletonBlock(width: 180, height: 16)
                Spacer().frame(height: 10)
                ForEach(0..<9, id: \.self) { line in
                    SkeletonBlock(width: line == 8 ? 240 : nil)
                }
                Spacer().frame(height: 6)
                SkeletonBlock(width: 220, height: 20, cornerRadius: 6)
                ForEach(0..<5, id: \.self) { line in
                    SkeletonBlock(width: line == 4 ? 300 : nil)
                }
            }
            .padding(36)
            .frame(maxWidth: 640, alignment: .leading)
            .estudaCard(cornerRadius: 10)

            Text(caption)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }
}

/// Esqueleto do índice enquanto o documento carrega: linhas na forma dos
/// itens do sumário.
struct OutlineSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<8, id: \.self) { row in
                HStack(spacing: 10) {
                    SkeletonBlock(width: row % 3 == 0 ? 150 : 110, height: 13)
                    Spacer()
                    SkeletonBlock(width: 24, height: 13)
                }
                .padding(.leading, CGFloat(row % 3) * 14)
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// Esqueleto de cartão de livro, mostrado na biblioteca durante a
/// importação: a grade já ganha a forma dos livros que estão entrando.
struct BookCardSkeletonView: View {
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            SkeletonBlock(width: 96, height: 132, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 10) {
                SkeletonBlock(width: 210, height: 18, cornerRadius: 6)
                SkeletonBlock(width: 130, height: 14)
                SkeletonBlock(width: 160, height: 12)
                Spacer(minLength: 8)
                SkeletonBlock(height: 6, cornerRadius: 3)
                SkeletonBlock(width: 90, height: 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .leading)
        .estudaCard(cornerRadius: 18)
        .accessibilityHidden(true)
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
