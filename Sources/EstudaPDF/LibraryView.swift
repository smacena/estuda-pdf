import SwiftUI
import AppKit

/// Ordenações da grade de livros (só apresentação; nada é gravado).
private enum LibrarySort: String, CaseIterable, Identifiable {
    case recent = "Recentes"
    case progress = "Progresso"
    case title = "Título"

    var id: String { rawValue }
}

struct LibraryView: View {
    @EnvironmentObject var store: LibraryStore
    let onOpen: (UUID) -> Void
    let onImport: () -> Void

    @State private var bookToRemove: Book?
    @State private var searchText = ""
    @State private var sort: LibrarySort = .recent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                dashboard
                if store.books.isEmpty {
                    emptyState
                } else if visibleBooks.isEmpty {
                    noResultsState
                } else {
                    bookGrid
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Remover da biblioteca?",
                            isPresented: Binding(get: { bookToRemove != nil },
                                                 set: { if !$0 { bookToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remover", role: .destructive) {
                if let bookToRemove {
                    store.removeBook(id: bookToRemove.id)
                }
                bookToRemove = nil
            }
            Button("Cancelar", role: .cancel) { bookToRemove = nil }
        } message: {
            Text("O progresso, os marcadores e as notas de \"\(bookToRemove?.title ?? "")\" serão apagados. O arquivo PDF continua no disco.")
        }
    }

    // MARK: - Busca e ordenação (locais, sem mudar o modelo)

    private var visibleBooks: [Book] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let filtered: [Book]
        if query.isEmpty {
            filtered = store.books
        } else {
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            filtered = store.books.filter {
                $0.title.range(of: query, options: options) != nil
                    || $0.fileName.range(of: query, options: options) != nil
            }
        }
        switch sort {
        case .recent:
            // store.books já vem ordenado por abertura/adição mais recente.
            return filtered
        case .progress:
            return filtered.sorted {
                if $0.studiedProgress != $1.studiedProgress {
                    return $0.studiedProgress > $1.studiedProgress
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .title:
            return filtered.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sua biblioteca")
                    .font(.system(size: 32, weight: .bold))
                Text("Continue de onde parou e acompanhe seu estudo.")
                    .foregroundStyle(.secondary)
            }
            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar na biblioteca", text: $searchText)
                    .textFieldStyle(.plain)
                    .frame(width: 130)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1))

            Picker("Ordenar", selection: $sort) {
                ForEach(LibrarySort.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 122)
            .help("Ordenar os livros da grade")

            Button {
                onImport()
            } label: {
                Label("Importar PDF", systemImage: "plus")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // MARK: - Cartões de estatísticas

    private var dashboard: some View {
        let today = store.todayActivity
        let settings = store.data.settings
        let streak = store.streak

        return HStack(spacing: 14) {
            StatCard(
                icon: "doc.text.fill",
                color: Theme.orange,
                title: "Páginas hoje",
                value: "\(today.pages)",
                suffix: "/ \(settings.dailyPageGoal)",
                progress: StudyLogic.progress(numerator: today.pages,
                                              denominator: settings.dailyPageGoal)
            )
            StatCard(
                icon: "clock.fill",
                color: .blue,
                title: "Minutos hoje",
                value: "\(today.minutes)",
                suffix: "/ \(settings.dailyMinuteGoal)",
                progress: StudyLogic.progress(numerator: today.minutes,
                                              denominator: settings.dailyMinuteGoal)
            )
            StatCard(
                icon: "flame.fill",
                color: Theme.orange,
                title: "Sequência",
                value: "\(streak)",
                suffix: streak == 1 ? "dia" : "dias",
                progress: nil,
                filledDots: min(streak, 7)
            )
            StatCard(
                icon: "arrow.triangle.2.circlepath",
                color: .green,
                title: "Revisões hoje",
                value: "\(today.reviews)",
                suffix: nil,
                progress: nil,
                detail: store.dueFlashcardCount > 0
                    ? "\(store.dueFlashcardCount) para revisar"
                    : "Tudo em dia"
            )
        }
    }

    // MARK: - Grade de livros

    private var bookGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Meus cursos")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(store.totalStudiedPages) páginas estudadas no total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16)],
                      spacing: 16) {
                ForEach(visibleBooks) { book in
                    BookCard(book: book) {
                        onOpen(book.id)
                    }
                    .contextMenu {
                        Button("Abrir") { onOpen(book.id) }
                        Divider()
                        Button("Remover da biblioteca", role: .destructive) {
                            bookToRemove = book
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 44))
                .foregroundStyle(Theme.orange)
            Text("Nenhum PDF por aqui ainda")
                .font(.title3.weight(.semibold))
            Text("Adicione os PDFs dos seus cursos para começar a estudar.\nVocê pode selecionar vários de uma vez.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Adicionar PDFs") {
                onImport()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var noResultsState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("Nenhum livro bate com \"\(searchText)\".")
                .font(.headline)
            Button("Limpar busca") {
                searchText = ""
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50)
    }
}

// MARK: - Cartão de estatística

private struct StatCard: View {
    let icon: String
    let color: Color
    let title: String
    let value: String
    let suffix: String?
    let progress: Double?
    var filledDots: Int? = nil
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 46, height: 46)
                    .background(color.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(value)
                            .font(.system(size: 28, weight: .bold).monospacedDigit())
                        if let suffix {
                            Text(suffix)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if let progress {
                ThinProgressBar(fraction: progress)
                    .frame(height: 14)
            } else if let filledDots {
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { index in
                        Circle()
                            .fill(index < filledDots
                                  ? Theme.orange
                                  : Color.secondary.opacity(0.25))
                            .frame(width: 8, height: 8)
                    }
                }
                .frame(height: 14, alignment: .leading)
            } else if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 14, alignment: .leading)
            } else {
                Spacer().frame(height: 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .estudaCard()
    }
}

// MARK: - Cartão horizontal do livro

private struct BookCard: View {
    @EnvironmentObject var store: LibraryStore
    let book: Book
    let onOpen: () -> Void

    @State private var coverImage: NSImage?
    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 16) {
                cover

                VStack(alignment: .leading, spacing: 5) {
                    Text(book.title)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("PDF • \(book.totalPages) páginas")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(Theme.orange)
                            .frame(width: 6, height: 6)
                        Text(book.lastPage > 0
                             ? "Continuar na página \(book.lastPage + 1)"
                             : "Começar a estudar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    ThinProgressBar(fraction: book.studiedProgress)

                    HStack(alignment: .center, spacing: 8) {
                        Text("\(Int(book.studiedProgress * 100))%")
                            .font(.callout.weight(.semibold).monospacedDigit())
                        Text("\(book.studiedPages.count) de \(book.totalPages) páginas")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: book.lastPage > 0 ? "play.fill" : "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.orange)
                            .frame(width: 32, height: 32)
                            .background(Theme.orange.opacity(0.14), in: Circle())
                            .overlay(Circle().stroke(Theme.orange.opacity(0.45),
                                                     lineWidth: 1))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 164, alignment: .leading)
            .estudaCard(cornerRadius: 18)
            .scaleEffect(isHovering ? 1.012 : 1)
            .animation(.easeOut(duration: 0.15), value: isHovering)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Abrir \(book.title)")
        .task(id: "\(book.id.uuidString)-\(book.path)") {
            // Capa gerada fora da main thread para a biblioteca não travar ao abrir.
            guard let url = store.resolveURL(for: book) else {
                coverImage = nil
                return
            }
            let image = await Task.detached(priority: .utility) {
                LibraryStore.makeThumbnail(url: url)
            }.value
            if !Task.isCancelled {
                coverImage = image
            }
        }
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.bookColor(for: book.title).opacity(0.85))
            if let thumbnail = coverImage {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 30))
                    Text(String(book.title.prefix(1)).uppercased())
                        .font(.title3.weight(.bold))
                }
                .foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(width: 96, height: 132)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 3)
    }
}
