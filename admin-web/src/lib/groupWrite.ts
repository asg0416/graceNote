type GroupUpdate = {
    name: string;
    color_hex?: string;
    active_from?: string | null;
    ended_at?: string | null;
    is_new_member_group?: boolean;
    climbing_threshold?: number | null;
};

type GroupClient = {
    from(table: 'groups'): {
        update(values: GroupUpdate): {
            eq(column: 'id', value: string): {
                select(columns: 'id'): {
                    single(): PromiseLike<{ data: { id: string } | null; error: { message?: string } | null }>;
                };
            };
        };
    };
};

// The database trigger updates the active directory projection in this same transaction.
export async function updateGroupDetails(client: GroupClient, id: string, values: GroupUpdate) {
    const name = values.name.trim();
    if (!id || !name) throw new Error('조와 조 이름을 확인해 주세요.');
    const { data, error } = await client.from('groups')
        .update({ ...values, name }).eq('id', id).select('id').single();
    if (error) throw new Error(error.message || '조 정보를 저장하지 못했습니다.');
    if (data?.id !== id) throw new Error('변경된 조를 확인하지 못했습니다.');
    return data;
}
