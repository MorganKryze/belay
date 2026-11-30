// The open account's Health run, as the attach's seal reaches it: the seal stops the run and
// waits for the batch Health is answering to be recorded before the local store closes, so no
// weigh-in reaches Health without its entry moving with the attach.
let quiet: (() => Promise<void>) | null = null;

export const setHealthQuiet = (q: (() => Promise<void>) | null): void => {
  quiet = q;
};
export const quietHealthRun = async (): Promise<void> => {
  await quiet?.();
};
