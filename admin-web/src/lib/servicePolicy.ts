import policy from '../../../assets/legal/service-policy.json';
export const servicePolicy = policy;
export type LegalDocumentKey = keyof typeof policy.documents;
export function isLegalDocumentKey(value: string): value is LegalDocumentKey {
    return Object.hasOwn(policy.documents, value);
}
