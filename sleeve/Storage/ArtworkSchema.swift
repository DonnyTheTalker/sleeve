enum ArtworkSchema: String, CaseIterable, Sendable {
    case cover = "edition_cover"
    case portrait = "artist_portrait"

    var ownerTable: String { self == .cover ? "edition" : "artist" }

    private static let valid = """
    typeof(revision) = 'blob' AND length(revision) = 16
        AND (digest IS NULL OR (typeof(digest) = 'blob' AND length(digest) = 32))
    """

    /// Keep a new revision on clear: an old editor cannot replace an intervening choice.
    static let statements = allCases.map { kind in
        """
        CREATE TABLE \(kind.rawValue) (
            owner_id BLOB PRIMARY KEY REFERENCES \(kind.ownerTable)(id),
            revision BLOB NOT NULL,
            digest BLOB,
            CHECK (\(valid))
        ) STRICT, WITHOUT ROWID
        """
    }

    static let invalidRows = allCases.map { "SELECT 1 FROM \($0.rawValue) WHERE NOT (\(valid))" }
        .joined(separator: " UNION ALL ") + " LIMIT 1"
}
