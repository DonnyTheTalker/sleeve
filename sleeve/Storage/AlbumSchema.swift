enum AlbumSchema {
    /// SQLite's one-argument trim removes only ordinary spaces.
    private static let whitespace = """
    char(9,10,11,12,13,32,133,160,0x1680,0x2000,0x2001,0x2002,0x2003,0x2004,0x2005,
         0x2006,0x2007,0x2008,0x2009,0x200A,0x200B,0x2028,0x2029,0x202F,0x205F,0x3000)
    """

    private static let id = "length(id) = 16"
    private static let title = "length(trim(title, \(whitespace))) > 0"
    private static let localTitle = "(local_title IS NULL OR length(trim(local_title, \(whitespace))) > 0)"
    private static let artist = "\(id) AND length(trim(name, \(whitespace))) > 0"
    private static let album = "\(id) AND \(title) AND \(localTitle) AND (year IS NULL OR year BETWEEN 1 AND 9999)"
    private static let edition = "\(id) AND (title IS NULL OR \(title))"
    private static let recording = """
    \(id) AND \(title) AND \(localTitle) AND (duration_seconds IS NULL OR duration_seconds >= 0)
    """
    private static let credit = "position >= 1"
    private static let track = "disc >= 1 AND position >= 1"

    /// Read-only integrity_check can skip CHECK constraints. Also require a readable single edition per album.
    static let invalidRows = """
    SELECT 1 FROM artist WHERE NOT (\(artist))
    UNION ALL SELECT 1 FROM album WHERE NOT (\(album))
        OR NOT EXISTS (SELECT 1 FROM album_credit WHERE album_id = album.id)
        OR (SELECT count(*) FROM edition WHERE album_id = album.id) != 1
    UNION ALL SELECT 1 FROM edition WHERE NOT (\(edition))
        OR NOT EXISTS (SELECT 1 FROM track WHERE edition_id = edition.id)
    UNION ALL SELECT 1 FROM recording WHERE NOT (\(recording))
    UNION ALL SELECT 1 FROM album_credit WHERE NOT (\(credit))
    UNION ALL SELECT 1 FROM recording_credit WHERE NOT (\(credit))
    UNION ALL SELECT 1 FROM track WHERE NOT (\(track))
    LIMIT 1
    """

    private static let artistTable = """
    CREATE TABLE artist (
        id BLOB PRIMARY KEY,
        name TEXT NOT NULL,
        CHECK (\(artist))
    ) STRICT, WITHOUT ROWID
    """

    private static let albumTable = """
    CREATE TABLE album (
        id BLOB PRIMARY KEY,
        title TEXT NOT NULL,
        local_title TEXT,
        year INTEGER,
        CHECK (\(album))
    ) STRICT, WITHOUT ROWID
    """

    private static let editionTable = """
    CREATE TABLE edition (
        id BLOB PRIMARY KEY,
        album_id BLOB NOT NULL REFERENCES album(id),
        title TEXT,
        CHECK (\(edition))
    ) STRICT, WITHOUT ROWID
    """

    private static let recordingTable = """
    CREATE TABLE recording (
        id BLOB PRIMARY KEY,
        title TEXT NOT NULL,
        local_title TEXT,
        duration_seconds INTEGER,
        CHECK (\(recording))
    ) STRICT, WITHOUT ROWID
    """

    private static let albumCreditTable = """
    CREATE TABLE album_credit (
        album_id BLOB NOT NULL REFERENCES album(id),
        position INTEGER NOT NULL,
        artist_id BLOB NOT NULL REFERENCES artist(id),
        PRIMARY KEY (album_id, position),
        CHECK (\(credit))
    ) STRICT, WITHOUT ROWID
    """

    private static let recordingCreditTable = """
    CREATE TABLE recording_credit (
        recording_id BLOB NOT NULL REFERENCES recording(id),
        position INTEGER NOT NULL,
        artist_id BLOB NOT NULL REFERENCES artist(id),
        PRIMARY KEY (recording_id, position),
        CHECK (\(credit))
    ) STRICT, WITHOUT ROWID
    """

    private static let trackTable = """
    CREATE TABLE track (
        edition_id BLOB NOT NULL REFERENCES edition(id),
        disc INTEGER NOT NULL,
        position INTEGER NOT NULL,
        recording_id BLOB NOT NULL REFERENCES recording(id),
        PRIMARY KEY (edition_id, disc, position),
        CHECK (\(track))
    ) STRICT, WITHOUT ROWID
    """

    static let statements: [String] = [artistTable, albumTable, editionTable, recordingTable,
                                       albumCreditTable, recordingCreditTable, trackTable,
                                       "CREATE INDEX edition_album ON edition(album_id)",
                                       "CREATE INDEX album_credit_artist ON album_credit(artist_id)",
                                       "CREATE INDEX recording_credit_artist ON recording_credit(artist_id)",
                                       "CREATE INDEX track_recording ON track(recording_id)"]
}
