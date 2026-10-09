export const PRIVATE_INQUIRY_BUCKET = 'inquiry-private-images';
export const PRIVATE_INQUIRY_REFERENCE_PREFIX = `storage://${PRIVATE_INQUIRY_BUCKET}/`;
export const PRIVATE_INQUIRY_SIGNED_URL_TTL_SECONDS = 120;

type SigningClient = {
    storage: {
        from(bucket: string): {
            createSignedUrl(path: string, expiresIn: number): Promise<{
                data: { signedUrl: string } | null;
                error: unknown | null;
            }>;
        };
    };
};

function privatePath(reference: string): string | null | undefined {
    if (!reference.startsWith(PRIVATE_INQUIRY_REFERENCE_PREFIX)) return undefined;
    const path = reference.slice(PRIVATE_INQUIRY_REFERENCE_PREFIX.length);
    const parts = path.split('/');
    if (!path || path.startsWith('/') || parts.some(part => !part || part === '.' || part === '..')) return null;
    return path;
}

export async function resolveInquiryImageUrls(
    client: SigningClient,
    ownerId: string,
    references: unknown,
): Promise<Array<string | null>> {
    if (!Array.isArray(references)) return [];
    return Promise.all(references.map(async (reference): Promise<string | null> => {
        if (typeof reference !== 'string') return null;
        const path = privatePath(reference);
        if (path === undefined) return reference; // Existing public URLs remain compatible.
        if (path === null || path.split('/', 1)[0] !== ownerId) return null;
        try {
            const { data, error } = await client.storage
                .from(PRIVATE_INQUIRY_BUCKET)
                .createSignedUrl(path, PRIVATE_INQUIRY_SIGNED_URL_TTL_SECONDS);
            if (error || !data?.signedUrl) return null;
            return data.signedUrl;
        } catch {
            return null;
        }
    }));
}
