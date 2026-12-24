import Foundation
import GRDB

/// Tables and their migrations. A released migration never changes: add a new one below it.
///
/// Times are UTC epoch seconds. `utc_offset` is in seconds; `(time + utc_offset) / 86400` is the local day.
/// Days are `YYYY-MM-DD`. NULL means no data, never 0.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in try db.execute(sql: version1) }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: "ALTER TABLE profile ADD COLUMN sleep_need_minutes INTEGER")
        }
        migrator.registerMigration("phone_workout") { db in try db.execute(sql: phoneWorkout) }
        migrator.registerMigration("workout_kind_window_deletion") { db in try db.execute(sql: workoutEdits) }
        migrator.registerMigration("workout_places") { db in try db.execute(sql: workoutPlaces) }
        // The app used to guess kinds from the heart rate and movement.
        migrator.registerMigration("workout_kind_without_algorithm") { db in
            try db.execute(sql: "DELETE FROM workout_kind WHERE source = 'algorithm'")
        }
        // 1: everything older than the first sync was asked for too, see `HelioDatabase.markPastRead(_:)`.
        migrator.registerMigration("sync_state_past") { db in
            try db.execute(sql: "ALTER TABLE sync_state ADD COLUMN is_past_read INTEGER NOT NULL DEFAULT 0")
        }
        migrator.registerMigration("kind_by_hour") { db in try db.execute(sql: kindByHour) }
        migrator.registerMigration("workout_company") { db in try db.execute(sql: workoutCompany) }
        migrator.registerMigration("zepp_import") { db in try db.execute(sql: zeppImport) }
        migrator.registerMigration("hour_rules_and_partner") { db in try db.execute(sql: hourRulesAndPartner) }
        return migrator
    }

    /// Where the user trains, and where the phone was around a workout.
    ///
    /// A place without coordinates waits for its address to be found, one without an address for its name.
    /// `departure` is NULL while the phone is still there; `is_kept` marks a stay that belongs to a training.
    private static let workoutPlaces = """
        CREATE TABLE place (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, radius REAL NOT NULL,
            address TEXT, latitude REAL, longitude REAL, is_not_found INTEGER NOT NULL DEFAULT 0,
            CHECK (address IS NOT NULL OR latitude IS NOT NULL), CHECK ((latitude IS NULL) = (longitude IS NULL))
        ) STRICT;
        CREATE TABLE stay (
            id INTEGER PRIMARY KEY, latitude REAL NOT NULL, longitude REAL NOT NULL, accuracy REAL NOT NULL,
            arrival INTEGER NOT NULL, departure INTEGER, is_kept INTEGER NOT NULL DEFAULT 0
        ) STRICT;
        CREATE INDEX stay_arrival ON stay (arrival);
        """

    /// One row with the moment the app first ran with this table. Only trainings from before it get their kind from
    /// the hour.
    private static let kindByHour = """
        CREATE TABLE kind_by_hour (id INTEGER PRIMARY KEY CHECK (id = 1), first_run INTEGER NOT NULL) STRICT;
        """

    /// Who the user trained with, like `workout_kind` apart from the recording. No row: not marked.
    private static let workoutCompany = """
        CREATE TABLE workout_company (
            is_phone INTEGER NOT NULL, start_time INTEGER NOT NULL, company TEXT NOT NULL,
            PRIMARY KEY (is_phone, start_time)
        ) STRICT, WITHOUT ROWID;
        """

    /// Rows that came from another app's export, next to the ones of the strap. The strap's always win, and only
    /// imported ones are removed with the import.
    private static let zeppImport = """
        ALTER TABLE activity_minute ADD COLUMN is_imported INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE sleep_day ADD COLUMN is_imported INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE workout ADD COLUMN is_imported INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE workout ADD COLUMN distance_m REAL;
        -- Holds everything that is asked about imported minutes, so the strap's are not read for it.
        CREATE INDEX activity_minute_imported ON activity_minute (time, utc_offset, heart_rate)
            WHERE is_imported = 1;
        -- Steps of the whole day. Exports have them for days without a single minute.
        CREATE TABLE imported_day (day TEXT PRIMARY KEY, steps INTEGER NOT NULL) STRICT, WITHOUT ROWID;
        """

    /// What was fixed in the code before: the usual hours and the name of the partner. Both start empty, so the kinds
    /// from the old hours move to a source of their own, which nothing works out again, and only the user names the
    /// partner.
    private static let hourRulesAndPartner = """
        CREATE TABLE hour_rule (
            id TEXT PRIMARY KEY, start_minute INTEGER NOT NULL, end_minute INTEGER NOT NULL,
            kind TEXT NOT NULL, name TEXT NOT NULL
        ) STRICT;
        CREATE TABLE partner (id INTEGER PRIMARY KEY CHECK (id = 1), name TEXT NOT NULL) STRICT;
        UPDATE workout_kind SET source = 'hour_before_rules' WHERE source = 'hour';
        UPDATE workout_company SET company = 'partner' WHERE company <> 'alone';
        """

    /// Does nothing after the first time.
    static func markFirstRun(at now: Date, in db: Database) throws {
        try db.execute(
            sql: "INSERT OR IGNORE INTO kind_by_hour (id, first_run) VALUES (1, ?)",
            arguments: [Int(now.timeIntervalSince1970)])
    }

    /// Asks the database, so a table added later cannot be forgotten when everything is deleted. Without
    /// `kind_by_hour`, which says nothing about the user and is written only once.
    static func dataTables(_ db: Database) throws -> [String] {
        try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT IN ('grdb_migrations', 'kind_by_hour')
                """)
    }

    /// Workouts recorded by the phone from the live heart rate. end_time is NULL until the workout is ended.
    private static let phoneWorkout = """
        CREATE TABLE phone_workout (
            start_time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, end_time INTEGER,
            pauses TEXT NOT NULL DEFAULT '[]', paused_since INTEGER, max_heart_rate INTEGER,
            battery_start INTEGER, battery_end INTEGER
        ) STRICT;
        CREATE TABLE phone_workout_heart_rate (
            workout_start INTEGER NOT NULL REFERENCES phone_workout (start_time) ON DELETE CASCADE,
            time INTEGER NOT NULL, bpm INTEGER NOT NULL,
            PRIMARY KEY (workout_start, time)
        ) STRICT, WITHOUT ROWID;
        """

    /// What the user or a place says about a workout, apart from the recording, which a sync replaces.
    /// `start_time` is the one of phone_workout (is_phone = 1) or workout (0), as recorded.
    private static let workoutEdits = """
        -- kind is NULL when the user chose none.
        CREATE TABLE workout_kind (
            is_phone INTEGER NOT NULL, start_time INTEGER NOT NULL, source TEXT NOT NULL, kind TEXT,
            PRIMARY KEY (is_phone, start_time, source)
        ) STRICT, WITHOUT ROWID;
        -- The part of the recording that was the workout.
        CREATE TABLE workout_window (
            is_phone INTEGER NOT NULL, start_time INTEGER NOT NULL,
            window_start INTEGER NOT NULL, window_end INTEGER NOT NULL,
            PRIMARY KEY (is_phone, start_time)
        ) STRICT, WITHOUT ROWID;
        -- Records of the strap that are not workouts anymore. They may not have come yet or come again.
        CREATE TABLE deleted_workout (start_time INTEGER PRIMARY KEY) STRICT;
        -- A record of the strap that comes later for the same time is deleted too.
        CREATE TABLE deleted_phone_workout (
            start_time INTEGER PRIMARY KEY, end_time INTEGER NOT NULL
        ) STRICT;
        """

    private static let version1 = """
        CREATE TABLE activity_minute (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            raw_mode INTEGER NOT NULL, intensity INTEGER, steps INTEGER, heart_rate INTEGER, raw_sleep BLOB NOT NULL
        ) STRICT;
        CREATE TABLE activity_detail_minute (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            version INTEGER NOT NULL, raw_distance_type INTEGER NOT NULL, floors INTEGER, run_duration INTEGER,
            fat_burn_duration INTEGER, stand_duration INTEGER, walk_duration INTEGER, sit_duration INTEGER,
            steps INTEGER, calories INTEGER, distance_cm INTEGER
        ) STRICT;
        CREATE TABLE heart_rate (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, heart_rate INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE hrv_rmssd (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, milliseconds REAL NOT NULL
        ) STRICT;
        CREATE TABLE hrv_sdnn (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, milliseconds REAL NOT NULL
        ) STRICT;
        CREATE TABLE resting_heart_rate (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, heart_rate INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE resting_heart_rate_realtime (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            heart_rate INTEGER, baseline INTEGER, raw_level INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE daily_max_heart_rate (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, heart_rate INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE spo2 (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            percent INTEGER NOT NULL, is_automatic INTEGER NOT NULL, preceding_samples TEXT NOT NULL
        ) STRICT;
        CREATE TABLE sleep_spo2 (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            percent INTEGER NOT NULL, raw_duration INTEGER NOT NULL, raw_details BLOB NOT NULL
        ) STRICT;
        CREATE TABLE stress (
            time INTEGER NOT NULL, utc_offset INTEGER NOT NULL,
            is_all_day INTEGER NOT NULL, stress INTEGER NOT NULL,
            PRIMARY KEY (time, is_all_day)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE skin_temperature (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL, skin_celsius REAL, ambient_celsius REAL
        ) STRICT;
        CREATE TABLE breath_rate (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            breaths_per_minute INTEGER NOT NULL, raw_signal_to_noise INTEGER NOT NULL, raw_channel INTEGER NOT NULL
        ) STRICT;
        CREATE TABLE pai (
            time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            version INTEGER NOT NULL, activity_scores TEXT NOT NULL, next_activity_scores TEXT NOT NULL,
            low_pai REAL, low_minutes INTEGER, low_limit INTEGER,
            medium_pai REAL, medium_minutes INTEGER, medium_limit INTEGER,
            high_pai REAL, high_minutes INTEGER, high_limit INTEGER,
            daily REAL, total REAL, resting_heart_rate INTEGER, max_heart_rate INTEGER,
            raw_index INTEGER NOT NULL, raw_type INTEGER NOT NULL, raw_gender INTEGER, age INTEGER
        ) STRICT;

        -- One row per day, also when there was no sleep (start_time is NULL then).
        CREATE TABLE sleep_day (
            day TEXT PRIMARY KEY, time INTEGER NOT NULL, utc_offset INTEGER NOT NULL,
            belong_time INTEGER NOT NULL, version INTEGER NOT NULL,
            start_time INTEGER, end_time INTEGER, on_bed INTEGER, off_bed INTEGER,
            average_heart_rate INTEGER, score INTEGER,
            rem_minutes INTEGER, light_minutes INTEGER, deep_minutes INTEGER, awake_minutes INTEGER
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE sleep_nap (
            day TEXT NOT NULL REFERENCES sleep_day (day) ON DELETE CASCADE,
            nap INTEGER NOT NULL, start_time INTEGER NOT NULL, end_time INTEGER NOT NULL,
            PRIMARY KEY (day, nap)
        ) STRICT, WITHOUT ROWID;
        -- nap 0 is the main sleep, others are sleep_nap.nap.
        CREATE TABLE sleep_stage (
            day TEXT NOT NULL REFERENCES sleep_day (day) ON DELETE CASCADE,
            nap INTEGER NOT NULL, position INTEGER NOT NULL,
            kind INTEGER NOT NULL, start_time INTEGER NOT NULL, end_time INTEGER NOT NULL,
            PRIMARY KEY (day, nap, position)
        ) STRICT, WITHOUT ROWID;

        -- events is NULL when there is no detail.
        CREATE TABLE workout (
            start_time INTEGER PRIMARY KEY, utc_offset INTEGER NOT NULL,
            sport_type INTEGER NOT NULL, sport_subtype INTEGER, total_seconds INTEGER, exercise_seconds INTEGER,
            calories INTEGER, average_heart_rate INTEGER, maximum_heart_rate INTEGER, minimum_heart_rate INTEGER,
            aerobic_effect REAL, anaerobic_effect REAL, training_load INTEGER, vo2_max INTEGER, steps INTEGER,
            events TEXT, detail_retry_cursor INTEGER
        ) STRICT;
        CREATE TABLE workout_heart_rate (
            workout_start INTEGER NOT NULL REFERENCES workout (start_time) ON DELETE CASCADE,
            position INTEGER NOT NULL, time_ms INTEGER NOT NULL, bpm INTEGER NOT NULL,
            PRIMARY KEY (workout_start, position)
        ) STRICT, WITHOUT ROWID;
        -- Not tied to a workout: they are fetched separately and the workout itself may be unreadable.
        CREATE TABLE workout_effect (
            end_time INTEGER PRIMARY KEY, user_max_heart_rate INTEGER, epoc REAL, vo2_max REAL,
            aerobic_effect REAL, anaerobic_effect REAL, recovery_minutes INTEGER,
            weekly_load REAL, monthly_load REAL, optimal_load_low INTEGER, optimal_load_high INTEGER,
            last_valid_vo2_max INTEGER
        ) STRICT;
        CREATE TABLE workout_recovery (
            workout_start INTEGER PRIMARY KEY, heart_rate TEXT NOT NULL
        ) STRICT;

        CREATE TABLE sync_state (
            type INTEGER PRIMARY KEY, cursor INTEGER, last_success INTEGER
        ) STRICT;
        -- Chunks the parser did not fully understand, as the strap sent them.
        CREATE TABLE unread_chunk (
            type INTEGER NOT NULL, first_time INTEGER NOT NULL, utc_offset INTEGER NOT NULL,
            record_size INTEGER, payload BLOB NOT NULL,
            PRIMARY KEY (type, first_time)
        ) STRICT;

        CREATE TABLE daily_result (
            kind TEXT NOT NULL, day TEXT NOT NULL, algorithm_version INTEGER NOT NULL, value TEXT NOT NULL,
            PRIMARY KEY (kind, day)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE profile (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            birth_year INTEGER, sex TEXT, height_cm REAL, weight_kg REAL, max_heart_rate INTEGER
        ) STRICT;
        """
}
