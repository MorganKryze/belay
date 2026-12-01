ALTER TABLE "workouts" ADD COLUMN "effort" smallint;--> statement-breakpoint
ALTER TABLE "workouts" ADD COLUMN "effort_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "workouts" ADD CONSTRAINT "workouts_effort" CHECK ("workouts"."effort" IS NULL OR "workouts"."effort" BETWEEN 1 AND 5);