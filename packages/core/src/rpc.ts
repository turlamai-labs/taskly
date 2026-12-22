// Generated from glaze-schema.json by scripts/gen-rpc-types.py — do not edit.
// Regenerate: pnpm gen:rpc (review the diff; the schema is the single source).

import { apiPost } from './bridge';

// ---- records (camelCase DTOs from Glaze) ----

export interface AppInfo {
  version: string;
  platform: string;
  architecture: string;
  configPath: string;
}

export interface UpdateCheck {
  status: string;
  error: string | null;
  currentVersion: string;
  availableVersion: string | null;
  build: number | null;
  publishedAt: string | null;
  installer: string | null;
  sizeBytes: number | null;
}

export interface UpdateState {
  phase: string;
  percent: number;
  message: string | null;
  downloadedPath: string | null;
  availableVersion: string | null;
}

// ---- RPC surface ----

export const RPC_NAMES = [
  'app_info',
  'check_updates',
  'get_setting',
  'set_setting',
  'start_download',
  'update_state',
] as const;

export function appInfo(): Promise<AppInfo> {
  return apiPost<AppInfo>('api/rpc/app_info', {  });
}

export function checkUpdates(): Promise<UpdateCheck> {
  return apiPost<UpdateCheck>('api/rpc/check_updates', {  });
}

export function getSetting(key: string): Promise<string> {
  return apiPost<string>('api/rpc/get_setting', { key });
}

export function setSetting(key: string, value: string): Promise<string> {
  return apiPost<string>('api/rpc/set_setting', { key, value });
}

export function startDownload(): Promise<void> {
  return apiPost<null>('api/rpc/start_download', {  }).then(() => undefined);
}

export function updateState(): Promise<UpdateState> {
  return apiPost<UpdateState>('api/rpc/update_state', {  });
}
