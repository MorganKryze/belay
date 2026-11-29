// What an instance keeps for an account, in the words of its privacy page. The server checks
// this map against its own catalogue, so a table added with an account's rows cannot be left out.
export const STORED_DATA = [
  "identity",
  "profile",
  "target",
  "records",
  "programs",
  "notes",
  "consent",
  "sessions",
] as const;

export type StoredData = (typeof STORED_DATA)[number];

export const STORED_BY_TABLE: Record<string, readonly StoredData[]> = {
  users: ["identity", "profile", "target", "consent"],
  sessions: ["sessions"],
  body_metrics: ["records"],
  intake_logs: ["records"],
  supplements: ["records"],
  supplement_logs: ["records"],
  daily_steps: ["records"],
  activities: ["records"],
  workouts: ["records", "notes"],
  workout_sets: ["records"],
  annotations: ["notes"],
  programs: ["programs"],
  active_programs: ["programs"],
  program_sessions: ["programs"],
  program_slots: ["programs"],
};
