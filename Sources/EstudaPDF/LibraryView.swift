import SwiftUI
import AppKit

struct LibraryView: View {
    @EnvironmentObject var store: LibraryStore
    let onOpen: (UUID) -> Void
    let onImport: () -> Void

    @State private var bookToRemove: Book?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                dashboard
                if store.books.isEmpty {
                    emptyState
                } else {
                    bookGrid
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sua biblioteca")
                    .font(.largeTitle.weight(.bold))
                Text("Continue de onde parou e acompanhe seu estudo.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                onImport()
            } label: {
                Label("Adicionar PDFs", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var dashboard: some View {
        let today = store.todayActivity
        let settings = store.data.settings
        let streak = store.streak

        return HStack(spacing: 14) {
            StatCard(
                icon: "doc.text",
                title: "Páginas hoje",
                value: "\(today.pages) de \(settings.dailyPageGoal)",
                progress: StudyLogic.progress(numerator: today.pages,
                                              denominator: settings.dailyPageGoal)
            )
            StatCard(
                icon: "clock",
                title: "Minutos hoje",
                value: "\(today.minutes) de \(settings.dailyMinuteGoal)",
                progress: StudyLogic.progress(numerator: today.minutes,
                                              denominator: settings.dailyMinuteGoal)
            )
            StatCard(
                icon: "rectangle.on.rectangle",
                title: "Revisões hoje",
                value: "\(today.reviews)",
                progress: nil
            )
            StatCard(
                icon: "flame",
                title: "Sequência",
                value: streak == 1 ? "1 dia" : "\(streak) dias",
                progress: nil
            )
            StatCard(
                icon: "checkmark.circle",
                title: "Páginas estudadas",
                value: "\(store.totalStudiedPages)",
                progress: nil
            )
        }
    }

    private var bookGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 18)], spacing: 18) {
            ForEach(store.books) { book in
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

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Nenhum PDF por aqui ainda")
                .font(.title3.weight(.semibold))
            Text("Adicione os PDFs dos seus cursos para começar a estudar.\nVocê pode selecionar vários de uma vez.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Adicionar PDFs") {
                onImport()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

private struct StatCard: View {
    let icon: String
    let title: String
    let value: String
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
            if let progress {
                ProgressView(value: progress)
            } else {
                Spacer().frame(height: 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct BookCard: View {
    @EnvironmentObject var store: LibraryStore
    let book: Book
    let onOpen: () -> Void

    @State private var coverImage: NSImage?

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                cover
                Text(book.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ProgressView(value: book.studiedProgress)

                HStack {
                    Text("\(Int(book.studiedProgress * 100))% estudado")
                    Spacer()
                    Text("\(book.totalPages) páginas")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Text(book.lastPage > 0
                     ? "Continuar na página \(book.lastPage + 1)"
                     : "Começar a estudar")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
            if let thumbnail = coverImage {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 190)
        .frame(maxWidth: .infinity)
    }
}
