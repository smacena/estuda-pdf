import SwiftUI

/// Tela de flashcards: sessão de revisão espaçada + lista completa.
struct FlashcardsView: View {
    @EnvironmentObject var store: LibraryStore

    @State private var queue: [UUID] = []
    @State private var initialCount = 0
    @State private var completedIDs: Set<UUID> = []
    @State private var reviewedCount = 0
    @State private var revealed = false
    @State private var sessionStarted = false
    /// Snapshot para desfazer a última nota (cartão, fila e contadores).
    @State private var lastReview: LastReview?

    private struct LastReview {
        var previousCard: Flashcard
        var queueBefore: [UUID]
        var completedBefore: Set<UUID>
        var reviewedCountBefore: Int
        var dayKey: String
    }

    @State private var searchText = ""
    /// Com a busca focada, os atalhos de tecla única (Espaço/Return/1–4)
    /// e o ⌘Z da sessão ficam desligados: digitar na busca não pode
    /// revelar resposta, dar nota nem roubar o desfazer de texto.
    @FocusState private var searchFocused: Bool
    @State private var bookFilter = "all"
    @State private var showingNewCard = false
    @State private var editingCard: Flashcard?
    @State private var cardToDelete: Flashcard?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                header
                sessionSection
                Divider()
                listSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showingNewCard) {
            FlashcardEditorView(
                title: "Novo cartão",
                books: store.data.books,
                initialFront: "",
                initialBack: "",
                initialBookID: nil,
                initialPage: nil
            ) { front, back, bookID, page in
                store.addFlashcard(bookID: bookID, front: front, back: back, page: page)
            }
        }
        .sheet(item: $editingCard) { card in
            FlashcardEditorView(
                title: "Editar cartão",
                books: store.data.books,
                initialFront: card.front,
                initialBack: card.back,
                initialBookID: card.bookID,
                initialPage: card.page
            ) { front, back, bookID, page in
                store.updateFlashcard(id: card.id, front: front, back: back,
                                      bookID: bookID, page: page)
            }
        }
        .confirmationDialog("Excluir cartão?",
                            isPresented: Binding(get: { cardToDelete != nil },
                                                 set: { if !$0 { cardToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Excluir", role: .destructive) {
                if let cardToDelete {
                    if lastReview?.previousCard.id == cardToDelete.id {
                        lastReview = nil
                    }
                    store.deleteFlashcard(id: cardToDelete.id)
                    if queue.contains(cardToDelete.id) {
                        // Não expõe a resposta do próximo cartão da fila.
                        revealed = false
                        queue.removeAll { $0 == cardToDelete.id }
                        if queue.isEmpty && reviewedCount == 0 {
                            sessionStarted = false
                        }
                    }
                }
                cardToDelete = nil
            }
            Button("Cancelar", role: .cancel) { cardToDelete = nil }
        } message: {
            Text("O cartão e o histórico de revisão dele serão apagados.")
        }
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Flashcards")
                    .font(.largeTitle.weight(.bold))
                Text("\(store.dueFlashcardCount) para revisar hoje • \(store.todayActivity.reviews) revisões feitas hoje • \(store.data.flashcards.count) cartões no total")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showingNewCard = true
            } label: {
                Label("Novo cartão", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // MARK: - Sessão de revisão

    @ViewBuilder
    private var sessionSection: some View {
        if sessionStarted && queue.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.green)
                Text("Revisão concluída!")
                    .font(.title3.weight(.semibold))
                Text(reviewedCount == 1 ? "Você fez 1 revisão nesta sessão." : "Você fez \(reviewedCount) revisões nesta sessão.")
                    .foregroundStyle(.secondary)
                if store.dueFlashcardCount > 0 {
                    Button("Revisar os que venceram agora") {
                        startSession()
                    }
                    .buttonStyle(.borderedProminent)
                }
                undoButton
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 18)
            .estudaCard(cornerRadius: 18)
        } else if sessionStarted, let cardID = queue.first,
                  let card = store.flashcard(id: cardID) {
            reviewCard(card)
        } else if sessionStarted {
            // Cartão da fila foi excluído no meio da sessão.
            Button("Continuar") {
                advanceQueue()
            }
        } else if store.dueFlashcardCount > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text(store.dueFlashcardCount == 1 ? "Você tem 1 cartão vencendo hoje." : "Você tem \(store.dueFlashcardCount) cartões vencendo hoje.")
                    .font(.headline)
                Button {
                    startSession()
                } label: {
                    Label("Começar revisão", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .estudaCard(cornerRadius: 18)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nada para revisar agora.")
                    .font(.headline)
                Text(store.data.flashcards.isEmpty
                     ? "Crie um cartão aqui ou selecione um trecho num livro e use \"Criar flashcard\" no leitor."
                     : "Volte amanhã: os próximos cartões vencem nos próximos dias.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .estudaCard(cornerRadius: 18)
        }
    }

    private func reviewCard(_ card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Restam \(queue.count) • \(reviewedCount) \(reviewedCount == 1 ? "revisão feita" : "revisões feitas")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer()
                if let origin = originText(card) {
                    Text(origin)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                undoButton
                Button("Encerrar sessão") {
                    queue = []
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Encerra a sessão mantendo as notas já dadas")
            }
            if initialCount > 0 {
                ThinProgressBar(fraction: Double(completedIDs.count)
                                / Double(initialCount))
            }

            Text(card.front)
                .font(.title3.weight(.semibold))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if revealed {
                Divider()
                Text(card.back)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    ForEach(Array(ReviewGrade.allCases.enumerated()), id: \.offset) { index, grade in
                        Button {
                            gradeCard(card, grade: grade)
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(index + 1) · \(grade.label)")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(gradeTextColor(grade))
                                Text(SpacedRepetition.intervalLabel(
                                    days: SpacedRepetition.previewIntervalDays(card: card, grade: grade)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(gradeColor(grade).opacity(0.13),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12)
                                .stroke(gradeColor(grade).opacity(0.4), lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(searchFocused ? nil
                                          : KeyboardShortcut(
                                              KeyEquivalent(Character("\(index + 1)")),
                                              modifiers: []))
                        .help("Tecla \(index + 1)")
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        revealed = true
                    } label: {
                        Label("Mostrar resposta", systemImage: "eye")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(searchFocused ? nil
                                      : KeyboardShortcut(.space, modifiers: []))
                    .help("Espaço ou Return revela a resposta")
                    // Segundo botão invisível só para o Return também revelar.
                    Button("") { revealed = true }
                        .keyboardShortcut(searchFocused ? nil
                                          : KeyboardShortcut(.return, modifiers: []))
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(20)
        .estudaCard(cornerRadius: 18)
    }

    /// Cor do texto da nota: variantes escuras com contraste no modo claro.
    private func gradeTextColor(_ grade: ReviewGrade) -> Color {
        switch grade {
        case .again: return Color(red: 0.75, green: 0.10, blue: 0.10)
        case .hard: return Theme.orangeDark
        case .good: return Color(red: 0.08, green: 0.45, blue: 0.15)
        case .easy: return Color(red: 0.05, green: 0.30, blue: 0.75)
        }
    }

    private func gradeColor(_ grade: ReviewGrade) -> Color {
        switch grade {
        case .again: return .red
        case .hard: return Theme.orange
        case .good: return .green
        case .easy: return .blue
        }
    }

    @ViewBuilder
    private var undoButton: some View {
        if lastReview != nil {
            Button("Desfazer última") {
                undoLastReview()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .keyboardShortcut(searchFocused ? nil
                              : KeyboardShortcut("z", modifiers: .command))
            .help("Desfaz a última nota (⌘Z)")
        }
    }

    private func startSession() {
        lastReview = nil
        queue = store.dueFlashcards.map(\.id)
        initialCount = queue.count
        completedIDs = []
        reviewedCount = 0
        revealed = false
        sessionStarted = true
    }

    private func gradeCard(_ card: Flashcard, grade: ReviewGrade) {
        lastReview = LastReview(previousCard: card,
                                queueBefore: queue,
                                completedBefore: completedIDs,
                                reviewedCountBefore: reviewedCount,
                                dayKey: DayKey.today)
        store.reviewFlashcard(id: card.id, grade: grade)
        reviewedCount += 1
        if grade == .again {
            // Volta no fim da fila desta sessão.
            queue.append(card.id)
        } else {
            completedIDs.insert(card.id)
        }
        advanceQueue()
    }

    private func undoLastReview() {
        guard let lastReview else { return }
        self.lastReview = nil
        guard store.undoReview(previousCard: lastReview.previousCard,
                               reviewedOn: lastReview.dayKey) else {
            return
        }
        queue = lastReview.queueBefore
        completedIDs = lastReview.completedBefore
        reviewedCount = lastReview.reviewedCountBefore
        sessionStarted = true
        revealed = true
    }

    private func advanceQueue() {
        if !queue.isEmpty {
            queue.removeFirst()
        }
        revealed = false
    }

    // MARK: - Lista completa

    private var filteredCards: [Flashcard] {
        store.flashcards.filter { card in
            let matchesBook: Bool
            switch bookFilter {
            case "all": matchesBook = true
            case "none": matchesBook = card.bookID == nil
            default: matchesBook = card.bookID?.uuidString == bookFilter
            }
            guard matchesBook else { return false }
            let query = searchText.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return true }
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            return card.front.range(of: query, options: options) != nil
                || card.back.range(of: query, options: options) != nil
        }
    }

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Todos os cartões")
                    .font(.title3.weight(.semibold))
                Spacer()
                Picker("Livro", selection: $bookFilter) {
                    Text("Todos os livros").tag("all")
                    Text("Sem livro").tag("none")
                    ForEach(store.data.books) { book in
                        Text(book.title).tag(book.id.uuidString)
                    }
                }
                .frame(width: 220)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Buscar nos cartões", text: $searchText)
                        .focused($searchFocused)
                        .frame(width: 180)
                }
            }

            let cards = filteredCards
            if cards.isEmpty {
                Text(store.data.flashcards.isEmpty
                     ? "Nenhum cartão ainda."
                     : "Nenhum cartão bate com a busca/filtro.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(cards) { card in
                    cardRow(card)
                }
            }
        }
    }

    private func cardRow(_ card: Flashcard) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.front)
                    .font(.headline)
                    .lineLimit(2)
                Text(card.back)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(dueLabel(card))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SpacedRepetition.isDue(card) ? Color.white : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(SpacedRepetition.isDue(card)
                                    ? Theme.orangeDark
                                    : Color.secondary.opacity(0.14),
                                    in: Capsule())
                    if let origin = originText(card) {
                        Text(origin)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text("intervalo \(card.intervalDays)d • \(card.repetitions) repetições • \(card.lapses) lapsos")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer()
            Button {
                editingCard = card
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("Editar cartão")
            .accessibilityLabel("Editar cartão")
            Button {
                cardToDelete = card
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Excluir cartão")
            .accessibilityLabel("Excluir cartão")
        }
        .padding(14)
        .estudaCard(cornerRadius: 14)
        .contextMenu {
            Button("Editar") { editingCard = card }
            Button("Excluir", role: .destructive) { cardToDelete = card }
        }
    }

    private func originText(_ card: Flashcard) -> String? {
        var parts: [String] = []
        var unit = "página"
        if let bookID = card.bookID, let book = store.book(id: bookID) {
            parts.append(book.title)
            unit = book.unitName
        }
        if let page = card.page {
            parts.append("\(unit) \(page + 1)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private static let dueDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter
    }()

    private func dueLabel(_ card: Flashcard) -> String {
        let calendar = Calendar.current
        if SpacedRepetition.isDue(card) {
            return card.dueDate < calendar.startOfDay(for: Date())
                ? "Vencido"
                : "Vence hoje"
        }
        if calendar.isDateInTomorrow(card.dueDate) {
            return "Vence amanhã"
        }
        return "Vence em \(Self.dueDateFormatter.string(from: card.dueDate))"
    }
}

/// Folha de criar/editar cartão, usada na lista e a partir do leitor.
struct FlashcardEditorView: View {
    @Environment(\.dismiss) var dismiss

    let title: String
    let books: [Book]
    let onSave: (String, String, UUID?, Int?) -> Void

    @State private var front: String
    @State private var back: String
    @State private var bookSelection: String
    @State private var pageText: String

    init(title: String,
         books: [Book],
         initialFront: String,
         initialBack: String,
         initialBookID: UUID?,
         initialPage: Int?,
         onSave: @escaping (String, String, UUID?, Int?) -> Void) {
        self.title = title
        self.books = books
        self.onSave = onSave
        _front = State(initialValue: initialFront)
        _back = State(initialValue: initialBack)
        _bookSelection = State(initialValue: initialBookID?.uuidString ?? "none")
        _pageText = State(initialValue: initialPage.map { "\($0 + 1)" } ?? "")
    }

    private var selectedBook: Book? {
        books.first(where: { $0.id.uuidString == bookSelection })
    }

    /// Página/seção tolerante: "p. 12" vale; além do total do livro,
    /// limita e avisa na hora em vez de só recusar.
    private var pageResult: StudyLogic.TolerantNumberResult? {
        if pageText.trimmingCharacters(in: .whitespaces).isEmpty {
            return nil
        }
        let total = selectedBook?.totalPages ?? 0
        return StudyLogic.parsePageInput(
            pageText, totalPages: total > 0 ? total : 10_000_000)
    }

    private var pageValue: Int? {
        pageResult?.resolvedValue.map { $0 - 1 }
    }

    private var pageIsInvalid: Bool {
        pageResult == .invalid
    }

    private var canSave: Bool {
        !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !pageIsInvalid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title2.weight(.bold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Frente (pergunta)")
                    .font(.subheadline.weight(.semibold))
                TextEditor(text: $front)
                    .frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.35)))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Verso (resposta)")
                    .font(.subheadline.weight(.semibold))
                TextEditor(text: $back)
                    .frame(height: 110)
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.35)))
            }

            HStack(spacing: 12) {
                Picker("Livro de origem", selection: $bookSelection) {
                    Text("Sem livro").tag("none")
                    ForEach(books) { book in
                        Text(book.title).tag(book.id.uuidString)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 2) {
                    TextField("Página/seção", text: $pageText)
                        .frame(width: 80)
                    if pageIsInvalid {
                        Text("Digite o número da página/seção.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if case .clamped(let limited, let requested) = pageResult {
                        Text("Só vai até \(limited): vou usar \(limited) (você pediu \(requested)).")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                if front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Frente e verso precisam de texto para salvar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Salvar cartão") {
                    onSave(front, back,
                           bookSelection == "none" ? nil : UUID(uuidString: bookSelection),
                           pageValue)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}
