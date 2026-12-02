//
//  SearchRequests.swift
//  AnkiProtoBridge
//

import Foundation
public import AnkiBackend
public import AnkiKit
import AnkiProto
import SwiftProtobuf

// MARK: - searchCards

extension Request where Response == [CardID] {
    /// Runs a card search with Anki search syntax and returns the matching
    /// card ids, unsorted. An empty query is rewritten to `deck:*`, matching
    /// `searchNoteIds`.
    public static func searchCardIds(query: String) -> Self {
        Self(
            serviceId: ServiceID.search,
            methodId: SearchMethod.searchCards,
            encode: {
                var proto = Anki_Search_SearchRequest()
                proto.search = query.isEmpty ? "deck:*" : query
                var order = Anki_Search_SortOrder()
                order.none = Anki_Generic_Empty()
                proto.order = order
                return try proto.serializedData()
            },
            decode: { bytes in
                let resp = try Anki_Search_SearchResponse(serializedBytes: bytes)
                return resp.ids.map { CardID($0) }
            }
        )
    }
}
