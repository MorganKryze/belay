public import Foundation

/// The file a person keeps of their records and gives back to any Belay app, the same one the web
/// writes: the sync contract's rows, with their tombstones and field times, in an envelope saying
/// where they come from. The shared schema checks it; `pnpm vectors` holds files the web wrote.
public struct ExportFile: Codable, Sendable, Equatable {
  public static let currentFormat = "belay-export"
  public static let currentVersion = 1

  public struct App: Codable, Sendable, Equatable {
    public var platform: String
    public var version: String
  }

  public enum Source: Codable, Sendable, Equatable {
    case instance(origin: String, account: String)
    case local(id: String)

    private enum CodingKeys: String, CodingKey { case kind, origin, account, id }

    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      switch try c.decode(String.self, forKey: .kind) {
      case "instance":
        // An id is read in either case, as the web reads it, and held in lower case, as written here.
        self = .instance(
          origin: try c.decode(String.self, forKey: .origin),
          account: try c.decode(String.self, forKey: .account).lowercased())
      case "local": self = .local(id: try c.decode(String.self, forKey: .id).lowercased())
      case let kind:
        throw DecodingError.dataCorruptedError(
          forKey: .kind, in: c, debugDescription: "source \(kind)")
      }
    }

    public func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .instance(let origin, let account):
        try c.encode("instance", forKey: .kind)
        try c.encode(origin, forKey: .origin)
        try c.encode(account, forKey: .account)
      case .local(let id):
        try c.encode("local", forKey: .kind)
        try c.encode(id, forKey: .id)
      }
    }
  }

  /// The effort felt on a session, as a file from before the effort was a session's field lists
  /// it: no write time of its own. Read, never written.
  public struct Effort: Codable, Sendable, Equatable {
    public var workoutId: String
    /// Nil: none given, or a number no floor is (a fraction), which fills nothing.
    public var floor: Int?

    public init(workoutId: String, floor: Int?) {
      self.workoutId = workoutId
      self.floor = floor
    }

    private enum CodingKeys: String, CodingKey { case workoutId, floor }

    // Any number reads, as the web reads it; the session's id is held as written, the import
    // matching it in any case.
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      workoutId = try c.decode(String.self, forKey: .workoutId)
      let number = try c.decodeNullable(Double.self, forKey: .floor)
      floor = number.flatMap { $0 == $0.rounded() && abs($0) < 1e9 ? Int($0) : nil }
    }

    public func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(workoutId, forKey: .workoutId)
      try c.encode(floor, forKey: .floor)
    }
  }

  /// Every record of a store, as the contract's rows; no device state (queue, open session,
  /// tools' memory, Health bookkeeping).
  public struct Rows: Codable, Sendable, Equatable {
    public var weights: [WeightRow]
    public var measures: [MeasureRow]
    public var intake: [IntakeRow]
    public var supplements: [SupplementRow]
    public var supplementLogs: [SupplementLogRow]
    public var annotations: [AnnotationRow]
    public var steps: [StepsRow]
    public var activities: [ActivityRow]
    public var workouts: [WorkoutRow]
    public var sets: [SetRow]
    public var programs: [ProgramRow]
    public var programSessions: [ProgramSessionRow]
    public var programSlots: [ProgramSlotRow]
    public var activeProgram: ActiveProgramRow?
    public var target: TargetRow?
    public var profile: ProfileRow?
    /// Only in a file from before the effort was a session's field: read, never written.
    public var efforts: [Effort]?

    private enum CodingKeys: String, CodingKey {
      case weights, measures, intake, supplements, supplementLogs, annotations, steps, activities
      case workouts, sets, programs, programSessions, programSlots, activeProgram, target, profile
      case efforts
    }

    // The schema wants every unwritten field as null, where the rows' own coding leaves it out.
    public func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(weights.map { try Self.withNulls($0) }, forKey: .weights)
      try c.encode(measures.map { try Self.withNulls($0) }, forKey: .measures)
      try c.encode(intake.map { try Self.withNulls($0) }, forKey: .intake)
      try c.encode(supplements.map { try Self.withNulls($0) }, forKey: .supplements)
      try c.encode(supplementLogs.map { try Self.withNulls($0) }, forKey: .supplementLogs)
      try c.encode(annotations.map { try Self.withNulls($0) }, forKey: .annotations)
      try c.encode(steps.map { try Self.withNulls($0) }, forKey: .steps)
      try c.encode(activities.map { try Self.withNulls($0) }, forKey: .activities)
      try c.encode(workouts, forKey: .workouts)
      try c.encode(sets.map { try Self.withNulls($0) }, forKey: .sets)
      try c.encode(programs.map { try Self.withNulls($0) }, forKey: .programs)
      try c.encode(programSessions.map { try Self.withNulls($0) }, forKey: .programSessions)
      try c.encode(programSlots.map { try Self.withNulls($0) }, forKey: .programSlots)
      try c.encode(
        (try activeProgram.map { try Self.withNulls($0) } ?? .null), forKey: .activeProgram)
      try c.encode((try target.map { try Self.withNulls($0) } ?? .null), forKey: .target)
      try c.encode((try profile.map { try Self.withNulls($0) } ?? .null), forKey: .profile)
      try c.encodeIfPresent(efforts, forKey: .efforts)
    }

    /// The row as its coding writes it, each key of its kind it left out written as null. A row
    /// that cannot be encoded, or writes a key its kind does not declare, fails the file.
    static func withNulls<Row: ExportedRow>(_ row: Row) throws -> JSONValue {
      let bytes = try JSONEncoder().encode(row)
      guard case .object(var object) = try JSONDecoder().decode(JSONValue.self, from: bytes) else {
        throw ExportKeysMismatch(keys: [])
      }
      let unknown = object.keys.filter { !Row.exportKeys.contains($0) }
      guard unknown.isEmpty else { throw ExportKeysMismatch(keys: unknown.sorted()) }
      for key in Row.exportKeys where object[key] == nil { object[key] = .null }
      return .object(object)
    }
  }

  public var format: String
  public var version: Int
  public var exportedAt: String
  public var app: App
  public var source: Source
  /// The last complete sync; nil: never, or local mode.
  public var lastSync: String?
  public var rows: Rows

  private enum CodingKeys: String, CodingKey {
    case format, version, exportedAt, app, source, lastSync, rows
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(format, forKey: .format)
    try c.encode(version, forKey: .version)
    try c.encode(exportedAt, forKey: .exportedAt)
    try c.encode(app, forKey: .app)
    try c.encode(source, forKey: .source)
    try c.encode(lastSync, forKey: .lastSync)
    try c.encode(rows, forKey: .rows)
  }

  /// The file's bytes. Slashes stay as they are, as the web writes them.
  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return try encoder.encode(self)
  }

  /// « Belay, tes données, 26 nov. 2026 » joined by em dashes, with « .json »: what the file holds
  /// and when, in the app's
  /// language, the date as the app writes it. The extension lets the share sheet and the import
  /// know the file.
  public static func name(at date: Date, language: String, timeZone: TimeZone = .current) -> String
  {
    let french = language == "fr"
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: french ? "fr_FR" : "en_GB")
    formatter.timeZone = timeZone
    formatter.setLocalizedDateFormatFromTemplate("dMMMy")
    // The web's Intl writes September « Sept » in British English, Foundation « Sep »: one file
    // gets one name on every app.
    if !french {
      formatter.shortMonthSymbols = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sept", "Oct", "Nov", "Dec",
      ]
    }
    let day = formatter.string(from: date)
    let dash = " \u{2014} "  // the web's separator, so one file gets one name on every app
    return french
      ? "Belay\(dash)tes données\(dash)\(day).json" : "Belay\(dash)your data\(dash)\(day).json"
  }
}

/// A built export: its name, its bytes, and whether it may miss what the server holds.
public struct BuiltExport: Sendable {
  public let name: String
  public let data: Data
  public let behind: Bool
  public let lastSync: String?
}

/// What Réglages says before an export, by the rule the file is built with.
public struct ExportFreshness: Sendable, Equatable {
  public let queued: Int
  public let lastSync: String?
  /// Signed in with changes still queued or no complete sync yet. A local store has no server to
  /// be behind.
  public let behind: Bool

  init(queued: Int, lastSync: String?, local: Bool) {
    self.queued = queued
    self.lastSync = lastSync
    behind = !local && (queued > 0 || lastSync == nil)
  }
}

extension ISO8601DateFormatter {
  /// As JavaScript's `toISOString()` writes a time, milliseconds included: the contract takes no
  /// other form.
  public static var withMilliseconds: ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }
}
