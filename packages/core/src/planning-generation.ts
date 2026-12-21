// One immutable generation per workspace. No state shared between clients.
export type PlanningPost = <T>(path: string, body?: unknown) => Promise<T>;
export function bindPlanningGeneration(post: PlanningPost, generation: number) {
  if (!Number.isSafeInteger(generation) || generation < 0) {
    throw new Error('Invalid planning workspace generation.');
  }
  return <T>(method: string, payload: object): Promise<T> =>
    post<T>('api/host/planning_candidate', { method, args: { generation, payload } });
}
