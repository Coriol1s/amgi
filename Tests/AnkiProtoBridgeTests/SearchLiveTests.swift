//
//  SearchLiveTests.swift
//  AnkiProtoBridgeTests
//

import Foundation
import Testing
import AnkiKit
@testable import AnkiProtoBridge
@testable import AnkiBackend

@Suite struct SearchLiveTests {
    @Test func searchCardIds_matchesByTagAndState() throws {
        try withScratchCollection("search-cards") { backend, _ in
            #expect(try backend.invoke(.searchCardIds(query: "tag:Probe")).isEmpty)

            let names = try backend.invoke(.notetypeNames)
            let basic = try #require(names.first { $0.name == "Basic" })
            var note = try backend.invoke(.newNote(notetypeId: basic.id))
            note.fields[0] = "front"
            note.fields[1] = "back"
            note.tags = ["Probe::Chapter"]
            try backend.invoke(.addNote(template: note, deckId: DeckID(1)))

            let tagged = try backend.invoke(.searchCardIds(query: "tag:Probe::Chapter"))
            #expect(tagged.count == 1)
            #expect(try backend.invoke(.searchCardIds(query: "tag:Probe::Chapter is:new")).count == 1)
            #expect(try backend.invoke(.searchCardIds(query: "tag:Probe::Chapter -is:new")).isEmpty)
            #expect(try backend.invoke(.searchCardIds(query: "")).count == 1)
        }
    }

    @Test func restoreBuriedAndSuspended_returnsCardsToTheirQueue() throws {
        try withScratchCollection("restore-suspended") { backend, _ in
            let names = try backend.invoke(.notetypeNames)
            let basic = try #require(names.first { $0.name == "Basic" })
            var note = try backend.invoke(.newNote(notetypeId: basic.id))
            note.fields[0] = "front"
            note.fields[1] = "back"
            try backend.invoke(.addNote(template: note, deckId: DeckID(1)))
            let ids = try backend.invoke(.searchCardIds(query: "deck:Default"))
            try backend.invoke(.suspendCards(cardIds: ids))
            #expect(try backend.invoke(.searchCardIds(query: "is:suspended")).count == ids.count)
            try backend.invoke(.restoreBuriedAndSuspended(cardIds: ids))
            #expect(try backend.invoke(.searchCardIds(query: "is:suspended")).isEmpty)
        }
    }
}
