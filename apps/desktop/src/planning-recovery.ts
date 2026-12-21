// Presentation only; activation and file validation remain host-owned.
import type { PlanningActivationMode } from '@taskly/core';
export type RecoveryMode=Exclude<PlanningActivationMode,'active'>|'unavailable';
type TextPair=readonly [string,string];
type RecoveryPresentation={title:TextPair;message:TextPair;action:'new'|'upgrade'|'select'|'retry'};
const messages:Record<RecoveryMode,RecoveryPresentation>={
  fresh:{title:['首次使用','Welcome to Taskly'],message:['创建新数据库，或打开已有 V6 数据库。','Create a new database or open an existing V6 database.'],action:'new'},
  'legacy-present':{title:['发现旧版数据库','Existing database found'],message:['将已关闭的 V5 数据库升级为独立副本，原文件保留。','Upgrade a closed V5 database to a separate copy. The original is retained.'],action:'upgrade'},
  'legacy-missing':{title:['找不到旧版数据库','Previous database missing'],message:['请找回旧文件或恢复备份。不会自动创建替代数据库。','Locate the old file or restore a backup. No replacement is created automatically.'],action:'select'},
  'legacy-invalid':{title:['旧版配置异常','Legacy configuration unavailable'],message:['检查旧版配置，或明确选择有效数据库。','Check the previous configuration or explicitly open a valid database.'],action:'select'},
  'selection-missing':{title:['找不到上次的数据库','Selected database missing'],message:['打开有效数据库或恢复备份。不会自动创建替代数据库。','Open a valid database or restore a backup. No replacement is created automatically.'],action:'select'},
  'selection-invalid':{title:['数据库选择记录异常','Invalid database selection record'],message:['在应用外修复选择记录，再重新检查。不会覆盖该记录。','Repair the selection record outside Taskly and retry. It will not be overwritten.'],action:'retry'},
  'selection-unavailable':{title:['数据库验证失败','Database validation failed'],message:['原文件保留。请重试，选择有效数据库或恢复备份。','The original is retained. Retry, open a valid database or restore a backup.'],action:'select'},
  unavailable:{title:['数据库管理不可用','Database management unavailable'],message:['请重新检查。不会自动创建数据库。','Retry the check. No database is created automatically.'],action:'retry'},
};
export function recoveryPresentation(mode:RecoveryMode):RecoveryPresentation {
  return messages[mode];
}
