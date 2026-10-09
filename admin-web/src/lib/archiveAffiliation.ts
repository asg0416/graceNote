// Future active periods also reserve an affiliation; an expired period does not.
export function isOpenAffiliation(
    row: { status: string | null; ends_at: string | null },
    now = Date.now(),
): boolean {
    if (row.status !== 'active') return false;
    if (!row.ends_at) return true;
    const end = Date.parse(row.ends_at);
    return Number.isFinite(end) && end > now;
}
