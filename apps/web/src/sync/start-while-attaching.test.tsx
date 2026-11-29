import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderHook } from "@testing-library/react";
import type { ReactNode } from "react";
import { describe, expect, it, vi } from "vitest";
import { type OpenAccount, useStartWorkout } from "./account";
import type { AccountDb } from "./db";

describe("starting a séance", () => {
  it("is refused while this phone's records are being sent, and writes nothing", async () => {
    const transaction = vi.fn();
    const schedule = vi.fn();
    const account = {
      kind: "open",
      local: true,
      attaching: true,
      user: { id: "local-1", displayName: "" },
      db: { transaction } as unknown as AccountDb,
      engine: { schedule } as unknown as OpenAccount["engine"],
      erase: async () => {},
    } as OpenAccount;
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    );
    const { result } = renderHook(() => useStartWorkout(account), { wrapper });
    await expect(result.current("w1", "A", [])).rejects.toThrow("attaching");
    expect(transaction).not.toHaveBeenCalled();
    expect(schedule).not.toHaveBeenCalled();
  });
});
