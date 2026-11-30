import { createLink } from "@tanstack/react-router";
import { ArrowUpRight, ChevronDown, ChevronRight, type LucideIcon } from "lucide-react";
import { Children, type ComponentProps, forwardRef, type ReactNode, useId } from "react";
import { haptic } from "@/lib/haptic";
import { cn } from "@/lib/utils";
import { groupCard, sectionLabel } from "./surfaces";

export type RowProps = {
  icon?: LucideIcon;
  // Drawn in place of the icon square, as the profile row's avatar.
  leading?: ReactNode;
  label: string;
  // A muted second line under the label, cut after two lines.
  sub?: string;
  value?: ReactNode;
  // external: leaves the app for the browser.
  trailing?: "push" | "menu" | "external" | "none";
  // The 17 px label of a row that heads the page, at least 72 px high.
  prominent?: boolean;
  destructive?: boolean;
  // The value stays on the label's line and the sub runs under both, rather than the value
  // wrapping under a sub too wide to share the line (the rhythm row's count at 360 px).
  valueBeside?: boolean;
};

// Also exported here, so a screen that lists rows imports one module.
export { groupCard, groupSurface, sectionLabel } from "./surfaces";

const row =
  "press-tint flex min-h-14 w-full items-center gap-3 px-4 py-2 text-left outline-ring focus-visible:outline-2 focus-visible:-outline-offset-2";

// The label keeps its own width (basis-auto) so a value that no longer fits wraps under it
// instead of squeezing it; only a label wider than the row ends in an ellipsis. A value with no
// break opportunity breaks inside its words rather than pushing the row wider than the screen.
// The whitespace between the label and what follows it takes no room in the flex row, but keeps
// the words apart in the row's accessible name.
function RowContent({
  icon: Icon,
  leading,
  label,
  sub,
  value,
  trailing = "none",
  prominent,
  destructive,
  valueBeside,
}: RowProps) {
  // A destructive row is red text alone, centred: no icon, no value, no chevron to dress it up.
  // Its label wraps, so a person reads the whole action before taking it.
  if (destructive) {
    return (
      <span className="min-w-0 text-center break-words text-body font-semibold text-destructive">
        {label}
      </span>
    );
  }
  const Chevron =
    trailing === "push"
      ? ChevronRight
      : trailing === "menu"
        ? ChevronDown
        : trailing === "external"
          ? ArrowUpRight
          : null;
  return (
    <>
      {leading != null ? (
        <span data-slot="row-leading" className="flex shrink-0">
          {leading}
        </span>
      ) : (
        Icon && (
          <span
            data-slot="row-icon"
            className="flex size-7 shrink-0 items-center justify-center rounded-icon bg-primary-soft"
          >
            <Icon aria-hidden="true" className="size-5 text-primary-ink" />
          </span>
        )
      )}
      {valueBeside && sub ? (
        // Read in the same order as the other rows: label, sub, value.
        <span className="grid min-w-0 flex-1 grid-cols-[minmax(0,1fr)_auto] gap-x-3">
          <span className={labelClass(prominent)}>{label}</span>{" "}
          <span className={cn("col-span-2 row-start-2", subClass)}>{sub}</span>{" "}
          <span className="col-start-2 row-start-1 text-body whitespace-nowrap text-muted-foreground">
            {value}
          </span>
        </span>
      ) : (
        <span className="flex min-w-0 flex-1 flex-wrap items-center justify-between gap-x-3">
          {sub ? (
            <span className="flex min-w-0 flex-1 basis-auto flex-col">
              <span className={labelClass(prominent)}>{label}</span>{" "}
              {/* The summary wraps rather than ends in an ellipsis: two lines at most. */}
              <span className={subClass}>{sub}</span>
            </span>
          ) : (
            <span className={cn("flex-1 basis-auto", labelClass(prominent))}>{label}</span>
          )}
          {value != null && (
            <>
              {" "}
              <span className="min-w-0 text-body break-words text-muted-foreground">{value}</span>
            </>
          )}
        </span>
      )}
      {Chevron && (
        <Chevron
          data-slot="row-chevron"
          aria-hidden="true"
          className="size-4 shrink-0 text-muted-foreground"
        />
      )}
    </>
  );
}

// A label and its sub run on over as many lines as the text size needs: at the largest sizes a
// cut word cannot be read, and the row grows with it.
const labelClass = (prominent?: boolean) =>
  cn("min-w-0 break-words", prominent ? "text-title-compact" : "text-body font-semibold");

const subClass =
  "break-words text-(length:--text-secondary) leading-(--text-secondary--line-height) text-muted-foreground";

// A destructive label sits alone in the middle of its row; a prominent row is taller.
const rowClass = ({ prominent, destructive }: RowProps, className?: string) =>
  cn(row, prominent && "min-h-18", destructive && "justify-center", className);

type AnchorRowProps = RowProps & Omit<ComponentProps<"a">, keyof RowProps>;

export const RowAnchor = forwardRef<HTMLAnchorElement, AnchorRowProps>(function RowAnchor(
  {
    icon,
    leading,
    label,
    sub,
    value,
    trailing,
    prominent,
    destructive,
    valueBeside,
    className,
    ...rest
  },
  ref,
) {
  const props = {
    icon,
    leading,
    label,
    sub,
    value,
    trailing,
    prominent,
    destructive,
    valueBeside,
  };
  return (
    <a ref={ref} {...rest} className={rowClass(props, className)}>
      <RowContent {...props} />
    </a>
  );
});

export const RowLink = createLink(RowAnchor);

export function RowButton({
  icon,
  leading,
  label,
  sub,
  value,
  trailing,
  prominent,
  destructive,
  valueBeside,
  className,
  type = "button",
  ...rest
}: RowProps & Omit<ComponentProps<"button">, keyof RowProps>) {
  const props = {
    icon,
    leading,
    label,
    sub,
    value,
    trailing,
    prominent,
    destructive,
    valueBeside,
  };
  return (
    <button type={type} {...rest} className={rowClass(props, className)}>
      <RowContent {...props} />
    </button>
  );
}

// An on/off row: the whole row is the switch, named by its label then its sub, so what a screen
// reader says starts with what the eye reads. The off track is the input token, which keeps 3:1 on
// the card in both themes; the knob slides only when motion is allowed.
export function RowSwitch({
  icon,
  label,
  sub,
  checked,
  onCheckedChange,
  className,
  onClick,
  ...rest
}: {
  icon?: LucideIcon;
  label: string;
  sub?: string;
  checked: boolean;
  onCheckedChange: (next: boolean) => void;
} & Omit<ComponentProps<"button">, "onChange" | "role">) {
  return (
    <button
      {...rest}
      type="button"
      role="switch"
      aria-checked={checked}
      className={cn(row, className)}
      onClick={(e) => {
        onClick?.(e);
        haptic("selection");
        onCheckedChange(!checked);
      }}
    >
      <RowContent icon={icon} label={label} sub={sub} />
      <span
        data-slot="switch-track"
        aria-hidden="true"
        className={cn(
          "flex h-[31px] w-[51px] shrink-0 items-center rounded-round p-0.5 motion-safe:transition-colors duration-(--tint-duration)",
          checked ? "bg-primary" : "bg-input",
        )}
      >
        {/* A white knob, except on the dark theme's light accent, where it takes the card's colour. */}
        <span
          data-slot="switch-knob"
          className={cn(
            "size-[27px] rounded-round shadow-xs motion-safe:transition-transform duration-(--slide-duration) ease-nav",
            checked ? "translate-x-5 bg-surface" : "bg-surface dark:bg-foreground",
          )}
        />
      </span>
    </button>
  );
}

// A row that only reads: no press tint, no focus. Its label and detail wrap rather than end in
// an ellipsis, since what it says (a refusal and its reason) must be read whole.
export function RowText({
  label,
  detail,
  icon,
}: {
  label: string;
  detail?: string;
  icon?: LucideIcon;
}) {
  if (icon)
    return (
      <div className="flex min-h-14 items-center gap-3 px-4 py-2">
        <RowContent icon={icon} label={label} sub={detail} />
      </div>
    );
  return (
    <div className="flex min-h-14 flex-col justify-center px-4 py-2">
      <span className="text-body font-semibold break-words">{label}</span>
      {detail && (
        <>
          {" "}
          <span className="text-(length:--text-secondary) leading-(--text-secondary--line-height) break-words text-muted-foreground">
            {detail}
          </span>
        </>
      )}
    </div>
  );
}

// One card of rows under an optional section label; each child is one row. The footer, under
// the card, is read as the list's description.
export function GroupedList({
  label,
  footer,
  children,
}: {
  label?: string;
  footer?: ReactNode;
  children: ReactNode;
}) {
  const id = useId();
  const footerId = useId();
  return (
    <section aria-labelledby={label ? id : undefined} className="flex flex-col gap-2">
      {label && (
        <h2 id={id} className={sectionLabel}>
          {label}
        </h2>
      )}
      {/* Named by its section alone, so a screen reader says the group's name once. */}
      <ul aria-describedby={footer ? footerId : undefined} className={groupCard}>
        {Children.map(children, (child) => (child == null ? null : <li>{child}</li>))}
      </ul>
      {footer && (
        <p
          id={footerId}
          className="px-4 text-(length:--text-secondary) leading-(--text-secondary--line-height) text-muted-foreground"
        >
          {footer}
        </p>
      )}
    </section>
  );
}

// The 28 px tile that numbers a row: the preview's exercises, a past session's cards.
export function NumberTile({ n }: { n: number }) {
  return (
    <span
      aria-hidden
      className="grid size-7 shrink-0 place-items-center rounded-icon bg-track text-(length:--text-secondary) font-semibold text-muted-foreground tabular-nums"
    >
      {n}
    </span>
  );
}

// The kit's empty list: read from the left like the rows it stands in for, drawn by its caller
// inside a grouped card. A quiet one stands in a list that will fill by itself: a regular
// sentence over a smaller muted line, with no action to call for.
export function EmptyState({
  sentence,
  precision,
  action,
  quiet,
}: {
  sentence: string;
  precision: string;
  action: ReactNode;
  quiet?: boolean;
}) {
  return (
    <div
      className={cn("flex flex-col items-start p-4 text-left", quiet ? "gap-0.5 py-3.5" : "gap-3")}
    >
      <p className={quiet ? "text-body" : "text-body font-semibold"}>{sentence}</p>
      <p
        className={`text-muted-foreground ${quiet ? "text-(length:--text-secondary) leading-(--text-secondary--line-height)" : "text-body"}`}
      >
        {precision}
      </p>
      {action}
    </div>
  );
}

// For data that comes from the network only: local data is already there on the first frame, so
// it never shows a skeleton. Static on purpose, a shimmer would be motion with no meaning.
export function SkeletonRows({ count }: { count: number }) {
  return (
    <div aria-hidden="true" className={groupCard}>
      {Array.from({ length: count }, (_, i) => (
        <div
          key={i}
          data-slot="skeleton-row"
          className="flex min-h-14 items-center gap-3 px-4 py-2"
        >
          <div className="size-7 shrink-0 rounded-icon bg-track" />
          <div className="flex flex-1 flex-col gap-2">
            <div className="h-3 w-1/2 rounded-round bg-track" />
            <div className="h-3 w-1/3 rounded-round bg-track" />
          </div>
        </div>
      ))}
    </div>
  );
}
