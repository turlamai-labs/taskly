// Coalesced read invalidation for one workspace lifetime. The caller owns
// its database generation, view, draft and operation serialization.
type RefreshOptions = {
  blocked: () => boolean;
  refresh: () => Promise<void>;
  onError: (error: unknown) => void;
};

export function createRefreshQueue(options: RefreshOptions) {
  let pending = false;
  let scheduled = false;
  let running = false;
  let disposed = false;

  function resume(): void {
    if (disposed || scheduled || running || !pending || options.blocked()) return;
    scheduled = true;
    queueMicrotask(() => {
      scheduled = false;
      // State can change between scheduling and entering this microtask.
      if (disposed || running || !pending || options.blocked()) return;
      pending = false;
      running = true;
      void drain();
    });
  }

  async function drain(): Promise<void> {
    try {
      await options.refresh();
    } catch (error) {
      if (!disposed) options.onError(error);
    } finally {
      running = false;
      // A new invalidation during this read requires a follow-up, but
      // a failed read alone never schedules a retry.
      resume();
    }
  }

  return {
    invalidate(): void {
      if (disposed) return;
      pending = true;
      resume();
    },
    resume,
    dispose(): void {
      disposed = true;
      pending = false;
    },
  };
}
