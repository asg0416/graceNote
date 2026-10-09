/** Development clones can inspect target calculation, but must never deliver. */
export const DEVELOPMENT_PROJECT_REF = "eftdfxmdiefdduksdpwg";

export function isDevelopmentDeliveryDisabled(
  supabaseUrl: string,
  dryRun = false,
): boolean {
  return supabaseUrl.includes(DEVELOPMENT_PROJECT_REF) && !dryRun;
}
