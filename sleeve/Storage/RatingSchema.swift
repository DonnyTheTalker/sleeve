enum RatingSchema {
    private static let scores = "('S', 'A', 'B', 'C', 'D')"

    /// Seconds since the Unix epoch, limited to calendar years 0001 through 9999 UTC.
    private static func validTime(_ column: String) -> String {
        "\(column) >= -62135596800 AND \(column) < 253402300800"
    }

    private static let session = """
    length(id) = 16
        AND (started_at IS NULL OR (\(validTime("started_at"))))
        AND (grade IS NULL OR (grade IN \(scores) AND started_at IS NOT NULL))
    """
    private static let recordingScore = "grade IN \(scores)"
    private static let order = "occurrence >= 1 AND position >= 1"
    private static let change = """
    grade_change.id >= 1 AND length(action_id) = 16 AND format_version = 1
        AND \(validTime("changed_at"))
        AND (session_id IS NOT NULL OR recording_id IS NOT NULL)
        AND (old_grade IS NULL OR old_grade IN \(scores))
        AND (new_grade IS NULL OR new_grade IN \(scores))
        AND old_grade IS NOT new_grade
    """

    private static let sessionTable = """
    CREATE TABLE rating_session (
        id BLOB PRIMARY KEY,
        album_id BLOB NOT NULL REFERENCES album(id),
        started_at REAL,
        grade TEXT,
        CHECK (\(session))
    ) STRICT, WITHOUT ROWID
    """

    private static let recordingScoreTable = """
    CREATE TABLE recording_grade (
        recording_id BLOB PRIMARY KEY REFERENCES recording(id),
        grade TEXT NOT NULL,
        CHECK (\(recordingScore))
    ) STRICT, WITHOUT ROWID
    """

    private static let orderTable = """
    CREATE TABLE rating_order (
        album_id BLOB NOT NULL REFERENCES album(id),
        recording_id BLOB NOT NULL REFERENCES recording(id),
        occurrence INTEGER NOT NULL,
        position INTEGER NOT NULL,
        PRIMARY KEY (album_id, recording_id, occurrence),
        CHECK (\(order))
    ) STRICT, WITHOUT ROWID
    """

    private static let changeTable = """
    CREATE TABLE grade_change (
        id INTEGER PRIMARY KEY,
        action_id BLOB NOT NULL,
        format_version INTEGER NOT NULL,
        changed_at REAL NOT NULL,
        session_id BLOB REFERENCES rating_session(id),
        recording_id BLOB REFERENCES recording(id),
        old_grade TEXT,
        new_grade TEXT,
        CHECK (\(change))
    ) STRICT
    """

    /// Keep album changes out of the recording index so their last-score lookup uses the session index.
    private static let recordingChangeIndex = """
    CREATE INDEX grade_change_recording ON grade_change(recording_id) WHERE recording_id IS NOT NULL
    """

    static let statements: [String] = [sessionTable, recordingScoreTable, orderTable, changeTable,
                                       "CREATE UNIQUE INDEX rating_session_album ON rating_session(album_id)",
                                       "CREATE UNIQUE INDEX rating_order_position ON rating_order(album_id, position)",
                                       "CREATE INDEX grade_change_session ON grade_change(session_id)",
                                       recordingChangeIndex]

    /// Validate changes in insertion order. A session scopes a recording change but isn't part of its target.
    static let invalidRows = """
    WITH scored_tracks AS (
        SELECT album_id, recording_id,
               row_number() OVER (PARTITION BY album_id, recording_id ORDER BY disc, position) AS occurrence
        FROM edition JOIN track ON track.edition_id = edition.id
        JOIN recording_grade USING (recording_id)
    ), targets AS (
        SELECT id, action_id, old_grade, new_grade, recording_id,
               CASE WHEN recording_id IS NULL THEN session_id END AS album_session
        FROM grade_change
    ), history AS (
        SELECT old_grade,
               lag(new_grade) OVER (PARTITION BY recording_id, album_session ORDER BY id) AS previous_score,
               count(*) OVER (PARTITION BY recording_id, album_session, action_id) AS action_count
        FROM targets
    )
    SELECT 1 FROM album WHERE NOT EXISTS (SELECT 1 FROM rating_session WHERE album_id = album.id)
    UNION ALL SELECT 1 FROM rating_session WHERE NOT (\(session))
        OR started_at IS NOT (
            SELECT changed_at FROM grade_change WHERE session_id = rating_session.id ORDER BY id LIMIT 1
        )
        OR grade IS NOT (
            SELECT new_grade FROM grade_change WHERE session_id = rating_session.id AND recording_id IS NULL
            ORDER BY id DESC LIMIT 1
        )
    UNION ALL SELECT 1 FROM recording LEFT JOIN recording_grade ON recording_id = recording.id
        WHERE NOT (\(recordingScore)) OR grade IS NOT (
            SELECT new_grade FROM grade_change WHERE recording_id = recording.id ORDER BY id DESC LIMIT 1
        )
    UNION ALL SELECT 1 FROM scored_tracks FULL JOIN rating_order USING (album_id, recording_id, occurrence)
        WHERE scored_tracks.album_id IS NULL OR rating_order.album_id IS NULL OR NOT (\(order))
    UNION ALL SELECT 1 FROM rating_order GROUP BY album_id HAVING max(position) != count(*)
    UNION ALL SELECT 1 FROM grade_change LEFT JOIN rating_session ON rating_session.id = grade_change.session_id
        WHERE NOT (\(change))
            OR (session_id IS NOT NULL AND recording_id IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM edition JOIN track ON track.edition_id = edition.id
                WHERE edition.album_id = rating_session.album_id AND track.recording_id = grade_change.recording_id
            ))
    UNION ALL SELECT 1 FROM history WHERE old_grade IS NOT previous_score OR action_count > 1
    LIMIT 1
    """
}
