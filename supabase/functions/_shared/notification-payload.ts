export function notificationRecordMatchesCurrent(
  incoming: Record<string, unknown> | null | undefined,
  current: Record<string, unknown> | null | undefined,
  fields: readonly string[],
): boolean {
  if (!incoming || !current) return false;
  return fields.every((field) => {
    if (!Object.prototype.hasOwnProperty.call(incoming, field)) return true;
    return (incoming[field] ?? null) === (current[field] ?? null);
  });
}
