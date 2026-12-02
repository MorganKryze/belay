import { expect, type Page, test } from "@playwright/test";
import { fakeServer } from "./fake-server";

// A phone, and a first session: no load from last time, so no warm-up until one is typed.
test.use({ locale: "en-US", timezoneId: "Europe/Paris", viewport: { width: 390, height: 844 } });

const bench = (page: Page) => page.getByRole("region", { name: /^Barbell bench press/ });
const load = (page: Page) => bench(page).getByRole("textbox", { name: "Load of set 1, kg" });
const reps = (page: Page) => bench(page).getByRole("textbox", { name: "Reps of set 1" });
const warmReps = (page: Page) => bench(page).getByRole("textbox", { name: /^Reps of warm-up/ });

test("reps tapped in after a first load land in the set being typed, not in a warm-up", async ({
  page,
}) => {
  await fakeServer(page, { changes: [] });
  await page.goto("/workout?start=A");
  await expect(page.locator(".launch")).toBeHidden();
  await expect(load(page)).toHaveValue("");
  await expect(warmReps(page)).toHaveCount(0);

  // The person aims at the reps cell where it stands, types the load, then taps there.
  await load(page).scrollIntoViewIfNeeded();
  const box = (await reps(page).boundingBox())!;
  await load(page).click();
  await page.keyboard.type("80");
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  await page.keyboard.type("8");

  await expect(load(page)).toHaveValue("80");
  await expect(reps(page)).toHaveValue("8");
  await expect(reps(page)).toBeFocused();
  // The warm-ups come from the load once it is in, and none of them took the reps.
  await expect(warmReps(page).first()).toBeVisible();
  for (const cell of await warmReps(page).all()) await expect(cell).not.toHaveValue("8");
});
