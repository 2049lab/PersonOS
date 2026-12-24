import Foundation
import SwiftUI

/// A reversible selection over the current catalog. No card text, query or
/// inferred relationship is sent to a provider to carry out a local edit.
@MainActor
final class KnowledgeOutline: ObservableObject, Identifiable {
    typealias Card = KristalLibrary.CardSummary
    let id = UUID()
    let original: KristalLibrary.Book?
    private let allCards: [Card]
    private let members: Set<String>
    @Published var currentOnly: Bool
    var source: [Card] { currentOnly ? allCards.filter { members.contains($0.id) } : allCards }
    let revision: UUID
    @Published var name: String
    @Published var ids: [String]

    init(shelf: KnowledgeShelf, original: KristalLibrary.Book?) {
        self.original = original
        revision = shelf.cardsRevision
        allCards = shelf.catalog
        members = Set(shelf.library?.cardIDs ?? [])
        currentOnly = false
        name = original?.name ?? ""
        ids = original?.cardIDs ?? []
    }
}
