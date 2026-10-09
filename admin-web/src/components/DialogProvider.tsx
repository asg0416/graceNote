'use client';

import React, {
    createContext,
    useCallback,
    useContext,
    useEffect,
    useMemo,
    useRef,
    useState,
} from 'react';

export type DialogOptions = {
    title?: string;
    confirmLabel?: string;
    cancelLabel?: string;
    destructive?: boolean;
    defaultValue?: string;
    placeholder?: string;
    required?: boolean;
    inputLabel?: string;
};

type AlertRequest = {
    id: number;
    kind: 'alert';
    message: React.ReactNode;
    options?: DialogOptions;
    resolve: () => void;
};

type ConfirmRequest = {
    id: number;
    kind: 'confirm';
    message: React.ReactNode;
    options?: DialogOptions;
    resolve: (value: boolean) => void;
};

type PromptRequest = {
    id: number;
    kind: 'prompt';
    message: React.ReactNode;
    options?: DialogOptions;
    resolve: (value: string | null) => void;
};

type DialogRequest = (AlertRequest | ConfirmRequest | PromptRequest) & {
    returnFocus?: HTMLElement;
};
type DialogResult = void | boolean | string | null;
type DialogHandler = (request: DialogRequest) => void;

let nextRequestId = 1;
let activeHandler: DialogHandler | null = null;
const waitingRequests: DialogRequest[] = [];

function enqueue(request: DialogRequest): void {
    // Capture before a caller's busy state disables its initiating button.
    if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
        request.returnFocus = document.activeElement;
    }
    if (activeHandler) {
        activeHandler(request);
        return;
    }

    waitingRequests.push(request);
}

export const dialog = {
    alert(message: React.ReactNode, options?: DialogOptions): Promise<void> {
        return new Promise((resolve) => {
            enqueue({ id: nextRequestId++, kind: 'alert', message, options, resolve });
        });
    },
    confirm(message: React.ReactNode, options?: DialogOptions): Promise<boolean> {
        return new Promise((resolve) => {
            enqueue({ id: nextRequestId++, kind: 'confirm', message, options, resolve });
        });
    },
    prompt(message: React.ReactNode, options?: DialogOptions): Promise<string | null> {
        return new Promise((resolve) => {
            enqueue({ id: nextRequestId++, kind: 'prompt', message, options, resolve });
        });
    },
};

export type DialogApi = typeof dialog;

function registerDialogHandler(handler: DialogHandler): () => void {
    activeHandler = handler;
    const queued = waitingRequests.splice(0);
    queued.forEach(handler);

    return () => {
        if (activeHandler === handler) {
            activeHandler = null;
        }
    };
}

const DialogContext = createContext<DialogApi>(dialog);

export function useDialog(): DialogApi {
    return useContext(DialogContext);
}

type NativeDialogProps = {
    request?: DialogRequest;
    onComplete: (result: DialogResult) => void;
};

function NativeDialog({ request, onComplete }: NativeDialogProps) {
    const dialogRef = useRef<HTMLDialogElement>(null);
    const inputRef = useRef<HTMLInputElement>(null);
    const primaryButtonRef = useRef<HTMLButtonElement>(null);
    const cancelButtonRef = useRef<HTMLButtonElement>(null);
    const settledRef = useRef(false);
    const [inputValue, setInputValue] = useState(() => (
        request?.kind === 'prompt' ? request.options?.defaultValue ?? '' : ''
    ));

    useEffect(() => {
        settledRef.current = false;

        const element = dialogRef.current;
        if (!request || !element) return;

        if (!element.open) {
            element.showModal();
        }

        const focusTarget = request.kind === 'prompt'
            ? inputRef.current
            : request.kind === 'confirm' ? cancelButtonRef.current : primaryButtonRef.current;
        const frame = window.requestAnimationFrame(() => focusTarget?.focus({ preventScroll: true }));

        return () => {
            window.cancelAnimationFrame(frame);
            if (element.open) element.close();
        };
    }, [request]);

    if (!request) return null;

    const complete = (result: DialogResult) => {
        if (settledRef.current) return;
        settledRef.current = true;
        if (dialogRef.current?.open) dialogRef.current.close();
        onComplete(result);
        window.requestAnimationFrame(() => {
            const target = request.returnFocus;
            const openDialogs = document.querySelectorAll('dialog[open]');
            const topDialog = openDialogs.item(openDialogs.length - 1);
            if (target?.isConnected && (!topDialog || topDialog.contains(target))) {
                target.focus({ preventScroll: true });
            }
        });
    };

    const cancelResult: DialogResult = request.kind === 'alert'
        ? undefined
        : request.kind === 'confirm'
            ? false
            : null;
    const title = request.options?.title ?? (
        request.kind === 'alert' ? '알림' : request.kind === 'confirm' ? '확인' : '입력'
    );
    const titleId = `app-dialog-title-${request.id}`;
    const descriptionId = `app-dialog-description-${request.id}`;
    const isPrompt = request.kind === 'prompt';
    const confirmLabel = request.options?.confirmLabel ?? '확인';
    const cancelLabel = request.options?.cancelLabel ?? '취소';

    const handleCancel = (event: React.SyntheticEvent<HTMLDialogElement>) => {
        event.preventDefault();
        complete(cancelResult);
    };

    const handleSubmit = (event: React.FormEvent<HTMLFormElement>) => {
        event.preventDefault();
        if (isPrompt) {
            if (request.options?.required && !inputValue.trim()) return;
            complete(inputValue);
            return;
        }
        complete(true);
    };

    return (
        <dialog
            ref={dialogRef}
            aria-labelledby={titleId}
            aria-describedby={descriptionId}
            onCancel={handleCancel}
            onClick={(event) => {
                if (event.target === event.currentTarget) complete(cancelResult);
            }}
            className="fixed inset-0 z-[120] m-0 h-full max-h-none w-full max-w-none bg-transparent p-4 backdrop:bg-slate-950/55 sm:p-6"
        >
            <div
                className="flex min-h-full items-center justify-center"
                onClick={(event) => {
                    if (event.target === event.currentTarget) complete(cancelResult);
                }}
            >
                <form
                    method="dialog"
                    onSubmit={handleSubmit}
                    className="flex max-h-[calc(100dvh-3rem)] w-full max-w-md flex-col overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-2xl outline-none dark:border-slate-700 dark:bg-slate-900"
                >
                    <div className="shrink-0 border-b border-slate-100 px-5 py-4 dark:border-slate-800 sm:px-6">
                        <h2 id={titleId} className="text-lg font-bold tracking-tight text-slate-950 dark:text-white">
                            {title}
                        </h2>
                    </div>
                    <div className="min-h-0 space-y-4 overflow-y-auto px-5 py-5 sm:px-6">
                        <div id={descriptionId} className="whitespace-pre-line text-sm leading-6 text-slate-600 dark:text-slate-300">
                            {request.message}
                        </div>
                        {isPrompt && (
                            <label className="block space-y-2 text-sm font-semibold text-slate-800 dark:text-slate-200">
                                <span>{request.options?.inputLabel ?? '내용'}</span>
                                <input
                                    ref={inputRef}
                                    value={inputValue}
                                    onChange={(event) => setInputValue(event.target.value)}
                                    placeholder={request.options?.placeholder}
                                    required={request.options?.required}
                                    className="w-full rounded-xl border border-slate-300 bg-white px-3 py-2.5 text-sm font-normal text-slate-900 outline-none transition focus:border-[#D2470D] focus:ring-2 focus:ring-[#D2470D]/20 dark:border-slate-600 dark:bg-slate-950 dark:text-white"
                                />
                            </label>
                        )}
                    </div>
                    <div className="flex shrink-0 justify-end gap-2 border-t border-slate-100 bg-slate-50/80 px-5 py-4 dark:border-slate-800 dark:bg-slate-950/50 sm:px-6">
                        {request.kind !== 'alert' && (
                            <button
                                ref={cancelButtonRef}
                                type="button"
                                onClick={() => complete(cancelResult)}
                                className="rounded-xl border border-slate-300 bg-white px-4 py-2.5 text-sm font-semibold text-slate-700 transition hover:bg-slate-100 focus:outline-none focus:ring-2 focus:ring-slate-400/40 dark:border-slate-600 dark:bg-slate-900 dark:text-slate-200 dark:hover:bg-slate-800"
                            >
                                {cancelLabel}
                            </button>
                        )}
                        <button
                            ref={primaryButtonRef}
                            type="submit"
                            className={
                                request.options?.destructive
                                    ? 'rounded-xl bg-rose-600 px-4 py-2.5 text-sm font-semibold text-white transition hover:bg-rose-700 focus:outline-none focus:ring-2 focus:ring-rose-500/40'
                                    : 'rounded-xl bg-[#D2470D] px-4 py-2.5 text-sm font-semibold text-white transition hover:bg-[#B83D0B] focus:outline-none focus:ring-2 focus:ring-[#D2470D]/40'
                            }
                        >
                            {request.kind === 'alert' ? '확인' : confirmLabel}
                        </button>
                    </div>
                </form>
            </div>
        </dialog>
    );
}

export function DialogProvider({ children }: { children: React.ReactNode }) {
    const [requests, setRequests] = useState<DialogRequest[]>([]);
    const currentRequest = requests[0];

    const handleRequest = useCallback((request: DialogRequest) => {
        setRequests((current) => [...current, request]);
    }, []);

    useEffect(() => registerDialogHandler(handleRequest), [handleRequest]);

    const complete = useCallback((result: DialogResult) => {
        if (!currentRequest) return;

        if (currentRequest.kind === 'alert') currentRequest.resolve();
        if (currentRequest.kind === 'confirm' && typeof result === 'boolean') currentRequest.resolve(result);
        if (currentRequest.kind === 'prompt' && (typeof result === 'string' || result === null)) currentRequest.resolve(result);

        setRequests((current) => current[0]?.id === currentRequest.id ? current.slice(1) : current);
    }, [currentRequest]);

    const api = useMemo(() => dialog, []);

    return (
        <DialogContext.Provider value={api}>
            {children}
            <NativeDialog
                key={currentRequest?.id ?? 'empty'}
                request={currentRequest}
                onComplete={complete}
            />
        </DialogContext.Provider>
    );
}
