import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";

// How hard a session felt, read only: five steps rising like a staircase, filled up to the floor,
// then its word. The steps are drawn for the eye; the word says it.
export function EffortMark({ floor, className }: { floor: number; className?: string }) {
  const { t } = useTranslation();
  const word = (t("history.effortFloors", { returnObjects: true }) as string[])[floor - 1];
  return (
    <span className={cn("inline-flex items-end gap-1.5", className)}>
      <span aria-hidden className="inline-flex items-end gap-0.5">
        {[1, 2, 3, 4, 5].map((step) => (
          <span
            key={step}
            data-step
            {...(step <= floor && { "data-filled": "" })}
            style={{ height: 4 + step * 3 }}
            className={cn("w-1 rounded-[1px]", step <= floor ? "bg-foreground" : "bg-border")}
          />
        ))}
      </span>
      <span>{word}</span>
    </span>
  );
}
