// A popup has a single save in flight and one acknowledged commit.
type CaptureOperations = {
  save: (text: string) => Promise<boolean>;
  close: () => Promise<void>;
  committed: () => void;
  changed: (locked: boolean) => void;
};

export function createCaptureFlow(ops: CaptureOperations) {
  let inFlight = false;
  let saved = false;
  let closed = false;

  async function run(action: () => Promise<void>): Promise<void> {
    if (inFlight || closed) return;
    inFlight = true;
    ops.changed(true);
    try {
      await action();
    } finally {
      inFlight = false;
      ops.changed(saved || closed);
    }
  }

  async function close(): Promise<void> {
    await ops.close();
    closed = true;
  }

  return {
    busy: () => inFlight,
    submit: (raw: string) => run(async () => {
      if (!saved) {
        if (!raw.trim() || !await ops.save(raw)) return;
        // From here on only close can be retried, never the acknowledged write.
        saved = true;
        ops.committed();
      }
      await close();
    }),
    dismiss: () => run(close),
  };
}
