import SwiftUI
import AppKit

struct LibraryView: View {
    @EnvironmentObject var store: LibraryStore
    let onOpen: (UUID) -> Void
    let onImport: () -> Void

    @State private var bookToRemove: Book?
    @State private var bookToRename: Book?
    @State private var renameDraft = ""
    @State private var searchText = ""
    @State private var sort: LibrarySortOrder = .recent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                dashboard
                if store.data.books.isEmpty {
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
        .modifier(RemoveBookDialog(bookToRemove: $bookToRemove) { book in
            store.removeBook(id: book.id)
        })
        .sheet(item: $bookToRename) { book in
            VStack(alignment: .leading, spacing: 14) {
                Text("Renomear livro")
                    .font(.title3.weight(.bold))
                TextField("Título", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 360)
                    .onSubmit { saveRename(book) }
                HStack {
                    Spacer()
                    Button("Cancelar") { bookToRename = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Salvar") { saveRename(book) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(renameDraft.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
        }
    }

    private func saveRename(_ book: Book) {
        store.renameBook(id: book.id, title: renameDraft)
        bookToRename = nil
    }

    // MARK: - Busca e ordenação (locais, sem mudar o modelo)

    private var visibleBooks: [Book] {
        // Busca/ordenação são lógica pura em StudyLogic (testável sem UI).
        StudyLogic.visibleBooks(store.books, query: searchText, sort: sort)
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sua biblioteca")
                    .font(.system(size: 32, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("Continue de onde parou e acompanhe seu estudo.")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar na biblioteca", text: $searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 90, idealWidth: 130, maxWidth: 150)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Limpar busca")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1))

            Picker("Ordenar", selection: $sort) {
                ForEach(LibrarySortOrder.allCases) { option in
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
                Text("Meus livros")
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
                        Button("Renomear…") {
                            renameDraft = book.title
                            bookToRename = book
                        }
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
                .lineLimit(2)
                .multilineTextAlignment(.center)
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(value)
                            .font(.system(size: 28, weight: .bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                        if let suffix {
                            Text(suffix)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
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
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
    @State private var fileMissing = false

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

                    if fileMissing {
                        Label("Arquivo ausente", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange, in: Capsule())
                    }

                    HStack(spacing: 5) {
                        Circle()
                            .fill(Theme.orange)
                            .frame(width: 6, height: 6)
                        Text(book.lastPage > 0
                             ? "Continuar na página \(min(book.lastPage + 1, max(book.totalPages, 1)))"
                             : "Começar a estudar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    ThinProgressBar(fraction: book.studiedProgress)

                    HStack(alignment: .center, spacing: 8) {
                        Text("\(Int(book.studiedProgress * 100))%")
                            .font(.callout.weight(.semibold).monospacedDigit())
                        Text("\(book.visibleStudiedCount) de \(book.totalPages) páginas")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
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
            // Arquivo sumiu? Mostra o selo no cartão em vez de só descobrir
            // ao abrir. A checagem roda mesmo com a capa em cache.
            let resolved = store.resolveURL(for: book)
            fileMissing = resolved == nil
            // Cache primeiro: rolar/voltar não regera a capa; falha também
            // fica registrada para não tentar de novo a cada aparição.
            if let cached = store.cachedThumbnail(id: book.id) {
                coverImage = cached
                return
            }
            if store.thumbnailFailed(id: book.id) {
                coverImage = nil
                return
            }
            guard let url = resolved else {
                coverImage = nil
                return
            }
            let image = await Task.detached(priority: .utility) {
                LibraryStore.makeThumbnail(url: url)
            }.value
            if !Task.isCancelled {
                store.storeThumbnail(image, id: book.id)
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
