export function iamMediaObjectPath(value: string | null | undefined, projectUrl: string): string | null {
    if (!value) return null;
    try {
        const url = new URL(value);
        if (url.origin !== new URL(projectUrl).origin) return null;
        const match = url.pathname.match(/^\/storage\/v1\/(?:object|render\/image)\/(?:public|sign|authenticated)\/iam-images\/(.+)$/);
        if (!match) return null;
        const path = decodeURIComponent(match[1]);
        if (/[\u0000-\u001f]/.test(path) || path.split('/').some(part => part === '.' || part === '..')) return null;
        return path;
    } catch {
        return null;
    }
}
